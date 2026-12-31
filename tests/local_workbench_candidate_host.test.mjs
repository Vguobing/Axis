import test from 'node:test';
import assert from 'node:assert/strict';
import {candidateRoute,openLocalWorkbenchCandidateHost,openRegisteredLocalWorkbenchCandidateHost} from '../services/host/local_workbench_candidate_host.mjs';
const session='candidate-session-1';
test('candidate raw route table accepts only one exact session, readback and explicit message',()=>{
  assert.deepEqual(candidateRoute('GET','/api/state',session),{kind:'state'});
  assert.deepEqual(candidateRoute('GET','/api/state?sessionId='+session,session),{kind:'state'});
  assert.deepEqual(candidateRoute('GET','/api/sessions/'+session+'/history?beforeSeq=101&limit=50',session),{kind:'history',beforeSeq:101,limit:50});
  assert.deepEqual(candidateRoute('POST','/api/sessions/'+session+'/messages',session),{kind:'message'});
  assert.deepEqual(candidateRoute('POST','/api/recovery/lookup',session),{kind:'lookup'});
  for(const [method,url] of [
    ['GET','/api/state?sessionId=other'],['GET','/api/state?sessionId='+session+'&sessionId='+session],
    ['GET','/api/sessions/'+session+'/history?limit=50&beforeSeq=101'],
    ['GET','/api/sessions/'+session+'/history?beforeSeq=101&limit=51'],
    ['GET','/api/sessions/'+session+'/history?beforeSeq=9007199254740992&limit=1'],
    ['GET','/api/sessions/'+session+'/history?beforeSeq=001&limit=1'],
    ['POST','/api/sessions/other/messages'],['POST','/api/sessions/'+session+'/messages?foo=1'],
    ['GET','/api/sessions/'+session+'/messages'],['POST','/api/projects'],['POST','/api/pair'],
    ['POST','/api/demo'],['POST','/api/sessions/'+session+'/demo-approval'],['POST','/api/host/stop'],
    ['GET','/api/remote/state'],['GET','/api/%73tate'],['GET','/api/state\n']
  ])assert.equal(candidateRoute(method,url,session),null,url);
});
test('candidate cannot be forged using a caller runtime or alternate host option',async()=>{
  await assert.rejects(openLocalWorkbenchCandidateHost({modelFile:'relative',productionAllowed:true}),/explicit candidate model file required/);
  await assert.rejects(openLocalWorkbenchCandidateHost({modelFile:'relative',runtime:{}}),/explicit candidate model file required/);
});

test('registered candidate rejects forged registry authority before local runtime startup',async()=>{
  const hex='a'.repeat(64);
  await assert.rejects(openRegisteredLocalWorkbenchCandidateHost({registry:{resolvePreparedProfile:()=>{throw new Error('must not call');}},profileId:hex,descriptorDigest:hex}),/explicit prepared model profile required/);
});
