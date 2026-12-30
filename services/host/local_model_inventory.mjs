// Explicit local-admin inventory refresh only. No default invocation, no host
// route, account, token, model files, inference, pull, CLI or cloud API.
// The only real endpoint this module can contact is GET /api/tags on literal
// 127.0.0.1:11434; the separate fixture profile permits a high loopback port.
// Ollama catalogue entries are observational evidence, not authorization,
// proof of an immutable installed artifact, no-cloud mode or safe execution.
// https://docs.ollama.com/api/tags ; https://docs.ollama.com/faq
import http from 'node:http';
import net from 'node:net';
import {types} from 'node:util';

const HEX=/^[a-f0-9]{64}$/;
const MODEL=/^[A-Za-z0-9][A-Za-z0-9._-]*(?:\/[A-Za-z0-9][A-Za-z0-9._-]*){0,2}:[A-Za-z0-9][A-Za-z0-9._-]*$/;
const MAX_BODY=128*1024, MAX_MODELS=128, REAL_PORT=11434;
// Exact additional catalogue metadata observed by the root on the authorized
// local read. These labels are reported claims, not verified capabilities.
// Reject unknown future values rather than accidentally treating a cloud
// runner/capability as local evidence. No inference uses these fields.
const CAPABILITIES=new Set(['completion','vision','tools','insert','thinking']);
const boundedInteger=(v,max)=>Number.isSafeInteger(v)&&v>0&&v<=max;
const SOURCE='ollama_loopback_tags';
const valid=(v,re)=>typeof v==='string'&&re.exec(v)?.[0]===v;
const safeTime=v=>Number.isSafeInteger(v)&&v>0&&v<8640000000000000;
const account=Object.freeze({status:'unknown',id:null,loginStatus:null});
const billing=Object.freeze({status:'unknown',currency:null,cost:null});
const usage=Object.freeze({status:'unknown',used:null,remaining:null,limit:null,resetAt:null});
export class LocalModelInventoryError extends Error {
  constructor(code){super(code);this.name='LocalModelInventoryError';this.code=code;}
}
const fail=code=>{throw new LocalModelInventoryError(code);};
function fields(value,required,optional=[]){
  try{
    if(!value||typeof value!=='object'||![Object.prototype,null].includes(Object.getPrototypeOf(value)))return null;
    const d=Object.getOwnPropertyDescriptors(value),keys=Reflect.ownKeys(d);
    if(required.some(k=>!Object.hasOwn(d,k))||keys.some(k=>!required.includes(k)&&!optional.includes(k))||
      keys.some(k=>!Object.hasOwn(d[k],'value')))return null;
    return Object.fromEntries(keys.map(k=>[k,d[k].value]));
  }catch{return null;}
}
function trueOnly(fn,...args){
  try{const v=fn(...args);if(v===true)return true;
    if(types.isPromise(v))Promise.prototype.then.call(v,undefined,()=>{});
  }catch{}
  return false;
}
function boundedText(v,max){
  return typeof v==='string'&&v.length<=max&&Buffer.byteLength(v,'utf8')<=max&&
    Buffer.from(v,'utf8').toString('utf8')===v&&!/[\u0000-\u001f\u007f-\u009f]/.test(v);
}
// Reject duplicate *decoded* JSON keys (including escaped cloud fields),
// malformed UTF-8, excess nesting and node count before interpreting rows.
function strictJSON(buffer){
  try{
    const source=new TextDecoder('utf-8',{fatal:true}).decode(buffer);
    let at=0,nodes=0;
    const space=()=>{while(at<source.length&&/[\x09\x0a\x0d\x20]/.test(source[at]))at++;};
    const take=c=>{space();if(source[at++]!==c)throw Error();};
    function string(){
      space();const start=at;take('"');
      while(at<source.length){
        const c=source[at++];
        if(c==='\\'){if(at>=source.length)throw Error();at++;continue;}
        if(c!=='"')continue;
        const result=JSON.parse(source.slice(start,at));
        if(Buffer.from(result,'utf8').toString('utf8')!==result)throw Error();
        return result;
      }
      throw Error();
    }
    function value(depth){
      if(++nodes>16000||depth>24)throw Error();
      space();
      if(source[at]==='{'){
        at++;space();const keys=new Set();
        if(source[at]==='}'){at++;return;}
        for(;;){
          const key=string();if(keys.has(key))throw Error();keys.add(key);
          take(':');value(depth+1);space();
          if(source[at]==='}'){at++;return;}take(',');
        }
      }
      if(source[at]==='['){
        at++;space();if(source[at]===']'){at++;return;}
        for(;;){value(depth+1);space();if(source[at]===']'){at++;return;}take(',');}
      }
      if(source[at]==='"'){string();return;}
      const token=/^(?:true|false|null|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)/.exec(source.slice(at));
      if(!token)throw Error();at+=token[0].length;
    }
    value(0);space();if(at!==source.length)throw Error();
    return JSON.parse(source);
  }catch{fail('invalid_catalogue_json');}
}
const cloudName=id=>/(?:^|[-_.:/])(?:cloud|remote)(?:$|[-_.:/])/i.test(id);
function catalogue(body){
  const top=fields(body,['models']);
  if(!top||!Array.isArray(top.models)||top.models.length>MAX_MODELS)fail('invalid_catalogue');
  const names=new Map();
  for(const raw of top.models){
    // Count either spelling even on invalid/cloud-marked rows. A duplicated
    // name/model alias cannot be made trustworthy by dropping the other row.
    if(!raw||typeof raw!=='object'||Array.isArray(raw))continue;
    for(const name of new Set([raw.name,raw.model]))if(typeof name==='string')names.set(name,(names.get(name)??0)+1);
  }
  const models=[];
  for(const raw of top.models){
    const r=fields(raw,['name','model','digest','size','details'],['modified_at','capabilities']);
    if(!r||!boundedText(r.name,256)||!valid(r.name,MODEL)||r.name!==r.model||cloudName(r.name)||names.get(r.name)!==1||
      !valid(r.digest,HEX)||!Number.isSafeInteger(r.size)||r.size<=0||
      (r.modified_at!==undefined&&!boundedText(r.modified_at,128))||
      (r.capabilities!==undefined&&(!Array.isArray(r.capabilities)||r.capabilities.length<1||
        r.capabilities.length>CAPABILITIES.size||new Set(r.capabilities).size!==r.capabilities.length||
        r.capabilities.some(v=>!CAPABILITIES.has(v)))))continue;
    // Unknown fields (including remote_host, remote_model, cloud) are
    // deliberately excluded, even when null/false. Only positive-size GGUF
    // candidates with recognized local metadata enter this list.
    const d=fields(r.details,['format'],['parent_model','family','families','parameter_size','quantization_level',
      'context_length','embedding_length','runner']);
    if(!d||d.format!=='gguf'||(d.parent_model!==undefined&&d.parent_model!=='')||
      (d.runner!==undefined&&d.runner!=='ggml')||
      (d.context_length!==undefined&&!boundedInteger(d.context_length,2097152))||
      (d.embedding_length!==undefined&&!boundedInteger(d.embedding_length,65536))||
      ['family','parameter_size','quantization_level'].some(k=>d[k]!==undefined&&(!boundedText(d[k],128)||cloudName(d[k])))||
      (d.families!==undefined&&(!Array.isArray(d.families)||d.families.length>16||d.families.some(v=>!boundedText(v,128)||cloudName(v)))))continue;
    models.push(Object.freeze({canonicalId:r.name,modelDigest:r.digest,sizeBytes:r.size,
      evidence:'positive_size_gguf_catalogue_entry',
      reportedCapabilities:r.capabilities?Object.freeze([...r.capabilities]):null,
      reportedContextLength:d.context_length??null,reportedEmbeddingLength:d.embedding_length??null,
      reportedRunner:d.runner??null,executionStatus:'not_tested',
      authorizationStatus:'not_assessed',account,billing,usage}));
  }
  models.sort((a,b)=>a.canonicalId<b.canonicalId?-1:a.canonicalId>b.canonicalId?1:0);
  return Object.freeze({models:Object.freeze(models),listedRowCount:top.models.length,
    localCandidateCount:models.length,excludedRowCount:top.models.length-models.length,
    catalogueCoverage:models.length===top.models.length?'complete_listed_candidates':'partial_unverified_rows'});
}
function responseAllowed(res){
  if(res.statusCode!==200)fail(res.statusCode>=300&&res.statusCode<400?'redirect_refused':'http_status');
  const counts=new Map();
  for(let i=0;i<res.rawHeaders.length;i+=2){
    const k=res.rawHeaders[i].toLowerCase();counts.set(k,(counts.get(k)??0)+1);
  }
  if(['content-length','transfer-encoding','content-type','content-encoding'].some(k=>(counts.get(k)??0)>1)||
    (counts.has('content-length')&&counts.has('transfer-encoding'))||
    typeof res.headers['content-type']!=='string'||!/^application\/json(?:\s*;\s*charset=utf-8)?$/i.test(res.headers['content-type'])||
    (res.headers['content-encoding']!==undefined&&res.headers['content-encoding']!=='identity')||
    (res.headers['transfer-encoding']!==undefined&&res.headers['transfer-encoding']!=='chunked'))fail('invalid_http_framing');
  const length=res.headers['content-length'];
  if(length!==undefined&&(typeof length!=='string'||!/^(0|[1-9][0-9]{0,7})$/.test(length)||Number(length)>MAX_BODY))fail('response_too_large');
}
function requestTags(port,timeoutMs){
  return new Promise((resolve,reject)=>{
    const agent=new http.Agent({keepAlive:false,maxSockets:1,proxyEnv:{}});
    agent.createConnection=()=>net.createConnection({host:'127.0.0.1',port,family:4});
    let req,res,timer,settled=false;
    const finish=(error,result)=>{
      if(settled)return;
      settled=true;clearTimeout(timer);
      if(error){res?.destroy();req?.destroy();}
      agent.destroy();
      error?reject(new LocalModelInventoryError(error)):resolve(result);
    };
    try{
      // Hard-coded method/path/host. No body, credentials, redirects,
      // arbitrary URL, DNS lookup, proxy or automatic retry.
      req=http.request({hostname:'127.0.0.1',port,family:4,method:'GET',path:'/api/tags',
        agent,maxHeaderSize:8192,insecureHTTPParser:false,
        headers:{host:'127.0.0.1:'+port,accept:'application/json',connection:'close'}},incoming=>{
        res=incoming;
        try{responseAllowed(res);}catch(e){finish(e.code??'invalid_http_framing');return;}
        let size=0;const chunks=[];
        res.on('data',chunk=>{
          if(settled)return;
          size+=chunk.length;if(size>MAX_BODY){finish('response_too_large');return;}
          chunks.push(chunk);
        });
        res.once('error',()=>finish('transport_error'));
        res.once('aborted',()=>finish('transport_error'));
        res.once('close',()=>{if(!settled)finish('transport_error');});
        res.once('end',()=>{
          if(settled)return;
          if(!res.complete){finish('transport_error');return;}
          try{finish(null,catalogue(strictJSON(Buffer.concat(chunks,size))));}
          catch(e){finish(e.code??'invalid_catalogue');}
        });
      });
      req.once('error',()=>finish('transport_error'));
      timer=setTimeout(()=>finish('deadline'),timeoutMs);
      req.end();
    }catch{finish('transport_error');}
  });
}
function config(raw){
  const c=fields(raw,['profile','authorizeLocal','isCurrent'],['origin','clock','timeoutMs','ttlMs']);
  if(!c||!['local-ollama','fixture-loopback'].includes(c.profile)||
    typeof c.authorizeLocal!=='function'||typeof c.isCurrent!=='function')fail('invalid_inventory_configuration');
  let port=REAL_PORT;
  if(c.profile==='local-ollama'){
    if(Object.hasOwn(c,'origin')||Object.hasOwn(c,'clock')||Object.hasOwn(c,'timeoutMs')||Object.hasOwn(c,'ttlMs'))fail('invalid_inventory_configuration');
  }else{
    const m=typeof c.origin==='string'&&/^http:\/\/127\.0\.0\.1:([1-9][0-9]{4})$/.exec(c.origin);
    if(!m||m[0]!==c.origin||Number(m[1])<32768||Number(m[1])>65535)fail('invalid_inventory_configuration');
    port=Number(m[1]);
  }
  const clock=c.clock??Date.now,timeoutMs=c.timeoutMs??1500,ttlMs=c.ttlMs??60000;
  if(typeof clock!=='function'||!Number.isSafeInteger(timeoutMs)||timeoutMs<100||timeoutMs>5000||
      !Number.isSafeInteger(ttlMs)||ttlMs<100||ttlMs>600000)fail('invalid_inventory_configuration');
  return Object.freeze({...c,port,clock,timeoutMs,ttlMs});
}

export function createLocalModelInventory(options){
  const c=config(options);
  const target=Object.freeze({profile:c.profile,source:SOURCE,origin:'http://127.0.0.1:'+c.port,method:'GET',path:'/api/tags'});
  let evidence=null,lastAttemptAt=null,lastError=null,active=false;
  function time(){
    try{const v=c.clock();return safeTime(v)?v:null;}catch{return null;}
  }
  function intent(operation){return Object.freeze({operation,target});}
  function authority(ctx,operation){
    const i=intent(operation);
    if(!trueOnly(c.authorizeLocal,ctx,i)||!trueOnly(c.isCurrent,ctx,i))fail('inventory_authority_required');
    return i;
  }
  function observed(){
    const now=time();
    const stale=evidence!==null&&(lastError!==null||now===null||now<evidence.observedAt||now-evidence.observedAt>=c.ttlMs);
    return Object.freeze({source:SOURCE,sourceProfile:c.profile,state:evidence===null?'unknown':stale?'stale':'fresh',
      observedAt:evidence?.observedAt??null,lastAttemptAt,refreshing:active,
      reason:lastError??(stale?(now===null||now<evidence.observedAt?'clock_unavailable':'expired'):evidence===null?'not_observed':null),
      models:evidence?.models??null,listedRowCount:evidence?.listedRowCount??null,
      localCandidateCount:evidence?.localCandidateCount??null,excludedRowCount:evidence?.excludedRowCount??null,
      catalogueCoverage:evidence?.catalogueCoverage??null,account,billing,usage,
      modelLocality:'catalogue_evidence_only',executionStatus:'not_tested',authorizationStatus:'not_assessed'});
  }
  function inspect(ctx){authority(ctx,'read-local-model-inventory');return observed();}
  async function refresh(ctx){
    const i=authority(ctx,'refresh-local-model-inventory');
    if(active)fail('inventory_busy');
    const startAt=time();lastAttemptAt=startAt;
    if(startAt===null){lastError='clock_unavailable';return observed();}
    active=true;
    try{
      const result=await requestTags(c.port,c.timeoutMs);
      if(!trueOnly(c.isCurrent,ctx,i)){lastError='authority_changed';fail('inventory_authority_required');}
      const observedAt=time();
      if(observedAt===null||observedAt<startAt||(evidence&&observedAt<evidence.observedAt)){
        lastError='clock_unavailable';
      }else{
        evidence=Object.freeze({...result,observedAt});lastError=null;
      }
    }catch(e){
      // Do not deliver even cached evidence to a now-revoked caller.
      if(!trueOnly(c.isCurrent,ctx,i)||e?.code==='inventory_authority_required'){
        lastError='authority_changed';fail('inventory_authority_required');
      }
      lastError=e instanceof LocalModelInventoryError?e.code:'inventory_unavailable';
    }finally{active=false;}
    return observed();
  }
  return Object.freeze({inspect,refresh});
}
