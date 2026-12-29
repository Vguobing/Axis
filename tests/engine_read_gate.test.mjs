import test from 'node:test';
import assert from 'node:assert/strict';
import { createSyntheticEngineReadGate } from '../services/host/engine_read_gate.mjs';

const scope=(projectId='project-a',sessionId='session-a')=>({engineId:'synthetic-engine',projectId,sessionId});
const aScope=scope(), bScope=scope('project-b','session-b');
const denied=error=>error instanceof Error&&error.message==='Engine read denied';
function fixture(){
  // Opaque in-process authenticated contexts, not client-chosen actor IDs.
  const a=Object.freeze({}),b=Object.freeze({}),stranger=Object.freeze({});
  const authenticated=new Map([[a,'actor-a'],[b,'actor-b']]);
  let time=1000,calls=0;
  const policy=new Map([['actor-a',aScope],['actor-b',bScope]]);
  let decision=({actorId,scope:requested})=>{
    const approved=policy.get(actorId);
    if(!approved||Object.keys(approved).some(key=>approved[key]!==requested[key]))return null;
    return {actorId,scope:approved,expiresAt:time+100};
  };
  const gate=createSyntheticEngineReadGate({
    resolveActor:context=>authenticated.get(context),
    approveGrant:candidate=>{calls++;return decision(candidate);},
    isGrantAllowed:({actorId,scope:requested})=>{
      const allowed=policy.get(actorId);
      return allowed!==undefined&&Object.keys(allowed).every(key=>allowed[key]===requested[key]);
    },
    now:()=>time,
  });
  return {gate,a,b,stranger,authenticated,policy,setDecision:fn=>decision=fn,setTime:value=>time=value,calls:()=>calls};
}
function request(grant,scope=grant.scope){return {grantId:grant.grantId,scope};}

test('explicit trusted approval creates two exact scoped synthetic read grants, not execution',()=>{
  const {gate,a,b,calls}=fixture();
  assert.equal(calls(),0);
  const ga=gate.issueGrant(a,aScope),gb=gate.issueGrant(b,bScope);
  assert.equal(calls(),2);assert.notEqual(ga.grantId,gb.grantId);
  assert.deepEqual(Object.keys(gate).sort(),['issueGrant','readEvents','readSession','revokeGrant']);
  const state=gate.readSession(a,request(ga));
  assert.equal(state.source,'synthetic');
  assert.equal(state.integrationStatus,'not_connected');
  assert.deepEqual(state.model,{status:'unknown',name:null});
  assert.deepEqual(state.usage,{status:'unknown',used:null,limit:null});
  assert.equal(state.capabilities.sendMessage,'not_supported');
  assert.equal(state.capabilities.approveAction,'not_supported');
  assert.deepEqual(gate.readSession(b,request(gb)).scope,bScope);
  assert.ok(Object.isFrozen(ga)&&Object.isFrozen(ga.scope));
  assert.equal(calls(),2); // no implicit policy/issuance by read
  const serialized=JSON.stringify([ga,state,gate.readEvents(a,{...request(ga),limit:1})]);
  assert.doesNotMatch(serialized,/"(?:token|credential|body|prompt|command|apiKey)"\s*:/i);
});

test('scope, grant ID, actor claims and cursors never substitute for authenticated actor + policy',()=>{
  const {gate,a,b,stranger,calls}=fixture();
  const ga=gate.issueGrant(a,aScope);
  const gb=gate.issueGrant(b,bScope);
  const cursor=gate.readEvents(a,{...request(ga),limit:1}).nextCursor;
  for(const badContext of [stranger,{actorId:'actor-a'},'actor-a',null]){
    assert.throws(()=>gate.readSession(badContext,request(ga)),denied);
    assert.throws(()=>gate.issueGrant(badContext,aScope),denied);
  }
  assert.equal(calls(),2);
  assert.throws(()=>gate.issueGrant(a,bScope),denied);
  assert.throws(()=>gate.readSession(b,request(ga)),denied);
  assert.throws(()=>gate.readSession(a,request(gb)),denied);
  assert.throws(()=>gate.readSession(a,request(ga,bScope)),denied);
  assert.throws(()=>gate.readSession(a,request(ga,scope('project-a','wrong-session'))),denied);
  assert.throws(()=>gate.readSession(a,request(ga,{...aScope,engineId:'actual-engine'})),denied);
  assert.throws(()=>gate.readSession(a,{...request(ga),actorId:'actor-a'}),denied);
  assert.throws(()=>gate.readSession(a,{...request(ga),grantId:'unknown'}),denied);
  for(const suffix of ['\n','\r','\r\n']){
    assert.throws(()=>gate.readSession(a,{...request(ga),grantId:ga.grantId+suffix}),denied);
    assert.throws(()=>gate.readSession(a,request(ga,{...aScope,projectId:'project-a'+suffix})),denied);
  }
  assert.throws(()=>gate.readEvents(b,{...request(gb),cursor}),denied);
  assert.throws(()=>gate.readEvents(a,{...request(ga),cursor:'incorrect'}),denied);
  assert.throws(()=>gate.revokeGrant(b,request(ga)),denied);
  assert.deepEqual(gate.readEvents(a,{...request(ga),cursor,limit:2}).events.map(e=>e.seq),[2,3]);
});

test('grant expiry, authentication revocation and explicit revoke all fail closed',()=>{
  const f=fixture(),{gate,a,b,authenticated}=f;
  const ga=gate.issueGrant(a,aScope),gb=gate.issueGrant(b,bScope);
  const cursor=gate.readEvents(a,{...request(ga),limit:1}).nextCursor;
  gate.revokeGrant(a,request(ga));
  assert.throws(()=>gate.readSession(a,request(ga)),denied);
  assert.throws(()=>gate.readEvents(a,{...request(ga),cursor}),denied);
  assert.throws(()=>gate.revokeGrant(a,request(ga)),denied);
  const replacement=gate.issueGrant(a,aScope);
  assert.notEqual(replacement.grantId,ga.grantId);
  assert.throws(()=>gate.readEvents(a,{...request(replacement),cursor}),denied);
  authenticated.delete(a);
  assert.throws(()=>gate.readSession(a,request(replacement)),denied);
  assert.deepEqual(gate.readSession(b,request(gb)).scope,bScope);
  f.setTime(gb.expiresAt);
  assert.throws(()=>gate.readSession(b,request(gb)),denied);
  f.setTime(gb.expiresAt-1);
  assert.throws(()=>gate.readSession(b,request(gb)),denied);
  assert.throws(()=>gate.issueGrant(b,bScope),denied); // rollback invalidates gate
});

test('trusted policy must return matching explicit actor/scope and bounded current expiry; asynchronous denied',()=>{
  const f=fixture(),{gate,a}=f;
  const good={actorId:'actor-a',scope:aScope,expiresAt:1100};
  for(const response of [true,null,{...good,actorId:'actor-b'},{...good,scope:bScope},
    {...good,scope:{...aScope,engineId:'actual-engine'}},{...good,expiresAt:1000},
    {...good,expiresAt:1000+5*60*1000+1},{...good,expiresAt:NaN},{...good,extra:true},
    Promise.resolve(good),Promise.reject(new Error('ignored async misconfiguration'))]){
    f.setDecision(()=>response);
    assert.throws(()=>gate.issueGrant(a,aScope),denied);
  }
  f.setDecision(()=>{throw new Error('unexpected internal detail');});
  assert.throws(()=>gate.issueGrant(a,aScope),denied);
  f.setDecision(()=>good);
  const grant=gate.issueGrant(a,aScope);
  assert.equal(grant.expiresAt,1100);
  assert.deepEqual(gate.readSession(a,request(grant)).scope,aScope);
});

test('strict request grammar, immutable binding and bounded capacity',()=>{
  const {gate,a}=fixture(),mutable=scope();
  const first=gate.issueGrant(a,mutable);
  mutable.projectId='project-b';
  assert.deepEqual(first.scope,aScope);
  const invalid=[{...request(first),extra:true},{grantId:first.grantId,scope:{...aScope,path:'/tmp'}},
    {grantId:first.grantId,scope:Object.create(aScope)},
    {grantId:first.grantId,get scope(){throw new Error('getter must not run');}}];
  for(const data of invalid)assert.throws(()=>gate.readSession(a,data),denied);
  for(const limit of [0,101,1.5,'2',null])assert.throws(()=>gate.readEvents(a,{...request(first),limit}),denied);
  for(let i=1;i<128;i++)gate.issueGrant(a,aScope);
  assert.throws(()=>gate.issueGrant(a,aScope),denied);
  gate.revokeGrant(a,request(first));
  assert.ok(gate.issueGrant(a,aScope).grantId);
});


test('current policy denial invalidates the matching grant; permission recovery requires explicit new grant',()=>{
  const {gate,a,b,policy,calls}=fixture();
  const first=gate.issueGrant(a,aScope),other=gate.issueGrant(b,bScope);
  const firstCursor=gate.readEvents(a,{...request(first),limit:1}).nextCursor;
  policy.delete('actor-a');
  assert.throws(()=>gate.readEvents(a,{...request(first),cursor:firstCursor}),denied);
  assert.deepEqual(gate.readSession(b,request(other)).scope,bScope);
  policy.set('actor-a',aScope);
  assert.throws(()=>gate.readSession(a,request(first)),denied);
  assert.equal(calls(),2);
  const replacement=gate.issueGrant(a,aScope);
  assert.throws(()=>gate.readEvents(a,{...request(replacement),cursor:firstCursor}),denied);
  assert.deepEqual(gate.readSession(a,request(replacement)).scope,aScope);
  assert.equal(calls(),3);
});

test('missing or invalid current-policy callback and expiry during policy check are fail closed',()=>{
  assert.throws(()=>createSyntheticEngineReadGate({resolveActor:()=> 'actor-a',approveGrant:()=>true}),denied);
  let now=1000,mode='allowed';
  const good={actorId:'actor-a',scope:aScope,expiresAt:1100};
  const gate=createSyntheticEngineReadGate({
    resolveActor:()=> 'actor-a',approveGrant:()=>good,now:()=>now,
    isGrantAllowed:()=>{
      if(mode==='throw')throw new Error('private policy failure');
      if(mode==='promise')return Promise.reject(new Error('private async failure'));
      if(mode==='expire')now=1100;
      return true;
    },
  });
  mode='promise';assert.throws(()=>gate.issueGrant(null,aScope),denied);
  mode='allowed';const first=gate.issueGrant(null,aScope);
  mode='throw';assert.throws(()=>gate.readSession(null,request(first)),denied);
  mode='allowed';assert.throws(()=>gate.readSession(null,request(first)),denied);
  const second=gate.issueGrant(null,aScope);
  mode='expire';assert.throws(()=>gate.readSession(null,request(second)),denied);
});
