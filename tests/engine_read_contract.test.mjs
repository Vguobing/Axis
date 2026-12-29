import test from 'node:test';
import assert from 'node:assert/strict';
import { createSyntheticEngineReadAdapter } from '../services/host/engine_read_contract.mjs';

const scope=()=>({engineId:'synthetic-engine',projectId:'project-demo',sessionId:'session-demo'});
const adapter=()=>createSyntheticEngineReadAdapter(scope());

test('synthetic engine read exposes no callable model, external quota or execution capability',()=>{
  const a=adapter(),session=a.readSession(scope());
  assert.deepEqual(Object.keys(a).sort(),['readEvents','readSession']);
  assert.deepEqual(session.scope,scope());
  assert.equal(session.source,'synthetic');
  assert.equal(session.integrationStatus,'not_connected');
  assert.equal(session.observedStatus,'completed');
  assert.deepEqual(session.model,{status:'unknown',name:null});
  assert.deepEqual(session.usage,{status:'unknown',used:null,limit:null});
  assert.deepEqual(session.capabilities,{
    readSession:'synthetic_only',readEvents:'synthetic_only',
    sendMessage:'not_supported',approveAction:'not_supported',
  });
  assert.ok(Object.isFrozen(a));
  assert.ok(Object.isFrozen(session));
  assert.ok(Object.isFrozen(session.scope));
  assert.ok(Object.isFrozen(session.usage));
});

test('every read requires exactly matching engine/project/session, no implicit fallback',()=>{
  const a=adapter();
  for(const denied of [
    {...scope(),engineId:'actual-engine'},
    {...scope(),projectId:'other-project'},
    {...scope(),sessionId:'other-session'},
    {engineId:'synthetic-engine',projectId:'project-demo'},
    {...scope(),token:'never-accept-credentials'},
    null,{},['synthetic-engine','project-demo','session-demo'],
  ]){
    assert.throws(()=>a.readSession(denied),/scope/);
    assert.throws(()=>a.readEvents({scope:denied}),/scope/);
  }
  assert.throws(()=>createSyntheticEngineReadAdapter({...scope(),engineId:'actual-engine'}),/scope/);
  assert.throws(()=>createSyntheticEngineReadAdapter({...scope(),projectId:'../../private'}),/scope/);
});

test('scope is captured by value, output cannot expand or change authorized reads',()=>{
  const mutable=scope(),a=createSyntheticEngineReadAdapter(mutable);
  mutable.projectId='other-project';
  assert.throws(()=>a.readSession(mutable),/scope/);
  assert.throws(()=>{a.readSession(scope()).scope.projectId='other-project';},TypeError);
  assert.deepEqual(a.readSession(scope()).scope,scope());
});

test('events use bounded stable incremental pagination, never imply an external event stream',()=>{
  const a=adapter();
  const first=a.readEvents({scope:scope(),limit:2});
  assert.equal(first.source,'synthetic');
  assert.deepEqual(first.events.map(e=>e.seq),[1,2]);
  assert.equal(first.hasMore,true);
  assert.equal(typeof first.nextCursor,'string');
  const second=a.readEvents({scope:scope(),cursor:first.nextCursor,limit:2});
  assert.deepEqual(second.events.map(e=>e.seq),[3]);
  assert.equal(second.hasMore,false);
  assert.deepEqual(a.readEvents({scope:scope(),cursor:first.nextCursor,limit:2}),second);
  assert.deepEqual(a.readEvents({scope:scope(),cursor:second.nextCursor}).events,[]);
  assert.equal(a.readEvents({scope:scope(),cursor:second.nextCursor}).nextCursor,second.nextCursor);
  assert.deepEqual(first.events.map(e=>e.status),['idle','running']);
  assert.equal(second.events[0].status,'completed');
  assert.ok(Object.isFrozen(first.events));
  assert.ok(Object.isFrozen(first.events[0]));
  assert.deepEqual(Object.keys(first.events[0]).sort(),['seq','status']);
});

test('bad cursor, malformed limit and foreign stream are rejected instead of restarting',()=>{
  const a=adapter(),b=adapter(),first=a.readEvents({scope:scope(),limit:1});
  for(const cursor of ['',123,'foreign.1',first.nextCursor+'x',first.nextCursor.replace(/\.1$/,'.99'),first.nextCursor.replace(/\.1$/,'.01')]){
    assert.throws(()=>a.readEvents({scope:scope(),cursor}),/cursor/);
  }
  assert.throws(()=>b.readEvents({scope:scope(),cursor:first.nextCursor}),/cursor/);
  for(const limit of [0,-1,1.5,101,'2',null,Infinity]){
    assert.throws(()=>a.readEvents({scope:scope(),limit}),/limit/);
  }
  assert.throws(()=>a.readEvents({scope:scope(),cursor:first.nextCursor,other:true}),/request/);
  assert.throws(()=>a.readEvents(),/request/);
});

test('serialized view includes neither credentials nor transcript/command payloads',()=>{
  const a=adapter();
  const view=JSON.stringify([a.readSession(scope()),a.readEvents({scope:scope()})]);
  assert.doesNotMatch(view,/"(?:token|apiKey|credential|body|command|transcript|prompt|reply|cost|modelCalls)"\s*:/i);
  assert.equal(a.readSession(scope()).usage.used,null);
});
