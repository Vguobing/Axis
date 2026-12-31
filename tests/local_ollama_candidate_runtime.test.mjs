import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import path from 'node:path';
import os from 'node:os';
import {openLocalOllamaCandidateRuntime,isLocalOllamaCandidateRuntime,isLocalOllamaCandidateResult,snapshotCandidateMessages,createCandidateTicketGate} from '../services/host/local_ollama_candidate_runtime.mjs';
const user=content=>({role:'user',content});
const assistant=content=>({role:'assistant',content});

test('candidate accepts only bounded alternating exact message shapes and makes immutable copies',()=>{
  const messages=[user('问题一'),assistant('答复一'),user('问题二')];
  const snapshot=snapshotCandidateMessages(messages);
  assert.deepEqual(snapshot,messages);
  messages[0].content='changed';messages.push(assistant('extra'));
  assert.equal(snapshot[0].content,'问题一');
  assert.equal(snapshot.length,3);
  assert.ok(Object.isFrozen(snapshot)&&snapshot.every(Object.isFrozen));
  assert.deepEqual(snapshotCandidateMessages([user('a'.repeat(512))]),[user('a'.repeat(512))]);
  assert.deepEqual(snapshotCandidateMessages([user('我'.repeat(512))]),[user('我'.repeat(512))]);
});

test('candidate rejects invented roles, non-final user, hidden fields, accessors and oversized context',()=>{
  const extra=[user('x')];extra.callback='forbidden';
  const accessor={role:'user',get content(){throw Error('must not invoke getter');}};
  for(const messages of [null,[],[assistant('a')],[user('x'),assistant('y')],[user('x'),user('y'),user('z')],
    [{role:'system',content:'x'}],[{role:'user',content:'x',tools:[]}],[{role:'user',content:'x',name:'foo'}],
    [accessor],extra,new Array(1),[user('x'.repeat(513))],[user('x\u202e')],[user('x\ud800')],
    [user('我'.repeat(512)),assistant('我'.repeat(512)),user('我'.repeat(512))],
    [user('x'),assistant('x'),user('x'),assistant('x'),user('x'),assistant('x'),user('x'),assistant('x'),user('x')]])
    assert.throws(()=>snapshotCandidateMessages(messages),/candidate /);
});

test('distinct one-use tickets run in order; concurrent, copied and repeated tickets rejected',()=>{
  const gate=createCandidateTicketGate();
  const first=gate.prepare([user('first')]);
  assert.throws(()=>gate.prepare([user('other')]),/busy/);
  assert.throws(()=>gate.consume({}),/unissued/);
  assert.deepEqual(gate.consume(first),[user('first')]);
  assert.throws(()=>gate.consume(first),/unissued/);
  assert.throws(()=>gate.prepare([user('in flight')]),/busy/);
  gate.complete();
  const second=gate.prepare([user('first'),assistant('answer'),user('second')]);
  assert.notEqual(first,second);
  assert.throws(()=>gate.consume(first),/unissued/);
  assert.deepEqual(gate.consume(second),[user('first'),assistant('answer'),user('second')]);
  gate.complete();
});

test('candidate fences uncertain outcome, closes prepared ticket, and exhausts eight dispatches',()=>{
  const fenced=createCandidateTicketGate();
  const t=fenced.prepare([user('x')]);fenced.consume(t);fenced.fail();
  assert.throws(()=>fenced.prepare([user('retry')]),/fenced/);
  assert.throws(()=>fenced.consume(t),/unissued/);
  const closed=createCandidateTicketGate();const pending=closed.prepare([user('x')]);closed.close();
  assert.throws(()=>closed.consume(pending),/unissued/);
  assert.throws(()=>closed.prepare([user('x')]),/fenced/);
  const limited=createCandidateTicketGate();
  for(let i=0;i<8;i++){const q=limited.prepare([user(String(i))]);limited.consume(q);limited.complete();}
  assert.throws(()=>limited.prepare([user('ninth')]),/exhausted/);
});

test('pure helpers cannot forge runtime brand; no arbitrary endpoints or flag override',async()=>{
  assert.equal(isLocalOllamaCandidateRuntime(createCandidateTicketGate()),false);
  assert.equal(isLocalOllamaCandidateRuntime(Object.freeze({inspect:()=>({mode:'local-workbench-candidate',productionAllowed:false})})),false);
  for(const options of [{},{modelFile:'relative.gguf'},{modelFile:'/tmp/invalid.gguf',endpoint:'http://127.0.0.1:11434'},{modelFile:'/tmp/invalid.gguf',approved:true}])await assert.rejects(openLocalOllamaCandidateRuntime(options),/explicit absolute local GGUF required|Mac QA only/);
});

test('candidate rejects incorrect file identity before executable startup', {skip:process.platform!=='darwin'},async()=>{
  const dir=await fs.mkdtemp(path.join(os.tmpdir(),'axis-candidate-test-'));
  try {
    const f=path.join(dir,'small.gguf'),link=path.join(dir,'link.gguf');
    await fs.writeFile(f,'invalid',{mode:0o600});await fs.symlink(f,link);
    await assert.rejects(openLocalOllamaCandidateRuntime({modelFile:f}),/unexpected model identity/);
    await assert.rejects(openLocalOllamaCandidateRuntime({modelFile:link}),/ELOOP/);
    assert.equal(await fs.readFile(f,'utf8'),'invalid');
  } finally {await fs.rm(dir,{recursive:true,force:true});}
});

test('receipt JSON or pure fixture gate cannot forge authenticated runtime result',()=>{
  const fake=Object.freeze({reply:'answer',generatedTokens:1,doneReason:'stop'});
  const messages=[user('question')];
  assert.equal(isLocalOllamaCandidateResult(createCandidateTicketGate(),fake,messages),false);
  assert.equal(isLocalOllamaCandidateResult(null,fake,messages),false);
  assert.equal(isLocalOllamaCandidateResult(Object.freeze({}),JSON.parse(JSON.stringify(fake)),messages),false);
});
