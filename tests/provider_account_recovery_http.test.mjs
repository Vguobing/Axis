import test from 'node:test';
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {createInterface} from 'node:readline';
import {DatabaseSync} from 'node:sqlite';
import {mkdtempSync,realpathSync,chmodSync,readFileSync,rmSync,writeFileSync,lstatSync,readdirSync,renameSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomUUID,randomBytes,createHash} from 'node:crypto';
import {spawn,spawnSync} from 'node:child_process';
import {makeProviderAccountProof,makeProviderRecoveryProof,providerRecoveryBinding} from '../services/host/provider_account_admin.mjs';
import {verifyJournalProof} from '../services/host/lifecycle.mjs';
import {start,createServer} from '../services/host/server.mjs';
const path='/api/host/provider-account-recovery-v2';
const hex=()=>randomBytes(32).toString('hex');
const hash=x=>createHash('sha256').update(x).digest('hex');
const root=()=>realpathSync.native(mkdtempSync(join(tmpdir(),'axis-provider-account-recovery-http-fixture-')));
const hidden=x=>assert.doesNotMatch(JSON.stringify(x),/nativecred-|credentialRef|apiKey|balance|tokenUsage/);
function signed(t){
 if(process.platform!=='darwin')return null;
 const root=realpathSync.native(mkdtempSync(join(tmpdir(),'axis-provider-native-ipc-fixture-')));chmodSync(root,0o700);
 t.after(()=>rmSync(root,{recursive:true,force:true}));
 const helperPath=join(root,'axis-provider-native-fixture');
 const files=['AxisDeepSeekPrivateBalance','AxisDeepSeekCredentialVault','AxisDeepSeekSecureEntry','AxisDeepSeekBindingIPC'].map(x=>'services/host/native/'+x+'.swift');
 const r=spawnSync('/usr/bin/xcrun',['swiftc','-warnings-as-errors','-parse-as-library','-module-cache-path',join(root,'cache'),...files,'tests/native-deepseek-binding-ipc-fixture.swift','-o',helperPath],{stdio:'pipe',timeout:90000});
 assert.equal(r.status,0,r.stderr.toString());
 assert.equal(spawnSync('/usr/bin/codesign',['--force','--sign','-',helperPath],{stdio:'ignore',timeout:10000}).status,0);
 chmodSync(helperPath,0o500);return {helperPath,sha256:hash(readFileSync(helperPath))};
}
async function child(t,cfg){
 const p=spawn(process.execPath,['tests/provider_account_recovery_http_child.mjs'],{
  cwd:process.cwd(),env:{PATH:'/usr/bin:/bin',TMPDIR:tmpdir()},stdio:['pipe','pipe','ignore']});
 p.stdin.on('error',()=>{});const ended=once(p,'exit');
 let done=false;p.once('exit',()=>{done=true;});
 t.after(async()=>{if(!done){p.kill('SIGKILL');await ended;}});
 const lines=createInterface({input:p.stdout})[Symbol.asyncIterator]();
 async function next(){const line=await lines.next();if(line.done)throw Error('fixture child closed');return JSON.parse(line.value);}
 const send=x=>p.stdin.write((typeof x==='string'?x:JSON.stringify(x))+'\n');
 send(cfg);const ready=await next();
 async function kill(){if(!done)p.kill('SIGKILL');await ended;}
 async function stop(){if(!done)send('stop');const [code]=await ended;assert.equal(code,0);}
 if(ready.type==='denied')return {ready,kill,stop,ended};
 assert.equal(ready.type,'ready');
 const base='http://127.0.0.1:'+ready.port,nonce=hex();
 const id=await(await fetch(base+'/api/host/identity?challenge='+nonce)).json();
 assert.equal(verifyJournalProof(ready.token,ready.port,nonce,id),true);
 assert.equal(ready.witness.runtimeId,id.runtimeId);assert.equal(ready.witness.journalId,id.journalId);
 const scope={runtimeId:id.runtimeId,instanceId:id.instanceId,port:id.port,journalId:id.journalId};
 function params(action,p={},intentId=randomUUID()){
   if(['status','lookup'].includes(action))return {actorId:'host-admin',...p};
   return {actorId:'host-admin',...p,intentId,confirm:true};
 }
 const sign=(action,params,opts)=>makeProviderRecoveryProof(ready.token,scope,action,params,opts);
 async function approve(action,params,pause){send({type:'approve',scope,action,params,pause});assert.equal((await next()).type,'approved');}
 async function request(action,params,opts={}){
   const body=opts.body??JSON.stringify(sign(action,params,opts));
   const r=await fetch(base+(opts.path??path+'/'+action),{method:'POST',headers:{authorization:'Bearer '+ready.token,
     'x-axis-journal-id':scope.journalId,'content-type':'application/json',...opts.headers},body,signal:opts.signal});
   return {status:r.status,body:await r.json()};
 }
 async function mutate(action,body={},pause=null){const p=params(action,body);await approve(action,p,pause);return {params:p,response:await request(action,p)};}
 async function lookup(action,p){const original=providerRecoveryBinding(action,p);return request('lookup',params('lookup',original));}
 async function counts(){send('counts');return next();}
 return {ready,scope,base,params,sign,approve,request,mutate,lookup,counts,kill,stop,next};
}
const select=a=>({accountRef:a.accountRef,credentialEpoch:a.credentialEpoch});
const addParams=a=>({...select(a),attemptId:a.attemptId,authorizationExpiresAt:Date.now()+600000});
test('actual recovery-v2 HTTP process restart: signed native commit/lost reply, durable pending/orphan, fresh host proof and no retry', {timeout:120000}, async t=>{
 const r=root();t.after(()=>rmSync(r,{recursive:true,force:true}));const helper=signed(t);
 let f=await child(t,{root:r,mode:'create',signed:helper});
 const initial=f.ready.witness,original=f.scope,token=f.ready.token;
 const health=await(await fetch(f.base+'/api/health')).json();
 assert.ok(health.capabilities.includes('provider-account-recovery-fixture-v2'));assert.ok(!health.capabilities.includes('provider-account-fixture-v1'));
 assert.deepEqual((await f.request('status',f.params('status'))).body.value,{accounts:[]});
 const a=await f.mutate('begin',{provider:'deepseek'});assert.equal(a.response.status,200);hidden(a.response.body);
 assert.equal((await f.lookup('begin',a.params)).body.value.disposition,'confirmed');
 const attempt=a.response.body.value;
 const p=f.params('add',addParams(attempt));await f.approve('add',p,'committed');
 const lost=f.request('add',p).catch(()=>null);
 assert.equal((await f.next()).type,'committed');await f.kill();assert.equal(await lost,null);
 f=await child(t,{root:r,mode:'open',witness:initial,signed:helper});
 assert.equal(f.ready.token,token);assert.equal(f.scope.runtimeId,original.runtimeId);assert.equal(f.scope.journalId,original.journalId);
 assert.notEqual(f.scope.instanceId,original.instanceId);assert.notEqual(f.scope.port,original.port);
 assert.deepEqual(f.ready.witness,initial);
 const oldProof=makeProviderRecoveryProof(token,original,'lookup',f.params('lookup',providerRecoveryBinding('add',p)));
 assert.notEqual((await f.request('lookup',null,{body:JSON.stringify(oldProof)})).status,200);
 const known=await f.lookup('add',p);assert.equal(known.status,200);assert.equal(known.body.value.disposition,'confirmed');
 assert.equal(known.body.value.receipt.accountRef,attempt.accountRef);assert.equal(known.body.value.receipt.state,'enabled');hidden(known.body);
 assert.deepEqual(await f.counts(),{type:'counts',nativeCalls:0,launches:0});
 const b=await f.mutate('begin',{provider:'deepseek'}),other=b.response.body.value;
 const q=f.params('add',addParams(other));await f.approve('add',q,'claim');
 const lostClaim=f.request('add',q).catch(()=>null);
 assert.equal((await f.next()).type,'claim');await f.kill();assert.equal(await lostClaim,null);
 f=await child(t,{root:r,mode:'open',witness:initial,signed:helper});
 assert.deepEqual((await f.lookup('add',q)).body.value,{disposition:'unknown'});
 await f.approve('add',q);assert.notEqual((await f.request('add',q)).status,200);
 assert.notEqual((await f.mutate('add',addParams(other))).response.status,200);
 assert.deepEqual(await f.counts(),{type:'counts',nativeCalls:0,launches:0});
 const cancelled=await f.mutate('cancel',{...select(other),attemptId:other.attemptId});
 assert.equal(cancelled.response.status,200);assert.deepEqual((await f.lookup('add',q)).body.value,{disposition:'unknown'});
 // A signed fake native receipt can be produced before registry completion;
 // kill the exact host after that private reply, leaving an unknown orphan.
 if(helper){
   const c=await f.mutate('begin',{provider:'deepseek'}),third=c.response.body.value;
   const q2=f.params('add',addParams(third));await f.approve('add',q2,'native_reply');
   const lostNative=f.request('add',q2).catch(()=>null);assert.equal((await f.next()).type,'native_reply');
   await f.kill();assert.equal(await lostNative,null);
   f=await child(t,{root:r,mode:'open',witness:initial,signed:helper});
   assert.deepEqual((await f.lookup('add',q2)).body.value,{disposition:'unknown'});
   assert.notEqual((await f.mutate('add',addParams(third))).response.status,200);
   assert.deepEqual(await f.counts(),{type:'counts',nativeCalls:0,launches:0});
 }
 const revoked=await f.mutate('revoke',select(attempt));assert.equal(revoked.response.status,200);
 const current=(await f.request('status',f.params('status'))).body.value.accounts;
 assert.equal(current.length,1);assert.equal(current[0].state,'revoked');hidden(current);
 assert.deepEqual((await f.lookup('add',p)).body.value,known.body.value);
 const disable=await f.mutate('disable',select(attempt));assert.notEqual(disable.response.status,200);
 assert.equal((await f.lookup('disable',disable.params)).body.value.disposition,'rejected');
 await f.stop();
});
test('strict local recovery proof: lookup read-only, v1/extra/unknown/refresh/nonce/path/header denied, wrong reopen witness no writes', {timeout:30000},async t=>{
 const r=root();t.after(()=>rmSync(r,{recursive:true,force:true}));const f=await child(t,{root:r,mode:'create'});
 const a=await f.mutate('begin',{provider:'deepseek'});assert.equal(a.response.status,200);
 const snapshot=()=>{
   const db=new DatabaseSync(join(r,'registry','provider.sqlite'),{readOnly:true});
   try{return {meta:db.prepare('SELECT * FROM axis_provider_meta').get(),
     claims:db.prepare('SELECT * FROM axis_provider_recovery').all(),attempts:db.prepare('SELECT * FROM axis_provider_attempts').all(),
     applied:db.prepare('SELECT * FROM axis_provider_intents').all()};}finally{db.close();}
 };
 const beforeLookup=snapshot();
 const lookup=f.params('lookup',providerRecoveryBinding('begin',a.params));
 const signed=f.sign('lookup',lookup),resp=await f.request('lookup',lookup,{body:JSON.stringify(signed)});
 assert.equal(resp.status,200);assert.equal(resp.body.value.disposition,'confirmed');
 assert.notEqual((await f.request('lookup',lookup,{body:JSON.stringify(signed)})).status,200);
 for(const opts of [
   {path:path+'/lookup?x=1'},{path:path+'/refresh'},{path:path+'/../stop'},
   {path:'/api/host/%70rovider-account-recovery-v2/lookup'},
   {headers:{origin:'https://example.invalid'}},{headers:{'x-axis-journal-id':hex()}},
   {body:JSON.stringify({...f.sign('lookup',lookup),params:{...lookup,confirm:true}})},
   {body:JSON.stringify({...f.sign('lookup',lookup),params:{...lookup,binding:{...lookup.binding,credentialRef:'fake'}}})},
   {body:JSON.stringify(makeProviderAccountProof(f.ready.token,f.scope,'status',{actorId:'host-admin'}))}
 ])assert.notEqual((await f.request('lookup',lookup,opts)).status,200);
 const missing=f.params('lookup',{...providerRecoveryBinding('begin',a.params),binding:{provider:'deepseek',intentId:randomUUID()}});
 assert.deepEqual((await f.request('lookup',missing)).body.value,{disposition:'unknown'});
 assert.deepEqual(await f.counts(),{type:'counts',nativeCalls:0,launches:0});
 assert.deepEqual(snapshot(),beforeLookup); // actual lookup never writes clock/domain/claim
 const witness=f.ready.witness;
 const competing=await child(t,{root:r,mode:'open',witness});assert.equal(competing.ready.type,'denied');await competing.ended;
 assert.deepEqual(snapshot(),beforeLookup);await f.stop();
 const hostDB=join(r,'host','axis.sqlite'),registryDB=join(r,'registry','provider.sqlite');
 const before=[hash(readFileSync(hostDB)),hash(readFileSync(registryDB))];
 const invalid=await child(t,{root:r,mode:'open',witness:{...witness,journalId:hex()}});assert.equal(invalid.ready.type,'denied');
 await invalid.ended;
 assert.deepEqual([hash(readFileSync(hostDB)),hash(readFileSync(registryDB))],before);
 renameSync(registryDB,join(r,'registry','saved-fixture'));
 const missingBefore=readdirSync(join(r,'registry')).sort();
 const absent=await child(t,{root:r,mode:'open',witness});assert.equal(absent.ready.type,'denied');await absent.ended;
 assert.deepEqual(readdirSync(join(r,'registry')).sort(),missingBefore);
 assert.ok(!missingBefore.includes('provider.sqlite'));
 // Replacement with byte-identical copy is not authorized by witness.
 writeFileSync(registryDB,readFileSync(join(r,'registry','saved-fixture')),{mode:0o600,flag:'wx'});
 const replaced=await child(t,{root:r,mode:'open',witness});assert.equal(replaced.ready.type,'denied');await replaced.ended;
 assert.equal(hash(readFileSync(registryDB)),before[1]);
 rmSync(registryDB);renameSync(join(r,'registry','saved-fixture'),registryDB);
 const fresh=await child(t,{root:r,mode:'create'});assert.equal(fresh.ready.type,'denied');await fresh.ended;
 assert.deepEqual([hash(readFileSync(hostDB)),hash(readFileSync(registryDB))],before);
});
test('ordinary managed host never publishes recovery fixture capability; direct createServer injection cannot enable it',async t=>{
 const r=mkdtempSync(join(tmpdir(),'axis-recovery-default-test-'));
 t.after(()=>rmSync(r,{recursive:true,force:true}));
 const f=start({runtimeDir:r,port:0});await once(f.server,'axis-ready');
 t.after(async()=>{const done=once(f.server,'axis-closed');f.server.close();await done;});
 const base='http://127.0.0.1:'+f.server.address().port;
 assert.ok(!(await(await fetch(base+'/api/health')).json()).capabilities.includes('provider-account-recovery-fixture-v2'));
 assert.equal((await fetch(base+path+'/lookup',{method:'POST'})).status,404);
 let calls=0;
 const fake={supportsStatus:true,supportsHost:()=>true,dispatch(){calls++;},interrupt(){},close(){}};
 const s=createServer(f.store,{providerRecoveryController:fake});
 s.listen(0,'127.0.0.1');await once(s,'listening');t.after(()=>s.close());
 const alternate='http://127.0.0.1:'+s.address().port;assert.equal((await fetch(alternate+path+'/lookup',{method:'POST'})).status,404);
 assert.equal(calls,0);
 const copies=readFileSync('scripts/package-host-helper.sh','utf8').match(/^for f in ([a-z0-9_. -]+); do$/m)[1].split(' ');
 for(const file of ['provider_recovery_runtime_fixture.mjs','provider_account_recovery_fixture.mjs','provider_account_registry_recovery_v2.mjs','provider_native_binding_ipc_fixture.mjs'])assert.ok(!copies.includes(file));
});
