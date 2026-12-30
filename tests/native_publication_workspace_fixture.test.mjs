import test from 'node:test';
import assert from 'node:assert/strict';
import {createNativePublicationWorkspaceFixture as create} from '../services/host/native_publication_workspace_fixture.mjs';
const success=Object.freeze({technical:'completed',quality:'pass',generated:2,eog:true,utf8:true,answerClass:'exact42',evidence:'native_qa_receiver_observation_unpublished',published:false});
const failed=Object.freeze({...success,quality:'fail',generated:10,answerClass:'contains42'});
function fixture(t){const f=create({fixtureOnly:true});t.after(()=>f.close());return f;}
function approve(f){const b=f.binding(f.owner);f.decide(f.owner,b,'approve');return b;}
function latest(f,c=f.desktop){return f.history(c,f.readScope);}
test('normalized terminal receipt, event and fixed system message share one sequence; no raw output',t=>{
  const f=fixture(t);assert.ok(f.ordinaryRefuses(f.owner));const baseline=latest(f);
  const b=approve(f),claim=f.claim(f.owner,b);assert.throws(()=>f.claim(f.owner,b));const ticket=claim.takeTicket();assert.throws(()=>claim.takeTicket());
  const r=ticket.settle(success);assert.equal(r.technical,'completed');assert.equal(r.quality,'pass');assert.throws(()=>ticket.settle(success));
  const desktop=latest(f),phone=latest(f,f.phone);assert.deepEqual(desktop,phone);assert.equal(desktop.messages.length,baseline.messages.length+1);
  assert.equal(desktop.messages.at(-1).id,r.publication.messageId);assert.equal(desktop.messages.at(-1).seq,r.publication.messageSeq);assert.equal(desktop.eventSequence,r.publication.eventSeq);
  assert.equal(desktop.messages.at(-1).role,'system');assert.match(desktop.messages.at(-1).body,/合成 QA.*不是实际 AI 回复/);assert.deepEqual(f.recover(f.owner,b),r);
  f.reopen(f.owner);assert.deepEqual(f.recover(f.owner,b),r);assert.deepEqual(latest(f),desktop);
});
test('quality fail distinct from technical completion; malformed or arbitrary payload resolves unknown',t=>{
  const f=fixture(t),b=approve(f);const r=f.claim(f.owner,b).takeTicket().settle(failed);assert.equal(r.technical,'completed');assert.equal(r.quality,'fail');assert.equal(r.generated,10);assert.match(latest(f).messages.at(-1).body,/未公布生成文本/);
  for(const wrong of [{...success,rawText:'private content'},{...success,generated:32},{...failed,eog:false},{...failed,answerClass:'exact42'},{...success,published:true}]){
    const b=approve(f);const r=f.claim(f.owner,b).takeTicket().settle(wrong);assert.equal(r.technical,'unknown');assert.equal(r.quality,'not_evaluated');assert.equal(r.generated,null);
  }assert.ok(!JSON.stringify(latest(f)).includes('private content'));
});
test('scope, approval and stale receipts fail closed; cancellation and restart never redeliver',t=>{
  const f=fixture(t),b=approve(f);assert.throws(()=>f.decide(f.owner,b,'approve'));assert.throws(()=>f.decide(f.owner,{...f.binding(f.owner),approvalId:b.approvalId},'approve'));
  for(const wrong of [{...b,instanceId:'b'.repeat(64)},{...b,modelId:'qwen2.5-coder:7b'},{...b,projectId:'other'},{...b,manifestDigest:'c'.repeat(64)}])assert.throws(()=>f.claim(f.owner,wrong));
  assert.throws(()=>f.claim(f.phone,b));assert.throws(()=>f.history(f.owner,f.readScope));assert.throws(()=>f.history(f.phone,{...f.readScope,sessionId:'other'}));
  const ticket=f.claim(f.owner,b).takeTicket();const cancel=f.cancel(f.owner,b);assert.equal(cancel.technical,'unknown');assert.throws(()=>ticket.settle(success));assert.deepEqual(f.cancel(f.owner,b),cancel);
  const c=approve(f),d=approve(f),late=f.claim(f.owner,c).takeTicket();const rejected=f.binding(f.owner);assert.equal(f.decide(f.owner,rejected,'reject').technical,'not_dispatched');assert.throws(()=>f.claim(f.owner,rejected));
  f.reopen(f.owner);assert.equal(f.recover(f.owner,c).technical,'unknown');assert.equal(f.recover(f.owner,d).technical,'not_dispatched');assert.throws(()=>late.settle(success));assert.throws(()=>f.claim(f.owner,c));assert.throws(()=>f.claim(f.owner,d));assert.deepEqual(latest(f),latest(f,f.phone));
});
test('terminal/message/event rollback on link failure; reopen produces only unknown',t=>{
  const f=fixture(t),b=approve(f),ticket=f.claim(f.owner,b).takeTicket(),baseline=latest(f);f.failPublication(f.owner);
  const r=ticket.settle(success);assert.equal(r.receiptConfirmed,false);assert.equal(r.publication,null);assert.deepEqual(latest(f),baseline);
  assert.equal(f.recover(f.owner,b).technical,'dispatch_committed');assert.throws(()=>ticket.settle(success));f.reopen(f.owner);
  const recovered=f.recover(f.owner,b);assert.equal(recovered.technical,'unknown');assert.equal(latest(f).messages.length,baseline.messages.length+1);assert.equal(latest(f).eventSequence,recovered.publication.eventSeq);
});
test('real history pagination across >100 fixed receipts, exact scopes and no duplicates',t=>{
  const f=fixture(t);for(let i=0;i<106;i++){const b=f.binding(f.owner);f.decide(f.owner,b,'reject');}
  let before=Number.MAX_SAFE_INTEGER,rows=[];let pages=0;
  do{const a=f.history(f.phone,f.readScope,before,50),d=f.history(f.desktop,f.readScope,before,50);assert.deepEqual(a,d);rows=[...a.messages,...rows];pages++;before=a.nextBeforeSeq;}while(before!==null);
  assert.equal(pages,3);assert.equal(rows.length,107);assert.equal(new Set(rows.map(x=>x.id)).size,rows.length);assert.ok(rows.every((x,i)=>i===0||x.seq>rows[i-1].seq));
  for(const [cursor,limit] of [[0,1],[0,50],[1,51],[1,0]])assert.throws(()=>f.history(f.phone,f.readScope,cursor,limit));
});
