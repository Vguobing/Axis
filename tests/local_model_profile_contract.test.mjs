import test from 'node:test';
import assert from 'node:assert/strict';
import {canonicalLocalModelProfileDescriptor,compareLocalModelInventoryCandidate} from '../services/host/local_model_profile_contract.mjs';
const digest='a'.repeat(64);
const profile=()=>({schema:'axis-local-model-profile-v1',displayName:'Qwen 本地模型 0.5B',
  artifact:{kind:'owner-selected-gguf',referenceId:'b'.repeat(64),weightSha256:digest,sizeBytes:491400064},
  engine:{kind:'ollama-macos-signed',version:'0.40.26'},limits:{contextTokens:1024,maxOutputTokens:128,requestTimeoutMs:120000}});
const row=()=>({canonicalId:'qwen2.5:latest',modelDigest:digest,sizeBytes:491400064,evidence:'positive_size_gguf_catalogue_entry',
  reportedCapabilities:['completion','tools'],reportedContextLength:32768,reportedEmbeddingLength:896,reportedRunner:'ggml',
  executionStatus:'not_tested',authorizationStatus:'not_assessed',account:{status:'unknown',id:null,loginStatus:null},
  billing:{status:'unknown',currency:null,cost:null},usage:{status:'unknown',used:null,remaining:null,limit:null,resetAt:null}});

test('canonical descriptor is deeply immutable, stable across key order; identity includes precise artifact',()=>{
  const p=profile(),value=canonicalLocalModelProfileDescriptor(p);
  assert.match(value.profileId,/^[a-f0-9]{64}$/);assert.match(value.descriptorDigest,/^[a-f0-9]{64}$/);
  assert.ok(Object.isFrozen(value)&&Object.isFrozen(value.descriptor)&&Object.isFrozen(value.descriptor.artifact)&&Object.isFrozen(value.descriptor.engine)&&Object.isFrozen(value.descriptor.limits));
  const reordered={limits:{requestTimeoutMs:120000,maxOutputTokens:128,contextTokens:1024},engine:p.engine,artifact:p.artifact,displayName:p.displayName,schema:p.schema};
  assert.deepEqual(canonicalLocalModelProfileDescriptor(reordered),value);
  p.artifact.referenceId='c'.repeat(64);p.displayName='changed';
  const updated=canonicalLocalModelProfileDescriptor(p);
  assert.equal(updated.profileId,value.profileId);assert.notEqual(updated.descriptorDigest,value.descriptorDigest);
  p.artifact.sizeBytes++;assert.notEqual(canonicalLocalModelProfileDescriptor(p).profileId,value.profileId);
  p.artifact.weightSha256='d'.repeat(64);assert.notEqual(canonicalLocalModelProfileDescriptor(p).profileId,value.profileId);
  assert.equal(value.descriptor.artifact.referenceId,'b'.repeat(64));
  assert.equal(value.executionStatus,'not_tested');assert.equal(value.productionAllowed,false);
  assert.deepEqual(value.usage,{status:'unknown',used:null,remaining:null,limit:null,resetAt:null});
});

test('no path, URL, command, credentials, accessors, trust override or unsupported engine version',()=>{
  for(const altered of [
    {...profile(),endpoint:'http://127.0.0.1:11434'},{...profile(),productionAllowed:true},{...profile(),approved:true},
    {...profile(),artifact:{...profile().artifact,path:'/Users/example/secret.gguf'}},
    {...profile(),artifact:{...profile().artifact,referenceId:'/path/model.gguf'}},
    {...profile(),artifact:{...profile().artifact,weightSha256:'A'.repeat(64)}},
    {...profile(),engine:{...profile().engine,command:'/usr/bin/ollama'}},
    {...profile(),engine:{...profile().engine,version:'latest'}},
    {...profile(),engine:{...profile().engine,kind:'remote'}},
    {...profile(),limits:{...profile().limits,apiKey:'fake'}}])assert.throws(()=>canonicalLocalModelProfileDescriptor(altered));
  const accessor=profile();Object.defineProperty(accessor,'displayName',{enumerable:true,get(){throw Error('getter must not execute');}});
  assert.throws(()=>canonicalLocalModelProfileDescriptor(accessor),/invalid local profile fields/);
});

test('bounded display names and resources deny malformed Unicode and misleading path-like labels',()=>{
  for(const displayName of ['',' x','x ','x\u0000','x\u202e','x\ud800','e\u0301','../file.gguf','/private/model.gguf','https://host','file:secret','C:model','--command','a'.repeat(65)])assert.throws(()=>canonicalLocalModelProfileDescriptor({...profile(),displayName}));
  for(const sizeBytes of [0,-1,8*1024**3+1,1.5,Infinity])assert.throws(()=>canonicalLocalModelProfileDescriptor({...profile(),artifact:{...profile().artifact,sizeBytes}}));
  for(const limits of [{contextTokens:4096,maxOutputTokens:128,requestTimeoutMs:120000},{contextTokens:128,maxOutputTokens:128,requestTimeoutMs:120000},{contextTokens:1024,maxOutputTokens:129,requestTimeoutMs:1000},{contextTokens:1024,maxOutputTokens:128,requestTimeoutMs:120001}])assert.throws(()=>canonicalLocalModelProfileDescriptor({...profile(),limits}));
  assert.equal(canonicalLocalModelProfileDescriptor({...profile(),displayName:'Qwen2.5:0.5B'}).descriptor.displayName,'Qwen2.5:0.5B');
});

test('even coincident digest and size do not equate catalogue manifest with weight SHA',()=>{
  const p=profile(),result=compareLocalModelInventoryCandidate(p,row());
  assert.equal(result.catalogueManifestDigest,p.artifact.weightSha256);
  assert.equal(result.relationship,'unbound_catalogue_manifest');
  assert.equal(result.evidence,'catalogue_observation_only');
  assert.equal(result.executionStatus,'not_tested');
  assert.equal(result.productionAllowed,false);
  assert.deepEqual(result.reportedCapabilities,['completion','tools']);
  assert.equal(result.usage.remaining,null);assert.equal(result.billing.cost,null);assert.equal(result.account.loginStatus,null);
  assert.ok(Object.isFrozen(result.reportedCapabilities));
});

test('catalogue rows are observational only; reject forged known quota, cloud, execution status and malformed capabilities',()=>{
  for(const invalid of [
    {...row(),canonicalId:'qwen:cloud'}, {...row(),remote_host:'host'}, {...row(),executionStatus:'tested'},
    {...row(),authorizationStatus:'allowed'}, {...row(),reportedCapabilities:['completion','cloud']},
    {...row(),reportedCapabilities:['completion','completion']},{...row(),reportedContextLength:0},
    {...row(),reportedRunner:'remote'}, {...row(),usage:{status:'unknown',used:null,remaining:0,limit:null,resetAt:null}},
    {...row(),billing:{status:'free',currency:null,cost:0}}, {...row(),account:{status:'known',id:'account',loginStatus:'logged_in'}}])assert.throws(()=>compareLocalModelInventoryCandidate(profile(),invalid));
  assert.equal(compareLocalModelInventoryCandidate(profile(),{...row(),reportedCapabilities:null}).reportedCapabilities,null);
});
