import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { copyFileSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { once } from 'node:events';
import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { AxisStore } from '../services/host/store.mjs';
import { createServer } from '../services/host/server.mjs';
import { createRemoteStoreBridge } from '../services/host/remote_store_bridge.mjs';
import { certificateFingerprint, pinnedRemoteRequest } from '../services/host/remote_transport.mjs';

const digest = value => createHash('sha256').update(JSON.stringify(value),'utf8').digest('hex');
const decide = (action,choice) => ({ decisionId:randomUUID(), revision:action.revision, digest:action.digest, choice });
const lookupDecision = (action,body) => ({type:'decision',actionId:action.id,...body});
const tokenHash = value => createHash('sha256').update(value).digest('hex');
async function listen(server,port=0) { server.listen(port,'127.0.0.1'); await once(server,'listening'); return server.address().port; }
const close = server => new Promise((resolve,reject) => server.close(err=>err?reject(err):resolve()));

async function fixture(t) {
  const dir=mkdtempSync(join(tmpdir(),'axis-remote-bridge-test-'));
  const db=join(dir,'test.sqlite'), otherDb=join(dir,'other.sqlite'), keyPath=join(dir,'key.pem'), certPath=join(dir,'cert.pem');
  let admin=randomBytes(32).toString('base64url');
  function generateCertificate(){execFileSync('openssl',['req','-x509','-newkey','rsa:2048','-sha256','-nodes','-days','1','-subj','/CN=Axis synthetic test','-addext','subjectAltName=IP:127.0.0.1','-keyout',keyPath,'-out',certPath],{stdio:'ignore'});return {key:readFileSync(keyPath),certificate:readFileSync(certPath)};}
  let {key,certificate}=generateCertificate();
  let store, http, bridge, localBase, scope, current=1000;
  async function start(file=db,port=0) {
    store=new AxisStore(file,admin,{clock:()=>current});
    http=createServer(store);localBase='http://127.0.0.1:'+await listen(http);
    scope=null;
    bridge=createRemoteStoreBridge({store,key,certificate,getScope:()=>scope,allowTestLoopback:true});
    const endpoint='https://127.0.0.1:'+await listen(bridge.server,port);
    scope=Object.freeze({endpoint,runtimeId:store.runtimeId,journalId:store.journalId,tlsFingerprint:certificateFingerprint(certificate)});
  }
  async function stop() {
    if(!store)return;
    bridge.closeEnrollment();await close(bridge.server);await close(http);store.close();store=null;
  }
  t.after(async()=>{await stop();rmSync(dir,{recursive:true,force:true});});await start();
  async function local(method,path,{token=admin,body}={}) {
    const headers={};if(token)headers.authorization='Bearer '+token;
    if(body)headers['content-type']='application/json';
    const response=await fetch(localBase+path,{method,headers,body:body?JSON.stringify(body):undefined});
    return {status:response.status,body:await response.json()};
  }
  const remote=(method,path,options={},scopeOverride=scope)=>pinnedRemoteRequest(scopeOverride,{certificate,method,path,allowTestLoopback:true,...options});
  const issue=(token=admin)=>bridge.issueInvitation(token);
  const pair=async(name='test phone')=>{const result=await remote('POST','/api/remote/pair',{body:{invitation:issue(),name}});assert.equal(result.status,201);return result.body;};
  return {admin,local,remote,issue,pair,scope:()=>scope,store:()=>store,bridge:()=>bridge,advance:n=>current+=n,restart:async()=>{const port=Number(new URL(scope.endpoint).port);await stop();await start(db,port);},changeEndpoint:async()=>{const old=scope.endpoint;await stop();await start();if(scope.endpoint===old){await stop();await start();}},
    changeCertificate:async()=>{const port=Number(new URL(scope.endpoint).port);await stop();({key,certificate}=generateCertificate());await start(db,port);},
    cloneDifferentRuntime:async()=>{const port=Number(new URL(scope.endpoint).port);await stop();copyFileSync(db,otherDb);admin=randomBytes(32).toString('base64url');await start(otherDb,port);},changeScope:value=>{scope=value;},replaceDb:async()=>{await stop();await start(otherDb);}};
}

test('same real temporary SQLite journal over HTTP and isolated HTTPS, exact actor receipts and restart',async t=>{
  const f=await fixture(t), firstScope=f.scope();
  const phone=await f.pair(), second=await f.pair('other test phone');
  assert.match(phone.device.id,/^remote-[a-f0-9-]+$/);
  assert.equal(f.store().db.prepare('SELECT token_hash FROM devices WHERE id=?').get(phone.device.id).token_hash,tokenHash(phone.token));
  assert.match(f.store().db.prepare('SELECT value FROM axis_metadata WHERE key=?').get('remote_scope:'+phone.device.id).value,/^[0-9a-f]{64}$/);
  const project=(await f.local('POST','/api/projects',{body:{requestId:randomUUID(),name:'test project'}})).body;
  const session=(await f.local('POST',`/api/projects/${project.projectId}/sessions`,{body:{requestId:randomUUID(),title:'test session'}})).body;
  const id=session.sessionId, messagePath=`/api/sessions/${id}/messages`, statePath=`/api/state?sessionId=${id}`;
  await f.local('POST',messagePath,{body:{requestId:randomUUID(),body:'Mac test'}});
  const seen=await f.remote('GET',statePath,{token:phone.token});
  assert.equal(seen.body.device.id,phone.device.id);assert.ok(seen.body.workbench.messages.some(m=>m.body==='Mac test'));
  const msg={requestId:randomUUID(),body:'Phone test'};
  const sent=await f.remote('POST',messagePath,{token:phone.token,body:msg});assert.equal(sent.status,201);
  const binding={type:'workspace',requestId:msg.requestId,kind:'message',target:id,digest:digest(msg.body)};
  assert.deepEqual((await f.remote('POST','/api/recovery/lookup',{token:phone.token,body:binding})).body,{state:'committed',result:{...sent.body,replayed:true}});
  assert.deepEqual((await f.remote('POST','/api/recovery/lookup',{token:second.token,body:binding})).body,{state:'not_recorded'});
  const demo=(await f.local('POST','/api/demo',{body:{}})).body,[a,b]=demo.actions;
  const reject=decide(a,'reject'),approve=decide(b,'approve');
  const da=await f.remote('POST',`/api/actions/${a.id}/decisions`,{token:phone.token,body:reject});
  const db=await f.remote('POST',`/api/actions/${b.id}/decisions`,{token:phone.token,body:approve});
  assert.equal(da.body.effectCount,0);assert.equal(db.body.effectCount,1);assert.equal(db.body.decidedBy,phone.device.id);
  assert.equal((await f.remote('POST',`/api/actions/${b.id}/decisions`,{token:second.token,body:approve})).status,409);
  const before=(await f.local('GET',statePath)).body;
  assert.ok(before.workbench.messages.some(m=>m.body==='Phone test'));
  assert.equal(before.actions.find(x=>x.id===b.id).effectCount,1);
  const unconsumed=f.issue();
  await f.restart();
  assert.equal(f.scope().journalId,firstScope.journalId);assert.equal(f.scope().runtimeId,firstScope.runtimeId);assert.equal(f.scope().endpoint,firstScope.endpoint);
  assert.equal((await f.remote('POST','/api/remote/pair',{body:{invitation:unconsumed,name:'stale'}})).status,401);
  const receipt=await f.remote('POST','/api/recovery/lookup',{token:phone.token,body:lookupDecision(b,approve)});
  assert.deepEqual(receipt.body,{state:'committed',result:{...db.body,replayed:true}});
  assert.deepEqual((await f.remote('POST','/api/recovery/lookup',{token:second.token,body:lookupDecision(b,approve)})).body,{state:'not_recorded'});
  const after=(await f.local('GET',statePath)).body;assert.equal(after.sequence,before.sequence);
  assert.equal(after.actions.find(x=>x.id===a.id).effectCount,0);assert.equal(after.actions.find(x=>x.id===b.id).effectCount,1);
  const replay=await f.remote('POST',`/api/actions/${b.id}/decisions`,{token:phone.token,body:approve});assert.equal(replay.body.replayed,true);assert.equal(replay.body.effectCount,1);
  assert.equal((await f.local('GET',statePath)).body.sequence,before.sequence);
});

test('bridge enrollment boundary: admin-only invite, no legacy crossover, malformed scope and replay fail closed',async t=>{
  const f=await fixture(t),oldCode=(await f.local('POST','/api/pair-codes',{body:{}})).body.code;
  const legacy=(await f.local('POST','/api/pair',{token:null,body:{code:oldCode,name:'legacy phone'}})).body;
  assert.throws(()=>f.issue(legacy.token),e=>e.status===403);assert.throws(()=>f.issue('x'),e=>e.status===401);
  const invite=f.issue();
  assert.equal((await f.local('POST','/api/pair',{token:null,body:{code:invite.code,name:'wrong channel'}})).status,401);
  assert.equal((await f.remote('POST','/api/remote/pair',{body:{invitation:{...invite,code:oldCode},name:'wrong channel'}})).status,400);
  assert.equal((await f.remote('POST','/api/remote/pair',{body:{invitation:{...invite,journalId:'f'.repeat(64)},name:'wrong journal'}})).status,401);
  assert.equal((await f.remote('POST','/api/remote/pair',{body:{invitation:invite,name:''}})).status,400);
  const pair=await f.remote('POST','/api/remote/pair',{body:{invitation:invite,name:'remote phone'}});assert.equal(pair.status,201);
  assert.equal((await f.remote('POST','/api/remote/pair',{body:{invitation:invite,name:'replay'}})).status,401);
  assert.equal((await f.remote('GET','/api/state',{token:legacy.token})).status,401);
  assert.equal((await f.remote('GET','/api/state',{token:f.admin})).status,403);
  assert.equal((await f.local('GET','/api/state',{token:pair.body.token})).status,401);
  assert.equal((await f.local('GET','/api/state',{token:legacy.token})).status,200);
  assert.throws(()=>f.issue(pair.body.token),e=>e.status===401);
  const expires=f.issue();f.advance(300000);
  assert.equal((await f.remote('POST','/api/remote/pair',{body:{invitation:expires,name:'expired'}})).status,401);
  assert.equal((await f.local('GET','/api/devices')).body.devices.length,2);
});

test('revocation/expiry immediate and other DB with same admin token denies old journal and actor',async t=>{
  const f=await fixture(t), phone=await f.pair(), expiring=await f.pair('expiring');
  assert.equal((await f.remote('GET','/api/state',{token:phone.token})).status,200);
  assert.equal((await f.local('POST',`/api/devices/${phone.device.id}/revoke`,{body:{}})).status,200);
  assert.equal((await f.remote('GET','/api/state',{token:phone.token})).status,401);
  f.advance(24*60*60*1000);
  assert.equal((await f.remote('GET','/api/state',{token:expiring.token})).status,401);
  const valid=await f.pair('valid'),old=f.scope();
  await f.replaceDb();const newScope=f.scope();
  assert.equal(newScope.runtimeId,old.runtimeId);assert.notEqual(newScope.journalId,old.journalId);
  const before=(await f.local('GET','/api/state')).body.sequence;
  assert.equal((await f.remote('GET','/api/state',{token:valid.token},{...newScope,journalId:old.journalId})).status,409);
  assert.equal((await f.remote('GET','/api/state',{token:valid.token})).status,401);
  assert.equal((await f.local('GET','/api/state')).body.sequence,before);
});

test('consume then issuance failure burns invitation; no phantom device or automatic retry',async t=>{
  const f=await fixture(t),invite=f.issue(),store=f.store();
  const original=store.issueRemoteDevice;
  store.issueRemoteDevice=()=>{throw Error('synthetic private failure');};
  const first=await f.remote('POST','/api/remote/pair',{body:{invitation:invite,name:'failed'}});
  assert.equal(first.status,500);assert.equal(first.body.error,'internal');assert.ok(!JSON.stringify(first.body).includes('synthetic private failure'));
  store.issueRemoteDevice=original;
  assert.equal((await f.remote('POST','/api/remote/pair',{body:{invitation:invite,name:'failed'}})).status,401);
  assert.equal((await f.local('GET','/api/devices')).body.devices.length,0);
  assert.equal((await f.pair()).device.role,'approver');
});


test('persistent enrollment bound to exact runtime, journal, certificate and endpoint; scope invalidation permanent',async t=>{
  const f=await fixture(t),phone=await f.pair(),scope=f.scope(),store=f.store();
  assert.equal(store.auth(phone.token,{remoteScope:scope}).id,phone.device.id);
  for(const change of [{runtimeId:'f'.repeat(64)},{journalId:'f'.repeat(64)},{tlsFingerprint:'f'.repeat(64)},{endpoint:'https://127.0.0.1:1024'}])
    assert.throws(()=>store.auth(phone.token,{remoteScope:{...scope,...change}}),e=>e.status===401);
  const invite=f.issue();
  f.changeScope(Object.freeze({...scope,tlsFingerprint:'f'.repeat(64)}));
  assert.equal((await f.remote('GET','/api/health',{},scope)).status,503);
  f.changeScope(scope);
  assert.equal((await f.remote('POST','/api/remote/pair',{body:{invitation:invite,name:'stale'}},scope)).status,503);
  assert.throws(()=>f.issue(),e=>e.status===503);
  await f.restart();
  assert.equal((await f.remote('GET','/api/state',{token:phone.token})).status,200);
  const actualPort=Number(new URL(f.scope().endpoint).port);
  await f.changeEndpoint();
  assert.notEqual(Number(new URL(f.scope().endpoint).port),actualPort);
  assert.equal((await f.remote('GET','/api/state',{token:phone.token})).status,401);
  const enrolled=await f.pair('new scope');
  assert.equal((await f.remote('GET','/api/state',{token:enrolled.token})).status,200);
});


test('actual TLS certificate replacement and copied DB under new runtime require explicit re-enrollment',async t=>{
  const f=await fixture(t),phone=await f.pair(),original=f.scope();
  await f.changeCertificate();const changed=f.scope();
  assert.equal(changed.endpoint,original.endpoint);assert.notEqual(changed.tlsFingerprint,original.tlsFingerprint);
  assert.equal(changed.journalId,original.journalId);assert.equal(changed.runtimeId,original.runtimeId);
  assert.equal((await f.remote('GET','/api/state',{token:phone.token})).status,401);
  const second=await f.pair('new pin');assert.equal((await f.remote('GET','/api/state',{token:second.token})).status,200);
  await f.cloneDifferentRuntime();const cloned=f.scope();
  assert.equal(cloned.journalId,changed.journalId);assert.equal(cloned.endpoint,changed.endpoint);assert.equal(cloned.tlsFingerprint,changed.tlsFingerprint);assert.notEqual(cloned.runtimeId,changed.runtimeId);
  assert.ok(f.store().db.prepare('SELECT id FROM devices WHERE id=?').get(second.device.id));
  assert.equal((await f.remote('GET','/api/state',{token:second.token})).status,401);
  const third=await f.pair('new runtime');assert.equal((await f.remote('GET','/api/state',{token:third.token})).status,200);
  f.store().db.prepare('DELETE FROM axis_metadata WHERE key=?').run('remote_scope:'+third.device.id);
  assert.equal((await f.remote('GET','/api/state',{token:third.token})).status,401);
});
