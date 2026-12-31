// Pure descriptor contract. No paths, account tokens, process launch, file
// reads, network, registration, cryptographic approval or execution authority.
// A profile is user intent/configuration, NOT proof of a file or signed engine.
// Registration must independently bind an owner-selected native file reference
// to a SHA-verified private artifact and persist it in the managed registry.
import {createHash} from 'node:crypto';
const SCHEMA='axis-local-model-profile-v1';
const SHA=/^[a-f0-9]{64}$/;
const MODEL=/^[A-Za-z0-9][A-Za-z0-9._-]*(?:\/[A-Za-z0-9][A-Za-z0-9._-]*){0,2}:[A-Za-z0-9][A-Za-z0-9._-]*$/;
const CAPABILITIES=new Set(['completion','vision','tools','insert','thinking']);
const MAX_WEIGHT=8*1024*1024*1024;
const check=(truth,message)=>{if(!truth)throw Error(message);};
const hex=x=>typeof x==='string'&&SHA.exec(x)?.[0]===x;
const hash=x=>createHash('sha256').update(JSON.stringify(x),'utf8').digest('hex');
const bounded=(x,min,max)=>Number.isSafeInteger(x)&&x>=min&&x<=max;
function exact(raw,keys){
  check(raw&&[Object.prototype,null].includes(Object.getPrototypeOf(raw)),'invalid local profile object');
  const descriptors=Object.getOwnPropertyDescriptors(raw);
  check(Reflect.ownKeys(descriptors).length===keys.length&&keys.every(k=>Object.hasOwn(descriptors,k)&&
    descriptors[k].enumerable&&Object.hasOwn(descriptors[k],'value')),'invalid local profile fields');
  return Object.fromEntries(keys.map(k=>[k,descriptors[k].value]));
}
function displayName(value){
  return typeof value==='string'&&value.length>=1&&value.length<=64&&Buffer.byteLength(value)<=256&&value.trim()===value&&
    Buffer.from(value,'utf8').toString('utf8')===value&&value.normalize('NFC')===value&&
    /^[\p{L}\p{N}][\p{L}\p{N}\p{M} ._:+()\-]*$/u.test(value)&&
    !/^(?:[A-Za-z]|https?|file|ftp|ssh|data|javascript|ollama):/i.test(value);
}
const unknownAccount=()=>Object.freeze({status:'unknown',id:null,loginStatus:null});
const unknownBilling=()=>Object.freeze({status:'unknown',currency:null,cost:null});
const unknownUsage=()=>Object.freeze({status:'unknown',used:null,remaining:null,limit:null,resetAt:null});
function unknownFacts(){return {account:unknownAccount(),billing:unknownBilling(),usage:unknownUsage()};}

export function canonicalLocalModelProfileDescriptor(raw){
  const v=exact(raw,['schema','displayName','artifact','engine','limits']);
  const artifact=exact(v.artifact,['kind','referenceId','weightSha256','sizeBytes']);
  const engine=exact(v.engine,['kind','version']);
  const limits=exact(v.limits,['contextTokens','maxOutputTokens','requestTimeoutMs']);
  check(v.schema===SCHEMA&&displayName(v.displayName),'invalid local profile schema or label');
  check(artifact.kind==='owner-selected-gguf'&&hex(artifact.referenceId)&&hex(artifact.weightSha256)&&
    bounded(artifact.sizeBytes,1,MAX_WEIGHT),'invalid local artifact descriptor');
  // Reference is an opaque registry ID, NEVER a path, bookmark bytes, or bearer
  // credential. Engine signature/version are independently verified on launch.
  check(engine.kind==='ollama-macos-signed'&&engine.version==='0.40.26','unsupported local engine descriptor');
  check(bounded(limits.contextTokens,128,1024)&&bounded(limits.maxOutputTokens,1,128)&&
    limits.maxOutputTokens<=Math.floor(limits.contextTokens/2)&&bounded(limits.requestTimeoutMs,1000,120000),'invalid local resource limits');
  const descriptor=Object.freeze({schema:SCHEMA,displayName:v.displayName,
    artifact:Object.freeze({kind:artifact.kind,referenceId:artifact.referenceId,weightSha256:artifact.weightSha256,sizeBytes:artifact.sizeBytes}),
    engine:Object.freeze({kind:engine.kind,version:engine.version}),
    limits:Object.freeze({contextTokens:limits.contextTokens,maxOutputTokens:limits.maxOutputTokens,requestTimeoutMs:limits.requestTimeoutMs})});
  return Object.freeze({descriptor,profileId:hash([SCHEMA,'artifact-identity',artifact.weightSha256,artifact.sizeBytes,engine.kind]),
    descriptorDigest:hash(descriptor),evidence:'descriptor_only',executionStatus:'not_tested',authorizationStatus:'not_assessed',
    productionAllowed:false,...unknownFacts()});
}

// The existing inventory's canonical rows report Ollama manifest digest and
// listed bytes, not imported GGUF weight identity. This helper exposes useful
// observational metadata but deliberately never matches manifest digest to
// weight SHA, even if their hex strings happen to be equal. The persistent
// trusted registrar must independently prove the relationship after explicit
// owner selection; hostname/catalogue status itself is never authority.
export function compareLocalModelInventoryCandidate(rawProfile,rawRow){
  const profile=canonicalLocalModelProfileDescriptor(rawProfile);
  const r=exact(rawRow,['canonicalId','modelDigest','sizeBytes','evidence','reportedCapabilities','reportedContextLength',
    'reportedEmbeddingLength','reportedRunner','executionStatus','authorizationStatus','account','billing','usage']);
  check(typeof r.canonicalId==='string'&&r.canonicalId.length<=256&&MODEL.exec(r.canonicalId)?.[0]===r.canonicalId&&
    !/(?:^|[-_.:/])(?:cloud|remote)(?:$|[-_.:/])/i.test(r.canonicalId)&&hex(r.modelDigest)&&bounded(r.sizeBytes,1,Number.MAX_SAFE_INTEGER)&&
    r.evidence==='positive_size_gguf_catalogue_entry'&&r.executionStatus==='not_tested'&&r.authorizationStatus==='not_assessed',
    'invalid inventory observation');
  const caps=r.reportedCapabilities;
  let reported=null;
  if(caps!==null){
    check(Array.isArray(caps)&&Object.getPrototypeOf(caps)===Array.prototype&&caps.length>=1&&caps.length<=CAPABILITIES.size&&
      Reflect.ownKeys(caps).length===caps.length+1,'invalid inventory reported capabilities');
    reported=[];
    for(let i=0;i<caps.length;i++){
      const d=Object.getOwnPropertyDescriptor(caps,String(i));
      check(d&&Object.hasOwn(d,'value')&&CAPABILITIES.has(d.value)&&!reported.includes(d.value),'invalid inventory reported capability');
      reported.push(d.value);
    }
    reported=Object.freeze(reported);
  }
  check((r.reportedContextLength===null||bounded(r.reportedContextLength,1,2097152))&&
    (r.reportedEmbeddingLength===null||bounded(r.reportedEmbeddingLength,1,65536))&&
    (r.reportedRunner===null||r.reportedRunner==='ggml'),'invalid inventory reported engine');
  const account=exact(r.account,['status','id','loginStatus']),billing=exact(r.billing,['status','currency','cost']),
    usage=exact(r.usage,['status','used','remaining','limit','resetAt']);
  for(const x of [account,billing,usage])check(x.status==='unknown'&&Object.keys(x).every(k=>k==='status'||x[k]===null),'unknown catalogue amounts required');
  return Object.freeze({profileId:profile.profileId,catalogueId:r.canonicalId,catalogueManifestDigest:r.modelDigest,
    catalogueListedSizeBytes:r.sizeBytes,relationship:'unbound_catalogue_manifest',evidence:'catalogue_observation_only',
    reportedCapabilities:reported,reportedContextLength:r.reportedContextLength,reportedEmbeddingLength:r.reportedEmbeddingLength,
    reportedRunner:r.reportedRunner,executionStatus:'not_tested',authorizationStatus:'not_assessed',
    productionAllowed:false,...unknownFacts()});
}
