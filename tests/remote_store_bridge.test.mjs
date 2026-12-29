import test from 'node:test';
import assert from 'node:assert/strict';
import https from 'node:https';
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
  // Exercise raw server spellings with the isolated certificate, bypassing
  // the synthetic client's route grammar. No URL normalization of the path.
  function raw(method,path,{token,journal=scope.journalId,body,extra={}}={}) {
    return new Promise((resolve,reject)=>{
      const url=new URL(scope.endpoint),payload=body===undefined?undefined:JSON.stringify(body);
      const req=https.request({hostname:url.hostname,port:Number(url.port),path,method,ca:certificate,agent:false,headers:{
        ...(token===undefined?{}:{authorization:'Bearer '+token}),
        ...(journal===null?{}:{'x-axis-journal-id':journal}),
        ...(payload===undefined?{}:{'content-type':'application/json','content-length':Buffer.byteLength(payload)}),
        ...extra,
      }},res=>{
        const chunks=[];res.on('data',chunk=>chunks.push(chunk));res.on('error',reject);
        res.on('end',()=>{try{resolve({status:res.statusCode,headers:res.headers,body:JSON.parse(Buffer.concat(chunks))});}catch(e){reject(e);}});
      });
      req.on('error',reject);req.end(payload);
    });
  }
  const issue=(token=admin)=>bridge.issueInvitation(token);
  const pair=async(name='test phone')=>{const result=await remote('POST','/api/remote/pair',{body:{invitation:issue(),name}});assert.equal(result.status,201);return result.body;};
  return {admin,local,remote,raw,issue,pair,scope:()=>scope,store:()=>store,bridge:()=>bridge,advance:n=>current+=n,restart:async()=>{const port=Number(new URL(scope.endpoint).port);await stop();await start(db,port);},changeEndpoint:async()=>{const old=scope.endpoint;await stop();await start();if(scope.endpoint===old){await stop();await start();}},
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


const historyPath=(id,beforeSeq,limit)=>`/api/sessions/${id}/history?beforeSeq=${beforeSeq}&limit=${limit}`;

test('concrete bridge advertises history and reads the same exact journal pages without mutations',async t=>{
  const f=await fixture(t),phone=await f.pair();
  assert.deepEqual((await f.remote('GET','/api/health')).body,{ok:true,transport:'synthetic-remote-tls-v1',capabilities:['history-v1']});
  const scope=f.scope();
  assert.deepEqual((await f.remote('GET','/api/remote/identity')).body,{runtimeId:scope.runtimeId,journalId:scope.journalId,tlsFingerprint:scope.tlsFingerprint});
  const initial=(await f.local('GET','/api/state')).body.workbench;
  const a=initial.selectedSessionId,p=initial.projects[0].id;
  const b=(await f.local('POST',`/api/projects/${p}/sessions`,{body:{requestId:randomUUID(),title:'other synthetic session'}})).body.sessionId;
  const send=async(id,index)=>{
    const r=await f.local('POST',`/api/sessions/${id}/messages`,{body:{requestId:randomUUID(),body:'synthetic sample '+index}});
    assert.equal(r.status,201);
  };
  for(let i=0;i<55;i++){await send(a,i);if(i%7===0)await send(b,i);}
  const approval=(await f.local('POST',`/api/sessions/${a}/demo-approval`,{body:{requestId:randomUUID()}})).body;
  const statePath=`/api/state?sessionId=${a}`,before=(await f.local('GET',statePath)).body;
  const read=async(id,cursor,limit)=>{
    const path=historyPath(id,cursor,limit);
    const local=await f.local('GET',path),remote=await f.remote('GET',path,{token:phone.token,historyEnabled:true});
    assert.equal(local.status,200);assert.equal(remote.status,200);
    assert.deepEqual(remote.body,local.body);
    assert.ok(remote.body.messages.every(m=>m.sessionId===id && m.seq<cursor));
    return remote.body;
  };
  const recent=before.workbench.messages;
  assert.equal(recent.length,100);
  const max=await read(a,Number.MAX_SAFE_INTEGER,50);
  assert.deepEqual(max.messages,recent.slice(-50));assert.equal(max.hasMore,true);assert.equal(max.messages.at(-1).actionId,approval.actionId);
  const first=await read(a,recent[0].seq,5);
  const second=await read(a,first.nextBeforeSeq,5);
  const last=await read(a,second.nextBeforeSeq,5);
  assert.equal(first.hasMore,true);assert.equal(second.hasMore,true);assert.equal(last.hasMore,false);assert.equal(last.nextBeforeSeq,null);
  const ordered=[...last.messages,...second.messages,...first.messages,...recent];
  assert.equal(ordered.length,112);
  assert.equal(new Set(ordered.map(m=>m.seq)).size,112);
  assert.ok(ordered.every((m,i)=>m.sessionId===a&&(i===0||ordered[i-1].seq<m.seq)));
  const empty=await read(a,1,50);
  assert.deepEqual(empty,{sessionId:a,messages:[],hasMore:false,nextBeforeSeq:null});
  const other=await read(b,Number.MAX_SAFE_INTEGER,50);
  assert.equal(other.hasMore,false);
  const unknown=await f.remote('GET',historyPath('unknown',10,1),{token:phone.token,historyEnabled:true});
  assert.equal(unknown.status,404);
  const actualBefore=(await f.local('GET',statePath)).body;
  assert.deepEqual(actualBefore,before); // no history-request event, message or session update.
  const actualRemoteState=(await f.remote('GET',statePath,{token:phone.token})).body;
  assert.deepEqual(actualRemoteState.workbench,before.workbench);assert.equal(actualRemoteState.device.id,phone.device.id);
  await send(a,'later');
  assert.deepEqual(await read(a,first.nextBeforeSeq,5),second); // concurrent append cannot shift older pages.
});

test('remote history rejects unbound actors, journal mismatch, revoked/expired and changed scope',async t=>{
  const f=await fixture(t),phone=await f.pair(),other=await f.pair('expiring'),scope=f.scope();
  const sid=(await f.local('GET','/api/state')).body.workbench.selectedSessionId,path=historyPath(sid,10,1);
  const before=(await f.local('GET','/api/state')).body;
  assert.equal((await f.raw('GET',path)).status,401);
  assert.equal((await f.raw('GET',path,{token:f.admin})).status,403);
  assert.equal((await f.raw('GET',path,{token:phone.token,journal:null})).status,409);
  assert.equal((await f.raw('GET',path,{token:phone.token,journal:'f'.repeat(64)})).status,409);
  assert.equal((await f.raw('GET',path,{token:phone.token,extra:{origin:'https://invalid.test'}})).status,403);
  assert.equal((await f.raw('GET',path,{token:phone.token})).status,200);
  assert.equal((await f.local('GET',path,{token:phone.token})).status,401);
  assert.deepEqual((await f.local('GET','/api/state')).body,before);
  const invitation=(await f.local('POST','/api/pair-codes',{body:{}})).body.code;
  const legacy=(await f.local('POST','/api/pair',{token:null,body:{code:invitation,name:'synthetic legacy'}})).body;
  assert.equal((await f.raw('GET',path,{token:legacy.token})).status,401);
  const legacyOnly=(await f.local('POST','/api/demo',{body:{}})).body.sessionId;
  assert.equal((await f.raw('GET',historyPath(legacyOnly,10,1),{token:phone.token})).status,404);
  assert.equal((await f.local('POST',`/api/devices/${phone.device.id}/revoke`,{body:{}})).status,200);
  const beforeRevoked=(await f.local('GET','/api/state')).body.sequence;
  assert.equal((await f.raw('GET',path,{token:phone.token})).status,401);
  f.advance(24*60*60*1000);
  assert.equal((await f.raw('GET',path,{token:other.token})).status,401);
  assert.equal((await f.local('GET','/api/state')).body.sequence,beforeRevoked);
  const valid=await f.pair('new valid');
  assert.equal((await f.raw('GET',path,{token:valid.token})).status,200);
  // Even the same field values in a replacement frozen scope are forbidden.
  f.changeScope(Object.freeze({...scope}));
  assert.equal((await f.raw('GET',path,{token:valid.token})).status,503);
  f.changeScope(scope);
  assert.equal((await f.raw('GET',path,{token:valid.token})).status,503);
});

test('concrete bridge history route remains exact and does not widen unrelated routes',async t=>{
  const f=await fixture(t),phone=await f.pair();
  const before=(await f.local('GET','/api/state')).body;
  const p=`/api/sessions/${before.workbench.selectedSessionId}/history`;
  const bad=['','?beforeSeq=10','?limit=1','?beforeSeq=0&limit=1','?beforeSeq=-1&limit=1',
    '?beforeSeq=01&limit=1','?beforeSeq=1.5&limit=1','?beforeSeq=1e2&limit=1','?beforeSeq=+1&limit=1',
    '?beforeSeq=%31&limit=1','?beforeSeq=9007199254740992&limit=1','?beforeSeq=10&limit=0',
    '?beforeSeq=10&limit=51','?beforeSeq=10&limit=01','?beforeSeq=10&limit=%31','?beforeSeq=10&limit=1&limit=1',
    '?beforeSeq=10&beforeSeq=10&limit=1','?beforeSeq=10&limit=1&extra=1','?limit=1&beforeSeq=10',
    '?beforeSeq=10&limit=1&','?beforeSeq=10&limit=1#fragment'];
  for(const q of bad){
    const result=await f.raw('GET',p+q,{token:phone.token});
    assert.equal(result.status,403,q);assert.equal(result.body.error,'route_denied');
  }
  const valid='?beforeSeq=10&limit=1';
  for(const path of [p.replace('/history','/./history'),p.replace('/history','/%2e/history'),p.replace('/history','/history/'),'https://127.0.0.1'+p])
    assert.equal((await f.raw('GET',path+valid,{token:phone.token})).status,403,path);
  assert.equal((await f.raw('GET',p+valid,{token:phone.token,body:{unexpected:true}})).status,400);
  assert.equal((await f.raw('POST',p+valid,{token:phone.token,body:{}})).status,403);
  assert.equal((await f.raw('GET','/api/devices',{token:phone.token})).status,403);
  assert.equal((await f.raw('POST','/api/projects',{token:phone.token,body:{}})).status,403);
  const success=await f.raw('GET',p+valid,{token:phone.token});
  assert.equal(success.status,200);assert.equal(success.headers['cache-control'],'no-store');
  assert.equal((await f.raw('GET','/api/state',{token:phone.token})).status,200);
  assert.deepEqual((await f.local('GET','/api/state')).body,before);
});
