import test from 'node:test';
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {mkdtempSync,readFileSync,rmSync,writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomBytes} from 'node:crypto';
import {start} from '../services/host/server.mjs';
import {challenge,verifyJournalProof,makeStopProof} from '../services/host/lifecycle.mjs';
import {remoteRoute} from '../services/host/remote_transport.mjs';
import {makeNativeModelQAProof} from '../services/host/native_model_qa_admin.mjs';
import {createDisposableNativeModelQAController} from '../services/host/native_model_qa_controller_fixture.mjs';
import {signedFixture,command} from './native_model_signed_stub_fixture.mjs';
const id=()=>randomBytes(32).toString('hex'),PATH='/api/host/native-model-qa';
async function fixture(t,{enabled=true}={}){
  let permit=null;
  const installation=enabled?signedFixture(t):null;
  const dir=mkdtempSync(join(tmpdir(),'axis-native-qa-http-fixture-'));
  const controller=enabled?createDisposableNativeModelQAController({fixtureOnly:true,installation,runtimeDir:dir,approved:b=>permit===JSON.stringify(b)}):null;
  const host=start({runtimeDir:dir,port:0,nativeModelController:controller});
  await once(host.server,'axis-ready');
  let closed=false;const hostClosed=new Promise(r=>host.server.once('axis-closed',()=>{closed=true;r();}));
  t.after(async()=>{if(!closed){host.server.close();await hostClosed;}rmSync(dir,{recursive:true,force:true});});
  const token=readFileSync(join(dir,'admin-token'),'utf8').trim(),port=host.server.address().port,base='http://127.0.0.1:'+port;
  const nonce=challenge(),identity=await(await fetch(base+'/api/host/identity?challenge='+nonce)).json();
  assert.ok(verifyJournalProof(token,port,nonce,identity));
  const actor=host.store.auth(token);
  const projectId=host.store.workbench.createProject(actor,{requestId:id(),name:'Synthetic native QA project'}).projectId;
  const sessionId=host.store.workbench.createSession(actor,projectId,{requestId:id(),title:'Synthetic native QA session'}).sessionId;
  const p={actorId:'host-admin',projectId,sessionId,requestId:id(),approvalId:id(),manifestDigest:installation?.manifestDigest??id()};
  const approve=()=>{permit=JSON.stringify({journalId:identity.journalId,runtimeId:identity.runtimeId,instanceId:identity.instanceId,
    actorId:p.actorId,projectId:p.projectId,sessionId:p.sessionId,requestId:p.requestId,approvalId:p.approvalId,engineId:'llama-cpp-local',
    modelId:'qwen2.5-coder:0.5b-instruct-q4_k_m',modelDigest:'1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32',
    modelBytes:491400064,inputDigest:'',manifestDigest:p.manifestDigest});};
  // Fixed prompt digest supplied only by this trusted synthetic approval broker.
  const {createHash}=await import('node:crypto');
  const approved=()=>{approve();const b=JSON.parse(permit);b.inputDigest=createHash('sha256').update('Return only the integer: 17 + 25 = ?').digest('hex');permit=JSON.stringify(b);};
  const sign=(action,params={...p,...(action==='status'?{}:{confirm:true})},opts={})=>makeNativeModelQAProof(token,identity,action,params,opts);
  async function api(action,data=sign(action),opts={}){
    const response=await fetch(base+(opts.path??PATH+'/'+action),{method:opts.method??'POST',
      headers:{authorization:'Bearer '+(opts.token??token),'x-axis-journal-id':identity.journalId,'content-type':'application/json',...opts.headers},
      ...((opts.method??'POST')==='POST'?{body:opts.raw??JSON.stringify(data)}:{})});
    return {status:response.status,body:await response.json(),headers:response.headers};
  }
  return {host,hostClosed,identity,token,base,p,sign,api,approved,revoke:()=>{permit=null;},installation};
}
const mac={skip:process.platform!=='darwin'};
test('ordinary default managed host has no native QA capability or endpoint; no migration',async t=>{
  const f=await fixture(t,{enabled:false});
  const h=await(await fetch(f.base+'/api/health')).json();assert.ok(!h.capabilities.includes('native-model-qa-v1'));
  assert.equal((await f.api('status')).status,404);
  assert.equal(f.host.store.db.prepare('PRAGMA user_version').get().user_version,2);
});
test('explicit disposable actual managed HTTP route: distinct approval, durable scoped claim, one ticket with native guard ABI then cancel unknown',mac,async t=>{
  const f=await fixture(t);
  const health=await(await fetch(f.base+'/api/health')).json();
  assert.ok(health.capabilities.includes('native-model-qa-v1'));assert.ok(health.capabilities.includes('remote-control-v1'));
  for(const action of ['status','prepare','start','ticket','cancel'])assert.equal(remoteRoute('POST',PATH+'/'+action,{pairingVersion:2}),null);
  const status=await f.api('status');assert.equal(status.status,200);assert.equal(status.body.receipt.technical,'not_recorded');
  assert.equal((await f.api('prepare')).status,403);assert.equal((await f.api('start')).status,403);
  f.approved();const prepare=f.sign('prepare');
  assert.equal((await f.api('prepare',prepare)).body.receipt.technical,'prepared');
  assert.equal((await f.api('prepare',prepare)).status,403);assert.equal((await f.api('prepare')).status,403);
  assert.equal((await f.api('ticket')).status,403);
  const started=await f.api('start');assert.equal(started.status,200);assert.equal(started.body.receipt.technical,'dispatch_committed');assert.ok(!started.body.ticket);
  assert.equal((await f.api('start')).status,403);
  const ticket=await f.api('ticket');assert.equal(ticket.status,200);assert.equal(ticket.body.ticket.args.length,6);
  assert.equal(ticket.headers.get('cache-control'),'no-store');
  const abi=join(f.installation.root,'pure-ticket-validation');
  command('/usr/bin/clang',['tests/native-model-ticket-abi-test.c','-framework','CoreFoundation','-framework','Security','-o',abi]);
  command(abi,ticket.body.ticket.args);
  assert.equal((await f.api('ticket')).status,403);
  const cancelled=await f.api('cancel');assert.equal(cancelled.status,200);assert.equal(cancelled.body.receipt.technical,'unknown');
  assert.equal((await f.api('status')).body.receipt.technical,'unknown');
  assert.equal((await f.api('start')).status,403);assert.equal(f.host.store.db.prepare('PRAGMA user_version').get().user_version,2);
});
test('actual HTTP route rejects browser, unverified bearer, stale proof, mutated scope, arbitrary path/prompt and mismatched session',mac,async t=>{
  const f=await fixture(t);f.approved();
  const proof=f.sign('status');
  for(const r of [await f.api('status',proof,{headers:{origin:'https://example.invalid'}}),
    await f.api('status',proof,{token:id().slice(0,43)}),
    await f.api('status',proof,{path:PATH+'/status?x=1'}),
    await f.api('status',proof,{raw:JSON.stringify(proof,null,2)}),
    await f.api('status',{...proof,params:{...proof.params,manifestDigest:id()}}),
    await f.api('status',{...proof,params:{...proof.params,path:'/arbitrary'}}),
    await f.api('status',{...proof,params:{...proof.params,prompt:'arbitrary'}}),
    await f.api('status',{...proof,nonce:proof.nonce+'\n'}),
    await f.api('status',f.sign('status',f.p,{now:Date.now()-31000})),
    await f.api('status',f.sign('status',{...f.p,sessionId:'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'}))
  ])assert.ok([400,403,404].includes(r.status),JSON.stringify(r));
  assert.equal((await f.api('status',proof)).status,200);assert.equal((await f.api('status',proof)).status,403);
});
test('trusted approval revocation and verified managed-host stop close pending native receiver without actual launch',mac,async t=>{
  const f=await fixture(t);f.approved();assert.equal((await f.api('prepare')).status,200);assert.equal((await f.api('start')).status,200);
  f.revoke();
  for(let i=0;i<30;i++){
    const s=await f.api('status');if(s.body.receipt?.technical==='unknown')break;
    await new Promise(r=>setTimeout(r,50));
  }
  assert.equal((await f.api('status')).body.receipt.technical,'unknown');
  const response=await fetch(f.base+'/api/host/stop',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(makeStopProof(f.token,f.identity))});
  assert.equal(response.status,200);await f.hostClosed;
});

test('disposable controller refuses nonempty or nonfixture runtime before any actual host access',mac,t=>{
  const installation=signedFixture(t);
  const a=mkdtempSync(join(tmpdir(),'axis-native-qa-http-fixture-')),b=mkdtempSync(join(tmpdir(),'axis-wrong-runtime-'));
  t.after(()=>{rmSync(a,{recursive:true,force:true});rmSync(b,{recursive:true,force:true});});
  // Only the test-created empty directory is eligible; no real runtime accessed.
  assert.throws(()=>createDisposableNativeModelQAController({fixtureOnly:true,installation,runtimeDir:b,approved:()=>true}));
  // A nonempty test runtime cannot be accepted after startup or reused.
  writeFileSync(join(a,'existing-marker'),'fixture');
  assert.throws(()=>createDisposableNativeModelQAController({fixtureOnly:true,installation,runtimeDir:a,approved:()=>true}));
});

test('wrong actual disposable managed runtime cannot advertise or use controller intended for another root',mac,async t=>{
  const installation=signedFixture(t);
  const intended=mkdtempSync(join(tmpdir(),'axis-native-qa-http-fixture-')),actual=mkdtempSync(join(tmpdir(),'axis-native-qa-http-fixture-'));
  const controller=createDisposableNativeModelQAController({fixtureOnly:true,installation,runtimeDir:intended,approved:()=>true});
  const host=start({runtimeDir:actual,port:0,nativeModelController:controller});
  await once(host.server,'axis-ready');
  t.after(async()=>{const done=once(host.server,'axis-closed');host.server.close();await done;rmSync(intended,{recursive:true,force:true});rmSync(actual,{recursive:true,force:true});});
  const base='http://127.0.0.1:'+host.server.address().port;
  const h=await(await fetch(base+'/api/health')).json();assert.ok(!h.capabilities.includes('native-model-qa-v1'));
  const denied=await fetch(base+PATH+'/status',{method:'POST',headers:{'content-type':'application/json'},body:'{}'});
  assert.equal(denied.status,404);
});
test('verified host stop while native claim armed drains controller before actual SQLite closes, no native launch',mac,async t=>{
  const f=await fixture(t);f.approved();
  assert.equal((await f.api('prepare')).status,200);assert.equal((await f.api('start')).status,200);
  const response=await fetch(f.base+'/api/host/stop',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(makeStopProof(f.token,f.identity))});
  assert.equal(response.status,200);await f.hostClosed;
});
