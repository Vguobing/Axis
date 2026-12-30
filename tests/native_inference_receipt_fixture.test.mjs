import test from 'node:test';
import assert from 'node:assert/strict';
import {createNativeInferenceReceiptFixture} from '../services/host/native_inference_receipt_fixture.mjs';

const counts=[1,1,1,1,1],required=491400064+1.5*1073741824+2*1073741824;
function fixture(t){
  const f=createNativeInferenceReceiptFixture({fixtureOnly:true}); t.after(()=>f.close());return f;
}
function active(f,b=f.binding()){
  f.decide(f.owner,b,'approve');
  const h=f.claim(f.owner,b);
  const base=k=>'AXIS_CONTAINER_MODEL_QA1 '+k+' '+h.nonce+' '+b.modelDigest;
  return {b,h,base};
}
function run(x){
  const {h,base}=x;
  assert.equal(h.accept(base('PROBE')+' EPERM EACCES EPERM EPERM EACCES',counts),base('GRANT')+'\n');
  assert.equal(h.accept(base('SELECTED')+' 491400064 '+(required+1)+' '+required,counts),base('READY')+'\n');
  assert.equal(h.accept(base('RUN'),counts),base('RUN_GRANT')+'\n');
}
test('synthetic exact light profile and approved single claim: technical generation and independent quality fail are durable, no body or publication',t=>{
  const f=fixture(t),x=active(f);
  assert.equal(x.b.modelId,'qwen2.5-coder:0.5b-instruct-q4_k_m');
  assert.equal(x.b.modelBytes,491400064);
  assert.equal(f.inspect(f.owner,x.b).technical,'dispatch_committed');
  run(x);
  const r=x.h.accept(x.base('DIAGNOSTIC')+' 10 1 1 contains42',counts);
  assert.deepEqual(r,{source:'synthetic_native_receipt_fixture',technical:'completed',quality:'fail',reason:'quality_failed',generated:10,eog:true,utf8:true,answerClass:'contains42',published:false});
  assert.deepEqual(f.events(f.owner,x.b),['approve','claimed','completed']);
  assert.deepEqual(f.inspect(f.owner,x.b),r);
  assert.throws(()=>x.h.accept(x.base('RESULT')+' 1 1 3432',counts));
  assert.throws(()=>f.claim(f.owner,x.b));
  assert.deepEqual(f.cancel(f.owner,x.b),r);
  f.reopen(f.owner);
  assert.deepEqual(f.inspect(f.owner,x.b),r);
  assert.deepEqual(f.events(f.owner,x.b),['approve','claimed','completed']);
});
test('fixed exact synthetic pass stays distinct and is not published as a real model answer',t=>{
  const f=fixture(t),x=active(f);run(x);
  const r=x.h.accept(x.base('RESULT')+' 2 1 3432',counts);
  assert.equal(r.technical,'completed');assert.equal(r.quality,'pass');assert.equal(r.answerClass,'exact42');assert.equal(r.published,false);
  assert.equal(Object.hasOwn(r,'content'),false);assert.equal(Object.hasOwn(r,'output'),false);
});
test('unknown on cancel/revoke and restart after dispatch claim; no late receipt resurrection',t=>{
  const f=fixture(t),a=active(f),b=active(f),c=active(f);
  run(a);run(b);run(c);
  assert.equal(f.cancel(f.owner,a.b).technical,'unknown');
  assert.equal(f.revoke(f.owner,b.b).technical,'unknown');
  const unclaimed=f.binding();f.decide(f.owner,unclaimed,'approve');
  f.reopen(f.owner);
  assert.equal(f.inspect(f.owner,unclaimed).technical,'not_dispatched');
  assert.equal(f.inspect(f.owner,c.b).technical,'unknown');
  for(const x of [a,b,c]){
    assert.throws(()=>x.h.accept(x.base('RESULT')+' 2 1 3432',counts));
    assert.throws(()=>f.claim(f.owner,x.b));assert.equal(f.inspect(f.owner,x.b).quality,'not_evaluated');
  }
});
test('wrong owner, scope, model, input digest, journal, duplicate approval/request, denied or cancelled before claim',t=>{
  assert.throws(()=>createNativeInferenceReceiptFixture({fixtureOnly:false}));
  assert.throws(()=>createNativeInferenceReceiptFixture({fixtureOnly:true,path:'/forbidden'}));
  const f=fixture(t),b=f.binding();
  assert.throws(()=>f.decide({},b,'approve'));
  for(const k of ['actorId','projectId','sessionId','engineId','modelId','modelDigest','inputDigest','journalId','modelBytes']){
    assert.throws(()=>f.decide(f.owner,{...b,[k]:'foreign'},'approve'));
  }
  assert.throws(()=>f.decide(f.owner,{...b,text:'not allowed'},'approve'));
  let accessed=0;const getter={...b};Object.defineProperty(getter,'requestId',{get(){accessed++;return b.requestId;}});
  assert.throws(()=>f.decide(f.owner,getter,'approve'));assert.equal(accessed,0);
  f.decide(f.owner,b,'approve');
  assert.throws(()=>f.decide(f.owner,b,'approve'));
  assert.throws(()=>f.decide(f.owner,{...f.binding(),approvalId:b.approvalId},'approve'));
  assert.throws(()=>f.claim(f.owner,{...b,approvalId:'a'.repeat(64)}));
  assert.equal(f.cancel(f.owner,b).technical,'not_dispatched');assert.throws(()=>f.claim(f.owner,b));
  const d=f.binding();f.decide(f.owner,d,'reject');assert.throws(()=>f.claim(f.owner,d));
});
test('malformed, extra traffic, premature or foreign receipt conservatively become unknown and burn one-use claim',t=>{
  const f=fixture(t);
  for(const bad of [
    x=>[x.base('RESULT')+' 1 1 3432',counts],
    x=>[x.base('PROBE')+' EPERM EACCES EPERM EPERM EACCES',[1,1,1,1,2]],
    x=>[x.base('PROBE').replace(x.h.nonce,'b'.repeat(64))+' EPERM EACCES EPERM EPERM EACCES',counts],
    x=>[x.base('FAIL')+' helper_failed',counts]
  ]){
    const x=active(f),r=x.h.accept(...bad(x));assert.equal(r.technical,'unknown');assert.equal(r.quality,'not_evaluated');
    assert.throws(()=>run(x));assert.throws(()=>f.claim(f.owner,x.b));
  }
});
test('terminal receipt and audit event rollback atomically on final event failure; no false completed/resurrection',t=>{
  const f=fixture(t),x=active(f);run(x);f.failFinalEvent(f.owner);
  const r=x.h.accept(x.base('DIAGNOSTIC')+' 10 1 1 contains42',counts);
  assert.equal(r.technical,'unknown');assert.equal(r.quality,'not_evaluated');assert.equal(r.generated,null);
  assert.deepEqual(f.events(f.owner,x.b),['approve','claimed','adapter_unknown']);
  assert.deepEqual(f.inspect(f.owner,x.b),r);
  assert.throws(()=>x.h.accept(x.base('RESULT')+' 2 1 3432',counts));
  f.reopen(f.owner);assert.deepEqual(f.inspect(f.owner,x.b),r);
});

test('impossible success EOG count, diagnostic token limit and invalid UTF8 never become quality pass',t=>{
  const f=fixture(t),a=active(f),b=active(f),c=active(f);
  run(a);run(b);run(c);
  assert.equal(a.h.accept(a.base('RESULT')+' 32 1 3432',counts).technical,'unknown');
  const limited=b.h.accept(b.base('DIAGNOSTIC')+' 32 0 1 exact42',counts);
  assert.equal(limited.technical,'completed');assert.equal(limited.quality,'fail');assert.equal(limited.eog,false);
  const invalid=c.h.accept(c.base('DIAGNOSTIC')+' 2 1 0 invalid_utf8',counts);
  assert.equal(invalid.technical,'completed');assert.equal(invalid.quality,'fail');assert.equal(invalid.utf8,false);
});
