import assert from 'node:assert/strict';
import test from 'node:test';
import http from 'node:http';
import {once} from 'node:events';
import {setTimeout as delay} from 'node:timers/promises';
import {
  createOllamaLocalFixtureAdapter, OllamaFixtureError,
} from '../services/host/ollama_local_fixture_adapter.mjs';

const MODEL='qwen2.5-coder:7b';
const DIGEST='a'.repeat(64); // synthetic; not the user's local catalogue digest
const owner=Object.freeze({}), outsider=Object.freeze({});
const code=expected=>e=>e instanceof OllamaFixtureError&&e.code===expected;
const request=(requestId,text='Synthetic fixture prompt.')=>({
  requestId,
  scope:{actorId:'fixture-actor',engineId:'ollama-local-fixture',projectId:'fixture-project',sessionId:'fixture-session'},
  input:{modelId:MODEL,digest:DIGEST,text},
});
const installed=()=>({
  name:MODEL,model:MODEL,digest:DIGEST,size:1000000,
  modified_at:'2026-01-01T00:00:00Z',
  details:{parent_model:'',format:'gguf',family:'qwen2',families:['qwen2'],
    parameter_size:'7B',quantization_level:'Q4_K_M'}
});
const catalogue=()=>({models:[installed()]});
const response=(content='Synthetic fixture reply.',reason='stop')=>({
  model:MODEL,created_at:'2026-01-01T00:00:00Z',message:{role:'assistant',content},
  done:true,done_reason:reason,total_duration:123,load_duration:0,prompt_eval_count:6,eval_count:9,
});
function send(res,value,status=200,headers={}){
  const raw=JSON.stringify(value);
  res.writeHead(status,{'content-type':'application/json','content-length':Buffer.byteLength(raw),...headers});
  res.end(raw);
}
async function fake(t,initial){
  const calls=[],timers=new Set();
  let handler=initial??((call,res)=>send(res,call.path==='/api/tags'?catalogue():response()));
  const server=http.createServer((req,res)=>{
    const chunks=[];req.on('data',c=>chunks.push(c));
    req.on('end',()=>{
      const body=Buffer.concat(chunks).toString('utf8');
      const call={method:req.method,path:req.url,headers:req.headers,raw:body};
      calls.push(call);
      handler(call,res,callback=>{
        const timer=setTimeout(()=>{timers.delete(timer);if(!res.destroyed)callback();},180);
        timers.add(timer);
      });
    });
  });
  // NEVER bind or invoke the real 11434 Ollama endpoint.
  server.listen(0,'127.0.0.1');await once(server,'listening');
  const port=server.address().port;
  assert.ok(port>=32768&&port<=65535&&port!==11434);
  t.after(async()=>{
    for(const timer of timers)clearTimeout(timer);
    server.closeAllConnections();
    await new Promise(resolve=>server.close(resolve));
  });
  return {calls,origin:'http://127.0.0.1:'+port,setHandler(fn){handler=fn;}};
}
function make(t,server,overrides={}){
  const authority=[],handles=[];let allowed=true;
  const config={
    fixtureOnly:true,origin:server.origin,model:{id:MODEL,digest:DIGEST},timeoutMs:500,
    authorizeOnce(ctx,intent){
      authority.push(intent);
      return ctx===owner&&intent.request.scope.actorId==='fixture-actor'&&
        intent.request.scope.projectId==='fixture-project'&&intent.request.scope.sessionId==='fixture-session';
    },
    isCurrent(ctx,intent){return ctx===owner&&allowed;},
    ...overrides
  };
  const adapter=createOllamaLocalFixtureAdapter(config);
  const start=(raw,ctx=owner)=>{
    const h=adapter.start(ctx,raw);handles.push(h);return h;
  };
  t.after(async()=>{
    for(const h of handles){try{h.cancel(owner);}catch{}}
    await Promise.all(handles.map(h=>h.result));
  });
  return {adapter,start,authority,config,revoke(){allowed=false;}};
}
const paths=server=>server.calls.map(c=>c.method+' '+c.path);
const posts=server=>server.calls.filter(c=>c.method==='POST');
async function waitFor(check,ms=1000){
  const until=Date.now()+ms;
  do{if(check())return;await delay(10);}while(Date.now()<until);
  throw Error('fake server condition deadline');
}
function noReplay(f,raw){
  assert.throws(()=>f.start(raw),code('request_already_attempted'));
  assert.throws(()=>f.start({...raw,input:{...raw.input,text:'Another fixture text'}}),code('request_already_attempted'));
}

test('exact local model and immutable one-shot request; successful pre/post catalogue checks and text response',async t=>{
  const s=await fake(t),f=make(t,s),raw=request('success');
  const h=f.start(raw);
  raw.input.text='Changed after approval';raw.scope.projectId='changed';
  const result=await h.result;
  assert.equal(result.status,'completed');
  assert.equal(result.observedDigest,DIGEST);
  assert.equal(result.catalogueEvidence,'before-and-after-only');
  assert.equal(result.content,'Synthetic fixture reply.');
  assert.equal(result.truncated,false);
  assert.deepEqual(paths(s),['GET /api/tags','POST /api/chat','GET /api/tags']);
  assert.deepEqual(JSON.parse(posts(s)[0].raw),{
    model:MODEL,messages:[{role:'user',content:'Synthetic fixture prompt.'}],
    stream:false,options:{num_ctx:2048,num_predict:128,temperature:0},keep_alive:0
  });
  for(const call of s.calls){
    assert.equal(call.headers.authorization,undefined);
    assert.equal(call.headers['proxy-authorization'],undefined);
    assert.equal(call.headers.cookie,undefined);
    assert.equal(call.headers.host,s.origin.slice(7));
  }
  const intent=f.authority[0];
  assert.equal(intent.operation,'dispatch-ollama-fixture-once');
  assert.equal(intent.approved.origin,s.origin);
  assert.equal(intent.request.input.text,'Synthetic fixture prompt.');
  assert.ok(Object.isFrozen(intent)&&Object.isFrozen(intent.approved)&&Object.isFrozen(intent.request.scope));
  assert.equal(h.snapshot(),result);
  assert.equal(h.cancel(owner),false);
  noReplay(f,request('success'));
  assert.equal(posts(s).length,1);
});

test('no default/live endpoint, cloud suffix, alias, DNS, arbitrary endpoint/header or provider configuration',async t=>{
  const s=await fake(t),f=make(t,s);
  assert.throws(()=>createOllamaLocalFixtureAdapter(),code('invalid_fixture_configuration'));
  for(const origin of [
    'http://127.0.0.1:11434','http://localhost:40000','https://127.0.0.1:40000',
    'http://[::1]:40000','http://127.1:40000','http://127.0.0.1:040000',
    'http://127.0.0.1:40000/','http://127.0.0.1:40000?api=chat',
    'http://example.invalid:40000','http://u@127.0.0.1:40000',
  ])assert.throws(()=>createOllamaLocalFixtureAdapter({...f.config,origin}),code('invalid_fixture_configuration'));
  for(const id of ['qwen2.5-coder','qwen2.5-coder:latest','qwen2.5-coder:7b-cloud','qwen2.5-coder:cloud','library/qwen2.5-coder:7b'])
    assert.throws(()=>createOllamaLocalFixtureAdapter({...f.config,model:{id,digest:DIGEST}}),code('invalid_fixture_configuration'));
  assert.throws(()=>createOllamaLocalFixtureAdapter({...f.config,fixtureOnly:false}),code('invalid_fixture_configuration'));
  assert.throws(()=>createOllamaLocalFixtureAdapter({...f.config,apiKey:'synthetic'}),code('invalid_fixture_configuration'));
  assert.throws(()=>createOllamaLocalFixtureAdapter({...f.config,proxy:s.origin}),code('invalid_fixture_configuration'));
  assert.deepEqual(s.calls,[]);
});

test('authority required before any GET/POST; no tools, suffix, history, endpoint, prompt overflow or foreign scope',async t=>{
  const s=await fake(t),f=make(t,s),base=request('x');
  assert.throws(()=>f.start(base,{role:'admin',id:'host-admin'}),code('fixture_authority_required'));
  assert.throws(()=>f.start({...base,scope:{...base.scope,projectId:'foreign'}}),code('fixture_authority_required'));
  for(const invalid of [
    {...base,endpoint:s.origin},{...base,tools:[]},{...base,headers:{}},
    {...base,input:{...base.input,suffix:'suffix'}},
    {...base,input:{...base.input,tools:[]}},
    {...base,input:{...base.input,messages:[]}},
    {...base,input:{...base.input,options:{num_predict:999999}}},
    {...base,input:{...base.input,modelId:MODEL+'-cloud'}},
    {...base,input:{...base.input,digest:'b'.repeat(64)}},
    request('x','\u0000'),request('x','a'.repeat(1025)),request('x','\ud800'),
    {...base,scope:{...base.scope,engineId:'real-engine'}},
    {...base,get input(){throw Error('getter must not run');}},
  ])assert.throws(()=>f.start(invalid),code('invalid_fixture_request'));
  const asynchronous=make(t,s,{authorizeOnce:async()=>true});
  assert.throws(()=>asynchronous.start(base),code('fixture_authority_required'));
  assert.deepEqual(s.calls,[]);
  // Denied IDs were not accepted. This explicit fresh approval may run.
  assert.equal((await f.start(base).result).status,'completed');
});

test('catalogue absent, duplicate, mismatched alias/digest, cloud metadata, nonlocal format and duplicate JSON keys deny POST',async t=>{
  const s=await fake(t),f=make(t,s);
  const cases=[
    {models:[]},
    {models:[installed(),installed()]},
    {models:[{...installed(),model:'different'}]},
    {models:[{...installed(),digest:'b'.repeat(64)}]},
    {models:[{...installed(),remote_host:'synthetic-cloud.invalid'}]},
    {models:[{...installed(),size:0}]},
    {models:[{...installed(),details:{...installed().details,format:'cloud'}}]},
    {models:[{...installed(),details:{...installed().details,parent_model:'x'}}]},
  ];
  for(let i=0;i<cases.length;i++){
    s.setHandler((call,res)=>send(res,cases[i]));
    const raw=request('tags-'+i),r=await f.start(raw).result;
    assert.equal(r.status,'not_dispatched');assert.equal(r.dispatched,false);
    assert.equal(Object.hasOwn(r,'content'),false);noReplay(f,raw);
  }
  // Duplicate *decoded* digest key, including escaped spelling.
  const ambiguous=JSON.stringify(catalogue()).replace('"digest":','"dig\\u0065st":"'+DIGEST+'","digest":');
  s.setHandler((call,res)=>{res.writeHead(200,{'content-type':'application/json'});res.end(ambiguous);});
  const duplicate=await f.start(request('duplicate-json')).result;
  assert.equal(duplicate.status,'not_dispatched');assert.equal(duplicate.reason,'invalid_json');
  assert.equal(posts(s).length,0);
});

test('invalid/malformed/oversized/cloud-ish chat replies are UNKNOWN, no partial/tool output, no replay',async t=>{
  const s=await fake(t),f=make(t,s);
  const cases=[
    {...response(),done:false},
    {...response(),model:MODEL+'-cloud'},
    {...response(),message:{role:'tool',content:'inert'}},
    {...response(),message:{...response().message,tool_calls:[]}},
    {...response(),message:{...response().message,function_call:{}}},
    {...response(),message:{...response().message,thinking:'synthetic'}},
    {...response(),message:{...response().message,images:[]}},
    {...response(),message:{role:'assistant',content:'a'.repeat(8193)}},
    {...response(),eval_count:129},
    {...response(),remote_model:'synthetic-cloud'},
    {...response(),done_reason:'error'},
  ];
  for(let i=0;i<cases.length;i++){
    s.setHandler((call,res)=>send(res,call.path==='/api/tags'?catalogue():cases[i]));
    const raw=request('bad-chat-'+i),r=await f.start(raw).result;
    assert.equal(r.status,'unknown');assert.equal(r.dispatched,true);
    assert.equal(r.reason,'invalid_chat_reply');assert.equal(Object.hasOwn(r,'content'),false);
    noReplay(f,raw);
  }
  s.setHandler((call,res)=>{
    if(call.path==='/api/tags'){send(res,catalogue());return;}
    res.writeHead(200,{'content-type':'application/json'});res.end('x'.repeat(32769));
  });
  const oversized=await f.start(request('huge')).result;
  assert.equal(oversized.status,'unknown');assert.equal(oversized.reason,'response_too_large');
  assert.equal(posts(s).length,cases.length+1);
});

test('GET and POST redirects never follow; proxy environment/global agent cannot route fixed direct loopback',async t=>{
  const target=await fake(t),s=await fake(t),f=make(t,s);
  s.setHandler((call,res)=>send(res,{},302,{location:target.origin+'/api/chat'}));
  const denied=await f.start(request('get-redirect')).result;
  assert.equal(denied.status,'not_dispatched');assert.equal(denied.reason,'redirect_refused');
  s.setHandler((call,res)=>call.path==='/api/tags'?send(res,catalogue()):send(res,{},307,{location:target.origin+'/api/chat'}));
  const unknown=await f.start(request('post-redirect')).result;
  assert.equal(unknown.status,'unknown');assert.equal(unknown.reason,'redirect_refused');
  const keys=['HTTP_PROXY','http_proxy','HTTPS_PROXY','https_proxy','ALL_PROXY','all_proxy','NO_PROXY','no_proxy'];
  const saved=Object.fromEntries(keys.map(k=>[k,process.env[k]]));
  const priorAgent=http.globalAgent;
  const poison=new http.Agent();
  poison.createConnection=()=>{throw Error('global agent must not be used');};
  try{
    for(const k of keys){if(k.toLowerCase()==='no_proxy')delete process.env[k];else process.env[k]=target.origin;}
    http.globalAgent=poison;
    s.setHandler((call,res)=>send(res,call.path==='/api/tags'?catalogue():response()));
    assert.equal((await f.start(request('direct')).result).status,'completed');
  }finally{
    http.globalAgent=priorAgent;poison.destroy();
    for(const k of keys){if(saved[k]===undefined)delete process.env[k];else process.env[k]=saved[k];}
  }
  assert.deepEqual(target.calls,[]);
});

test('postflight model drift or revoked authority withhold response; revoke before dispatch sends no POST',async t=>{
  const s=await fake(t),f=make(t,s);
  let tags=0;
  s.setHandler((call,res)=>send(res,call.path==='/api/chat'?response():++tags===1?catalogue():{models:[{...installed(),digest:'b'.repeat(64)}]}));
  const drift=await f.start(request('drift')).result;
  assert.equal(drift.status,'unknown');assert.equal(drift.reason,'model_not_current');
  assert.equal(Object.hasOwn(drift,'content'),false);
  assert.deepEqual(paths(s),['GET /api/tags','POST /api/chat','GET /api/tags']);
  const before=make(t,s);
  s.setHandler((call,res)=>{before.revoke();send(res,catalogue());});
  let count=posts(s).length;
  const pre=await before.start(request('pre-revoke')).result;
  assert.equal(pre.status,'not_dispatched');assert.equal(pre.reason,'scope_changed');
  assert.equal(posts(s).length,count);
  const after=make(t,s);
  s.setHandler((call,res)=>{
    if(call.path==='/api/tags')send(res,catalogue());
    else{after.revoke();send(res,response());}
  });
  const post=await after.start(request('post-revoke')).result;
  assert.equal(post.status,'unknown');assert.equal(post.reason,'scope_changed');
  assert.equal(Object.hasOwn(post,'content'),false);
});

test('lost reply and deadline after POST are UNKNOWN, never resend; completed length stop explicitly truncated',async t=>{
  const s=await fake(t),f=make(t,s,{timeoutMs:130});
  s.setHandler((call,res)=>{if(call.path==='/api/tags')send(res,catalogue());else res.destroy();});
  const lostRaw=request('lost'),lost=await f.start(lostRaw).result;
  assert.equal(lost.status,'unknown');assert.equal(lost.reason,'transport_error');noReplay(f,lostRaw);
  s.setHandler((call,res)=>{if(call.path==='/api/tags')send(res,catalogue());});
  const lateRaw=request('deadline'),late=await f.start(lateRaw).result;
  assert.equal(late.status,'unknown');assert.equal(late.reason,'deadline');noReplay(f,lateRaw);
  assert.equal(posts(s).length,2);
  s.setHandler((call,res)=>send(res,call.path==='/api/tags'?catalogue():response('bounded output','length')));
  const bounded=await f.start(request('bounded')).result;
  assert.equal(bounded.status,'completed');assert.equal(bounded.truncated,true);
});

test('explicit cancellation before/after POST and single flight; late provider reply cannot resurrect terminal',async t=>{
  const s=await fake(t),f=make(t,s);
  s.setHandler((call,res,later)=>later(()=>send(res,catalogue())));
  const p=f.start(request('pre-cancel'));
  await waitFor(()=>s.calls.length===1);
  assert.throws(()=>p.cancel(outsider),code('fixture_authority_required'));
  assert.throws(()=>f.start(request('busy')),code('fixture_busy'));
  assert.equal(p.cancel(owner),true);assert.equal(p.cancel(owner),false);
  const pre=await p.result;
  assert.equal(pre.status,'not_dispatched');assert.equal(pre.reason,'cancelled');
  assert.equal(posts(s).length,0);noReplay(f,request('pre-cancel'));
  s.setHandler((call,res,later)=>call.path==='/api/tags'?send(res,catalogue()):later(()=>send(res,response())));
  const h=f.start(request('post-cancel'));
  await waitFor(()=>posts(s).length===1);
  assert.equal(h.snapshot().dispatched,true);assert.equal(h.cancel(owner),true);
  const post=await h.result;
  assert.equal(post.status,'unknown');assert.equal(post.reason,'cancelled');
  await delay(220);
  assert.equal(h.snapshot(),post);assert.equal(Object.hasOwn(post,'content'),false);
  noReplay(f,request('post-cancel'));assert.equal(posts(s).length,1);
  s.setHandler((call,res)=>send(res,call.path==='/api/tags'?catalogue():response()));
  assert.equal((await f.start(request('busy')).result).status,'completed');
});

test('strict transport framing, UTF-8 and duplicate reply fields; preflight bounds deny POST, post-dispatch malformed replies unknown',async t=>{
  const s=await fake(t),f=make(t,s);
  s.setHandler((call,res)=>{
    res.writeHead(200,{'content-type':'application/json'});
    res.end('x'.repeat(64*1024+1));
  });
  const bigTags=await f.start(request('tags-too-large')).result;
  assert.equal(bigTags.status,'not_dispatched');assert.equal(bigTags.reason,'response_too_large');
  assert.equal(posts(s).length,0);
  const cases=[
    res=>{res.writeHead(200,{'content-type':'application/x-ndjson'});res.end(JSON.stringify(response()));},
    res=>{res.writeHead(200,{'content-type':'application/json','content-encoding':'gzip'});res.end(JSON.stringify(response()));},
    res=>{res.writeHead(200,{'content-type':'application/json'});res.end(Buffer.from([0xff,0xfe]));},
    res=>{res.writeHead(200,{'content-type':'application/json'});res.end(JSON.stringify(response()).replace('"done":','"d\\u006fne":true,"done":'));},
    res=>{res.writeHead(200,{'content-type':'application/json','content-length':100000});res.end('');},
  ];
  for(let i=0;i<cases.length;i++){
    s.setHandler((call,res)=>call.path==='/api/tags'?send(res,catalogue()):cases[i](res));
    const raw=request('framing-'+i),r=await f.start(raw).result;
    assert.equal(r.status,'unknown');
    assert.equal(Object.hasOwn(r,'content'),false);
    assert.ok(['invalid_http_reply','invalid_json'].includes(r.reason),r.reason);
    noReplay(f,raw);
  }
  assert.equal(posts(s).length,cases.length);
});

test('catalogue timeout before dispatch and failed postflight never produce unverified output',async t=>{
  const s=await fake(t),f=make(t,s,{timeoutMs:130});
  s.setHandler(()=>{});
  const preRaw=request('pre-timeout'),pre=await f.start(preRaw).result;
  assert.equal(pre.status,'not_dispatched');assert.equal(pre.reason,'deadline');
  assert.equal(posts(s).length,0);noReplay(f,preRaw);
  let tags=0;
  s.setHandler((call,res)=>{
    if(call.path==='/api/chat')send(res,response());
    else if(++tags===1)send(res,catalogue());
    else send(res,{error:'synthetic failure'},503);
  });
  const afterRaw=request('postflight-error'),after=await f.start(afterRaw).result;
  assert.equal(after.status,'unknown');assert.equal(after.reason,'invalid_http_reply');
  assert.equal(Object.hasOwn(after,'content'),false);noReplay(f,afterRaw);
  assert.equal(posts(s).length,1);
});
