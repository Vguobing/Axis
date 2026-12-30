// FIXTURE-ONLY Ollama API contract. No production route/default endpoint.
// In particular the real standard Ollama port 11434 is refused. Explicitly
// configured endpoint must be a trusted disposable server on literal 127.0.0.1.
// No external calls, DNS, proxy, redirects, credentials, tools, suffix,
// attachments, pull, shell, CLI, or arbitrary provider options.
//
// API references: https://docs.ollama.com/api/chat
// https://docs.ollama.com/api/tags ; https://docs.ollama.com/capabilities/streaming
// https://docs.ollama.com/faq ; https://docs.ollama.com/quickstart
// Ollama's chat API chooses a NAME, not a digest. Fresh catalogue checks before
// and after cannot prove an immutable dispatch-time model or cloud isolation.
// Even loopback can route cloud models. Real integration requires independently
// verified no-cloud configuration, egress containment and immutable model
// selection (no concurrent tag replacement); no real inference is approved by
// this fixture. Never use the result as proof of physical execution/locality.
//
// Strict, one-flight, one explicit request per accepted ID for this instance.
// In-memory tombstones, not a durable journal or cross-restart exactly-once.
// When a POST may have been attempted, every error/cancellation/mismatch is
// UNKNOWN, withholding output. Client abort does not attest server cancellation.
import http from 'node:http';
import net from 'node:net';

const MODEL = 'qwen2.5-coder:7b';
const ID = /^[A-Za-z0-9_-]{1,128}$/;
const HEX = /^[0-9a-f]{64}$/;
const MAX_PROMPT = 1024;
const MAX_TEXT = 8192;
const MAX_CATALOGUE = 64 * 1024;
const MAX_REPLY = 32 * 1024;
const MAX_MODELS = 128;
const MAX_RUNS = 64;
const GENERATION = Object.freeze({num_ctx:2048,num_predict:128,temperature:0});
const validId = x => typeof x === 'string' && ID.exec(x)?.[0] === x;
const validDigest = x => typeof x === 'string' && HEX.exec(x)?.[0] === x;

export class OllamaFixtureError extends Error {
  constructor(code) { super(code); this.name='OllamaFixtureError'; this.code=code; }
}
const fail = code => { throw new OllamaFixtureError(code); };
function plain(value) {
  if (!value || typeof value !== 'object') return false;
  return [Object.prototype,null].includes(Object.getPrototypeOf(value));
}
function fields(value, required, optional = []) {
  try {
    if (!plain(value)) return null;
    const descriptors = Object.getOwnPropertyDescriptors(value);
    const keys = Reflect.ownKeys(descriptors);
    if (keys.some(k => !required.includes(k) && !optional.includes(k)) ||
        required.some(k => !Object.hasOwn(descriptors,k)) ||
        keys.some(k => !Object.hasOwn(descriptors[k],'value'))) return null;
    return Object.fromEntries(keys.map(k => [k,descriptors[k].value]));
  } catch { return null; }
}
function text(value, limit, allowEmpty = false) {
  return typeof value === 'string' && value.length <= limit &&
    Buffer.byteLength(value,'utf8') <= limit &&
    Buffer.from(value,'utf8').toString('utf8') === value &&
    (allowEmpty || value.trim().length > 0) &&
    !/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]/.test(value);
}
function portFrom(origin) {
  if (typeof origin !== 'string') return null;
  const m = /^http:\/\/127\.0\.0\.1:([1-9][0-9]{0,4})$/.exec(origin);
  if (!m || m[0] !== origin) return null;
  const port=Number(m[1]);
  // Fixture-only ephemeral/high port; never standard live Ollama port.
  return port >= 32768 && port <= 65535 && port !== 11434 ? port : null;
}

function strictJSON(buffer) {
  try {
    const source = new TextDecoder('utf-8',{fatal:true}).decode(buffer);
    // Detect duplicate *decoded* object keys, bound nesting and total nodes.
    // Preserve normal Go/JSON whitespace and escape spellings. JSON.parse
    // separately validates complete grammar.
    let at = 0, nodes = 0;
    const space = () => { while (at < source.length && /[\x09\x0a\x0d\x20]/.test(source[at])) at++; };
    const take = c => { space(); if (source[at++] !== c) throw Error(); };
    function string() {
      space(); const start = at; take('"');
      while (at < source.length) {
        const c = source[at++];
        if (c === '\\') { if (at >= source.length) throw Error(); at++; continue; }
        if (c !== '"') continue;
        const value = JSON.parse(source.slice(start,at));
        if (Buffer.from(value,'utf8').toString('utf8') !== value) throw Error();
        return value;
      }
      throw Error();
    }
    function value(depth) {
      if (++nodes > 16000 || depth > 24) throw Error();
      space();
      if (source[at] === '{') {
        at++;space();const keys=new Set();
        if (source[at] === '}') {at++;return;}
        for (;;) {
          const key=string();
          if (keys.has(key)) throw Error();
          keys.add(key);take(':');value(depth+1);space();
          if (source[at] === '}') {at++;return;}
          take(',');
        }
      }
      if (source[at] === '[') {
        at++;space();
        if (source[at] === ']') {at++;return;}
        for (;;) {
          value(depth+1);space();
          if (source[at] === ']') {at++;return;}
          take(',');
        }
      }
      if (source[at] === '"') {string();return;}
      const token=/^(?:true|false|null|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)/.exec(source.slice(at));
      if (!token) throw Error();
      at+=token[0].length;
    }
    value(0);space();
    if (at !== source.length) throw Error();
    return JSON.parse(source);
  } catch { fail('invalid_json'); }
}

function parseRun(raw,digest) {
  const data=fields(raw,['requestId','scope','input']);
  const scope=data && fields(data.scope,['actorId','engineId','projectId','sessionId']);
  const input=data && fields(data.input,['modelId','digest','text']);
  if (!data || !validId(data.requestId) || !scope ||
      ![scope.actorId,scope.projectId,scope.sessionId].every(validId) ||
      scope.engineId !== 'ollama-local-fixture' || !input ||
      input.modelId !== MODEL || input.digest !== digest || !text(input.text,MAX_PROMPT)) {
    fail('invalid_fixture_request');
  }
  return Object.freeze({requestId:data.requestId,scope:Object.freeze(scope),input:Object.freeze(input)});
}

function requireCatalogue(body,digest) {
  const top=fields(body,['models']);
  if (!top || !Array.isArray(top.models) || top.models.length > MAX_MODELS) fail('invalid_catalogue');
  // Any overlapping name/model row, not just exact-pair matches, must be
  // unique. Do not select the first entry or fall back to alias/latest.
  const matches=top.models.filter(row => plain(row) && (row.name===MODEL || row.model===MODEL));
  if (matches.length !== 1) fail('model_not_current');
  const row=fields(matches[0],['name','model','digest','size','details'],['modified_at']);
  if (!row || row.name!==MODEL || row.model!==MODEL || row.digest!==digest ||
      !Number.isSafeInteger(row.size) || row.size<=0 ||
      (row.modified_at!==undefined && !text(row.modified_at,128))) fail('model_not_current');
  // Reject selected rows with unknown/remote/cloud metadata. GGUF + nonzero
  // installed size is necessary fixture evidence, not independent disk proof.
  const details=fields(row.details,['format'],['parent_model','family','families','parameter_size','quantization_level']);
  if (!details || details.format!=='gguf' ||
      (details.parent_model!==undefined && details.parent_model!=='') ||
      ['family','parameter_size','quantization_level'].some(k=>details[k]!==undefined &&
        !text(details[k],128)) ||
      (details.families!==undefined && (!Array.isArray(details.families) ||
        details.families.length>16 || details.families.some(v=>!text(v,128))))) {
    fail('model_not_current');
  }
}
function parseReply(body) {
  const metrics=['total_duration','load_duration','prompt_eval_count','prompt_eval_cached_count',
    'prompt_eval_duration','eval_count','eval_duration'];
  const top=fields(body,['model','message','done','done_reason'],['created_at',...metrics]);
  const message=top && fields(top.message,['role','content']);
  if (!top || top.model!==MODEL || top.done!==true || !['stop','length'].includes(top.done_reason) ||
      !message || message.role!=='assistant' || !text(message.content,MAX_TEXT) ||
      (top.created_at!==undefined && !text(top.created_at,128)) ||
      metrics.some(k=>top[k]!==undefined && (!Number.isSafeInteger(top[k]) || top[k]<0)) ||
      (top.eval_count!==undefined && top.eval_count>GENERATION.num_predict) ||
      (top.prompt_eval_count!==undefined && top.prompt_eval_count>GENERATION.num_ctx)) {
    fail('invalid_chat_reply');
  }
  // No extra fields such as tool_calls/function_call/thinking/images. Unknown fields
  // cause rejection, including empty tool lists, never execute model output.
  return Object.freeze({content:message.content,truncated:top.done_reason==='length'});
}
function responseAllowed(res,limit) {
  if (res.statusCode!==200) return false;
  const counts=new Map();
  for(let i=0;i<res.rawHeaders.length;i+=2){
    const key=res.rawHeaders[i].toLowerCase();
    counts.set(key,(counts.get(key)??0)+1);
  }
  const unique=['content-length','transfer-encoding','content-type','content-encoding'];
  if(unique.some(k=>(counts.get(k)??0)>1) ||
      (counts.has('content-length') && counts.has('transfer-encoding')) ||
      typeof res.headers['content-type']!=='string' ||
      !/^application\/json(?:\s*;\s*charset=utf-8)?$/i.test(res.headers['content-type']) ||
      (res.headers['content-encoding']!==undefined && res.headers['content-encoding']!=='identity') ||
      (res.headers['transfer-encoding']!==undefined && res.headers['transfer-encoding']!=='chunked')) return false;
  const length=res.headers['content-length'];
  if(length!==undefined && (typeof length!=='string' || !/^(0|[1-9][0-9]{0,7})$/.test(length) ||
      Number(length)>limit)) return false;
  return true;
}

// All routes/host/methods are internal constants. Direct net socket overrides
// proxy environment/agent selection; no DNS, redirect handling or retries.
function requestJson({port,method,path,body=null,limit,timeoutMs,signal}) {
  return new Promise((resolve,reject)=>{
    let req,res,timer,settled=false;
    const agent=new http.Agent({keepAlive:false,maxSockets:1,proxyEnv:{}});
    agent.createConnection=()=>net.createConnection({host:'127.0.0.1',port,family:4});
    const finish=(error,value)=>{
      if(settled)return;
      settled=true;clearTimeout(timer);signal.removeEventListener('abort',onAbort);
      if(error){res?.destroy();req?.destroy();}
      agent.destroy();
      if(error)reject(new OllamaFixtureError(error));
      else resolve(value);
    };
    const onAbort=()=>finish('cancelled');
    if(signal.aborted){finish('cancelled');return;}
    signal.addEventListener('abort',onAbort,{once:true});
    const raw=body===null?null:Buffer.from(JSON.stringify(body),'utf8');
    try{
      req=http.request({
        hostname:'127.0.0.1',port,family:4,method,path,agent,
        maxHeaderSize:8192,insecureHTTPParser:false,
        headers:{
          host:'127.0.0.1:'+port,accept:'application/json',connection:'close',
          ...(raw?{'content-type':'application/json','content-length':String(raw.length)}:{})
        }
      },incoming=>{
        res=incoming;
        if(!responseAllowed(res,limit)){
          finish(res.statusCode>=300&&res.statusCode<400?'redirect_refused':'invalid_http_reply');return;
        }
        let bytes=0;const chunks=[];
        res.on('data',chunk=>{
          if(settled)return;
          bytes+=chunk.length;
          if(bytes>limit){finish('response_too_large');return;}
          chunks.push(chunk);
        });
        res.once('error',()=>finish('transport_error'));
        res.once('aborted',()=>finish('transport_error'));
        res.once('close',()=>{if(!settled)finish('transport_error');});
        res.once('end',()=>{
          if(settled)return;
          if(!res.complete){finish('transport_error');return;}
          try{finish(null,strictJSON(Buffer.concat(chunks,bytes)));}
          catch{finish('invalid_json');}
        });
      });
      req.once('error',()=>finish('transport_error'));
      timer=setTimeout(()=>finish('deadline'),timeoutMs);
      req.end(raw??undefined);
    }catch{finish('transport_error');}
  });
}
function trueOnly(fn,...args){
  try{
    const value=fn(...args);
    if(value instanceof Promise)Promise.prototype.then.call(value,undefined,()=>{});
    return value===true;
  }catch{return false;}
}

export function createOllamaLocalFixtureAdapter(config) {
  const cfg=fields(config,['fixtureOnly','origin','model','authorizeOnce','isCurrent'],['timeoutMs']);
  const model=cfg&&fields(cfg.model,['id','digest']);
  const port=cfg&&portFrom(cfg.origin);
  const timeoutMs=cfg?.timeoutMs===undefined?1000:cfg.timeoutMs;
  if(!cfg||cfg.fixtureOnly!==true||!port||!model||model.id!==MODEL||
    !validDigest(model.digest)||typeof cfg.authorizeOnce!=='function'||typeof cfg.isCurrent!=='function'||
    !Number.isSafeInteger(timeoutMs)||timeoutMs<100||timeoutMs>5000)fail('invalid_fixture_configuration');
  const approved=Object.freeze({origin:cfg.origin,modelId:MODEL,digest:model.digest,
    bounds:GENERATION,stream:false,keep_alive:0});
  const seen=new Set();let active=false;
  function start(context,raw){
    const request=parseRun(raw,approved.digest);
    const dispatchIntent=Object.freeze({operation:'dispatch-ollama-fixture-once',approved,request});
    if(!trueOnly(cfg.authorizeOnce,context,dispatchIntent))fail('fixture_authority_required');
    if(seen.has(request.requestId))fail('request_already_attempted');
    if(seen.size>=MAX_RUNS)fail('fixture_capacity');
    if(active)fail('fixture_busy');
    // Consume before any network, even a preflight refusal; no implicit retry.
    seen.add(request.requestId);active=true;
    const controller=new AbortController();
    let phase='preflight',dispatched=false,terminal;
    function ensureCurrent(){
      if(controller.signal.aborted)fail('cancelled');
      if(!trueOnly(cfg.isCurrent,context,dispatchIntent))fail('scope_changed');
    }
    const getCatalogue=async()=>requireCatalogue(await requestJson({
      port,method:'GET',path:'/api/tags',limit:MAX_CATALOGUE,timeoutMs,signal:controller.signal
    }),approved.digest);
    const result=(async()=>{
      let reply,reason,status;
      try{
        ensureCurrent();await getCatalogue();ensureCurrent();
        // Name cannot carry digest to the API, so this is a conservative
        // post-intent boundary before constructing/sending the sole POST.
        phase='dispatch';dispatched=true;
        reply=parseReply(await requestJson({
          port,method:'POST',path:'/api/chat',limit:MAX_REPLY,timeoutMs,signal:controller.signal,
          body:{model:MODEL,messages:[{role:'user',content:request.input.text}],
            stream:false,options:GENERATION,keep_alive:0}
        }));
        phase='verify-receipt';ensureCurrent();await getCatalogue();ensureCurrent();
        status='completed';reason='validated_text';
      }catch(error){
        status=dispatched?'unknown':'not_dispatched';
        reason=error instanceof OllamaFixtureError?error.code:'fixture_error';
        reply=null;
      }finally{
        phase='terminal';active=false;
      }
      terminal=Object.freeze({
        phase,requestId:request.requestId,scope:request.scope,status,reason,dispatched,
        ...(status==='completed'?{modelId:MODEL,observedDigest:approved.digest,
          catalogueEvidence:'before-and-after-only',content:reply.content,truncated:reply.truncated}:{})
      });
      return terminal;
    })();
    const cancel=ctx=>{
      if(!trueOnly(cfg.authorizeOnce,ctx,Object.freeze({operation:'cancel-ollama-fixture',approved,request})))
        fail('fixture_authority_required');
      if(phase==='terminal'||controller.signal.aborted)return false;
      controller.abort();return true;
    };
    return Object.freeze({requestId:request.requestId,result,cancel,
      snapshot:()=>terminal??Object.freeze({phase,requestId:request.requestId,dispatched})});
  }
  return Object.freeze({start});
}
