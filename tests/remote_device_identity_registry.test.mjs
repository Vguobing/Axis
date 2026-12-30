import test from 'node:test';
import assert from 'node:assert/strict';
import {createHash,generateKeyPairSync,randomBytes,sign,randomUUID} from 'node:crypto';
import {DatabaseSync} from 'node:sqlite';
import {mkdtempSync,rmSync,closeSync,openSync,fsyncSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {Worker} from 'node:worker_threads';
import {AxisStore} from '../services/host/store.mjs';
import {createDurableRemoteDeviceIdentityRegistry,migrateRemoteDeviceIdentityV2} from '../services/host/remote_device_identity_registry.mjs';
import {enrollmentTranscript} from '../services/host/remote_device_identity_contract.mjs';

const TABLE='axis_remote_device_identity_v2',label='iPhone 15 Pro Max';
const digest=x=>createHash('sha256').update(x).digest('hex');
function phone(){
  const {privateKey,publicKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),jwk=publicKey.export({format:'jwk'});
  const pub=Buffer.concat([Buffer.from([4]),Buffer.from(jwk.x,'base64url'),Buffer.from(jwk.y,'base64url')]).toString('base64url');
  return {pub,key:privateKey.export({type:'pkcs8',format:'pem'}),request(invitation,name=label){
    return {invitation,name,publicKey:pub,signature:sign('sha256',enrollmentTranscript(invitation,pub,name),{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url')};
  }};
}
const schema=(db,name)=>db.prepare('SELECT sql FROM sqlite_schema WHERE name=?').get(name)?.sql;
function fixture(t,{migrate=true}={}){
  const dir=mkdtempSync(join(tmpdir(),'axis-v2-identity-registry-')),path=join(dir,'dispose.sqlite'),admin=randomBytes(32).toString('base64url');
  let at=1_800_000_000_000,store,registry,backups=[];
  function open(){store=new AxisStore(path,admin,{clock:()=>at});}
  function scope(overrides={}){
    return Object.freeze({endpoint:'https://127.0.0.1:8044',tlsFingerprint:'a'.repeat(64),runtimeId:store.runtimeId,journalId:store.journalId,...overrides});
  }
  function backup(target){
    const backupPath=join(dir,'pre-migrate-'+randomUUID()+'.sqlite');
    closeSync(openSync(backupPath,'wx',0o600));
    target.db.prepare('VACUUM INTO ?').run(backupPath);
    const fd=openSync(backupPath,'r+');try{fsyncSync(fd);}finally{closeSync(fd);}
    backups.push(backupPath);return true;
  }
  function install(){migrateRemoteDeviceIdentityV2(store,{backupBeforeMigration:backup});registry=createDurableRemoteDeviceIdentityRegistry(store,{allowTestLoopback:true});}
  function close(){registry?.close();store?.close();registry=null;store=null;}
  function reopen(){close();open();registry=createDurableRemoteDeviceIdentityRegistry(store,{allowTestLoopback:true});}
  open();if(migrate)install();t.after(()=>{close();rmSync(dir,{recursive:true,force:true});});
  return {get store(){return store;},get registry(){return registry;},scope,install,backup,backups,path,admin,reopen,advance:n=>at+=n,get clock(){return at;}};
}
function enroll(f,p,scope=f.scope(),name=label){return f.registry.consume(p.request(f.registry.issue(f.admin,scope),name),scope);}
function rotate(f,p,id,scope=f.scope()){return f.registry.consume(p.request(f.registry.issue(f.admin,scope,{mode:'rotate',target:id})),scope);}
function oldReceipt(f,token,scope){
  const actor=f.store.auth(token,{remoteScope:scope});
  const session=f.store.db.prepare('SELECT session_id FROM workspace_sessions LIMIT 1').get().session_id;
  const requestId=randomUUID(),body='synthetic workbench request',sent=f.store.workbench.send(actor,session,{requestId,body});
  return {lookup:{kind:'message',target:session,requestId,digest:digest(JSON.stringify(body))},sent,actor,session};
}
function bindingLookup(f,token,scope,receipt){
  return f.store.workbench.recovery(f.store.auth(token,{remoteScope:scope}),receipt.lookup);
}

test('additive migration backs up v1 rows and exact schema; old actors, journal, receipts unchanged on reopen',t=>{
  const f=fixture(t,{migrate:false}),scope=f.scope(),tableBefore=schema(f.store.db,'devices'),journal=f.store.journalId;
  const first=f.store.issueRemoteDevice(label,scope),second=f.store.issueRemoteDevice(label,scope),third=f.store.issueRemoteDevice(label,scope);
  const receipt=oldReceipt(f,first.token,scope);
  const before=f.store.devices({role:'admin'}),events=f.store.db.prepare('SELECT COUNT(*) AS n FROM events').get().n;
  assert.throws(()=>migrateRemoteDeviceIdentityV2(f.store),/migration_backup_required/);
  assert.throws(()=>migrateRemoteDeviceIdentityV2(f.store,{backupBeforeMigration:()=>false}),/migration_backup_required/);
  assert.equal(schema(f.store.db,TABLE),undefined);
  f.install();
  assert.equal(f.backups.length,1);
  const backup=new DatabaseSync(f.backups[0],{readOnly:true});t.after(()=>backup.close());
  assert.equal(schema(backup,TABLE),undefined);
  assert.equal(backup.prepare('SELECT COUNT(*) AS n FROM devices').get().n,3);
  assert.equal(schema(f.store.db,'devices'),tableBefore);
  assert.equal(f.store.db.prepare('PRAGMA user_version').get().user_version,3);
  assert.equal(backup.prepare('PRAGMA user_version').get().user_version,2);
  assert.equal(f.store.db.prepare('SELECT COUNT(*) AS n FROM events').get().n,events);
  assert.deepEqual(f.store.devices({role:'admin'}),before);
  migrateRemoteDeviceIdentityV2(f.store);assert.equal(f.backups.length,1);
  f.reopen();assert.equal(f.store.journalId,journal);assert.deepEqual(f.store.devices({role:'admin'}),before);
  assert.equal(bindingLookup(f,first.token,scope,receipt).state,'committed');
  assert.equal(f.store.auth(second.token,{remoteScope:scope}).id,second.device.id);
  assert.equal(f.store.auth(third.token,{remoteScope:scope}).id,third.device.id);
});

test('durable same installation rotates after expiry/reopen while preserving actor receipts; same name distinct phones untouched',t=>{
  const f=fixture(t),scope=f.scope(),a=phone(),b=phone(),first=enroll(f,a),other=enroll(f,b);
  const receipt=oldReceipt(f,first.token,scope);
  assert.notEqual(first.device.id,other.device.id);
  const outstanding=f.registry.issue(f.admin,scope,{mode:'rotate',target:first.device.id});
  f.reopen();
  assert.throws(()=>f.registry.consume(a.request(outstanding),scope),/invitation_denied/);
  assert.throws(()=>enroll(f,a),/identity_exists/);
  assert.equal(f.store.auth(first.token,{remoteScope:scope}).id,first.device.id);
  f.advance(86_400_001);
  assert.throws(()=>f.store.auth(first.token,{remoteScope:scope}),e=>e.status===401);
  const renewed=rotate(f,a,first.device.id);
  assert.equal(renewed.device.id,first.device.id);assert.equal(renewed.device.createdAt,first.device.createdAt);
  assert.equal(renewed.device.expiresAt-renewed.credentialIssuedAt,86_400_000);
  assert.equal(bindingLookup(f,renewed.token,scope,receipt).state,'committed');
  assert.equal(f.store.workbench.send(f.store.auth(renewed.token,{remoteScope:scope}),receipt.session,{requestId:receipt.lookup.requestId,body:'synthetic workbench request'}).replayed,true);
  f.reopen();
  assert.equal(f.store.auth(renewed.token,{remoteScope:scope}).id,first.device.id);
  assert.throws(()=>f.store.auth(first.token,{remoteScope:scope}),e=>e.status===401);
  assert.equal(f.store.devices({role:'admin'}).length,2);
  assert.equal(f.store.db.prepare(`SELECT generation FROM ${TABLE} WHERE actor_id=?`).get(first.device.id).generation,2);
});

test('legacy bind requires current exact bearer, unchanged scope and explicit admin; no ambiguous-name dedup or implicit privilege',t=>{
  const f=fixture(t,{migrate:false}),scope=f.scope(),p=phone(),a=f.store.issueRemoteDevice(label,scope),b=f.store.issueRemoteDevice(label,scope),c=f.store.issueRemoteDevice(label,scope);
  f.install();
  const receipt=oldReceipt(f,a.token,scope);
  assert.throws(()=>f.registry.issue(a.token,scope,{mode:'bind-legacy',target:a.device.id}),e=>e.status===401||e.status===403);
  const wrong=f.registry.issue(f.admin,scope,{mode:'bind-legacy',target:a.device.id});
  assert.throws(()=>f.registry.consume(p.request(wrong),scope,{legacyBearer:b.token}),/target_denied/);
  const correct=f.registry.issue(f.admin,scope,{mode:'bind-legacy',target:a.device.id});
  const bound=f.registry.consume(p.request(correct),scope,{legacyBearer:a.token});
  assert.equal(bound.device.id,a.device.id);
  assert.equal(f.store.devices({role:'admin'}).length,3);
  assert.equal(bindingLookup(f,bound.token,scope,receipt).state,'committed');
  assert.equal(f.store.auth(b.token,{remoteScope:scope}).id,b.device.id);
  assert.equal(f.store.auth(c.token,{remoteScope:scope}).id,c.device.id);
  assert.throws(()=>f.store.auth(a.token,{remoteScope:scope}),e=>e.status===401);
  f.reopen();assert.throws(()=>enroll(f,p),/identity_exists/);
  assert.throws(()=>f.registry.issue(f.admin,scope,{mode:'bind-legacy',target:a.device.id}),/target_denied/);
});

test('explicit scope change updates existing metadata and invalidates old bearer; tombstone persists through reopen and FK prevents alias',t=>{
  const f=fixture(t),scope=f.scope(),otherScope=f.scope({endpoint:'https://127.0.0.1:8054',tlsFingerprint:'d'.repeat(64)}),a=phone(),first=enroll(f,a);
  const changed=rotate(f,a,first.device.id,otherScope);
  assert.equal(changed.device.id,first.device.id);
  assert.throws(()=>f.store.auth(first.token,{remoteScope:otherScope}),e=>e.status===401);
  assert.throws(()=>f.store.auth(changed.token,{remoteScope:scope}),e=>e.status===401);
  assert.equal(f.store.auth(changed.token,{remoteScope:otherScope}).id,first.device.id);
  const outstanding=f.registry.issue(f.admin,otherScope,{mode:'rotate',target:first.device.id});
  f.store.revoke({role:'admin',id:'host-admin'},first.device.id);
  assert.throws(()=>f.registry.consume(a.request(outstanding),otherScope),/target_denied/);
  f.reopen();
  assert.throws(()=>f.registry.issue(f.admin,otherScope,{mode:'rotate',target:first.device.id}),/target_denied/);
  assert.throws(()=>enroll(f,a,otherScope),/identity_exists/);
  assert.throws(()=>f.store.db.prepare('DELETE FROM devices WHERE id=?').run(first.device.id),/FOREIGN KEY/);
  assert.equal(f.store.devices({role:'admin'}).length,1);
});

test('rollback after post-identity write failure removes actor/scope/key and consumes invite; rotation failure preserves old token/generation',t=>{
  const f=fixture(t),scope=f.scope(),a=phone();
  const failEvent=()=>f.store.db.exec("CREATE TRIGGER stop_identity_event BEFORE INSERT ON events WHEN NEW.detail='v2' BEGIN SELECT RAISE(ABORT,'synthetic failure'); END;");
  const drop=()=>f.store.db.exec('DROP TRIGGER stop_identity_event;');
  failEvent();
  const invite=f.registry.issue(f.admin,scope),request=a.request(invite);
  assert.throws(()=>f.registry.consume(request,scope),/synthetic failure/);
  assert.equal(f.store.devices({role:'admin'}).length,0);
  assert.equal(f.store.db.prepare(`SELECT COUNT(*) AS n FROM ${TABLE}`).get().n,0);
  assert.equal(f.store.db.prepare("SELECT COUNT(*) AS n FROM axis_metadata WHERE key LIKE 'remote_scope:%'").get().n,0);
  assert.throws(()=>f.registry.consume(request,scope),/invitation_denied/);
  drop();const first=enroll(f,a),before=f.store.db.prepare(`SELECT * FROM ${TABLE}`).get();
  failEvent();assert.throws(()=>rotate(f,a,first.device.id),/synthetic failure/);
  assert.deepEqual(f.store.db.prepare(`SELECT * FROM ${TABLE}`).get(),before);
  assert.equal(f.store.auth(first.token,{remoteScope:scope}).id,first.device.id);
  drop();
});

test('malformed existing identity schema or inconsistent durable row fails closed, not rebuilt',t=>{
  const f=fixture(t),a=phone(),r=enroll(f,a);
  f.store.db.prepare(`UPDATE ${TABLE} SET fingerprint=? WHERE actor_id=?`).run('e'.repeat(64),r.device.id);
  assert.throws(()=>createDurableRemoteDeviceIdentityRegistry(f.store),/invalid_identity_row/);
  assert.throws(()=>migrateRemoteDeviceIdentityV2(f.store),/invalid_identity_row/);
  const another=fixture(t,{migrate:false});
  another.store.db.exec(`CREATE TABLE ${TABLE}(actor_id TEXT PRIMARY KEY)`);
  assert.throws(()=>migrateRemoteDeviceIdentityV2(another.store),/invalid_identity_schema/);
  assert.equal(another.store.db.prepare(`PRAGMA table_info(${TABLE})`).all().length,1);
  const lost=fixture(t);
  lost.store.db.exec(`DROP TABLE ${TABLE}`);
  assert.throws(()=>migrateRemoteDeviceIdentityV2(lost.store,{backupBeforeMigration:()=>true}),/invalid_identity_schema/);
  assert.equal(schema(lost.store.db,TABLE),undefined);
});

async function concurrent(t,f,p,mode,target=null){
  const workers=[];
  t.after(async()=>{await Promise.all(workers.map(w=>w.terminate()));});
  function ready(w){
    return new Promise((resolve,reject)=>{
      w.on('error',reject);w.once('message',m=>m.type==='ready'?resolve():reject(Error('unexpected readiness')));
      w.once('exit',code=>{if(code!==0)reject(Error('worker failed '+code));});
    });
  }
  const data={path:f.path,admin:f.admin,scope:f.scope(),key:p.key,pub:p.pub,mode,target,at:f.clock};
  for(let i=0;i<2;i++)workers.push(new Worker(new URL('./remote_device_identity_registry_worker.mjs',import.meta.url),{workerData:data}));
  const timeout=(promise)=>{let timer;return Promise.race([promise,new Promise((_,rej)=>{timer=setTimeout(()=>rej(Error('worker deadline')),8000);})]).finally(()=>clearTimeout(timer));};
  await timeout(Promise.all(workers.map(ready)));
  const results=workers.map(w=>new Promise((resolve,reject)=>{w.once('error',reject);w.once('message',m=>m.type==='result'?resolve(m):reject(Error('unexpected result')));}));
  const exits=workers.map(w=>new Promise((resolve,reject)=>w.once('exit',code=>code===0?resolve():reject(Error('worker failed '+code)))));
  workers.forEach(w=>w.postMessage('go'));
  const found=await timeout(Promise.all(results));
  await timeout(Promise.all(exits));
  return found;
}

test('concurrent separate database connections enrolling same public key commit one actor; stale rotating generation commits only once',async t=>{
  const f=fixture(t),scope=f.scope(),a=phone();
  const initial=await concurrent(t,f,a,'enroll');
  const winners=initial.filter(v=>v.result);
  assert.equal(winners.length,1);
  assert.deepEqual(initial.filter(v=>v.code).map(v=>v.code),['identity_exists']);
  assert.equal(f.store.devices({role:'admin'}).length,1);
  const first=winners[0].result;assert.equal(f.store.auth(first.token,{remoteScope:scope}).id,first.device.id);
  f.advance(1);
  const rotated=await concurrent(t,f,a,'rotate',first.device.id),renewed=rotated.filter(v=>v.result);
  assert.equal(renewed.length,1);
  assert.deepEqual(rotated.filter(v=>v.code).map(v=>v.code),['target_changed']);
  assert.equal(renewed[0].result.device.id,first.device.id);
  assert.equal(f.store.devices({role:'admin'}).length,1);
  assert.throws(()=>f.store.auth(first.token,{remoteScope:scope}),e=>e.status===401);
  assert.equal(f.store.auth(renewed[0].result.token,{remoteScope:scope}).id,first.device.id);
  assert.equal(f.store.db.prepare(`SELECT generation FROM ${TABLE} WHERE actor_id=?`).get(first.device.id).generation,2);
});

test('V3 preparation disables legacy remote issuance; existing actors and receipts stay intact',t=>{
  const f=fixture(t),scope=f.scope(),a=phone(),bound=enroll(f,a);
  assert.throws(()=>f.store.issueRemoteDevice(label,scope),e=>e.code==='remote_protocol_mismatch');
  assert.equal(f.store.devices({role:'admin'}).length,1);
  assert.equal(f.store.auth(bound.token,{remoteScope:scope}).id,bound.device.id);
  assert.equal(f.store.db.prepare(`SELECT COUNT(*) AS n FROM ${TABLE}`).get().n,1);
  assert.throws(()=>enroll(f,a),/identity_exists/);
  // Retained legacy actors are not silently removed or bound.
});

// These corrupted versions exist only in disposable fixture copies. Never
// reopen a partially migrated identity journal as ordinary V1.
test('version-marker-table mismatch rejects on host store open without repair',t=>{
  const f=fixture(t),g=fixture(t),h=fixture(t),k=fixture(t,{migrate:false});
  f.store.db.exec('PRAGMA user_version=2');
  g.store.db.prepare("DELETE FROM axis_metadata WHERE key='remote_device_identity_v2_schema'").run();
  h.store.db.exec(`DROP TABLE ${TABLE}`);
  k.store.db.exec('PRAGMA user_version=3');
  for(const sample of [f,g,h,k]){
    const before=sample.store.db.prepare('PRAGMA user_version').get().user_version;
    assert.throws(()=>new AxisStore(sample.path,sample.admin),/invalid_identity_schema/);
    assert.equal(sample.store.db.prepare('PRAGMA user_version').get().user_version,before);
  }
});
