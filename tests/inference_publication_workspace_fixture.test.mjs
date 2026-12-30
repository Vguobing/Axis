import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import {once} from 'node:events';
import {setTimeout as delay} from 'node:timers/promises';
import {createHash} from 'node:crypto';
import {createInferencePublicationWorkspaceFixture} from '../services/host/inference_publication_workspace_fixture.mjs';
import {AxisStore} from '../services/host/store.mjs';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';

const MODEL='qwen2.5-coder:7b',DIGEST='a'.repeat(64);
const body='Synthetic fixture assistant body.\n精确保留 UTF-8。';
const catalogue=()=>({models:[{name:MODEL,model:MODEL,digest:DIGEST,size:123,details:{format:'gguf'}}]});
const reply=(content=body,reason='stop')=>({model:MODEL,message:{role:'assistant',content},done:true,done_reason:reason});
function send(res,value){
  const raw=JSON.stringify(value);
  res.writeHead(200,{'content-type':'application/json','content-length':Buffer.byteLength(raw)});
  res.end(raw);
}
async function fixture(t,{timeoutMs=500,clockMode}={}){
  let handler=(call,res)=>send(res,call.method==='POST'?reply():catalogue());
  const calls=[],handles=[];
  const server=http.createServer((req,res)=>{
    const chunks=[];req.on('data',c=>chunks.push(c));req.on('end',()=>{
      const call={method:req.method,path:req.url,body:Buffer.concat(chunks).toString('utf8')};calls.push(call);handler(call,res);
    });
  });
  server.listen(0,'127.0.0.1');await once(server,'listening');
  const port=server.address().port;assert.ok(port>=32768&&port!==11434);
  const config={fixtureOnly:true,origin:'http://127.0.0.1:'+port,modelDigest:DIGEST,timeoutMs,...(clockMode?{clockMode}:{})};
  const f=createInferencePublicationWorkspaceFixture(config);
  t.after(async()=>{
    server.closeAllConnections();await new Promise(resolve=>server.close(resolve));
    await Promise.allSettled(handles.map(h=>h.result));f.close();
  });
  const start=(b,text='fixed fixture prompt')=>{const h=f.start(f.owner,b,text);handles.push(h);return h;};
  return {f,calls,config,start,handler(fn){handler=fn;}};
}
const posts=x=>x.calls.filter(c=>c.method==='POST');
const code=c=>e=>e?.code===c;
async function waitFor(check,ms=1000){
  const until=Date.now()+ms;
  do{if(check())return;await delay(5);}while(Date.now()<until);
  throw Error('fixture deadline');
}
const assertUnknown=r=>{assert.equal(r.state,'unknown');assert.equal(Object.hasOwn(r,'content'),false);};

test('approved exact synthetic receipt and actual workspace assistant/event commit together; same body and sequences on reopen',async t=>{
  const x=await fixture(t),{f}=x,initial=f.history(f.owner);
  const b=f.binding('fixed fixture prompt');
  f.decide(f.owner,b,'approve');
  const started=performance.now();
  const result=await x.start(b).result;
  assert.equal(result.state,'completed',JSON.stringify({state:result.state,reason:result.reason,receiptConfirmed:result.receiptConfirmed,diagnostic:f.diagnostic(f.owner),elapsedMs:performance.now()-started,paths:x.calls.map(c=>c.method+' '+c.path)}));assert.equal(result.source,'synthetic_fixture');assert.equal(result.receiptConfirmed,true);
  assert.equal(result.content,body);assert.equal(result.outputDigest,createHash('sha256').update(body,'utf8').digest('hex'));
  const history=f.history(f.owner);
  assert.equal(history.messages.length,initial.messages.length+1);
  assert.equal(history.eventSequence,initial.eventSequence+1);
  assert.equal(result.eventSeq,history.eventSequence);
  assert.equal(history.messages.at(-1).body,body);
  assert.equal(history.messages.at(-1).id,result.messageId);
  assert.equal(history.messages.at(-1).seq,result.messageSeq);
  assert.equal(history.messages.at(-1).role,'assistant');
  assert.equal(history.messages.at(-1).sessionId,f.scope.sessionId);
  assert.equal(history.source,'synthetic_fixture');
  assert.equal(f.ordinaryHostRefuses(f.owner),true);
  assert.equal(f.ordinaryDemoAccessRefuses(f.owner),true);
  assert.deepEqual(await f.ordinaryHostStartupProbe(f.owner),{ready:false,error:'unsupported_database_version',closed:true});
  const scope=f.reopen(f.owner);
  assert.equal(scope.journalId,f.scope.journalId);
  const recovered=f.recover(f.owner,b);
  assert.deepEqual(recovered,{state:'completed',reason:'stop',outputDigest:result.outputDigest,
    messageId:result.messageId,messageSeq:result.messageSeq,eventSeq:result.eventSeq,content:body,source:'synthetic_fixture'});
  assert.deepEqual(f.history(f.owner),history);
  assert.throws(()=>x.start(b),code('binding_unavailable'));
  assert.throws(()=>f.decide(f.owner,{...b,requestId:'another'},'approve'),code('fixture_decision_already_recorded'));
  assert.throws(()=>f.decide(f.owner,{...b,approvalId:'another'},'approve'),code('fixture_decision_already_recorded'));
  assert.equal(posts(x).length,1);
});

test('reject, foreign actor/project/session, incorrect model or input digest, unapproved request and demo alias never dispatch',async t=>{
  const x=await fixture(t),{f}=x,text='fixed fixture prompt',b=f.binding(text),start=f.history(f.owner);
  assert.throws(()=>x.start(b),code('denied'));
  assert.throws(()=>f.decide({},b,'approve'),code('fixture_authority_required'));
  f.decide(f.owner,b,'reject');
  assert.deepEqual(f.recover(f.owner,b),{state:'not_recorded'});
  assert.throws(()=>x.start(b),code('denied'));
  assert.throws(()=>f.decide(f.owner,b,'approve'),code('fixture_decision_already_recorded'));
  const a=f.binding(text);f.decide(f.owner,a,'approve');
  for(const field of ['actorId','projectId','sessionId','engineId']){
    const invalid={...a,scope:{...a.scope,[field]:'demo-marker'}};
    assert.throws(()=>x.start(invalid),code('fixture_scope_denied'));
    assert.throws(()=>f.recover(f.owner,invalid),code('fixture_scope_denied'));
  }
  assert.throws(()=>x.start({...a,model:{...a.model,digest:'b'.repeat(64)}}),code('fixture_scope_denied'));
  assert.throws(()=>x.start(a,'changed prompt'),code('invalid_fixture_binding'));
  assert.throws(()=>x.start({...a,approvalId:'different'}),code('denied'));
  assert.throws(()=>f.recover({},a),code('fixture_authority_required'));
  assert.deepEqual(f.history(f.owner),start);assert.equal(posts(x).length,0);
});

test('database failure after assistant and event writes rolls back publication and completion; restart unknown not replayed',async t=>{
  const x=await fixture(t),{f}=x,initial=f.history(f.owner),b=f.binding('fixed fixture prompt');
  f.decide(f.owner,b,'approve');f.failPublicationWrite(f.owner);
  const r=await x.start(b).result;
  assertUnknown(r);assert.equal(r.receiptConfirmed,false);
  assert.deepEqual(f.history(f.owner),initial);
  f.reopen(f.owner);
  assert.deepEqual(f.recover(f.owner,b),{state:'unknown',reason:'reopened_after_claim',outputDigest:null});
  assert.deepEqual(f.history(f.owner),initial);
  assert.throws(()=>x.start(b),code('binding_unavailable'));
  assert.equal(posts(x).length,1);
});

test('cancel and revocation during fake POST withhold late response; no new authoritative message or event',async t=>{
  const x=await fixture(t),{f}=x,initial=f.history(f.owner);let held;
  x.handler((call,res)=>{if(call.method==='POST')held=res;else send(res,catalogue());});
  const b=f.binding('fixed fixture prompt');f.decide(f.owner,b,'approve');
  const h=x.start(b);await waitFor(()=>held);
  assert.equal(h.cancel(f.owner).reason,'cancel_requested');
  if(!held.destroyed)send(held,reply('late body'));
  assertUnknown(await h.result);assert.deepEqual(f.history(f.owner),initial);
  assert.equal(f.recover(f.owner,b).reason,'cancel_requested');
  held=null;
  const a=f.binding('fixed fixture prompt');f.decide(f.owner,a,'approve');
  const h2=x.start(a);await waitFor(()=>held);
  f.revoke(f.owner,a);send(held,reply('revoked late body'));
  assertUnknown(await h2.result);
  assert.throws(()=>f.recover(f.owner,a),code('denied'));
  f.reopen(f.owner);
  assert.deepEqual(f.history(f.owner),initial);
  assert.throws(()=>x.start(b),code('binding_unavailable'));
  assert.throws(()=>x.start(a),code('denied'));
  assert.equal(posts(x).length,2);
});

test('reopening while request is in flight leaves unknown, valid late output withheld and no replay',async t=>{
  const x=await fixture(t),{f}=x,initial=f.history(f.owner);let held;
  x.handler((call,res)=>{if(call.method==='POST')held=res;else send(res,catalogue());});
  const b=f.binding('fixed fixture prompt');f.decide(f.owner,b,'approve');
  const h=x.start(b);await waitFor(()=>held);
  f.reopen(f.owner);
  assert.equal(f.recover(f.owner,b).state,'unknown');
  send(held,reply('late valid body'));
  const result=await h.result;assertUnknown(result);assert.equal(result.receiptConfirmed,false);
  assert.deepEqual(f.history(f.owner),initial);
  assert.throws(()=>x.start(b),code('binding_unavailable'));
  assert.equal(posts(x).length,1);
});

test('fixture v4 opt-in cannot be passed to ordinary v2 journal; factory rejects paths and default/real endpoint',t=>{
  const dir=mkdtempSync(join(tmpdir(),'axis-publication-version-test-'));
  const path=join(dir,'fixture.sqlite'),token='a'.repeat(43);
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const normal=new AxisStore(path,token);const journalId=normal.journalId;normal.close();
  assert.throws(()=>new AxisStore(path,token,{allowInferencePublicationFixture:true}),/Invalid inference publication fixture/);
  const normalAgain=new AxisStore(path,token);
  assert.equal(normalAgain.journalId,journalId);
  assert.equal(normalAgain.db.prepare('PRAGMA user_version').get().user_version,2);
  assert.equal(normalAgain.inferencePublicationFixture,false);normalAgain.close();
  assert.throws(()=>createInferencePublicationWorkspaceFixture({fixtureOnly:true,path,origin:'http://127.0.0.1:40000',modelDigest:DIGEST,timeoutMs:100}),code('invalid_fixture_configuration'));
  assert.throws(()=>createInferencePublicationWorkspaceFixture({fixtureOnly:true,origin:'http://127.0.0.1:11434',modelDigest:DIGEST,timeoutMs:100}),code('invalid_fixture_configuration'));
});

test('fake POST deadline leaves durable unknown without workspace publication or restart replay',async t=>{
  const x=await fixture(t,{timeoutMs:100}),{f}=x,initial=f.history(f.owner);
  x.handler((call,res)=>{if(call.method!=='POST')send(res,catalogue());});
  const b=f.binding('fixed fixture prompt');f.decide(f.owner,b,'approve');
  const result=await x.start(b).result;
  assertUnknown(result);assert.equal(result.receiptConfirmed,true);
  assert.equal(posts(x).length,1);
  f.reopen(f.owner);
  assert.deepEqual(f.recover(f.owner,b),{state:'unknown',reason:'adapter_unknown',outputDigest:null});
  assert.deepEqual(f.history(f.owner),initial);
  assert.throws(()=>x.start(b),code('binding_unavailable'));
  assert.equal(posts(x).length,1);
});

test('atomic publication accepts independent message and event wall-clock timestamps; deterministic old bug reproduction',async t=>{
  const x=await fixture(t,{clockMode:'stepping'}),{f}=x,b=f.binding('fixed fixture prompt');
  f.decide(f.owner,b,'approve');
  const r=await x.start(b).result;
  assert.equal(r.state,'completed',JSON.stringify({state:r.state,reason:r.reason,diagnostic:f.diagnostic(f.owner)}));
  const h=f.history(f.owner);
  assert.equal(h.messages.at(-1).id,r.messageId);
  assert.equal(h.eventSequence,r.eventSeq);
  assert.equal(h.latestEventAt,h.messages.at(-1).createdAt+1); // deliberately unequal
  f.reopen(f.owner);
  assert.equal(f.recover(f.owner,b).content,body);
  assert.deepEqual(f.history(f.owner),h);
});
