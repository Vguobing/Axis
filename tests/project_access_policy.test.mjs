import test from 'node:test';
import assert from 'node:assert/strict';
import { createSyntheticProjectAccessPolicy } from '../services/host/project_access_policy.mjs';
import { createSyntheticEngineReadGate } from '../services/host/engine_read_gate.mjs';

const scope=(projectId='p-1',sessionId='s-1')=>({engineId:'synthetic-engine',projectId,sessionId});
const fixture=()=>{
  let time=1000;
  const projects=['p-1','p-2'];
  const sessions=[{projectId:'p-1',sessionId:'s-1'},{projectId:'p-1',sessionId:'s-2'},{projectId:'p-2',sessionId:'s-3'}];
  const permissions=[{actorId:'a-1',scope:scope(),expiresAt:2000},{actorId:'a-1',scope:scope('p-1','s-2'),expiresAt:2000},{actorId:'a-2',scope:scope('p-2','s-3'),expiresAt:1000000}];
  const policy=createSyntheticProjectAccessPolicy({projects,sessions,permissions,now:()=>time});
  const a={},b={},admin={},contexts=new Map([[a,'a-1'],[b,'a-2'],[admin,'host-admin']]);
  const gate=createSyntheticEngineReadGate({resolveActor:context=>contexts.get(context),approveGrant:policy.approveGrant,isGrantAllowed:policy.isGrantAllowed,now:()=>time});
  return {policy,gate,a,b,admin,projects,sessions,permissions,setTime:n=>{time=n;}};
};
const request=({grantId,scope})=>({grantId,scope});
const deny=err=>err.message==='Engine read denied';

test('real gate accepts only registered exact actor/project/session memberships',()=>{
  const {gate,a,b,admin}=fixture();
  const x=gate.issueGrant(a,scope()),y=gate.issueGrant(b,scope('p-2','s-3'));
  assert.equal(x.expiresAt,2000);
  assert.equal(y.expiresAt,301000);
  assert.equal(gate.readSession(a,request(x)).source,'synthetic');
  for(const s of [scope('p-2','s-1'),scope('p-1','s-3'),scope('p-2','s-3'),scope('p-1','missing'),scope('p-1','s-1\n')]){
    assert.throws(()=>gate.issueGrant(a,s),deny);
  }
  assert.throws(()=>gate.issueGrant(admin,scope()),deny);
  assert.throws(()=>gate.readSession(b,request(x)),deny);
  assert.throws(()=>gate.issueGrant({actorId:'a-1'},scope()),deny);
});

test('labels, path aliases and hashtag routing are never authorization sources',()=>{
  const {gate,a,policy}=fixture();
  for(const projectId of ['#p-1','/p-1','p-1/../p-2','./p-1','P-1','p%2D1','Project One']){
    assert.throws(()=>gate.issueGrant(a,scope(projectId)),deny);
    assert.equal(policy.approveGrant({actorId:'a-1',scope:scope(projectId)}),null);
  }
  for(const field of ['name','label','directory','path','projectTag']) {
    assert.throws(()=>gate.issueGrant(a,{...scope(),[field]:'p-1'}),deny);
    assert.equal(policy.approveGrant({actorId:'a-1',scope:scope(),[field]:'p-1'}),null);
  }
});

test('membership revocation kills every issued grant for the exact scope and cannot reissue',()=>{
  const {gate,a,b,policy}=fixture();
  const x=gate.issueGrant(a,scope()),x2=gate.issueGrant(a,scope()),sibling=gate.issueGrant(a,scope('p-1','s-2')),other=gate.issueGrant(b,scope('p-2','s-3'));
  const cursor=gate.readEvents(a,{...request(x),limit:1}).nextCursor;
  assert.equal(policy.revokeAccess({actorId:'a-1',scope:scope()}),true);
  assert.equal(policy.revokeAccess({actorId:'a-1',scope:scope()}),false);
  assert.throws(()=>gate.readEvents(a,{...request(x),cursor}),deny);
  assert.throws(()=>gate.readSession(a,request(x2)),deny);
  assert.throws(()=>gate.issueGrant(a,scope()),deny);
  assert.equal(gate.readSession(a,request(sibling)).source,'synthetic');
  assert.equal(gate.readSession(b,request(other)).source,'synthetic');
});

test('expiry is bounded by membership; registry clock rollback fails permanently closed',()=>{
  const f=fixture(),{gate,a,b,policy}=f;
  const x=gate.issueGrant(a,scope()),y=gate.issueGrant(b,scope('p-2','s-3'));
  f.setTime(2000);
  assert.throws(()=>gate.readSession(a,request(x)),deny);
  assert.throws(()=>gate.issueGrant(a,scope()),deny);
  assert.equal(gate.readSession(b,request(y)).source,'synthetic');
  assert.equal(policy.approveGrant({actorId:'a-2',scope:scope('p-2','s-3')}).expiresAt,302000);
  f.setTime(1999);
  assert.equal(policy.approveGrant({actorId:'a-2',scope:scope('p-2','s-3')}),null);
  f.setTime(2001);
  assert.equal(policy.approveGrant({actorId:'a-2',scope:scope('p-2','s-3')}),null);
  assert.throws(()=>gate.readSession(b,request(y)),deny);
});

test('fixture inputs cannot mutate registered identity or silently add access',()=>{
  const {gate,a,projects,sessions,permissions}=fixture();
  projects.push('p-3');
  sessions[0].projectId='p-3';
  permissions[0].scope.projectId='p-3';
  permissions[0].expiresAt=9999999;
  assert.equal(gate.issueGrant(a,scope()).expiresAt,2000);
  assert.throws(()=>gate.issueGrant(a,scope('p-3','s-1')),deny);
  assert.throws(()=>createSyntheticProjectAccessPolicy({projects:['p'],sessions:[{projectId:'other',sessionId:'s'}],permissions:[]}),/registry/);
  assert.throws(()=>createSyntheticProjectAccessPolicy({projects:['p','q'],sessions:[{projectId:'p',sessionId:'s'},{projectId:'q',sessionId:'s'}],permissions:[]}),/registry/);
  assert.throws(()=>createSyntheticProjectAccessPolicy({projects:['p'],sessions:[{projectId:'p',sessionId:'s'}],permissions:[{actorId:'a',scope:scope('q','s'),expiresAt:2000}]}),/registry/);
});
