import test from 'node:test';
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {mkdtempSync,readFileSync,rmSync,writeFileSync,readdirSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomUUID,randomBytes} from 'node:crypto';
import http from 'node:http';
import {start,createServer} from '../services/host/server.mjs';
import {challenge,verifyJournalProof,makeStopProof} from '../services/host/lifecycle.mjs';
import {remoteRoute} from '../services/host/remote_transport.mjs';
import {makeProviderAccountProof} from '../services/host/provider_account_admin.mjs';
import {createDisposableProviderAccountController} from '../services/host/provider_account_controller_fixture.mjs';
const PATH='/api/host/provider-accounts',ACTOR={actorId:'host-admin'};
const runtime=()=>mkdtempSync(join(tmpdir(),'axis-provider-account-http-fixture-'));
const waitGate=()=>{let release,entered;const ready=new Promise(r=>entered=r),done=new Promise(r=>release=r);return {ready,release,enter:entered,done};};
async function fixture(t,{enabled=true}={}){
  const dir=runtime(),approvals=new Set(),nativeCalls=[],balanceCalls=[];
  let nativeImpl=async expected=>({...expected,credentialRef:'nativecred-'+randomUUID()});
  let balanceImpl=async()=>{};
  const controller=enabled?createDisposableProviderAccountController({fixtureOnly:true,runtimeDir:dir,
    approved:v=>approvals.has(JSON.stringify(v)),
    completeNativeBinding:async(expected,signal)=>{nativeCalls.push({expected,signal});return nativeImpl(expected,signal);},
    onBalanceRead:async v=>{balanceCalls.push(v);return balanceImpl(v);}
  }):null;
  const host=start({runtimeDir:dir,port:0,providerAccountController:controller});
  await once(host.server,'axis-ready');let closed=false;
  const hostClosed=new Promise(r=>host.server.once('axis-closed',()=>{closed=true;r();}));
  t.after(async()=>{if(!closed){host.server.close();await hostClosed;}rmSync(dir,{recursive:true,force:true});});
  const token=readFileSync(join(dir,'admin-token'),'utf8').trim(),port=host.server.address().port,base='http://127.0.0.1:'+port;
  const nonce=challenge(),identity=await(await fetch(base+'/api/host/identity?challenge='+nonce)).json();
  assert.equal(verifyJournalProof(token,port,nonce,identity),true);
  const scope={runtimeId:identity.runtimeId,instanceId:identity.instanceId,port,journalId:identity.journalId};
  const sign=(action,params={},options={})=>makeProviderAccountProof(token,identity,action,{...ACTOR,...(action==='status'?{}:{intentId:randomUUID(),confirm:true}),...params},options);
  function approve(action,proof){approvals.add(JSON.stringify({scope,action,params:proof.params}));return proof;}
  async function api(action,proof=sign(action),options={}){
    const response=await fetch(base+(options.path??PATH+'/'+action),{method:options.method??'POST',
      headers:{authorization:'Bearer '+(options.token??token),'x-axis-journal-id':identity.journalId,'content-type':'application/json',...options.headers},
      ...((options.method??'POST')==='POST'?{body:options.raw??JSON.stringify(proof)}:{}),...(options.signal?{signal:options.signal}:{})});
    return {status:response.status,body:await response.json(),headers:response.headers};
  }
  async function mutate(action,params){const proof=approve(action,sign(action,params));return api(action,proof);}
  async function begin(){const r=await mutate('begin',{provider:'deepseek'});assert.equal(r.status,200,JSON.stringify(r.body));return r.body.value;}
  async function add(a){const r=await mutate('add',{accountRef:a.accountRef,credentialEpoch:a.credentialEpoch,attemptId:a.attemptId,authorizationExpiresAt:Date.now()+600000});assert.equal(r.status,200,JSON.stringify(r.body));return r.body.value;}
  const status=()=>api('status');
  async function raw(path,proof,headers={}){
    const payload=JSON.stringify(proof);
    return new Promise((resolve,reject)=>{
      const req=http.request({hostname:'127.0.0.1',port,path,method:'POST',headers:{authorization:'Bearer '+token,
        'x-axis-journal-id':identity.journalId,'content-type':'application/json','content-length':Buffer.byteLength(payload),...headers}},res=>{
        res.resume();res.on('end',()=>resolve(res.statusCode));});
      req.on('error',reject);req.end(payload);
    });
  }
  return {host,hostClosed,controller,dir,base,identity,scope,token,sign,approve,api,mutate,begin,add,status,raw,nativeCalls,balanceCalls,
    native:fn=>nativeImpl=fn,balance:fn=>balanceImpl=fn,unapprove:()=>approvals.clear()};
}
const selection=a=>({accountRef:a.accountRef,credentialEpoch:a.credentialEpoch});
function hidden(body){assert.doesNotMatch(JSON.stringify(body),/nativecred-|credentialRef|apiKey|Bearer /);}
test('ordinary default managed host has no provider capability, route, registry or query',async t=>{
  const f=await fixture(t,{enabled:false});
  const h=await(await fetch(f.base+'/api/health')).json();
  assert.ok(!h.capabilities.includes('provider-account-fixture-v1'));
  assert.ok(h.capabilities.includes('remote-control-v1'));
  assert.equal((await f.status()).status,404);
  assert.equal(f.host.store.db.prepare('PRAGMA user_version').get().user_version,2);
  assert.equal(f.host.store.db.prepare("SELECT count(*) AS n FROM sqlite_schema WHERE name LIKE 'axis_provider_%'").get().n,0);
  assert.equal(f.nativeCalls.length,0);assert.equal(f.balanceCalls.length,0);
});
test('actual fixture host metadata only: add two selected same-provider accounts, explicit synthetic refresh, reauthorize/disable/revoke',async t=>{
  const f=await fixture(t),h=await(await fetch(f.base+'/api/health')).json();
  assert.ok(h.capabilities.includes('provider-account-fixture-v1'));
  for(const action of ['status','begin','add','cancel','reauthorize','disable','revoke','refresh'])
    assert.equal(remoteRoute('POST',PATH+'/'+action,{pairingVersion:2}),null);
  const initial=await f.status();assert.equal(initial.status,200);assert.equal(initial.body.synthetic,true);assert.equal(initial.body.source,'disposable_provider_account_fixture');
  assert.deepEqual(initial.body.value.accounts,[]);assert.deepEqual(initial.body.value.attempts,[]);
  assert.equal(f.nativeCalls.length,0);assert.equal(f.balanceCalls.length,0);
  assert.equal((await f.api('begin',f.sign('begin',{provider:'deepseek'}))).status,403);
  const a=await f.begin(),b=await f.begin();assert.notEqual(a.accountRef,b.accountRef);
  assert.equal((await f.status()).body.value.accounts.length,0);assert.equal(f.nativeCalls.length,0);
  const x=await f.add(a),y=await f.add(b);
  assert.equal(x.authorization,'configured_not_verified');assert.equal(x.balance,null);assert.equal(x.plan,'unknown');assert.equal(x.tokenUsage,null);
  assert.equal(x.accountRef,a.accountRef);assert.equal(y.accountRef,b.accountRef);assert.equal(f.nativeCalls.length,2);
  hidden(await f.status());hidden(x);hidden(y);
  assert.equal((await f.api('refresh',f.sign('refresh',selection(x)))).status,403);assert.equal(f.balanceCalls.length,0);
  const proof=f.approve('refresh',f.sign('refresh',selection(x))),read=await f.api('refresh',proof);
  assert.equal(read.status,200,JSON.stringify(read.body));assert.equal(read.body.synthetic,true);assert.equal(read.body.value.synthetic,true);
  assert.deepEqual(read.body.value.balances,[{currency:'CNY',totalBalance:'12.34',grantedBalance:'2.00',toppedUpBalance:'10.34'}]);
  assert.equal(read.body.value.accountRef,x.accountRef);assert.equal(read.body.value.tokenUsage,'unknown');
  assert.equal(read.body.value.meter,'api_prepaid_balance');assert.equal(read.headers.get('cache-control'),'no-store');
  hidden(read.body);
  assert.equal((await f.api('refresh',proof)).status,403);
  const list=(await f.status()).body.value.accounts;
  assert.equal(list.find(q=>q.accountRef===x.accountRef).balanceSnapshot.status,'observed');
  assert.equal(list.find(q=>q.accountRef===y.accountRef).balanceSnapshot.status,'not_queried');
  assert.equal(f.balanceCalls.length,1);
  const reauth=(await f.mutate('reauthorize',selection(x))).body.value;
  assert.equal(reauth.credentialEpoch,2);
  const inactive=(await f.status()).body.value.accounts.find(q=>q.accountRef===x.accountRef);
  assert.equal(inactive.state,'reauthorizing');assert.equal(inactive.balanceSnapshot,null);
  assert.equal((await f.mutate('refresh',selection(x))).status,403);
  const renewed=await f.add(reauth);assert.equal(renewed.accountRef,x.accountRef);assert.equal(renewed.credentialEpoch,2);
  assert.equal((await f.status()).body.value.accounts.find(q=>q.accountRef===x.accountRef).balanceSnapshot.status,'not_queried');
  assert.equal((await f.mutate('disable',selection(y))).body.value.state,'disabled');
  assert.equal((await f.mutate('revoke',selection(renewed))).body.value.state,'revoked');
  assert.equal((await f.status()).body.value.accounts.find(q=>q.accountRef===renewed.accountRef).balanceSnapshot,null);
  assert.equal((await f.mutate('refresh',selection(renewed))).status,403);
  assert.equal(f.balanceCalls.length,1);assert.equal(f.host.store.db.prepare('PRAGMA user_version').get().user_version,2);
  assert.equal(f.host.store.db.prepare("SELECT count(*) AS n FROM sqlite_schema WHERE name LIKE 'axis_provider_%'").get().n,0);
});
test('actual HMAC/canonical HTTP denies wrong scope, nonce, browser, private input, raw traversal and wrong selected attempt',async t=>{
  const f=await fixture(t),proof=f.sign('status');
  for(const r of [await f.api('status',proof,{token:randomBytes(32).toString('base64url')}),
    await f.api('status',proof,{headers:{origin:'https://example.invalid'}}),
    await f.api('status',proof,{headers:{'sec-fetch-site':'same-origin'}}),
    await f.api('status',proof,{headers:{'x-axis-journal-id':'f'.repeat(64)}}),
    await f.api('status',proof,{raw:JSON.stringify(proof,null,2)}),
    await f.api('status',{...proof,journalId:'f'.repeat(64)}),
    await f.api('status',{...proof,instanceId:'f'.repeat(64)}),
    await f.api('status',{...proof,runtimeId:'f'.repeat(64)}),
    await f.api('status',{...proof,port:proof.port+1}),
    await f.api('status',{...proof,params:{...proof.params,credentialRef:'nativecred-'+randomUUID()}}),
    await f.api('status',f.sign('status',{}, {now:Date.now()-31000})),
    await f.api('status',proof,{path:PATH+'/status?x=1'}),
    await f.api('status',proof,{raw:JSON.stringify(proof).replace('"action":"status"','"action":"begin","action":"status"')})
  ])assert.ok([400,403,404].includes(r.status));
  for(const path of [PATH+'/../stop',PATH+'/../../health',PATH+'/%2e%2e/identity','/api/host/%70rovider-accounts/../stop',PATH+'/status/',PATH+'/%73tatus'])
    assert.ok([400,403,404].includes(await f.raw(path,proof)));
  assert.equal((await f.api('status',proof)).status,200);assert.equal((await f.api('status',proof)).status,403);
  const a=await f.begin(),other=await f.begin(),params={...selection(a),attemptId:other.attemptId,authorizationExpiresAt:Date.now()+600000};
  assert.equal((await f.mutate('add',params)).status,403);
  const good=f.approve('add',f.sign('add',{...selection(a),attemptId:a.attemptId,authorizationExpiresAt:Date.now()+600000}));
  assert.equal((await f.api('add',{...good,params:{...good.params,credentialRef:'nativecred-'+randomUUID()}})).status,403);
  assert.equal((await f.api('add',{...good,params:{...good.params,key:'not-a-user-key'}})).status,403);
  assert.equal(f.nativeCalls.length,0);
  assert.equal((await f.api('add',good)).status,200);assert.equal(f.nativeCalls.length,1);
});
test('actual late native binding after cancel/approval loss, disconnected HTTP and revoke during balance cannot publish',async t=>{
  const f=await fixture(t),a=await f.begin();
  const wait=waitGate();f.native(async(expected,signal)=>{wait.enter({signal});await wait.done;return {...expected,credentialRef:'nativecred-'+randomUUID()};});
  const pending=f.mutate('add',{...selection(a),attemptId:a.attemptId,authorizationExpiresAt:Date.now()+600000});
  const observed=await wait.ready;
  assert.equal((await f.mutate('cancel',{...selection(a),attemptId:a.attemptId})).status,200);
  assert.equal(observed.signal.aborted,true);wait.release();
  assert.equal((await pending).status,403);assert.deepEqual((await f.status()).body.value.accounts,[]);
  const b=await f.begin(),wait2=waitGate();f.native(async(expected,signal)=>{wait2.enter({signal});await wait2.done;return {...expected,credentialRef:'nativecred-'+randomUUID()};});
  const pending2=f.mutate('add',{...selection(b),attemptId:b.attemptId,authorizationExpiresAt:Date.now()+600000});
  await wait2.ready;f.unapprove();wait2.release();assert.equal((await pending2).status,403);
  assert.equal((await f.status()).body.value.accounts.length,0);
  const c=await f.begin(),wait3=waitGate(),abort=new AbortController();
  f.native(async(expected,signal)=>{wait3.enter({signal});await wait3.done;return {...expected,credentialRef:'nativecred-'+randomUUID()};});
  const p=f.approve('add',f.sign('add',{...selection(c),attemptId:c.attemptId,authorizationExpiresAt:Date.now()+600000}));
  const pending3=f.api('add',p,{signal:abort.signal});const rejection=assert.rejects(pending3);
  const third=await wait3.ready;abort.abort();await rejection;
  for(let n=0;n<100&&!third.signal.aborted;n++)await new Promise(r=>setTimeout(r,5));
  assert.equal(third.signal.aborted,true);wait3.release();
  assert.equal((await f.status()).body.value.accounts.length,0);
  f.native(async expected=>({...expected,credentialRef:'nativecred-'+randomUUID()}));
  const x=await f.add(await f.begin()),wait4=waitGate();
  f.balance(async v=>{wait4.enter(v);await wait4.done;});
  const reading=f.mutate('refresh',selection(x));const br=await wait4.ready;
  assert.equal((await f.mutate('revoke',selection(x))).status,200);
  assert.equal(br.signal.aborted,true);wait4.release();
  assert.equal((await reading).status,403);
  const r=(await f.status()).body.value.accounts.find(v=>v.accountRef===x.accountRef);
  assert.equal(r.state,'revoked');assert.equal(r.balanceSnapshot,null);
  const y=await f.add(await f.begin()),wait5=waitGate();
  f.balance(async v=>{wait5.enter(v);await wait5.done;});
  const losingConsent=f.mutate('refresh',selection(y));await wait5.ready;f.unapprove();wait5.release();
  assert.equal((await losingConsent).status,403);
  assert.equal((await f.status()).body.value.accounts.find(v=>v.accountRef===y.accountRef).balanceSnapshot.status,'not_queried');
  assert.equal(f.balanceCalls.length,2);
});
test('verified managed host stop cancels active fixture refresh before closing host DB; no late publication',async t=>{
  const f=await fixture(t),x=await f.add(await f.begin()),wait=waitGate();
  f.balance(async v=>{wait.enter(v);await wait.done;});
  const reading=f.mutate('refresh',selection(x));const observed=await wait.ready;
  const stop=await fetch(f.base+'/api/host/stop',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(makeStopProof(f.token,f.identity))});
  assert.equal(stop.status,200);
  assert.equal(observed.signal.aborted,true);wait.release();
  assert.ok([403,409].includes((await reading).status));await f.hostClosed;
  assert.equal(f.controller.supportsStatus,false);
});
test('fixture constructor and injected startup refuse wrong/nonempty runtime before any token/DB/migration side effects',async t=>{
  const intended=runtime(),wrong=runtime(),nonempty=runtime(),invalid=mkdtempSync(join(tmpdir(),'axis-wrong-provider-runtime-'));
  t.after(()=>{for(const d of [intended,wrong,nonempty,invalid])rmSync(d,{recursive:true,force:true});});
  writeFileSync(join(nonempty,'axis.sqlite'),'synthetic existing bytes');
  const options=dir=>({fixtureOnly:true,runtimeDir:dir,approved:()=>false,completeNativeBinding:()=>{throw Error('never');},onBalanceRead:()=>{throw Error('never');}});
  assert.throws(()=>createDisposableProviderAccountController(options(nonempty)));
  assert.throws(()=>createDisposableProviderAccountController(options(invalid)));
  for(const candidate of [wrong,nonempty]){
    const controller=createDisposableProviderAccountController(options(intended));
    const host=start({runtimeDir:candidate,port:0,providerAccountController:controller});
    const closed=new Promise(r=>host.server.once('axis-closed',r));
    const [error]=await once(host.server,'error');assert.equal(error.code,'PROVIDER_FIXTURE_RUNTIME_DENIED');await closed;
    assert.equal(host.store,null);
    assert.deepEqual(readdirSync(candidate),candidate===wrong?[]:['axis.sqlite']);
    assert.deepEqual(readdirSync(intended),[]);
  }
  assert.equal(readFileSync(join(nonempty,'axis.sqlite'),'utf8'),'synthetic existing bytes');
});

test('direct createServer injection cannot acquire managed fixture capability or close another bound host; independent start gate rejects lying controller',async t=>{
  const f=await fixture(t);
  const direct=createServer(f.host.store,{identity:()=>f.identity,providerAccountController:f.controller});
  direct.listen(0,'127.0.0.1');await once(direct,'listening');
  const directBase='http://127.0.0.1:'+direct.address().port;
  const health=await(await fetch(directBase+'/api/health')).json();
  assert.ok(!health.capabilities.includes('provider-account-fixture-v1'));
  const rejected=await fetch(directBase+PATH+'/status',{method:'POST',headers:{'content-type':'application/json'},body:'{}'});
  assert.equal(rejected.status,404);
  await new Promise(r=>direct.close(r));
  assert.equal((await f.status()).status,200); // only original server owns it

  const wrong=runtime();t.after(()=>rmSync(wrong,{recursive:true,force:true}));
  writeFileSync(join(wrong,'axis.sqlite'),'synthetic existing marker');
  let checks=0,dispatches=0;
  const lying={supportsStatus:true,supportsHost:()=>true,validateStartRuntime:()=>{checks++;return true},
    dispatch:()=>{dispatches++;throw Error('never');},interrupt:()=>{},close:()=>{}};
  const attempted=start({runtimeDir:wrong,port:0,providerAccountController:lying});
  const closed=new Promise(r=>attempted.server.once('axis-closed',r));
  const [error]=await once(attempted.server,'error');assert.equal(error.code,'PROVIDER_FIXTURE_RUNTIME_DENIED');await closed;
  assert.equal(checks,0);assert.equal(dispatches,0);assert.equal(attempted.store,null);
  assert.deepEqual(readdirSync(wrong),['axis.sqlite']);
  assert.equal(readFileSync(join(wrong,'axis.sqlite'),'utf8'),'synthetic existing marker');
});
test('helper copy list includes inert account admin gate, never ships fake controller or balance/native credential code',()=>{
  const script=readFileSync(new URL('../scripts/package-host-helper.sh',import.meta.url),'utf8');
  const names=/^for f in ([a-z0-9_. -]+); do$/m.exec(script)[1].split(' ');
  assert.ok(names.includes('provider_account_admin.mjs'));
  for(const name of ['provider_account_controller_fixture.mjs','provider_account_registry.mjs','deepseek_balance_contract.mjs','AxisDeepSeekCredentialVault.swift'])assert.ok(!names.includes(name));
});
