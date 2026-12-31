import test from 'node:test';
import assert from 'node:assert/strict';
import {createLocalRegisteredModelSupervisor,createSyntheticLocalRegisteredModelSupervisor,isLocalRegisteredModelSupervisor} from '../services/host/local_registered_model_supervisor.mjs';
const profileId='a'.repeat(64),descriptorDigest='b'.repeat(64),scope={profileId,descriptorDigest};
const journalRef={directory:'/synthetic-private-journal',profileId:'c'.repeat(64)};
const id=n=>'fixture-intent-'+String(n).padStart(4,'0');
function deferred(){let resolve,reject;const promise=new Promise((a,b)=>{resolve=a;reject=b;});return {promise,resolve,reject};}
function fakeHost(state='ready',{failClose=false,persistedUnknown=true}={}){
  let status=state,closed=0;
  const token=Buffer.alloc(32,7).toString('base64url');
  return {origin:'http://127.0.0.1:45678',token,journalId:'d'.repeat(64),instanceId:'e'.repeat(64),projectId:'fixture-project',sessionId:'fixture-session',profile:journalRef,
    snapshotForQa(){return {workbench:{localCandidate:{state:status,canSend:['ready','completed'].includes(status),activeRequestId:status==='unknown'&&persistedUnknown?id(99):null}}};},
    async close(){closed++;if(failClose)throw Error('synthetic close failure');if(status==='pending')status='unknown';},
    get closeCount(){return closed;},state(s){status=s;}};
}
const fixture=(fakeFactory,clock=()=>1,profile)=>createSyntheticLocalRegisteredModelSupervisor({...scope,fakeFactory,clock,...(profile?{profile}:{})});
test('status does not start; start intent idempotent, concurrent distinct denied; private connection scoped',async()=>{
  const launch=deferred(),h=fakeHost();let calls=0;
  const sup=fixture(ref=>{calls++;assert.equal(ref,null);return launch.promise;});
  assert.equal(isLocalRegisteredModelSupervisor(sup),false);
  assert.equal(sup.status().state,'configured');assert.equal(calls,0);
  const first=sup.start({intentId:id(1)});assert.equal(sup.status().state,'starting');
  assert.equal(sup.start({intentId:id(1)}),first);
  assert.equal((await sup.start({intentId:id(2)})).outcome,'rejected');
  assert.throws(()=>sup.stop({intentId:id(1)}),/intent conflict/);
  launch.resolve(h);const receipt=await first;
  assert.equal(receipt.outcome,'confirmed');assert.equal(sup.status().state,'ready');assert.equal(calls,1);
  assert.equal(sup.status().productionAllowed,false);assert.equal(sup.status().mode,'synthetic-test');
  assert.equal(sup.status().usage.remaining,null);
  assert.equal(JSON.stringify(sup.status()).includes(h.token),false);
  assert.equal(JSON.stringify(sup.status()).includes(h.origin),false);
  assert.equal(JSON.stringify(sup.status()).includes(journalRef.directory),false);
  assert.throws(()=>sup.connection({...scope,profileId:'f'.repeat(64)}),/scope mismatch/);
  assert.equal(sup.connection(scope).token,h.token);assert.equal(sup.connection(scope).mode,'synthetic-test');
  await sup.close();assert.equal(h.closeCount,1);
});

test('normal idle stop idempotently preserves journal; only new explicit start uses same ref',async()=>{
  const a=fakeHost(),b=fakeHost();const calls=[];
  const sup=fixture(ref=>{calls.push(ref);return calls.length===1?a:b;});
  await sup.start({intentId:id(1)});
  const stop=sup.stop({intentId:id(2)});assert.equal(stop,sup.stop({intentId:id(2)}));
  assert.equal((await stop).outcome,'confirmed');assert.equal(sup.status().state,'stopped');
  assert.equal(a.closeCount,1);assert.deepEqual(sup.profileReference(scope),journalRef);
  assert.throws(()=>sup.connection(scope),/unavailable/);
  assert.equal((await sup.start({intentId:id(1)})).outcome,'confirmed');
  assert.equal(calls.length,1);assert.equal(sup.status().state,'stopped');
  await sup.start({intentId:id(3)});assert.deepEqual(calls[1],journalRef);
  await sup.close();assert.equal(b.closeCount,1);
});

test('stop during generating rejects and never auto stops; explicit close preserves unknown and stops once',async()=>{
  const h=fakeHost();const sup=fixture(()=>h);
  await sup.start({intentId:id(1)});h.state('pending');
  assert.equal(sup.status().state,'generating');assert.equal(sup.status().canStop,false);
  const rejected=await sup.stop({intentId:id(2)});assert.equal(rejected.outcome,'rejected');assert.equal(rejected.reason,'request_pending');assert.equal(h.closeCount,0);
  h.state('completed');
  assert.equal((await sup.stop({intentId:id(2)})).outcome,'rejected');assert.equal(h.closeCount,0);
  h.state('pending');
  const close=sup.close();assert.equal(close,sup.close());
  const outcome=await close;assert.equal(outcome.outcome,'unknown');assert.equal(outcome.ownedCloseConfirmed,true);
  assert.equal(h.closeCount,1);assert.equal(sup.status().state,'unknown');
  assert.deepEqual(sup.profileReference(scope),journalRef);
  assert.equal((await sup.start({intentId:id(3)})).outcome,'rejected');
});

test('start/stop failure unknown fences and repeated operations never replay',async()=>{
  let calls=0;const failed=fixture(()=>{calls++;throw Error('fixture launch failure');});
  const first=await failed.start({intentId:id(1)});assert.equal(first.outcome,'unknown');assert.equal(failed.status().state,'unknown');
  assert.deepEqual(await failed.start({intentId:id(1)}),first);
  assert.equal((await failed.start({intentId:id(2)})).outcome,'rejected');assert.equal(calls,1);
  assert.equal((await failed.close()).outcome,'unknown');
  const h=fakeHost('ready',{failClose:true}),sup=fixture(()=>h);
  await sup.start({intentId:id(1)});const stopped=await sup.stop({intentId:id(2)});
  assert.equal(stopped.outcome,'unknown');assert.equal(sup.status().state,'unknown');
  assert.deepEqual(await sup.stop({intentId:id(2)}),stopped);assert.equal(h.closeCount,1);
  assert.equal((await sup.start({intentId:id(3)})).outcome,'rejected');
  assert.equal((await sup.close()).outcome,'unknown');
});

test('lease exhaustion conservatively disables new connection; no automatic launch or stop',async()=>{
  let now=0,calls=0;const h=fakeHost();const sup=fixture(()=>{calls++;return h;},()=>now);
  await sup.start({intentId:id(1)});now=15*60*1000;
  assert.equal(sup.status().state,'exhausted');assert.equal(sup.status().canConnect,false);
  assert.equal(h.closeCount,0);assert.equal(calls,1);
  assert.throws(()=>sup.connection(scope),/unavailable/);
  await sup.stop({intentId:id(2)});assert.equal(h.closeCount,1);
  assert.equal(calls,1);
});

test('close during starting waits for exact returned host and stops it, no successor start',async()=>{
  const gate=deferred(),h=fakeHost();let calls=0;
  const sup=fixture(()=>{calls++;return gate.promise;});
  const start=sup.start({intentId:id(1)});const close=sup.close();gate.resolve(h);
  assert.equal((await start).outcome,'unknown');
  assert.equal((await close).outcome,'confirmed');assert.equal(h.closeCount,1);
  assert.equal((await sup.start({intentId:id(2)})).outcome,'rejected');assert.equal(calls,1);
});

test('actual constructor rejects fake registry or injected factory; synthetic cannot forge actual brand',()=>{
  assert.throws(()=>createLocalRegisteredModelSupervisor({...scope,registry:{resolvePreparedProfile(){}}}),/branded/);
  assert.throws(()=>createLocalRegisteredModelSupervisor({...scope,registry:{},fakeFactory(){}}),/fields/);
  assert.equal(isLocalRegisteredModelSupervisor(fixture(()=>fakeHost())),false);
});

test('confirmed reopen of exact terminal unknown journal allows read-only recovery, unconfirmed runtime does not',async()=>{
  const known=fakeHost('unknown'),suspect=fakeHost('unknown',{persistedUnknown:false});
  const readback=fixture(ref=>{assert.deepEqual(ref,journalRef);return known;},()=>1,journalRef);
  const receipt=await readback.start({intentId:id(1)});
  assert.equal(receipt.outcome,'confirmed');assert.equal(receipt.state,'unknown');assert.equal(receipt.reason,'journal_unknown_read_only');
  assert.equal(readback.status().canConnect,true);assert.equal(readback.connection(scope).readOnly,true);
  assert.equal(readback.status().canStop,false);
  assert.equal((await readback.start({intentId:id(2)})).outcome,'rejected');
  await readback.close();
  const unconfirmed=fixture(()=>suspect);
  const failed=await unconfirmed.start({intentId:id(1)});
  assert.equal(failed.outcome,'unknown');assert.equal(unconfirmed.status().canConnect,false);
  assert.throws(()=>unconfirmed.connection(scope),/unavailable/);
  await unconfirmed.close();
});
