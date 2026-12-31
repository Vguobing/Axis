import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createHash,randomBytes} from 'node:crypto';
import {DatabaseSync} from 'node:sqlite';
import {AxisStore} from '../services/host/store.mjs';
import {createWorkbenchLocalCandidateJournal,createSyntheticWorkbenchLocalCandidateJournalForTest} from '../services/host/workbench_local_candidate_journal.mjs';
const id=()=>randomBytes(32).toString('hex');
const digest=s=>createHash('sha256').update(JSON.stringify(s),'utf8').digest('hex');
const plainKeys=['actionId','body','createdAt','id','role','seq','sessionId'].sort();
function turn(j,body,reply,key=id()){
  const p=j.prepare(j.scope,{requestId:key,body}),b=j.begin(j.scope,p);
  assert.equal(b.fresh,true);
  const f=j.finish(j.scope,{requestId:key,inputDigest:p.inputDigest,reply,generatedTokens:5,doneReason:'stop'});
  assert.equal(f.state,'committed');
  return {p,b,f,key,body};
}
test('fresh candidate only, rejects ordinary host/forged authority/foreign scope and keeps normal row shape',async()=>{
  assert.throws(()=>createWorkbenchLocalCandidateJournal({runtime:{inspect(){throw Error('fake');}}}),/candidate_runtime_authority/);
  const j=createSyntheticWorkbenchLocalCandidateJournalForTest();
  try{
    assert.throws(()=>new AxisStore(j.databasePath,j.token),/Unsupported database version/);
    assert.equal(j.snapshot(j.scope).workbench.mode,'synthetic-test');
    assert.deepEqual(j.snapshot(j.scope).workbench.messages,[]);
    for(const scope of [{...j.scope,actorId:'other'},{...j.scope,sessionId:'fake'},{...j.scope,modelDigest:'0'.repeat(64)},{...j.scope,projectId:'axis-demo'},{...j.scope,journalId:'f'.repeat(64)}])assert.throws(()=>j.snapshot(scope),/candidate_scope_denied/);
    const t=turn(j,'synthetic first question','synthetic first reply');
    assert.equal(j.snapshot(j.scope).workbench.localCandidate.provenance[0].source,'synthetic_test');
    assert.equal(j.snapshot(j.scope).workbench.localCandidate.provenance[0].messageId,t.f.result.replyId);
    for(const m of j.snapshot(j.scope).workbench.messages)assert.deepEqual(Object.keys(m).sort(),plainKeys);
    for(const m of j.history(j.scope,{beforeSeq:Number.MAX_SAFE_INTEGER,limit:50}).messages)assert.deepEqual(Object.keys(m).sort(),plainKeys);
  }finally{await j.cleanup();}
});
test('multi-turn exact context, stable duplicate receipt, busy/conflict and stale-plan rejection',async()=>{
  const j=createSyntheticWorkbenchLocalCandidateJournalForTest();
  try{
    const key=id(),body='first user',reply='first answer',p=j.prepare(j.scope,{requestId:key,body}),alternative=j.prepare(j.scope,{requestId:id(),body:'alternate'});
    assert.deepEqual(p.messages,[{role:'user',content:body}]);
    assert.throws(()=>j.begin(j.scope,{...p}),/candidate_plan_denied/);
    const b=j.begin(j.scope,p);assert.equal(b.receipt.state,'pending');
    assert.equal(j.begin(j.scope,p).fresh,false);
    assert.equal(j.prepare(j.scope,{requestId:key,body}).receipt.state,'pending');
    assert.throws(()=>j.prepare(j.scope,{requestId:key,body:'edited'}),/candidate_conflict/);
    assert.throws(()=>j.prepare(j.scope,{requestId:id(),body:'blocked'}),/candidate_busy_or_unavailable/);
    assert.equal(j.snapshot(j.scope).workbench.modelCalls,null);
    const f=j.finish(j.scope,{requestId:key,inputDigest:p.inputDigest,reply,generatedTokens:4,doneReason:'stop'});
    assert.throws(()=>j.begin(j.scope,alternative),/candidate_stale_context/);
    const t=turn(j,'second user','second answer');
    assert.deepEqual(t.p.messages,[{role:'user',content:body},{role:'assistant',content:reply},{role:'user',content:'second user'}]);
    assert.deepEqual(j.lookup(j.scope,{requestId:key,inputDigest:digest(body)}),f);
    assert.equal(j.begin(j.scope,p).receipt.result.replyId,f.result.replyId);
    assert.equal(j.snapshot(j.scope).workbench.modelCalls,2);
    const snapshotBefore=j.snapshot(j.scope).workbench;const after=j.reopen().workbench;
    assert.deepEqual(after.messages,snapshotBefore.messages);assert.deepEqual(after.localCandidate,snapshotBefore.localCandidate);
  }finally{await j.cleanup();}
});
test('contiguous complete bounded context and max eight turns; long previous reply omitted as a pair',async()=>{
  const j=createSyntheticWorkbenchLocalCandidateJournalForTest();
  try{
    turn(j,'first','x'.repeat(513));
    const second=turn(j,'second','reply2');assert.equal(second.p.messages.length,1);
    for(let n=3;n<=8;n++){
      const t=turn(j,'user'+n,'reply'+n);
      assert.ok([1,3,5,7].includes(t.p.messages.length));
      assert.ok(t.p.messages.length<=7);
      assert.equal(t.p.messages.at(-1).content,'user'+n);
      assert.ok(t.p.messages.every(m=>m.content.length<=512&&Buffer.byteLength(m.content)<=2048));
    }
    assert.equal(j.ready(j.scope).state,'exhausted');assert.equal(j.ready(j.scope).canSend,false);
    assert.throws(()=>j.prepare(j.scope,{requestId:id(),body:'ninth'}),/candidate_busy_or_unavailable/);
    assert.equal(j.snapshot(j.scope).workbench.messages.length,16);
  }finally{await j.cleanup();}
});
test('reopen fences pending intent, preserves unknown and disallows rerun or another turn',async()=>{
  const j=createSyntheticWorkbenchLocalCandidateJournalForTest();
  try{
    const key=id(),body='uncertain',p=j.prepare(j.scope,{requestId:key,body});
    j.begin(j.scope,p);j.reopen();
    assert.equal(j.lookup(j.scope,{requestId:key,inputDigest:p.inputDigest}).state,'unknown');
    assert.equal(j.ready(j.scope).state,'unknown');assert.equal(j.ready(j.scope).activeRequestId,key);
    assert.equal(j.ready(j.scope).canSend,false);
    assert.equal(j.begin(j.scope,j.prepare(j.scope,{requestId:key,body})).fresh,false);
    assert.throws(()=>j.begin(j.scope,p),/candidate_plan_denied/);
    assert.throws(()=>j.prepare(j.scope,{requestId:id(),body:'new'}),/candidate_busy_or_unavailable/);
    assert.throws(()=>j.finish(j.scope,{requestId:key,inputDigest:p.inputDigest,reply:'late',generatedTokens:1,doneReason:'stop'}),/candidate_terminal_scope/);
    assert.equal(j.snapshot(j.scope).workbench.messages.length,1);
  }finally{await j.cleanup();}
});
test('terminal publication failure rolls back assistant, completion event and workspace receipt atomically',async()=>{
  const j=createSyntheticWorkbenchLocalCandidateJournalForTest();
  try{
    const key=id(),p=j.prepare(j.scope,{requestId:key,body:'atomic'});
    j.begin(j.scope,p);
    const db=new DatabaseSync(j.databasePath);
    try{db.exec("CREATE TRIGGER synthetic_bad_receipt BEFORE INSERT ON workspace_requests BEGIN SELECT RAISE(ABORT,'synthetic final write failure'); END");}finally{db.close();}
    assert.throws(()=>j.finish(j.scope,{requestId:key,inputDigest:p.inputDigest,reply:'synthetic reply',generatedTokens:1,doneReason:'stop'}),/synthetic final write failure/);
    assert.equal(j.snapshot(j.scope).workbench.messages.length,1);
    assert.equal(j.lookup(j.scope,{requestId:key,inputDigest:p.inputDigest}).state,'pending');
    assert.equal(j.unknown(j.scope,{requestId:key,inputDigest:p.inputDigest}).state,'unknown');
    assert.equal(j.snapshot(j.scope).workbench.localCandidate.provenance.length,0);
  }finally{await j.cleanup();}
});
