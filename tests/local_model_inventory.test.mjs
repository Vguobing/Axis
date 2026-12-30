import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import {once} from 'node:events';
import {setTimeout as delay} from 'node:timers/promises';
import {createLocalModelInventory,LocalModelInventoryError} from '../services/host/local_model_inventory.mjs';

const owner=Object.freeze({}),outsider=Object.freeze({});
const code=c=>e=>e instanceof LocalModelInventoryError&&e.code===c;
const row=(name='qwen2.5-coder:7b',overrides={})=>({name,model:name,digest:'a'.repeat(64),size:4680000000,
  modified_at:'2026-12-01T00:00:00Z',details:{format:'gguf',parent_model:'',family:'qwen2',families:['qwen2'],
    parameter_size:'7B',quantization_level:'Q4_K_M'},...overrides});
const usage={status:'unknown',used:null,remaining:null,limit:null,resetAt:null};
function send(res,value,status=200,headers={}){
  const raw=JSON.stringify(value);
  res.writeHead(status,{'content-type':'application/json','content-length':Buffer.byteLength(raw),...headers});
  res.end(raw);
}
async function fixture(t,{timeoutMs=300,ttlMs=1000}={}){
  const calls=[],intents=[];let at=1_800_000_000_000,current=true,authority=()=>true;
  let handler=(call,res)=>send(res,{models:[row()]});
  const server=http.createServer((req,res)=>{
    const chunks=[];req.on('data',c=>chunks.push(c));req.on('end',()=>{
      const call={method:req.method,path:req.url,headers:req.headers,body:Buffer.concat(chunks).toString('utf8')};
      calls.push(call);handler(call,res);
    });
  });
  server.listen(0,'127.0.0.1');await once(server,'listening');
  const port=server.address().port;assert.ok(port>=32768&&port<=65535&&port!==11434);
  const origin='http://127.0.0.1:'+port;
  const options={profile:'fixture-loopback',origin,timeoutMs,ttlMs,clock:()=>at,
    authorizeLocal(ctx,intent){intents.push(intent);return ctx===owner&&authority(intent);},
    isCurrent(){return current;}};
  const inventory=createLocalModelInventory(options);
  t.after(async()=>{server.closeAllConnections();await new Promise(resolve=>server.close(resolve));});
  return {calls,intents,inventory,options,get at(){return at;},advance(n){at+=n;},setClock(v){at=v;},
    setCurrent(v){current=v;},allow(fn){authority=fn;},handler(fn){handler=fn;}};
}
function assertNoQuota(value){
  assert.deepEqual(value.usage,usage);
  assert.deepEqual(value.account,{status:'unknown',id:null,loginStatus:null});
  assert.deepEqual(value.billing,{status:'unknown',currency:null,cost:null});
  assert.equal(value.executionStatus,'not_tested');assert.equal(value.authorizationStatus,'not_assessed');
}
async function waitFor(check,ms=1000){
  const until=Date.now()+ms;
  do{if(check())return;await delay(5);}while(Date.now()<until);
  throw Error('fixture deadline');
}

test('construction and inspect never dial; explicit owner refresh sends exactly one fixed GET and returns observed local candidates, not quota',async t=>{
  const f=await fixture(t);
  const local=f.inventory.inspect(owner);
  assert.equal(local.state,'unknown');assert.equal(local.observedAt,null);assert.equal(local.models,null);
  assert.equal(local.localCandidateCount,null);assertNoQuota(local);assert.deepEqual(f.calls,[]);
  assert.throws(()=>f.inventory.inspect(outsider),code('inventory_authority_required'));
  await assert.rejects(f.inventory.refresh(outsider),code('inventory_authority_required'));
  assert.deepEqual(f.calls,[]);
  f.handler((call,res)=>send(res,{models:[row('zeta:latest'),row()]}));
  const result=await f.inventory.refresh(owner);
  assert.equal(result.state,'fresh');assert.equal(result.observedAt,f.at);assert.equal(result.source,'ollama_loopback_tags');
  assert.equal(result.sourceProfile,'fixture-loopback');assert.equal(result.modelLocality,'catalogue_evidence_only');
  assert.equal(result.localCandidateCount,2);assert.equal(result.listedRowCount,2);
  assert.deepEqual(result.models.map(m=>m.canonicalId),['qwen2.5-coder:7b','zeta:latest']);
  for(const m of result.models){
    assert.equal(m.modelDigest,'a'.repeat(64));assert.equal(m.sizeBytes,4680000000);
    assert.equal(m.evidence,'positive_size_gguf_catalogue_entry');assertNoQuota(m);
  }
  assertNoQuota(result);assert.ok(Object.isFrozen(result.models)&&Object.isFrozen(result.models[0]));
  assert.deepEqual(f.calls.map(c=>[c.method,c.path,c.body]),[['GET','/api/tags','']]);
  assert.equal(f.calls[0].headers.authorization,undefined);assert.equal(f.calls[0].headers.cookie,undefined);
  assert.equal(f.calls[0].headers['proxy-authorization'],undefined);
  assert.equal(f.intents.at(-1).target.method,'GET');assert.equal(f.intents.at(-1).target.path,'/api/tags');
  f.inventory.inspect(owner);await delay(30);assert.equal(f.calls.length,1);
});

test('real-profile contract is fixed 11434 GET only and unauthorized refresh does not invoke it; no public/alternate path config',async t=>{
  const f=await fixture(t);
  const deny={profile:'local-ollama',authorizeLocal:()=>false,isCurrent:()=>true};
  const real=createLocalModelInventory(deny);
  await assert.rejects(real.refresh(owner),code('inventory_authority_required'));
  // Read target metadata with no I/O; even real profile inspect is inert.
  let target;
  const reader=createLocalModelInventory({...deny,authorizeLocal:(ctx,i)=>{target=i.target;return i.operation==='read-local-model-inventory';}});
  assert.equal(reader.inspect(owner).state,'unknown');
  assert.deepEqual(target,{profile:'local-ollama',source:'ollama_loopback_tags',origin:'http://127.0.0.1:11434',method:'GET',path:'/api/tags'});
  await assert.rejects(reader.refresh(owner),code('inventory_authority_required'));
  for(const options of [
    {...deny,origin:'http://127.0.0.1:11434/api/chat'},{...deny,method:'POST'},{...deny,path:'/api/pull'},
    {...deny,origin:'http://127.0.0.1:11434'},{...deny,token:'x'},{...deny,clock:Date.now},
    {...f.options,origin:'http://127.0.0.1:11434'},{...f.options,origin:'http://localhost:40000'},
    {...f.options,origin:'http://example.invalid:40000'},{...f.options,origin:f.options.origin+'/api/chat'},
    {...f.options,path:'/api/chat'},{...f.options,method:'POST'},{...f.options,proxy:f.options.origin}
  ])assert.throws(()=>createLocalModelInventory(options),code('invalid_inventory_configuration'));
  assert.deepEqual(f.calls,[]);
});

test('cloud/remote names and metadata, ambiguous duplicate names, mismatch, unknown details and zero size never claim local evidence',async t=>{
  const f=await fixture(t);
  const rows=[row(),row('gpt-oss:cloud'),row('tool:1b-cloud'),row('remote:model'),
    row('metadata:latest',{remote_model:'x'}),row('remotehost:latest',{remote_host:null}),
    row('unknown:latest',{details:{format:'gguf',cloud:false}}),
    row('badformat:latest',{details:{format:'cloud'}}),row('familymetadata2:latest',{details:{format:'gguf',family:'cloud'}}),
    row('familymetadata:latest',{details:{format:'gguf',families:['remote']}}),row('zero:latest',{size:0}),
    row('alias:latest',{model:'different:latest'}),row('dupe:latest'),
    row('dupe:latest',{remote_model:'x'}),row('unversioned'),row('https://not-a-model:latest')];
  f.handler((call,res)=>send(res,{models:rows}));
  const result=await f.inventory.refresh(owner);
  assert.equal(result.state,'fresh');assert.equal(result.catalogueCoverage,'partial_unverified_rows');
  assert.equal(result.listedRowCount,rows.length);assert.equal(result.excludedRowCount,rows.length-1);
  assert.deepEqual(result.models.map(m=>m.canonicalId),['qwen2.5-coder:7b']);assertNoQuota(result);
  f.handler((call,res)=>send(res,{models:[]}));
  const empty=await f.inventory.refresh(owner);
  assert.equal(empty.state,'fresh');assert.equal(empty.localCandidateCount,0);assert.deepEqual(empty.models,[]);
  assert.equal(empty.catalogueCoverage,'complete_listed_candidates');assertNoQuota(empty);
});

test('expired, failed and malformed observations retain last exact evidence with stale state; absence remains unknown',async t=>{
  const f=await fixture(t),initial=await f.inventory.refresh(owner);
  f.advance(1000);
  const aged=f.inventory.inspect(owner);
  assert.equal(aged.state,'stale');assert.equal(aged.reason,'expired');assert.equal(aged.observedAt,initial.observedAt);
  assert.deepEqual(aged.models,initial.models);
  f.handler((call,res)=>send(res,{error:'unavailable'},503));
  const bad=await f.inventory.refresh(owner);
  assert.equal(bad.state,'stale');assert.equal(bad.reason,'http_status');assert.equal(bad.observedAt,initial.observedAt);
  assert.deepEqual(bad.models,initial.models);
  f.handler((call,res)=>{const raw='{"models":[{"name":"x:1","name":"x:2"}]}';res.writeHead(200,{'content-type':'application/json'});res.end(raw);});
  const duplicate=await f.inventory.refresh(owner);
  assert.equal(duplicate.state,'stale');assert.equal(duplicate.reason,'invalid_catalogue_json');assert.deepEqual(duplicate.models,initial.models);
  f.handler((call,res)=>send(res,{models:[row('fresh:latest')]}));f.advance(10);
  const fresh=await f.inventory.refresh(owner);
  assert.equal(fresh.state,'fresh');assert.equal(fresh.reason,null);assert.equal(fresh.observedAt,f.at);
  assert.deepEqual(fresh.models.map(m=>m.canonicalId),['fresh:latest']);
  f.setClock(f.at-20);assert.equal(f.inventory.inspect(owner).reason,'clock_unavailable');
  const second=createLocalModelInventory(f.options);
  f.handler((call,res)=>send(res,{models:'not-array'}));
  const unknown=await second.refresh(owner);
  assert.equal(unknown.state,'unknown');assert.equal(unknown.models,null);assert.equal(unknown.localCandidateCount,null);assertNoQuota(unknown);
});

test('redirect and proxy trap cannot be contacted; response framing/content/size/UTF8 and deadline are bounded',async t=>{
  const f=await fixture(t,{timeoutMs:100});
  let trapHits=0;
  const trap=http.createServer((req,res)=>{trapHits++;res.end('trap');});
  trap.listen(0,'127.0.0.1');await once(trap,'listening');
  t.after(async()=>{trap.closeAllConnections();await new Promise(resolve=>trap.close(resolve));});
  const target='http://127.0.0.1:'+trap.address().port+'/api/chat';
  const oldAgent=http.globalAgent;
  const trapAgent=new http.Agent();trapAgent.createConnection=()=>{trapHits++;throw Error('global agent trap');};
  const previous={HTTP_PROXY:process.env.HTTP_PROXY,HTTPS_PROXY:process.env.HTTPS_PROXY,ALL_PROXY:process.env.ALL_PROXY,NO_PROXY:process.env.NO_PROXY};
  try{
    http.globalAgent=trapAgent;
    process.env.HTTP_PROXY=target;process.env.HTTPS_PROXY=target;process.env.ALL_PROXY=target;process.env.NO_PROXY='';
    f.handler((call,res)=>send(res,{},302,{location:target}));
    assert.equal((await f.inventory.refresh(owner)).reason,'redirect_refused');
    f.handler((call,res)=>send(res,{models:[row()]}));
    assert.equal((await f.inventory.refresh(owner)).state,'fresh');
  }finally{http.globalAgent=oldAgent;trapAgent.destroy();for(const [key,value] of Object.entries(previous))if(value===undefined)delete process.env[key];else process.env[key]=value;}
  assert.equal(trapHits,0);
  const failures=[
    [(call,res)=>send(res,{models:[row()]},200,{'content-type':'text/html'}),'invalid_http_framing'],
    [(call,res)=>send(res,{models:[row()]},200,{'content-encoding':'gzip'}),'invalid_http_framing'],
    [(call,res)=>{res.writeHead(200,{'content-type':'application/json'});res.end(Buffer.alloc(129*1024,32));},'response_too_large'],
    [(call,res)=>{res.writeHead(200,{'content-type':'application/json'});res.end(Buffer.from([0xff]));},'invalid_catalogue_json'],
    [(call,res)=>send(res,{models:Array.from({length:129},()=>row())}),'invalid_catalogue'],
    [()=>{},'deadline'],
  ];
  for(const [handler,reason] of failures){
    f.handler(handler);const result=await f.inventory.refresh(owner);
    assert.equal(result.state,'stale');assert.equal(result.reason,reason);assert.equal(result.models[0].canonicalId,'qwen2.5-coder:7b');
    assertNoQuota(result);
  }
  assert.equal(trapHits,0);
  assert.ok(f.calls.every(c=>c.method==='GET'&&c.path==='/api/tags'&&c.body===''));
});

test('single active refresh, exact current permission and rejected native Promise handled without disclosure',async t=>{
  const f=await fixture(t);const initial=await f.inventory.refresh(owner);let held;
  f.handler((call,res)=>{held=res;});
  const pending=f.inventory.refresh(owner);await waitFor(()=>held);
  await assert.rejects(f.inventory.refresh(owner),code('inventory_busy'));
  assert.equal(f.inventory.inspect(owner).refreshing,true);
  f.setCurrent(false);send(held,{models:[row('new:latest')]});
  await assert.rejects(pending,code('inventory_authority_required'));
  assert.throws(()=>f.inventory.inspect(owner),code('inventory_authority_required'));
  f.setCurrent(true);
  const stale=f.inventory.inspect(owner);assert.equal(stale.state,'stale');assert.equal(stale.reason,'authority_changed');
  assert.deepEqual(stale.models,initial.models);
  const before=f.calls.length;
  const asyncAuthority=createLocalModelInventory({...f.options,authorizeLocal:()=>Promise.reject(Error('fixture denial'))});
  await assert.rejects(asyncAuthority.refresh(owner),code('inventory_authority_required'));
  const asyncCurrent=createLocalModelInventory({...f.options,isCurrent:()=>Promise.resolve(true)});
  await assert.rejects(asyncCurrent.refresh(owner),code('inventory_authority_required'));
  await new Promise(resolve=>setImmediate(resolve));assert.equal(f.calls.length,before);
});

test('observed four-row catalogue shape accepts exact bounded ggml metadata, excludes unresolved parent and reports labels only',async t=>{
  const f=await fixture(t);
  const shapes=[
    ['fixture-vision:latest',['completion','vision'],128000,3584,''],
    ['fixture-tools:latest',['completion','tools'],32768,4096,''],
    ['fixture-insert:latest',['completion','tools','insert'],32768,3584,''],
    ['fixture-thinking:latest',['completion','tools','thinking'],40960,4096,'fixture-parent:latest'],
  ];
  const listed=shapes.map(([id,capabilities,context_length,embedding_length,parent_model])=>row(id,{
    capabilities,details:{...row().details,runner:'ggml',context_length,embedding_length,parent_model},
  }));
  f.handler((call,res)=>send(res,{models:listed}));
  const r=await f.inventory.refresh(owner);
  assert.equal(r.state,'fresh');assert.equal(r.listedRowCount,4);assert.equal(r.localCandidateCount,3);
  assert.equal(r.excludedRowCount,1);assert.equal(r.catalogueCoverage,'partial_unverified_rows');
  for(const m of r.models){
    const shape=shapes.find(s=>s[0]===m.canonicalId);
    assert.deepEqual(m.reportedCapabilities,shape[1]);
    assert.equal(m.reportedContextLength,shape[2]);assert.equal(m.reportedEmbeddingLength,shape[3]);
    assert.equal(m.reportedRunner,'ggml');assert.ok(Object.isFrozen(m.reportedCapabilities));
    assertNoQuota(m);
  }
  assert.equal(r.modelLocality,'catalogue_evidence_only');
  assertNoQuota(r);
  assert.equal(f.calls.length,1);assert.equal(f.calls[0].method,'GET');assert.equal(f.calls[0].path,'/api/tags');
});

test('known capability/runner/length extension stays strict against unknown, cloud, duplicate, invalid and excessive values',async t=>{
  const f=await fixture(t);
  const details={...row().details,runner:'ggml',context_length:32768,embedding_length:4096};
  const good=row('known:latest',{capabilities:['completion','tools'],details});
  const invalid=[];
  for(const capabilities of [
    ['completion','cloud'],['completion','remote'],['completion','unknown'],['completion','completion'],
    ['completion',{}],['Completion'],[],null,'completion',
  ])invalid.push({capabilities});
  for(const d of [
    {...details,runner:'cloud'},{...details,runner:'remote'},{...details,runner:'unexpected'},
    {...details,runner:null},{...details,context_length:0},{...details,context_length:-1},
    {...details,context_length:2097153},{...details,context_length:1.5},{...details,context_length:'32768'},
    {...details,embedding_length:0},{...details,embedding_length:65537},{...details,embedding_length:'4096'},
    {...details,parent_model:'other:latest'},{...details,remote_host:null},{...details,unrecognized:true},
  ])invalid.push({details:d});
  const rows=[good,...invalid.map((change,i)=>row('bad'+i+':latest',{capabilities:['completion','tools'],details,...change}))];
  f.handler((call,res)=>send(res,{models:rows}));
  const result=await f.inventory.refresh(owner);
  assert.equal(result.state,'fresh');assert.equal(result.localCandidateCount,1);assert.equal(result.excludedRowCount,invalid.length);
  assert.equal(result.models[0].canonicalId,'known:latest');assertNoQuota(result);
  assert.ok(f.calls.every(c=>c.method==='GET'&&c.path==='/api/tags'));
});
