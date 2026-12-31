import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createHash,randomBytes} from 'node:crypto';
import {DatabaseSync} from 'node:sqlite';
import {AxisStore} from '../services/host/store.mjs';
import {createSyntheticPreviewJournalForTest,openRealLocalPreviewHost} from '../services/host/real_local_preview_host.mjs';
const id=()=>randomBytes(32).toString('hex');
const digest=s=>createHash('sha256').update(JSON.stringify(s),'utf8').digest('hex');

test('synthetic private journal only: same request burns once, publication is atomic, reopen preserves exact reply',()=>{
  const j=createSyntheticPreviewJournalForTest();
  try{
    assert.throws(()=>new AxisStore(j.path,j.token),/Unsupported database version/);
    const first=id(),text='synthetic test question';
    assert.equal(j.snapshot().workbench.mode,'synthetic-test');
    assert.deepEqual(j.snapshot().workbench.messages,[]);
    assert.equal(j.lookup(first,digest(text)).state,'not_recorded');
    const pending=j.burn(first,text,id());
    assert.equal(pending.fresh,true);
    assert.equal(pending.receipt.state,'pending');
    assert.equal(j.burn(first,text,id()).fresh,false);
    assert.equal(j.lookup(first,digest('different')).state,'conflict');
    assert.throws(()=>j.burn(id(),text,id()),/preview_request_spent/);
    assert.throws(()=>j.complete(first,{reply:'fake',generatedTokens:0,doneReason:'stop'}),/preview_unverified_reply/);
    assert.equal(j.snapshot().workbench.messages.length,1);
    const completed=j.complete(first,{reply:'SYNTHETIC fixture answer',generatedTokens:4,doneReason:'stop'});
    assert.equal(completed.state,'committed');
    assert.equal(j.snapshot().workbench.messages[1].provenance.source,'synthetic_test');
    assert.equal(j.snapshot().workbench.messages[1].provenance.requestId,first);
    assert.equal(j.lookup(first,digest(text)).result.replyId,completed.result.replyId);
    assert.equal(j.history(Number.MAX_SAFE_INTEGER,1).messages[0].id,completed.result.replyId);
    j.reopen();
    assert.equal(j.lookup(first,digest(text)).result.replyId,completed.result.replyId);
    assert.equal(j.snapshot().workbench.messages.length,2);
    assert.throws(()=>j.complete(first,{reply:'duplicate',generatedTokens:1,doneReason:'stop'}),/preview_terminal/);
  }finally{j.cleanup();}
});

test('synthetic private journal only: burned request becomes unknown on reopen without assistant or another claim',()=>{
  const j=createSyntheticPreviewJournalForTest();
  try{
    const first=id(),text='synthetic crash test';
    j.burn(first,text,id());
    j.reopen();
    const r=j.lookup(first,digest(text));
    assert.equal(r.state,'unknown');
    assert.equal(j.burn(first,text,id()).fresh,false);
    assert.equal(j.burn(first,text,id()).receipt.state,'unknown');
    assert.throws(()=>j.burn(id(),text,id()),/preview_request_spent/);
    assert.equal(j.snapshot().workbench.messages.length,1);
    assert.equal(j.snapshot().workbench.messages[0].role,'user');
  }finally{j.cleanup();}
});

test('actual factory is unavailable absent a valid explicit local GGUF; no proof from caller flags',async()=>{
  await assert.rejects(openRealLocalPreviewHost({modelFile:'relative-invalid',runtime:{inspect(){return {productionAllowed:true};}},verified:true}),/explicit absolute local GGUF required|Mac QA only/);
});

test('synthetic journal only: failure at terminal write rolls back assistant and completion event',()=>{
  const j=createSyntheticPreviewJournalForTest();
  try{
    const first=id(),text='synthetic atomic failure';
    j.burn(first,text,id());
    const db=new DatabaseSync(j.path);
    try{db.exec("CREATE TRIGGER synthetic_refuse_completion BEFORE UPDATE ON axis_preview_request WHEN NEW.state='completed' BEGIN SELECT RAISE(ABORT,'synthetic terminal failure'); END");}finally{db.close();}
    assert.throws(()=>j.complete(first,{reply:'synthetic answer',generatedTokens:4,doneReason:'stop'}),/synthetic terminal failure/);
    assert.equal(j.snapshot().workbench.messages.length,1);
    assert.equal(j.snapshot().workbench.modelCalls,null);
    assert.equal(j.lookup(first,digest(text)).state,'pending');
    assert.equal(j.unknown(first,'result_unconfirmed').state,'unknown');
    assert.equal(j.snapshot().workbench.messages.length,1);
    assert.equal(j.snapshot().workbench.modelCalls,null);
  }finally{j.cleanup();}
});
