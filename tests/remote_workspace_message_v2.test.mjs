// Real file-backed SQLite, real V2 enrollment signatures and exact internal
// host dispatch. No network listener, product activation or user data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash, generateKeyPairSync, randomBytes, randomUUID, sign } from 'node:crypto';
import { mkdtempSync,writeFileSync,rmSync,openSync,closeSync,fsyncSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join,resolve } from 'node:path';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { createRemoteStoreBridgeV2 } from '../services/host/remote_store_bridge_v2.mjs';
import { AxisStore } from '../services/host/store.mjs';
import { createDurableRemoteDeviceIdentityRegistry,migrateRemoteDeviceIdentityV2,migrateRemoteCredentialRenewalFixture,assertRemoteIdentitySchemaVersion } from '../services/host/remote_device_identity_registry.mjs';
import { enrollmentTranscript } from '../services/host/remote_device_identity_contract.mjs';
import { prepareRemoteWorkspaceMessageV2,createRemoteWorkspaceMessageV2 } from '../services/host/remote_workspace_message_v2.mjs';
const SHA=s=>createHash('sha256').update(s).digest('hex');
const digest=s=>SHA(JSON.stringify(s.trim()));
const key=()=>randomBytes(24).toString('hex');
const paths={status:'/api/remote/workspace-credential-v2',send:'/api/remote/workspace-message-v2',lookup:'/api/remote/workspace-message-lookup-v2'};
const burn='axis_remote_workspace_message_burn_v2',origin='axis_remote_workspace_message_origin_v2';
const reject=(fn)=>assert.throws(fn,e=>e.code==='workspace_message_denied');
const unknown=(fn)=>assert.throws(fn,e=>e.code==='workspace_message_unavailable');
function fixture(t){
  const dir=mkdtempSync(join(tmpdir(),'axis-v2-message-journal-')),path=join(dir,'journal.sqlite'),admin=randomBytes(32).toString('base64url');
  let at=1_800_000_000_000,store,registry,lane,scope,selectedScope,backups=0;
  function open(){store=new AxisStore(path,admin,{clock:()=>at,allowRemoteCredentialRenewalFixture:true});}
  function close(){lane?.close();registry?.close();store?.close();lane=null;registry=null;store=null;}
  t.after(()=>{close();rmSync(dir,{recursive:true,force:true});});
  function backup(s){
    const dest=join(dir,'backup-'+(++backups)+'.sqlite');closeSync(openSync(dest,'wx',0o600));s.db.prepare('VACUUM INTO ?').run(dest);
    const fd=openSync(dest,'r+');try{fsyncSync(fd);}finally{closeSync(fd);}return true;
  }
  open();migrateRemoteDeviceIdentityV2(store,{backupBeforeMigration:backup});migrateRemoteCredentialRenewalFixture(store,{backupBeforeMigration:backup});
  scope=Object.freeze({endpoint:'https://192.168.40.8:8789',tlsFingerprint:'a'.repeat(64),runtimeId:store.runtimeId,journalId:store.journalId});
  selectedScope=scope;
  const setup=()=>{
    registry=createDurableRemoteDeviceIdentityRegistry(store);
    lane=createRemoteWorkspaceMessageV2({store,scope,getScope:()=>selectedScope});
  };
  reject(()=>createRemoteWorkspaceMessageV2({store,scope,getScope:()=>selectedScope}));
  const adminActor=store.auth(admin);
  const project=store.workbench.createProject(adminActor,{requestId:randomUUID(),name:'Isolated project'}).projectId;
  const session=store.workbench.createSession(adminActor,project,{requestId:randomUUID(),title:'One session'}).sessionId;
  const otherSession=store.workbench.createSession(adminActor,project,{requestId:randomUUID(),title:'No access'}).sessionId;
  const otherProject=store.workbench.createProject(adminActor,{requestId:randomUUID(),name:'Other project'}).projectId;
  const foreignSession=store.workbench.createSession(adminActor,otherProject,{requestId:randomUUID(),title:'Other project session'}).sessionId;
  const before=()=>({messages:store.db.prepare('SELECT count(*) AS n FROM workspace_messages').get().n,
    events:store.db.prepare('SELECT count(*) AS n FROM events').get().n,requests:store.db.prepare('SELECT count(*) AS n FROM workspace_requests').get().n,
    burns:store.db.prepare(`SELECT count(*) AS n FROM ${burn}`).get().n,origins:store.db.prepare(`SELECT count(*) AS n FROM ${origin}`).get().n});
  reject(()=>prepareRemoteWorkspaceMessageV2(store,admin));
  prepareRemoteWorkspaceMessageV2(store,admin,{backupBeforeMigration:backup});
  assert.equal(backups,3);
  setup();
  assert.throws(()=>createRemoteStoreBridgeV2({store,key:null,certificate:null,getScope:()=>scope,allowTestLoopback:true,enableRenewalFixture:true}),/workspace_guard_internal_only/);
  function phone(){
    const {privateKey,publicKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),jwk=publicKey.export({format:'jwk'});
    const publicKeyRaw=Buffer.concat([Buffer.from([4]),Buffer.from(jwk.x,'base64url'),Buffer.from(jwk.y,'base64url')]).toString('base64url'),name='Synthetic iPhone';
    const enroll=(target=null)=>{
      const invitation=registry.issue(admin,scope,{mode:target?'rotate':'enroll',target});
      const signature=sign('sha256',enrollmentTranscript(invitation,publicKeyRaw,name),{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url');
      return registry.consume({invitation,publicKey:publicKeyRaw,signature,name},scope);
    };
    return {enroll};
  }
  function wire(path,token,body=null,override={}){
    return lane.dispatch({method:body===null?'GET':'POST',path,scope,journalId:scope.journalId,bearer:token,body,...override});
  }
  function grant(actor,expectedGeneration=1,overrides={}){
    return lane.grant(admin,{actor,projectId:project,sessionId:session,expectedGeneration,expiresAt:at+60_000,...overrides});
  }
  function intent(g,body='  中文 😀 / \\ \n U+2028: \u2028  ',overrides={}){
    return {v:2,grantId:g.grantId,projectId:g.projectId,sessionId:g.sessionId,expectedGeneration:g.generation,
      requestId:key(),digest:digest(body),body,...overrides};
  }
  function lookup(token,i,activeGrant,overrides={}){
    return wire(paths.lookup,token,{v:2,grantId:activeGrant.grantId,projectId:i.projectId,sessionId:i.sessionId,
      expectedGeneration:activeGrant.generation,originGrantId:i.grantId,originGeneration:i.expectedGeneration,
      requestId:i.requestId,digest:i.digest,...overrides});
  }
  return {admin,path,scope,project,session,otherSession,otherProject,foreignSession,before,phone,wire,grant,intent,lookup,
    get store(){return store;},get lane(){return lane;},get at(){return at;},advance(ms){at+=ms;},
    setScope(v){selectedScope=v;},suspend:close,reopen(){close();open();setup();},
    childInput(mode,token,intent){const file=join(dir,'fixture-'+randomUUID()+'.json');
      writeFileSync(file,JSON.stringify({mode,token,intent,path,admin,scope,at}),{mode:0o600});return file;}};
}
test('strict active grant, pinned scope, exact intent, single SQLite business commit and lookup only',t=>{
  const f=fixture(t),a=f.phone().enroll(),b=f.phone().enroll();
  const blank=f.before();
  reject(()=>f.wire(paths.status,a.token));assert.deepEqual(f.before(),blank);
  reject(()=>f.lane.grant(a.token,{actor:a.device.id,projectId:f.project,sessionId:f.session,expectedGeneration:1,expiresAt:f.at+1}));
  reject(()=>f.grant(a.device.id,2));reject(()=>f.grant(a.device.id,1,{sessionId:f.foreignSession}));
  const g=f.grant(a.device.id);
  assert.deepEqual(f.wire(paths.status,a.token),{v:2,...g,credentialIssuedAt:a.credentialIssuedAt,credentialExpiresAt:a.device.expiresAt});
  reject(()=>f.grant(b.device.id));reject(()=>f.grant(a.device.id));
  const i=f.intent(g),before=f.before();
  assert.throws(()=>f.store.transaction(()=>f.store.workbench.sendGuardedV2InTransaction(
    {id:a.device.id,role:'approver'},f.session,{requestId:i.requestId,body:i.body,digest:i.digest,at:f.at,
      scopeDigest:'0'.repeat(64),grantId:g.grantId,generation:1,projectId:f.project})),/guarded_message_denied/);
  reject(()=>f.wire(paths.send,b.token,i));
  reject(()=>f.wire(paths.send,a.token,{...i,expectedGeneration:2}));
  reject(()=>f.wire(paths.send,a.token,{...i,sessionId:f.otherSession}));
  reject(()=>f.wire(paths.send,a.token,{...i,projectId:f.otherProject,sessionId:f.foreignSession}));
  reject(()=>f.wire(paths.send,a.token,{...i,digest:'f'.repeat(64)}));
  reject(()=>f.wire(paths.send,a.token,{...i,extra:'denied'}));
  reject(()=>f.wire(paths.send,a.token,{...i,body:'invalid\ud800',digest:digest('invalid\ud800')}));
  reject(()=>f.wire(paths.send,a.token,i,{journalId:'f'.repeat(64)}));
  reject(()=>f.wire(paths.send,a.token,i,{scope:Object.freeze({...f.scope})}));
  reject(()=>f.wire('/api/sessions/'+f.session+'/messages',a.token,i));
  assert.deepEqual(f.before(),before);
  assert.deepEqual(f.lookup(a.token,i,g),{state:'not_recorded'});
  const committed=f.wire(paths.send,a.token,i);
  assert.equal(committed.state,'committed');assert.equal(committed.result.digest,i.digest);
  assert.deepEqual(f.before(),{messages:before.messages+2,events:before.events+1,requests:before.requests+1,burns:before.burns+1,origins:before.origins+1});
  const row=f.store.db.prepare('SELECT body,role FROM workspace_messages WHERE id=?').get(committed.result.messageId);
  assert.equal(row.body,i.body.trim());assert.equal(row.role,'user');
  assert.match(f.store.db.prepare('SELECT body FROM workspace_messages WHERE id=?').get(committed.result.replyId).body,/没有调用 AI/);
  const durable=f.store.db.prepare(`SELECT * FROM ${burn} WHERE request_id=?`).get(i.requestId);
  assert.ok(!Object.hasOwn(durable,'body'));assert.ok(!JSON.stringify(durable).includes(a.token));
  reject(()=>f.wire(paths.send,a.token,i));reject(()=>f.wire(paths.send,a.token,{...i,body:'changed',digest:digest('changed')}));
  assert.deepEqual(f.lookup(a.token,i,g),committed);assert.deepEqual(f.lookup(a.token,i,g,{digest:'0'.repeat(64)}),{state:'conflict'});
  reject(()=>f.lookup(b.token,i,g));
  assert.equal(f.before().messages,before.messages+2);
  // Simulate missing response in the caller + file-backed close/reopen.
  f.reopen();assert.deepEqual(f.lookup(a.token,i,g),committed);reject(()=>f.wire(paths.send,a.token,i));
  assert.equal(f.before().messages,before.messages+2);
});
test('old credential and grant cannot write after rotation; exact old origin lookup after explicit same-target regrant',t=>{
  const f=fixture(t),p=f.phone(),a=p.enroll(),g=f.grant(a.device.id),i=f.intent(g);
  const committed=f.wire(paths.send,a.token,i);f.advance(5);const next=p.enroll(a.device.id);
  assert.equal(next.device.id,a.device.id);
  reject(()=>f.wire(paths.status,a.token));reject(()=>f.wire(paths.status,next.token));
  reject(()=>f.wire(paths.send,next.token,f.intent(g)));
  reject(()=>f.grant(a.device.id,2,{sessionId:f.otherSession}));
  const g2=f.grant(a.device.id,2);
  assert.equal(g2.generation,2);
  assert.deepEqual(f.lookup(next.token,i,g2),committed);
  assert.deepEqual(f.lookup(next.token,i,g2,{originGeneration:2}),{state:'conflict'});
  reject(()=>f.lookup(a.token,i,g2));reject(()=>f.wire(paths.send,next.token,{...i,grantId:g2.grantId,expectedGeneration:2}));
  const before=f.before();
  f.lane.revoke(f.admin,g2.grantId);reject(()=>f.wire(paths.send,next.token,f.intent(g2)));reject(()=>f.lookup(next.token,i,g2));
  assert.deepEqual(f.before(),before);
  const g3=f.grant(a.device.id,2);f.store.revoke(f.store.auth(f.admin),a.device.id);
  reject(()=>f.wire(paths.send,next.token,f.intent(g3)));reject(()=>f.lookup(next.token,i,g3));
  assert.deepEqual(f.before(),{...before,events:before.events+1});
});
test('write receipt failure rolls back all business rows; durable burn remains unknown across restart and rejects resubmit',t=>{
  const f=fixture(t),a=f.phone().enroll(),g=f.grant(a.device.id),i=f.intent(g),before=f.before();
  // Simulate actual SQLite failure after existing message/event/request writes.
  f.store.db.exec(`CREATE TRIGGER qa_receipt_failure BEFORE INSERT ON ${origin} BEGIN SELECT RAISE(ABORT,'QA receipt fault'); END`);
  unknown(()=>f.wire(paths.send,a.token,i));
  assert.deepEqual(f.before(),{...before,burns:before.burns+1});
  f.store.db.exec('DROP TRIGGER qa_receipt_failure');f.reopen();
  assert.deepEqual(f.lookup(a.token,i,g),{state:'unknown'});
  reject(()=>f.wire(paths.send,a.token,i));assert.deepEqual(f.before(),{...before,burns:before.burns+1});
});
test('expired grant/credential and clock rollback stay denied, immutable scope loss has no fallback',t=>{
  const f=fixture(t),a=f.phone().enroll(),g=f.grant(a.device.id,1,{expiresAt:f.at+50}),i=f.intent(g),before=f.before();
  f.setScope(Object.freeze({...f.scope}));reject(()=>f.wire(paths.send,a.token,i));f.setScope(f.scope);
  reject(()=>f.wire(paths.send,a.token,i));f.reopen();
  f.advance(51);reject(()=>f.wire(paths.send,a.token,i));
  f.reopen();f.advance(-20);unknown(()=>f.wire(paths.send,a.token,i));assert.deepEqual(f.before(),before);
});
test('ordinary V1/V2 database cannot prepare guarded service, and existing V1 workbench behavior remains',t=>{
  const dir=mkdtempSync(join(tmpdir(),'axis-v1-guard-refusal-')),admin=randomBytes(32).toString('base64url'),store=new AxisStore(join(dir,'db.sqlite'),admin);
  t.after(()=>{store.close();rmSync(dir,{recursive:true,force:true});});
  for(const prepare of [()=>prepareRemoteWorkspaceMessageV2(store,admin,{backupBeforeMigration:()=>{throw Error('must not backup');}}),
    ()=>createRemoteWorkspaceMessageV2({store,scope:null,getScope:()=>null})])reject(prepare);
  const actor=store.auth(admin),session=store.workbench.snapshot(null,()=>{}).selectedSessionId,requestId=key();
  const first=store.workbench.send(actor,session,{requestId,body:'original'});
  const again=store.workbench.send(actor,session,{requestId,body:'original'});
  assert.equal(first.messageId,again.messageId);assert.equal(again.replayed,true);
  assert.equal(store.db.prepare('SELECT 1 AS present FROM sqlite_schema WHERE name=?').get(origin),undefined);
  migrateRemoteDeviceIdentityV2(store,{backupBeforeMigration(s){
    const backup=join(dir,'backup.sqlite');closeSync(openSync(backup,'wx',0o600));s.db.prepare('VACUUM INTO ?').run(backup);
    const fd=openSync(backup,'r+');try{fsyncSync(fd);}finally{closeSync(fd);}return true;
  }});
  reject(()=>prepareRemoteWorkspaceMessageV2(store,admin,{backupBeforeMigration:()=>{throw Error('must not backup');}}));
  reject(()=>createRemoteWorkspaceMessageV2({store,scope:null,getScope:()=>null}));
  assert.equal(store.db.prepare('PRAGMA user_version').get().user_version,3);
});

async function runChild(file){
  const child=spawn(process.execPath,[resolve('tests/remote_workspace_message_v2_worker.mjs'),file],{stdio:['ignore','pipe','pipe']});
  let out='';child.stdout.on('data',data=>out+=data);child.stderr.resume();
  const timer=setTimeout(()=>child.kill('SIGKILL'),10_000);
  try{const [code]=await once(child,'close');return {code,state:out?JSON.parse(out).state:null};}finally{clearTimeout(timer);}
}
test('actual process death after durable dispatch burn and simultaneous process contention preserve exactly-once effects',async t=>{
  const f=fixture(t),a=f.phone().enroll(),g=f.grant(a.device.id),lost=f.intent(g),before=f.before();
  const crashFile=f.childInput('crash',a.token,lost);
  f.suspend();assert.deepEqual(await runChild(crashFile),{code:77,state:null});f.reopen();
  assert.deepEqual(f.before(),{...before,burns:before.burns+1});
  assert.deepEqual(f.lookup(a.token,lost,g),{state:'unknown'});reject(()=>f.wire(paths.send,a.token,lost));
  const i=f.intent(g),one=f.childInput('race',a.token,i),two=f.childInput('race',a.token,i);
  f.suspend();const results=await Promise.all([runChild(one),runChild(two)]);f.reopen();
  assert.deepEqual(results.map(r=>r.state).sort(),['committed','denied']);
  assert.equal(f.lookup(a.token,i,g).state,'committed');
  assert.deepEqual(f.before(),{messages:before.messages+2,events:before.events+1,requests:before.requests+1,burns:before.burns+2,origins:before.origins+1});
});

test('guard installation presence refuses an ordinary version even if metadata is partially retained',t=>{
  const f=fixture(t),db=f.store.db;
  // Simulate a corrupted/downgraded version marker within the disposable DB.
  db.exec('PRAGMA user_version=3');
  assert.throws(()=>assertRemoteIdentitySchemaVersion(db),/workspace_guard_internal_only/);
  db.exec('PRAGMA user_version=10');
});

test('credential revoked during durable burn cannot enter the atomic business phase',t=>{
  const f=fixture(t),a=f.phone().enroll(),g=f.grant(a.device.id),i=f.intent(g),before=f.before();
  f.store.db.exec(`CREATE TRIGGER qa_revoke_on_burn AFTER INSERT ON ${burn} BEGIN
    UPDATE devices SET revoked_at=NEW.created_at WHERE id=NEW.actor_id;
  END`);
  unknown(()=>f.wire(paths.send,a.token,i));
  assert.deepEqual(f.before(),{...before,burns:before.burns+1});
  reject(()=>f.wire(paths.status,a.token));reject(()=>f.lookup(a.token,i,g));
});
