// Offline policy + no-capability denials only. No file hashes of real models,
// actual memory sampler, model daemon, external network, or user data.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import {canonicalLocalModelProfileDescriptor} from '../services/host/local_model_profile_contract.mjs';
import {LIGHT_CANDIDATE,REGISTERED_7B_CANDIDATE,matchRegistered7BCandidateProfile,parseMacCandidateMemory,hasRegistered7BMemory,hasRegistered7BDisk,validRegistered7BGGUFHeader} from '../services/host/local_ollama_candidate_model_policy.mjs';
import {openLocalOllamaCandidateRuntime,openRegisteredLocalOllama7BCandidateRuntime} from '../services/host/local_ollama_candidate_runtime.mjs';
import {createLocalModelArtifactRegistry,createSyntheticLocalModelArtifactRegistry,isLocalModelArtifactRegistry} from '../services/host/local_model_artifact_registry.mjs';
const hex=c=>c.repeat(64), GiB=1073741824, p=REGISTERED_7B_CANDIDATE;
function descriptor({hash=p.weightSha256,size=p.weightBytes,context=1024,maxOutputTokens=128,requestTimeoutMs=120000}={}){
  return canonicalLocalModelProfileDescriptor({
    schema:'axis-local-model-profile-v1',displayName:'Qwen2.5-Coder 7B candidate',
    artifact:{kind:'owner-selected-gguf',referenceId:hex('a'),weightSha256:hash,sizeBytes:size},
    engine:{kind:'ollama-macos-signed',version:'0.40.26'},
    limits:{contextTokens:context,maxOutputTokens,requestTimeoutMs}
  });
}
test('exact fixed 0.5B default and explicit 7B independent pin; no generic prepared model selection',async()=>{
  assert.ok(Object.isFrozen(LIGHT_CANDIDATE)&&Object.isFrozen(p));
  assert.equal(LIGHT_CANDIDATE.model,'axis-qa-qwen:0.5b');
  assert.equal(LIGHT_CANDIDATE.weightBytes,491400064);
  assert.equal(LIGHT_CANDIDATE.weightSha256,'1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32');
  assert.equal(p.model,'axis-qa-qwen:7b');assert.equal(p.weightBytes,4683074048);
  assert.equal(p.weightSha256,'60e05f2100071479f596b964f89f510f057ce397ea22f2833a0cfe029bfc2463');
  assert.equal(p.requiredAvailableBytes,8441170432);
  assert.equal(p.productionAllowed,false);assert.equal(p.qualityNotTested,true);
  const good=descriptor();assert.equal(matchRegistered7BCandidateProfile(good,good.profileId,good.descriptorDigest),p);
  for(const changed of [descriptor({hash:LIGHT_CANDIDATE.weightSha256,size:LIGHT_CANDIDATE.weightBytes}),descriptor({hash:hex('b')}),descriptor({size:p.weightBytes+1}),descriptor({context:512}),descriptor({maxOutputTokens:64}),descriptor({requestTimeoutMs:1000})]){
    assert.throws(()=>matchRegistered7BCandidateProfile(changed,changed.profileId,changed.descriptorDigest),/not the explicit 7B/);
  }
  assert.throws(()=>matchRegistered7BCandidateProfile(good,hex('f'),good.descriptorDigest),/digest mismatch/);
  const forged={...good,descriptorDigest:hex('f')};
  assert.throws(()=>matchRegistered7BCandidateProfile(forged,good.profileId,hex('f')),/digest mismatch/);
  await assert.rejects(openLocalOllamaCandidateRuntime({modelFile:'/tmp/not-used.gguf',profile:p}),/explicit absolute local GGUF required/);
});
test('strict conservative vm_stat free+inactive; exact page-rounded threshold, reject malformed/missing/forged',()=>{
  const total=16*GiB,page=16384,limit=Math.ceil(p.requiredAvailableBytes/page);
  const vm=(free,inactive,header=page)=>`Mach Virtual Memory Statistics: (page size of ${header} bytes)\nPages free:  ${free}.\nPages active:  100.\nPages inactive:  ${inactive}.\nPages speculative:  400.\n`;
  const observed=parseMacCandidateMemory(vm(7203,216762),total);
  assert.equal(observed.availableBytes,(7203+216762)*page);assert.equal(hasRegistered7BMemory(observed),false);
  assert.equal(hasRegistered7BMemory(parseMacCandidateMemory(vm(0,limit-1),total)),false);
  assert.equal(hasRegistered7BMemory(parseMacCandidateMemory(vm(0,limit),total)),true);
  assert.equal(hasRegistered7BMemory(parseMacCandidateMemory(vm(1,limit),total)),true);
  assert.equal(hasRegistered7BMemory({...observed,availableBytes:total+page}),false);
  assert.equal(hasRegistered7BMemory({...observed,availableBytes:total,override:true}),false);
  assert.equal(hasRegistered7BMemory({...observed,availableBytes:total-1}),false);
  for(const malformed of [vm(1,2,8192),vm(1,2,4096)+'Pages free: 1.\n',vm('01',2),vm('-1',2),vm(1,2).replace('Pages inactive:  2.','Pages inactive:  unknown'),vm(1,1048576),vm(1048577,0),vm(1,0).replace('Pages free:','Pages missing:'),'metadata-only']){
    assert.throws(()=>parseMacCandidateMemory(malformed,total),/candidate/);
  }
  assert.throws(()=>parseMacCandidateMemory(vm(0,limit),total+1),/candidate/);
});
test('disk headroom stage policy and minimum GGUF v2/v3 header (not authority)',()=>{
  const b=4096n;
  for(const [stage,bytes] of [['before_copy',p.requiredInitialDiskBytes],['before_import',p.requiredImportDiskBytes]]){
    const blocks=(BigInt(bytes)+b-1n)/b;
    assert.equal(hasRegistered7BDisk(blocks,b,stage),true);
    assert.equal(hasRegistered7BDisk(blocks-1n,b,stage),false);
  }
  assert.equal(hasRegistered7BDisk(999999n,b,'unknown'),false);
  assert.equal(hasRegistered7BDisk(999999,4096,'before_copy'),false);
  function header(version,tensors,metadata){const h=Buffer.alloc(24);h.write('GGUF');h.writeUInt32LE(version,4);h.writeBigUInt64LE(tensors,8);h.writeBigUInt64LE(metadata,16);return h;}
  assert.equal(validRegistered7BGGUFHeader(header(2,1n,1n)),true);
  assert.equal(validRegistered7BGGUFHeader(header(3,1n,1n)),true);
  for(const h of [null,Buffer.alloc(24),header(1,1n,1n),header(3,0n,1n),header(3,1n,0n),header(3,1000001n,1n),header(3,1n,1n).subarray(0,23)])assert.equal(validRegistered7BGGUFHeader(h),false);
});
test('7B owner-only entry rejects fake registry, caller paths/override, synthetic registry and unknown real prepared identity before model launch',async()=>{
  const good=descriptor();let invoked=0;
  const fake={resolvePreparedProfile(){invoked++;throw Error('fake must not run');}};
  for(const options of [{registry:fake,profileId:good.profileId,descriptorDigest:good.descriptorDigest},
    {registry:fake,profileId:good.profileId,descriptorDigest:good.descriptorDigest,modelFile:'/tmp/not-used'},
    {registry:fake,profileId:good.profileId,descriptorDigest:good.descriptorDigest,resourceProbe:()=>({})},
    {registry:fake,profileId:good.profileId,descriptorDigest:good.descriptorDigest,approved:true},
    {get registry(){invoked++;return fake;},profileId:good.profileId,descriptorDigest:good.descriptorDigest}]){
    await assert.rejects(openRegisteredLocalOllama7BCandidateRuntime(options),/explicit registered 7B owner candidate required/);
  }
  assert.equal(invoked,0);
  // Synthetic and real empty registries are isolated metadata-only test roots.
  // No test accesses a real weight or the vm_stat sampler.
  const synthetic=await createSyntheticLocalModelArtifactRegistry(),real=await createLocalModelArtifactRegistry();
  try{
    assert.equal(isLocalModelArtifactRegistry(synthetic),false);assert.equal(isLocalModelArtifactRegistry(real),true);
    await assert.rejects(openRegisteredLocalOllama7BCandidateRuntime({registry:synthetic,profileId:good.profileId,descriptorDigest:good.descriptorDigest}),/explicit registered 7B owner candidate required/);
    await assert.rejects(openRegisteredLocalOllama7BCandidateRuntime({registry:real,profileId:good.profileId,descriptorDigest:good.descriptorDigest}),/prepared profile unknown or stale/);
  }finally{await synthetic.close();await real.close();await fs.rm(synthetic.registryPath,{recursive:true,force:true});await fs.rm(real.registryPath,{recursive:true,force:true});}
});
