import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import {once} from 'node:events';
import {setTimeout as delay} from 'node:timers/promises';
import {DatabaseSync} from 'node:sqlite';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {createHash} from 'node:crypto';
import {createInferenceFixtureRunner,digestFixtureInferenceInput} from '../services/host/inference_fixture_runner.mjs';

const MODEL='qwen2.5-coder:7b', DIGEST='b'.repeat(64), JOURNAL='a'.repeat(64);
const owner=Object.freeze({}), other=Object.freeze({});
const request=(r='r1',a='a1',text='同一个 synthetic prompt\n')=>({text,binding:{
  requestId:r,approvalId:a,scope:{actorId:'actor',projectId:'project',sessionId:'session',engineId:'ollama-local'},
  model:{id:MODEL,digest:DIGEST},inputDigest:digestFixtureInferenceInput(text),
}});
const code=expected=>error=>error?.code===expected;
const catalogue=()=>({models:[{name:MODEL,model:MODEL,digest:DIGEST,size:123,details:{format:'gguf'}}]});
const reply=(content='Synthetic response.',reason='stop')=>({model:MODEL,message:{role:'assistant',content},done:true,done_reason:reason});
function send(res,value){
  const raw=JSON.stringify(value);
  res.writeHead(200,{'content-type':'application/json','content-length':Buffer.byteLength(raw)});
  res.end(raw);
}
const normal=(call,res)=>send(res,call.path==='/api/tags'?catalogue():reply());
async function fixture(t,{timeoutMs=500}={}){
  const calls=[],handles=[],intents=[];
  let handler=normal,db,runner,allowed=()=>true,current=true;
  const server=http.createServer((req,res)=>{
    const chunks=[];req.on('data',c=>chunks.push(c));
    req.on('end',()=>{
      const call={method:req.method,path:req.url,body:Buffer.concat(chunks).toString('utf8')};
      calls.push(call);handler(call,res);
    });
  });
  server.listen(0,'127.0.0.1');await once(server,'listening');
  const port=server.address().port;
  assert.ok(port>=32768&&port!==11434);
  const origin='http://127.0.0.1:'+port;
  const dir=mkdtempSync(join(tmpdir(),'axis-inference-runner-fixture-'));
  const path=join(dir,'fixture.sqlite');
  function open(){
    db=new DatabaseSync(path);
    db.exec('PRAGMA synchronous=FULL; PRAGMA journal_mode=WAL; PRAGMA busy_timeout=1000;');
  }
  const authorize=(ctx,intent)=>{
    intents.push(intent);
    return ctx===owner&&intent.journalId===JOURNAL&&intent.binding.scope.actorId==='actor'&&
      intent.binding.scope.projectId==='project'&&intent.binding.scope.sessionId==='session'&&
      allowed(intent)===true;
  };
  const isCurrent=()=>current;
  function config(){return {fixtureOnly:true,db,journalId:JOURNAL,origin,modelDigest:DIGEST,timeoutMs,authorize,isCurrent};}
  function rebuild(){runner=createInferenceFixtureRunner(config());}
  open();db.exec('PRAGMA user_version=2; CREATE TABLE axis_metadata(key TEXT PRIMARY KEY,value TEXT NOT NULL)');
  db.prepare('INSERT INTO axis_metadata VALUES(?,?)').run('journal_id',JOURNAL);
  rebuild();
  t.after(async()=>{
    for(const h of handles){try{h.cancel(owner);}catch{}}
    server.closeAllConnections();await new Promise(resolve=>server.close(resolve));
    await Promise.allSettled(handles.map(h=>h.result));
    db.close();rmSync(dir,{recursive:true,force:true});
  });
  return {calls,intents,config,
    get db(){return db;},get runner(){return runner;},
    start(raw,ctx=owner){const h=runner.start(ctx,raw);handles.push(h);return h;},
    handler(fn){handler=fn;},setCurrent(v){current=v;},allow(fn){allowed=fn;},
    reopen(){db.close();open();rebuild();return runner;},
  };
}
const posts=f=>f.calls.filter(c=>c.method==='POST');
const paths=f=>f.calls.map(c=>c.method+' '+c.path);
async function waitFor(check,ms=1000){
  const until=Date.now()+ms;
  do{if(check())return;await delay(5);}while(Date.now()<until);
  throw Error('fixture deadline');
}
function assertUnpublished(result,confirmed=true){
  assert.equal(result.state,'unknown');assert.equal(result.receiptConfirmed,confirmed);
  assert.equal(result.outputDigest,null);assert.equal(Object.hasOwn(result,'content'),false);
  assert.equal(Object.hasOwn(result,'truncated'),false);
}

test('exact UTF-8 binding, synchronous authority and durable claim precede fake GET/POST; result only after receipt',async t=>{
  const f=await fixture(t),raw=request(),text=raw.text,b=structuredClone(raw.binding);
  const observed=[];
  f.handler((call,res)=>{
    observed.push(f.db.prepare('SELECT state FROM axis_inference_executions WHERE request_id=?').get(b.requestId)?.state);
    normal(call,res);
  });
  const handle=f.start(raw);
  // Before yielding control, claim committed and internal adapter authorized.
  assert.equal(f.runner.inspect(owner,b).state,'dispatch_committed');
  assert.deepEqual(f.intents.slice(0,3).map(i=>i.operation),['prepare-inference','commit-inference-dispatch','consume-inference-dispatch']);
  raw.text='mutated';raw.binding.scope.projectId='mutated';
  const result=await handle.result;
  assert.deepEqual(result,{state:'completed',reason:'stop',outputDigest:createHash('sha256').update('Synthetic response.').digest('hex'),
    receiptConfirmed:true,content:'Synthetic response.',truncated:false});
  assert.deepEqual(paths(f),['GET /api/tags','POST /api/chat','GET /api/tags']);
  assert.deepEqual(observed,['dispatch_committed','dispatch_committed','dispatch_committed']);
  assert.deepEqual(JSON.parse(posts(f)[0].body).messages,[{role:'user',content:text}]);
  assert.equal(f.runner.inspect(owner,b).state,'completed');
  assert.equal(f.db.prepare('SELECT input_digest FROM axis_inference_executions WHERE request_id=?').get(b.requestId).input_digest,b.inputDigest);
  f.reopen();
  const receipt=f.runner.inspect(owner,b);
  assert.deepEqual(receipt,{state:'completed',reason:'stop',outputDigest:result.outputDigest});
  assert.throws(()=>f.start({binding:b,text}),code('binding_unavailable'));
  assert.throws(()=>f.start(request('r2','a1')),code('binding_unavailable'));
  assert.equal(posts(f).length,1);
});

test('scope, model, exact digest and text mismatches, extra fields, wrong authorization denied without socket',async t=>{
  const f=await fixture(t),b=request();
  assert.notEqual(digestFixtureInferenceInput('é'),digestFixtureInferenceInput('e\u0301'));
  assert.throws(()=>f.start(b,other),code('denied'));
  assert.throws(()=>f.start({...b,text:b.text.trim()}),code('invalid_fixture_binding'));
  assert.throws(()=>f.start({...b,binding:{...b.binding,inputDigest:'c'.repeat(64)}}),code('invalid_fixture_binding'));
  assert.throws(()=>f.start({...b,binding:{...b.binding,model:{...b.binding.model,digest:'c'.repeat(64)}}}),code('invalid_fixture_binding'));
  assert.throws(()=>f.start({...b,binding:{...b.binding,scope:{...b.binding.scope,engineId:'ollama-local-fixture'}}}),code('invalid_fixture_binding'));
  assert.throws(()=>f.start({...b,binding:{...b.binding,scope:{...b.binding.scope,projectId:'foreign'}}}),code('denied'));
  assert.throws(()=>f.start({...b,endpoint:f.config().origin}),code('invalid_fixture_binding'));
  assert.throws(()=>createInferenceFixtureRunner({...f.config(),origin:'http://127.0.0.1:11434'}),code('invalid_fixture_configuration'));
  assert.throws(()=>createInferenceFixtureRunner({...f.config(),fixtureOnly:false}),code('invalid_fixture_configuration'));
  assert.deepEqual(f.calls,[]);
  assert.equal(f.db.prepare('SELECT count(*) n FROM axis_inference_executions').get().n,0);
  f.allow(i=>i.operation!=='consume-inference-dispatch');
  assert.throws(()=>f.start(b),code('denied'));
  assert.deepEqual(f.calls,[]);
  f.allow(()=>true);f.reopen();
  assert.equal(f.runner.inspect(owner,b.binding).state,'unknown');
  assert.throws(()=>f.start(b),code('binding_unavailable'));
});

test('explicit cancel during POST commits unknown before best-effort stop; late reply cannot publish or retry',async t=>{
  const f=await fixture(t),raw=request();let held;
  f.handler((call,res)=>{if(call.method==='POST')held=res;else normal(call,res);});
  const h=f.start(raw);
  await waitFor(()=>held);
  assert.throws(()=>h.cancel(other),code('denied'));
  assert.throws(()=>f.start(request('r2','a2')),code('fixture_busy'));
  const cancelled=h.cancel(owner);
  assert.deepEqual(cancelled,{state:'unknown',reason:'cancel_requested',outputDigest:null});
  assert.equal(f.runner.inspect(owner,raw.binding).state,'unknown');
  if(!held.destroyed)send(held,reply('Late text must not publish'));
  const result=await h.result;assertUnpublished(result);
  assert.equal(result.reason,'cancel_requested');
  assert.throws(()=>f.start(raw),code('binding_unavailable'));
  f.reopen();assert.throws(()=>f.start(raw),code('binding_unavailable'));
  assert.equal(posts(f).length,1);
});

test('deadline after POST and malformed response each commit unknown; no replay on restart',async t=>{
  const f=await fixture(t,{timeoutMs:100}),r1=request();
  f.handler((call,res)=>{if(call.method!=='POST')normal(call,res);});
  const h=f.start(r1);
  const result=await h.result;assertUnpublished(result);
  assert.equal(posts(f).length,1);
  f.reopen();assert.throws(()=>f.start(r1),code('binding_unavailable'));
  const r2=request('r2','a2');
  f.handler((call,res)=>{if(call.method==='POST')send(res,{...reply(),message:{role:'assistant',content:'withhold',tool_calls:[]}});else normal(call,res);});
  assertUnpublished(await f.start(r2).result);
  assert.equal(f.runner.inspect(owner,r2.binding).state,'unknown');
  assert.equal(posts(f).length,2);
  f.reopen();assert.throws(()=>f.start(r2),code('binding_unavailable'));
});

test('preflight digest drift and scope revocation withhold output; durable boundary conservatively unknown even when no POST',async t=>{
  const f=await fixture(t),r1=request();
  f.handler((call,res)=>send(res,{models:[{...catalogue().models[0],digest:'c'.repeat(64)}]}));
  assertUnpublished(await f.start(r1).result);assert.equal(posts(f).length,0);
  assert.equal(f.runner.inspect(owner,r1.binding).state,'unknown');
  const r2=request('r2','a2');let held;
  f.handler((call,res)=>{if(call.method==='POST')held=res;else normal(call,res);});
  const h=f.start(r2);await waitFor(()=>held);
  f.setCurrent(false);send(held,reply('Must be withheld after revoke'));
  assertUnpublished(await h.result);
  f.setCurrent(true);
  assert.equal(f.runner.inspect(owner,r2.binding).state,'unknown');
  assert.equal(posts(f).length,1);
});

test('lost ledger ownership mid-flight withholds even valid result; reopened ledger unknown and no automatic resend',async t=>{
  const f=await fixture(t),raw=request();let held;
  f.handler((call,res)=>{if(call.method==='POST')held=res;else normal(call,res);});
  const h=f.start(raw);await waitFor(()=>held);
  f.reopen();
  assert.equal(f.runner.inspect(owner,raw.binding).state,'unknown');
  send(held,reply('Valid response but receipt cannot commit'));
  assertUnpublished(await h.result,false);
  assert.throws(()=>f.start(raw),code('binding_unavailable'));
  assert.equal(posts(f).length,1);
});

test('length stop explicitly retained; postflight digest drift and settlement denial never publish generated text',async t=>{
  const f=await fixture(t),r1=request();
  f.handler((call,res)=>send(res,call.method==='POST'?reply('Truncated synthetic reply','length'):catalogue()));
  const r=await f.start(r1).result;
  assert.equal(r.state,'completed');assert.equal(r.reason,'length');assert.equal(r.truncated,true);
  assert.equal(f.runner.inspect(owner,r1.binding).reason,'length');
  let n=0;
  f.handler((call,res)=>{
    if(call.method==='POST')return send(res,reply('Postflight drift text'));
    n++;
    return send(res,n===1?catalogue():{models:[{...catalogue().models[0],digest:'c'.repeat(64)}]});
  });
  const r2=request('r2','a2');
  assertUnpublished(await f.start(r2).result);
  f.handler(normal);
  f.allow(i=>i.operation!=='settle-inference');
  const r3=request('r3','a3');
  assertUnpublished(await f.start(r3).result,false);
  assert.equal(f.runner.inspect(owner,r3.binding).state,'dispatch_committed');
  f.allow(()=>true);f.reopen();
  assert.equal(f.runner.inspect(owner,r3.binding).state,'unknown');
  assert.throws(()=>f.start(r3),code('binding_unavailable'));
  assert.equal(posts(f).length,3);
});
