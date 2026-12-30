import test from 'node:test';
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {mkdtempSync,realpathSync,chmodSync,readFileSync,rmSync,writeFileSync,copyFileSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {randomUUID,randomBytes,createHash,createHmac} from 'node:crypto';
import {spawnSync} from 'node:child_process';
import {start} from '../services/host/server.mjs';
import {makeProviderAccountProof} from '../services/host/provider_account_admin.mjs';
import {createDisposableProviderAccountController} from '../services/host/provider_account_controller_fixture.mjs';
import {createNativeBindingIPCFixture,makeNativeBindingFixtureRequest,verifyNativeBindingFixtureReply} from '../services/host/provider_native_binding_ipc_fixture.mjs';
const sha=v=>createHash('sha256').update(v).digest('hex');
const mac=(key,value)=>createHmac('sha256',key).update(JSON.stringify(value)).digest('hex');
const hex=()=>randomBytes(32).toString('hex');
const now=Date.now;
function makeHelper(t){
 const root=realpathSync.native(mkdtempSync(join(tmpdir(),'axis-provider-native-ipc-fixture-')));chmodSync(root,0o700);
 t.after(()=>rmSync(root,{recursive:true,force:true}));
 const helperPath=join(root,'axis-provider-native-fixture');
 const files=['AxisDeepSeekPrivateBalance','AxisDeepSeekCredentialVault','AxisDeepSeekSecureEntry','AxisDeepSeekBindingIPC'].map(x=>'services/host/native/'+x+'.swift');
 const build=spawnSync('/usr/bin/xcrun',['swiftc','-warnings-as-errors','-parse-as-library','-module-cache-path',join(root,'cache'),...files,'tests/native-deepseek-binding-ipc-fixture.swift','-o',helperPath],{stdio:'pipe',timeout:90000});
 assert.equal(build.status,0,build.stderr.toString());
 assert.equal(spawnSync('/usr/bin/codesign',['--force','--sign','-',helperPath],{stdio:'ignore',timeout:10000}).status,0);
 chmodSync(helperPath,0o500);
 return {root,helperPath,sha256:sha(readFileSync(helperPath))};
}
async function managed(t,ipc){
 const dir=mkdtempSync(join(tmpdir(),'axis-provider-account-http-fixture-'));
 let permit=null,calls=0;
 const controller=createDisposableProviderAccountController({fixtureOnly:true,runtimeDir:dir,approved:x=>JSON.stringify(x)===permit,
 completeNativeBinding(...args){calls++;return ipc.completeNativeBinding(...args)},onBalanceRead:async()=>{}});
 const host=start({runtimeDir:dir,port:0,providerAccountController:controller});await once(host.server,'axis-ready');
 const closed=once(host.server,'axis-closed');
 t.after(async()=>{await ipc.close();host.server.close();await closed;rmSync(dir,{recursive:true,force:true});});
 const token=readFileSync(join(dir,'admin-token'),'utf8').trim(),port=host.server.address().port,base='http://127.0.0.1:'+port;
 const identity=await(await fetch(base+'/api/host/identity?challenge='+hex())).json();
 const scope={runtimeId:identity.runtimeId,instanceId:identity.instanceId,port,journalId:identity.journalId};
 async function api(action,p={},approved=true,signal){
   const params={actorId:'host-admin',...p,...(action==='status'?{}:{intentId:randomUUID(),confirm:true})};
   if(approved)permit=JSON.stringify({scope,action,params});
   const body=makeProviderAccountProof(token,scope,action,params);
   const response=await fetch(base+'/api/host/provider-accounts/'+action,{method:'POST',headers:{authorization:'Bearer '+token,'x-axis-journal-id':scope.journalId,'content-type':'application/json'},body:JSON.stringify(body),signal});
   return {status:response.status,body:await response.json()};
 }
 async function begin(){const r=await api('begin',{provider:'deepseek'});assert.equal(r.status,200);return r.body.value;}
 const add=(a,approved=true,signal)=>api('add',{accountRef:a.accountRef,credentialEpoch:a.credentialEpoch,attemptId:a.attemptId,authorizationExpiresAt:now()+600000},approved,signal);
 return {api,begin,add,calls:()=>calls};
}
const select=a=>({accountRef:a.accountRef,credentialEpoch:a.credentialEpoch});
const hidden=v=>assert.doesNotMatch(JSON.stringify(v),/nativecred-|credentialRef|persistentRef|synthetic-ipc-fixture-key|FAKETEAM01/);
test('actual signed native fixture: canonical binary pipe proof, actual fake vault, managed host metadata only, unknown burn', {skip:process.platform!=='darwin'},async t=>{
 const installation=makeHelper(t);
 let lose=false,receiptCount=0,barrier=null;
 const ipc=createNativeBindingIPCFixture({fixtureOnly:true,...installation,onVerifiedReply:async()=>{receiptCount++;if(lose)throw Error('simulated lost private result');if(barrier){barrier.enter();await barrier.wait;}}});
 const f=await managed(t,ipc);
 assert.deepEqual((await f.api('status')).body.value,{accounts:[],attempts:[]});
 const first=await f.begin(),second=await f.begin();assert.notEqual(first.accountRef,second.accountRef);
 assert.equal((await f.add(first,false)).status,403);assert.equal(f.calls(),0);
 const success=await f.add(first);assert.equal(success.status,200);assert.equal(success.body.synthetic,true);
 assert.equal(success.body.value.accountRef,first.accountRef);hidden(success.body);
 assert.equal(receiptCount,1);assert.equal(f.calls(),1);
 lose=true;
 const unknown=await f.add(second);assert.notEqual(unknown.status,200);
 assert.equal(receiptCount,2);
 lose=false;
 // The registry still has a pending/unknown attempt, but transport burns it:
 // no helper re-launch, replacement credential, or automatic bind.
 assert.notEqual((await f.add(second)).status,200);assert.equal(receiptCount,2);assert.equal(ipc.fixtureLaunchCount,2);
 const status=await f.api('status');assert.equal(status.status,200);hidden(status.body);
 assert.equal(status.body.value.accounts.length,1);
 assert.equal(status.body.value.attempts.find(a=>a.attemptId===second.attemptId).state,'pending');
 assert.equal((await f.api('cancel',{...select(second),attemptId:second.attemptId})).status,200);
 const third=await f.begin();const another=await f.add(third);assert.equal(another.status,200);
 assert.notEqual(another.body.value.accountRef,first.accountRef);assert.equal(receiptCount,3);hidden(await f.api('status'));
 assert.equal((await f.api('revoke',select(first))).status,200);
 // Raw renderer-supplied reference is impossible, and no real provider calls.
 assert.equal((await f.api('status')).body.value.accounts.find(a=>a.accountRef===first.accountRef).state,'revoked');
 // The real native helper has produced a valid receipt after fake vault storage,
 // but the host has not yet committed. A trusted cancel aborts the barrier
 // even when its callback ignores the signal, and the late reply cannot bind.
 let enter,release;
 let entered=new Promise(r=>enter=r),wait=new Promise(r=>release=r);barrier={enter,wait};
 const late=await f.begin(),lateAdd=f.add(late);
 await entered;assert.equal(ipc.fixtureLaunchCount,4);
 assert.equal((await f.api('cancel',{...select(late),attemptId:late.attemptId})).status,200);
 assert.notEqual((await lateAdd).status,200);release();barrier=null;
 let latest=await f.api('status');assert.ok(!latest.body.value.accounts.some(a=>a.accountRef===late.accountRef));
 assert.notEqual((await f.add(late)).status,200);assert.equal(ipc.fixtureLaunchCount,4);
  const expected={attemptId:randomUUID(),accountRef:'account-'+randomUUID(),ownerId:'host-admin',provider:'deepseek',
 runtimeId:hex(),journalId:hex(),credentialEpoch:1,expiresAt:now()+600000};
 const ctx={fixtureOnly:true,scope:{runtimeId:expected.runtimeId,instanceId:hex(),port:12345,journalId:expected.journalId},
 intentId:randomUUID(),attemptExpiresAt:now()+300000,isCurrent:()=>true};
 const key=randomBytes(32),nonce=hex(),at=now();
 const req=makeNativeBindingFixtureRequest(expected,ctx,key,nonce,at,at+10000);
 function run(wire){return spawnSync(installation.helperPath,[],{input:wire,stdio:['pipe','pipe','ignore'],env:{PATH:'/usr/bin:/bin',HOME:installation.root,TMPDIR:installation.root},timeout:15000,maxBuffer:8192});}
 const wire=key.toString('hex')+'\n'+req.wire;
 const valid=run(wire);assert.equal(valid.status,0);
 const evidence=verifyNativeBindingFixtureReply(valid.stdout.toString(),req,key,expected);
 assert.match(evidence.credentialRef,/^nativecred-/);assert.deepEqual(Object.fromEntries(Object.entries(evidence).filter(([k])=>k!=='credentialRef')),expected);
 for(const [idx,v] of [[5,'remote-user'],[6,'other-provider'],[9,0],[13,'wrong-nonce'],[15,at-1],[16,'arbitrary-command']]){
   const p=[...req.payload];p[idx]=v;
   assert.notEqual(run(key.toString('hex')+'\n'+JSON.stringify([p,mac(key,p)])+'\n').status,0);
 }
 assert.notEqual(run(wire+'\n').status,0);
 assert.notEqual(run('0'.repeat(64)+'\n'+req.wire).status,0);
 assert.notEqual(run('x'.repeat(8193)).status,0);
 const response=JSON.parse(valid.stdout.toString());
 for(const [idx,v] of [[1,hex()],[2,hex()],[3,'unknown'],[4,'raw-key']]){
   const p=[...response[0]];p[idx]=v;
   assert.throws(()=>verifyNativeBindingFixtureReply(JSON.stringify([p,mac(key,p)])+'\n',req,key,expected));
 }
 assert.throws(()=>verifyNativeBindingFixtureReply(valid.stdout.toString(),req,randomBytes(32),expected));
 assert.throws(()=>verifyNativeBindingFixtureReply(valid.stdout.toString().replace('[','[ '),req,key,expected));
 // Separate adapter close during a verified receipt barrier must drain even
 // if the injected barrier ignores cancellation. No host account commits.
 const secondIpc=createNativeBindingIPCFixture({fixtureOnly:true,...installation,onVerifiedReply:async()=>{closeEnter();await closeWait;}});
 let closeEnter,closeRelease;
 const closeEntered=new Promise(r=>closeEnter=r),closeWait=new Promise(r=>closeRelease=r);
 const f2=await managed(t,secondIpc),closing=await f2.begin(),closingAdd=f2.add(closing);
 await closeEntered;assert.equal(secondIpc.fixtureLaunchCount,1);
 await secondIpc.close();assert.notEqual((await closingAdd).status,200);
 closeRelease();assert.deepEqual((await f2.api('status')).body.value.accounts,[]);
 assert.notEqual((await f2.add(closing)).status,200);assert.equal(secondIpc.fixtureLaunchCount,1);
 // Artifact-change rejection before child spawn. New explicit attempt is
 // denied after replacing exact signed bytes even if supplied digest is valid.
 const replacedPath=join(installation.root,'untrusted');
 copyFileSync(installation.helperPath,replacedPath);chmodSync(replacedPath,0o700);
 assert.throws(()=>createNativeBindingIPCFixture({fixtureOnly:true,helperPath:replacedPath,sha256:sha(readFileSync(replacedPath))}));
 chmodSync(installation.helperPath,0o700);writeFileSync(installation.helperPath,'not executable');chmodSync(installation.helperPath,0o500);
 assert.throws(()=>createNativeBindingIPCFixture({fixtureOnly:true,helperPath:installation.helperPath,sha256:sha(readFileSync(installation.helperPath))}));
 assert.notEqual((await f.add(await f.begin())).status,200);assert.equal(receiptCount,4);assert.equal(ipc.fixtureLaunchCount,4);
});
