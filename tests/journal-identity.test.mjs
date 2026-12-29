import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createHash,createHmac,randomBytes,randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { DatabaseSync } from 'node:sqlite';
import { AxisStore } from '../services/host/store.mjs';
import { start,createServer } from '../services/host/server.mjs';
import { challenge,makeHostIdentity,verifyHostProof,verifyJournalProof,makeStopProof } from '../services/host/lifecycle.mjs';
import { status,stop } from '../services/host/host-manager.mjs';

const sha=value=>createHash('sha256').update(JSON.stringify(value),'utf8').digest('hex');
const secret=()=>randomBytes(32).toString('base64url');
const journalHex=/^[0-9a-f]{64}$/;
function temp(t){
  const dir=fs.mkdtempSync(join(tmpdir(),'axis-journal-test-'));
  t.after(()=>fs.rmSync(dir,{recursive:true,force:true}));return dir;
}
async function close(server){
  if(server.listening)await new Promise((resolve,reject)=>server.close(e=>e?reject(e):resolve()));
}
async function host(t,runtimeDir){
  const h=start({runtimeDir,port:0});await once(h.server,'axis-ready');
  t.after(()=>close(h.server));return h;
}
const portOf=h=>h.server.address().port;
async function api(port,method,path,actor,body,expectedJournal){
  const headers={};if(actor)headers.authorization='Bearer '+actor;
  if(method==='POST')headers['content-type']='application/json';
  if(expectedJournal!==undefined)headers['X-Axis-Journal-Id']=expectedJournal;
  const r=await fetch('http://127.0.0.1:'+port+path,{method,headers,body:method==='POST'?JSON.stringify(body??{}):undefined});
  return {status:r.status,body:await r.json()};
}
async function proof(port,token){
  const nonce=challenge(),r=await api(port,'GET','/api/host/identity?challenge='+nonce);
  assert.equal(r.status,200);assert.equal(verifyHostProof(token,port,nonce,r.body),true);
  assert.equal(verifyJournalProof(token,port,nonce,r.body),true);
  return r.body;
}
const look=(requestId,kind,target,payload)=>({type:'workspace',requestId,kind,target,digest:sha(payload)});

test('signed journal identity persists across a real HTTP restart; same-token replacement is a different journal',async t=>{
  const dir=temp(t),db=join(dir,'axis.sqlite');
  const first=await host(t,dir),p=portOf(first),token=fs.readFileSync(join(dir,'admin-token'),'utf8').trim();
  const h=(await api(p,'GET','/api/health')).body;
  assert.ok(h.capabilities.includes('host-proof-v1'));assert.ok(h.capabilities.includes('journal-proof-v1'));
  assert.equal(h.protocol,1);assert.equal(h.journalId,undefined); // public health alone is not an identity
  const a=await proof(p,token);assert.match(a.journalId,journalHex);assert.match(a.journalProof,journalHex);
  assert.equal(first.store.journalId,a.journalId);
  // Keep original signature compatible and independently validate the new exact domain.
  const sign=msg=>createHmac('sha256',token).update(msg,'utf8').digest('hex');
  assert.equal(a.proof,sign(['axis/host-proof/v1',a.runtimeId,a.instanceId,String(p),a.nonce].join('\n')));
  assert.equal(a.journalProof,sign(['axis/journal-proof/v1',a.runtimeId,a.instanceId,String(p),a.nonce,a.journalId].join('\n')));
  assert.equal((await status({runtimeDir:dir,port:p})).journalId,a.journalId);
  const s0=(await api(p,'GET','/api/state',token,undefined,a.journalId)).body,project='persist 测试',requestId=randomUUID();
  const committed=await api(p,'POST','/api/projects',token,{name:project,requestId},a.journalId);
  assert.equal(committed.status,201);
  const binding=look(requestId,'project','',project);
  const record=(await api(p,'POST','/api/recovery/lookup',token,binding,a.journalId)).body;
  assert.equal(record.state,'committed');assert.equal(record.result.projectId,committed.body.projectId);
  const s1=(await api(p,'GET','/api/state',token,undefined,a.journalId)).body;
  assert.equal(s1.sequence,s0.sequence+1);
  // Identity proof/lookup are read-only even with repeated challenges.
  const again=await proof(p,token);assert.equal(again.journalId,a.journalId);
  assert.notEqual(again.nonce,a.nonce);assert.notEqual(again.journalProof,a.journalProof);
  assert.equal((await api(p,'GET','/api/state',token,undefined,a.journalId)).body.sequence,s1.sequence);

  // Original instance-bound stop signature continues working, without new fields.
  const oldStop=makeStopProof(token,a);
  assert.equal(Object.hasOwn(oldStop,'journalId'),false);
  const closed=once(first.server,'close');
  assert.equal((await api(p,'POST','/api/host/stop',undefined,oldStop)).body.accepted,true);
  await closed;
  const second=await host(t,dir),p2=portOf(second),b=await proof(p2,token);
  assert.equal(b.runtimeId,a.runtimeId);assert.equal(b.journalId,a.journalId);assert.notEqual(b.instanceId,a.instanceId);
  assert.deepEqual((await api(p2,'POST','/api/recovery/lookup',token,binding,b.journalId)).body,record);
  assert.equal((await api(p2,'GET','/api/state',token,undefined,b.journalId)).body.sequence,s1.sequence);
  await close(second.server);

  // Replacing the DB with a new empty journal retains the same private local
  // admin token/runtime identity; only the SQLite identity changes.
  fs.renameSync(db,join(dir,'original-journal.sqlite'));
  const third=await host(t,dir),p3=portOf(third),c=await proof(p3,token);
  assert.equal(c.runtimeId,a.runtimeId);assert.notEqual(c.journalId,a.journalId);
  assert.equal(fs.readFileSync(join(dir,'admin-token'),'utf8').trim(),token);
  const before=(await api(p3,'GET','/api/state',token,undefined,c.journalId)).body;
  const stale=await api(p3,'POST','/api/projects',token,{name:'must not create',requestId:randomUUID()},a.journalId);
  assert.equal(stale.status,409);assert.equal(stale.body.error,'journal_mismatch');
  assert.equal((await api(p3,'GET','/api/state',token,undefined,a.journalId)).status,409);
  assert.equal((await api(p3,'POST','/api/recovery/lookup',token,binding,a.journalId)).status,409);
  assert.equal((await api(p3,'POST','/api/pair-codes',token,{},'malformed')).status,409);
  assert.equal((await api(p3,'POST','/api/projects',undefined,{name:'unauthenticated',requestId:randomUUID()},a.journalId)).status,401);
  assert.equal((await api(p3,'POST','/api/recovery/lookup',token,binding,c.journalId)).body.state,'not_recorded');
  const after=(await api(p3,'GET','/api/state',token,undefined,c.journalId)).body;
  assert.equal(after.sequence,before.sequence);assert.deepEqual(after.workbench,before.workbench);
  const legacy=(await api(p3,'GET','/api/state',token)).body;
  assert.deepEqual(legacy.workbench,after.workbench);
});

test('journal proof reject tampering/nonce/port/runtime/instance and deliberately remain compatible with legacy proof',async t=>{
  const dir=temp(t),h=await host(t,dir),p=portOf(h),token=fs.readFileSync(join(dir,'admin-token'),'utf8').trim(),a=await proof(p,token);
  for(const field of ['journalId','journalProof','proof','runtimeId','instanceId','nonce']){
    const changed={...a,[field]:(a[field]==='0'.repeat(64)?'1':'0').repeat(64)};
    assert.equal(verifyJournalProof(token,p,a.nonce,changed),false,field);
  }
  assert.equal(verifyJournalProof(token,p+1,a.nonce,a),false);
  assert.equal(verifyJournalProof(token,p,challenge(),a),false);
  assert.equal(verifyJournalProof(secret(),p,a.nonce,a),false);
  const {journalId,journalProof,...legacyOnly}=a;
  assert.equal(verifyHostProof(token,p,a.nonce,legacyOnly),true);
  assert.equal(verifyJournalProof(token,p,a.nonce,legacyOnly),false);
  const bad=(await api(p,'GET','/api/host/identity?challenge=bad'));
  assert.equal(bad.status,400);
});

test('supervisor accepts old v1 stop proof but rejects an invalid additional journal proof',async t=>{
  const dir=temp(t),token=secret();
  fs.writeFileSync(join(dir,'admin-token'),token+'\n',{flag:'wx',mode:0o600});
  const store=new AxisStore(join(dir,'axis.sqlite'),token);
  t.after(()=>store.close());
  let identity=null,server;
  server=createServer(store,{identity:()=>identity,onStop:()=>server.close()});
  server.listen(0,'127.0.0.1');await once(server,'listening');t.after(()=>close(server));
  const p=server.address().port;
  // An intact old identity is recognized for local process control only.
  const legacy=makeHostIdentity(token,p);
  identity=legacy;
  const h=(await api(p,'GET','/api/health')).body;
  assert.ok(h.capabilities.includes('host-proof-v1'));assert.ok(!h.capabilities.includes('journal-proof-v1'));
  const oldStatus=await status({runtimeDir:dir,port:p});
  assert.equal(oldStatus.state,'ready');assert.equal(oldStatus.journalId,undefined);
  // If either new field is advertised via proof, supervisor must verify both.
  const v2=makeHostIdentity(token,p,challenge(),store.journalId);
  identity={...v2,proof:n=>({...v2.proof(n),journalProof:'0'.repeat(64)})};
  assert.equal((await status({runtimeDir:dir,port:p})).state,'unknown_listener');
  assert.equal((await stop({runtimeDir:dir,port:p})).state,'unknown_listener');assert.ok(server.listening);
  // Signing a different journal than the open database is itself an invariant failure.
  identity=makeHostIdentity(token,p,challenge(),challenge());
  assert.equal((await api(p,'GET','/api/host/identity?challenge='+challenge())).status,503);
  identity=legacy;
  assert.equal((await stop({runtimeDir:dir,port:p,instanceId:oldStatus.instanceId})).state,'stopped');
});

test('legacy v2 gains an additive identity after a private consistent backup; restore/copy limits are explicit',t=>{
  const dir=temp(t),db=join(dir,'legacy.sqlite'),token=secret();
  let store=new AxisStore(db,token),actor=store.auth(token);
  const sid=store.snapshot(actor).workbench.selectedSessionId,requestId=randomUUID();
  const prior=store.workbench.send(actor,sid,{requestId,body:'already committed'});
  store.close();

  // Simulate the exact pre-metadata v2 schema and a committed WAL-only event.
  const old=new DatabaseSync(db);
  try{
    old.exec('PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; DROP TABLE axis_metadata');
    assert.equal(old.prepare('PRAGMA user_version').get().user_version,2);
    old.prepare('INSERT INTO events(kind,actor,at,detail) VALUES(?,?,?,?)').run('legacy_test_event','host-admin',1,'committed-in-WAL');
    const oldCount=old.prepare('SELECT count(*) AS n FROM events').get().n;
    store=new AxisStore(db,token);actor=store.auth(token);
    assert.equal(store.db.prepare('PRAGMA user_version').get().user_version,2); // compatible with installed old app
    assert.match(store.journalId,journalHex);
    assert.equal(store.db.prepare('SELECT count(*) AS n FROM events').get().n,oldCount);
    assert.equal(store.recovery(actor,look(requestId,'message',sid,'already committed')).result.messageId,prior.messageId);
    const files=()=>fs.readdirSync(dir).filter(name=>name.includes('.pre-journal-backup-'));
    assert.equal(files().length,1);
    const backup=join(dir,files()[0]);if(process.platform!=='win32')assert.equal(fs.statSync(backup).mode&0o777,0o600);
    const snapshot=new DatabaseSync(backup,{readOnly:true});
    try{
      assert.equal(snapshot.prepare('PRAGMA user_version').get().user_version,2);
      assert.equal(snapshot.prepare("SELECT name FROM sqlite_schema WHERE name='axis_metadata'").get(),undefined);
      assert.equal(snapshot.prepare('SELECT count(*) AS n FROM events').get().n,oldCount);
      assert.equal(snapshot.prepare('SELECT body FROM workspace_messages WHERE id=?').get(prior.messageId).body,'already committed');
    }finally{snapshot.close();}
    const migratedId=store.journalId;
    store.close();store=new AxisStore(db,token);assert.equal(store.journalId,migratedId);
    assert.equal(files().length,1);
    store.close();
    old.close();

    // A copy of an already-identified journal is intentionally the same
    // lineage; detection of rollback/cloned history needs a separate mechanism.
    const copy=join(dir,'copy.sqlite');fs.copyFileSync(db,copy);
    const clone=new AxisStore(copy,token);try{assert.equal(clone.journalId,migratedId);}finally{clone.close();}
    // Restoring the pre-addition v2 backup has no identity and is distinct on
    // first new start, while historical rows remain compatible.
    const restoredPath=join(dir,'restored.sqlite');fs.copyFileSync(backup,restoredPath);
    const restored=new AxisStore(restoredPath,token);
    try{
      assert.notEqual(restored.journalId,migratedId);
      assert.equal(restored.db.prepare('PRAGMA user_version').get().user_version,2);
      assert.equal(restored.recovery(restored.auth(token),look(requestId,'message',sid,'already committed')).result.messageId,prior.messageId);
    }finally{restored.close();}
  }finally{try{old.close();}catch{}}
});

test('corrupt existing journal identity fails closed without generating a replacement',t=>{
  const dir=temp(t),db=join(dir,'broken.sqlite'),token=secret();
  const store=new AxisStore(db,token);
  store.db.prepare("UPDATE axis_metadata SET value='broken' WHERE key='journal_id'").run();store.close();
  assert.throws(()=>new AxisStore(db,token),/Invalid journal identity/);
  const inspect=new DatabaseSync(db,{readOnly:true});
  try{
    assert.equal(inspect.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get().value,'broken');
    assert.equal(inspect.prepare('PRAGMA user_version').get().user_version,2);
    assert.equal(fs.readdirSync(dir).filter(name=>name.includes('.pre-journal-backup-')).length,0);
  }finally{inspect.close();}
});
