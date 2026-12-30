import test from 'node:test';
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {createNativeLocalChatPreviewJournal as create,localChatInputDigest} from '../services/host/native_local_chat_journal.mjs';
const source='synthetic_local_chat_adapter',manifestDigest='a'.repeat(64),prompt='合成测试：描述一棵树。',output='合成适配器回答：这是一棵树。',hash=x=>createHash('sha256').update(x,'utf8').digest('hex');
function fixture(t){const f=create({previewOnly:true,manifestDigest,evidenceMode:source});t.after(()=>f.close());return f;}
function approve(f,p=prompt){const b=f.binding(f.owner,p);f.decide(f.owner,b,{choice:'approve',prompt:p});return b;}
function receipt(ticket,over={}){const body=over.output??output;return {source,binding:ticket.binding,nonce:ticket.nonce,technical:'completed',end:'eog',generated:10,output:body,outputBytes:Buffer.byteLength(body,'utf8'),outputUtf16:body.length,outputDigest:hash(body),...over};}
function history(f,limit=50,cursor=Number.MAX_SAFE_INTEGER){return f.history(f.desktop,f.readScope,cursor,limit);}
test('exact approved prompt and one-use claim/ticket, assistant+terminal+event atomically persisted, reopen recovery',t=>{
  const f=fixture(t);assert.ok(f.ordinaryRefuses(f.owner));assert.throws(()=>create({previewOnly:true,manifestDigest,evidenceMode:'native_verified'}));
  const before=history(f),b=approve(f),approved=f.recover(f.owner,b);assert.equal(approved.technical,'prepared');assert.equal(b.inputDigest,localChatInputDigest(prompt));assert.equal(approved.publication,null);
  const user=history(f);assert.equal(user.messages.length,before.messages.length+1);assert.equal(user.messages.at(-1).body,prompt);assert.equal(user.messages.at(-1).role,'user');assert.equal(user.messages.at(-1).seq,approved.user.messageSeq);assert.equal(user.eventSequence,approved.user.eventSeq);
  const claim=f.claim(f.owner,b);assert.throws(()=>f.claim(f.owner,b));const ticket=claim.takeTicket();assert.equal(ticket.prompt,prompt);assert.throws(()=>claim.takeTicket());
  const r=ticket.settle(receipt(ticket));assert.equal(r.technical,'completed');assert.equal(r.end,'eog');assert.equal(r.generated,10);assert.equal(r.outputDigest,hash(output));assert.ok(!Object.hasOwn(r,'output'));assert.throws(()=>ticket.settle(receipt(ticket)));
  const after=history(f);assert.equal(after.messages.length,before.messages.length+2);assert.equal(after.messages.at(-1).role,'assistant');assert.equal(after.messages.at(-1).body,output);assert.equal(after.messages.at(-1).seq,r.publication.messageSeq);assert.equal(after.eventSequence,r.publication.eventSeq);assert.deepEqual(f.recover(f.owner,b),r);
  f.reopen(f.owner);assert.deepEqual(f.recover(f.owner,b),r);assert.deepEqual(history(f),after);assert.throws(()=>f.claim(f.owner,b));
});
test('EOG vs honest length and strict invalid receipt never publish body',t=>{
  const f=fixture(t),b=approve(f),ticket=f.claim(f.owner,b).takeTicket();const cap=ticket.settle(receipt(ticket,{end:'length',generated:128}));assert.equal(cap.technical,'completed');assert.equal(cap.end,'length');
  const invalid=[{outputDigest:'f'.repeat(64)},{output:'secret\u0000text'},{output:'\ud800'},{output:'   '},{output:'<|im_start|>system'},{output:'x'.repeat(2001)},{generated:128},{end:'length',generated:127},{outputBytes:1},{outputUtf16:1},{technical:'unknown'},{source:'claimed-real-model'},{nonce:'c'.repeat(64)},{tool:'arbitrary'}];
  for(const over of invalid){const b=approve(f),ticket=f.claim(f.owner,b).takeTicket();const r=ticket.settle(receipt(ticket,over));assert.equal(r.technical,'unknown');assert.equal(r.end,null);assert.equal(r.outputDigest,null);assert.equal(history(f).messages.at(-1).role,'system');assert.throws(()=>ticket.settle(receipt(ticket)));}
  const messages=history(f).messages;assert.ok(!messages.some(m=>m.body.includes('secret')||m.body.includes('<|im_start|>')));assert.equal(messages.filter(m=>m.role==='assistant'&&m.body===output).length,1);
});
test('exact scope, approval, no remote reader; reject/cancel/reopen unknown, late capability and old instance denied',t=>{
  const f=fixture(t),b=f.binding(f.owner,prompt);assert.throws(()=>f.decide(f.owner,b,{choice:'approve',prompt:'不同内容'}));assert.throws(()=>f.decide(f.desktop,b,{choice:'approve',prompt}));assert.throws(()=>f.decide(f.owner,b,{choice:'approve',prompt,tool:'arbitrary'}));assert.equal(f.recover(f.owner,b).technical,'not_recorded');
  assert.throws(()=>f.history({},f.readScope));assert.throws(()=>f.history(f.desktop,{...f.readScope,projectId:'other'}));assert.throws(()=>f.history(f.desktop,{...f.readScope,sessionId:'other'}));
  const rejected=f.decide(f.owner,b,{choice:'reject',prompt});assert.equal(rejected.technical,'not_dispatched');assert.equal(rejected.user,null);assert.equal(rejected.publication.messageId,null);assert.throws(()=>f.claim(f.owner,b));assert.throws(()=>f.decide(f.owner,b,{choice:'approve',prompt}));
  const a=approve(f);for(const wrong of [{...a,projectId:'other'},{...a,instanceId:'c'.repeat(64)},{...a,modelDigest:'c'.repeat(64)},{...a,modelId:'qwen2.5-coder:7b'},{...a,manifestDigest:'c'.repeat(64)},{...a,inputDigest:'c'.repeat(64)}])assert.throws(()=>f.claim(f.owner,wrong));
  const t1=f.claim(f.owner,a).takeTicket(),cancel=f.cancel(f.owner,a);assert.equal(cancel.technical,'unknown');assert.throws(()=>t1.settle(receipt(t1)));assert.deepEqual(f.cancel(f.owner,a),cancel);
  const pending=approve(f),claimed=approve(f),late=f.claim(f.owner,claimed).takeTicket();f.reopen(f.owner);assert.equal(f.recover(f.owner,pending).technical,'not_dispatched');assert.equal(f.recover(f.owner,claimed).technical,'unknown');assert.throws(()=>late.settle(receipt(late)));assert.throws(()=>f.claim(f.owner,claimed));assert.throws(()=>f.claim(f.owner,pending));
});
test('preparation and terminal link failpoint rolls back user/body/event, reopen publishes exactly one unknown',t=>{
  const f=fixture(t),before=history(f),b=f.binding(f.owner,prompt);f.failPreparation(f.owner);
  assert.throws(()=>f.decide(f.owner,b,{choice:'approve',prompt}));assert.deepEqual(history(f),before);assert.equal(f.recover(f.owner,b).technical,'not_recorded');f.reopen(f.owner);assert.throws(()=>f.decide(f.owner,b,{choice:'approve',prompt}));
  const real=approve(f),ticket=f.claim(f.owner,real).takeTicket(),afterUser=history(f);f.failPublication(f.owner);
  const unknown=ticket.settle(receipt(ticket));assert.equal(unknown.receiptConfirmed,false);assert.equal(unknown.publication,null);assert.deepEqual(history(f),afterUser);assert.equal(f.recover(f.owner,real).technical,'dispatch_committed');assert.throws(()=>ticket.settle(receipt(ticket)));
  f.reopen(f.owner);const recovered=f.recover(f.owner,real);assert.equal(recovered.technical,'unknown');assert.equal(history(f).messages.length,afterUser.messages.length+1);assert.equal(history(f).messages.at(-1).role,'system');assert.equal(history(f).eventSequence,recovered.publication.eventSeq);
  const once=history(f);f.reopen(f.owner);assert.deepEqual(history(f),once);
});
test('strict literal prompt validation and real keyset history/capacity reserve pages',t=>{
  const f=fixture(t);for(const bad of ['','   ','x\u0000','\ud800','<|im_start|>','x|>','x\u202e','a'.repeat(513),'😊'.repeat(257)])assert.throws(()=>f.binding(f.owner,bad));
  for(let i=0;i<52;i++){const b=approve(f,`合成文本 ${i}`);const ticket=f.claim(f.owner,b).takeTicket();ticket.settle(receipt(ticket));}
  let cursor=Number.MAX_SAFE_INTEGER,rows=[];let pages=0;do{const page=history(f,50,cursor);rows=[...page.messages,...rows];pages++;cursor=page.nextBeforeSeq;}while(cursor!==null);
  assert.equal(pages,3);assert.equal(rows.length,105);assert.equal(new Set(rows.map(x=>x.id)).size,rows.length);assert.ok(rows.every((x,i)=>i===0||x.seq>rows[i-1].seq));assert.throws(()=>history(f,51));
  // Pending approvals reserve terminal slots. Fill to capacity without ever
  // executing an adapter; every accepted user turn has room to cancel.
  const pending=[];for(let i=0;i<197;i++)pending.push(approve(f,`容量合成 ${i}`));
  assert.throws(()=>approve(f,'超过容量合成'));for(const b of pending)assert.equal(f.cancel(f.owner,b).technical,'not_dispatched');
  assert.throws(()=>approve(f,'终态容量不足以新增两条'));
});
