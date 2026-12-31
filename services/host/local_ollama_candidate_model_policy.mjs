// Pure model/descriptor/resource policy; no model file, process, network,
// registry, credentials or launch authority. The 7B artifact is an explicit
// separately reviewed candidate only, NOT an advertised/usable product model.
import {canonicalLocalModelProfileDescriptor} from './local_model_profile_contract.mjs';
const GiB=1073741824;
const assert=(yes,message)=>{if(!yes)throw Error(message);};
const sha=x=>typeof x==='string'&&/^[0-9a-f]{64}$/.exec(x)?.[0]===x;
const plain=x=>x!==null&&typeof x==='object'&&Object.getPrototypeOf(x)===Object.prototype;
const exact=(x,keys)=>plain(x)&&Reflect.ownKeys(x).length===keys.length&&keys.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(x,k)??{},'value'));

export const LIGHT_CANDIDATE=Object.freeze({
  model:'axis-qa-qwen:0.5b',weightSha256:'1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32',
  weightBytes:491400064,contextTokens:1024,maxOutputTokens:128,requestTimeoutMs:120000,
  productionAllowed:false
});
export const REGISTERED_7B_CANDIDATE=Object.freeze({
  model:'axis-qa-qwen:7b',weightSha256:'60e05f2100071479f596b964f89f510f057ce397ea22f2833a0cfe029bfc2463',
  weightBytes:4683074048,contextTokens:1024,maxOutputTokens:128,requestTimeoutMs:120000,
  requiredAvailableBytes:4683074048+1.5*GiB+2*GiB,
  // Own copy + import storage worst case, retaining two GiB free; the registry
  // artifact already exists at this point. Before actual import the first
  // copy has already been written, so one further weight is reserved.
  requiredInitialDiskBytes:2*4683074048+2*GiB,
  requiredImportDiskBytes:4683074048+2*GiB,
  productionAllowed:false,qualityNotTested:true
});

// Match an independently re-canonicalized registry descriptor to the one
// review-approved candidate pin. This pure check does not validate registry
// ownership, authorize execution or read/hash any file.
export function matchRegistered7BCandidateProfile(profile,profileId,descriptorDigest){
  assert(plain(profile)&&sha(profileId)&&sha(descriptorDigest),'invalid 7B prepared profile identity');
  const fields=Object.getOwnPropertyDescriptors(profile);
  assert(['profileId','descriptorDigest','descriptor'].every(k=>Object.hasOwn(fields[k]??{},'value')),'invalid 7B prepared profile fields');
  const canonical=canonicalLocalModelProfileDescriptor(fields.descriptor.value);
  assert(fields.profileId.value===profileId&&fields.descriptorDigest.value===descriptorDigest&&
    canonical.profileId===profileId&&canonical.descriptorDigest===descriptorDigest,'7B prepared profile digest mismatch');
  const d=canonical.descriptor,p=REGISTERED_7B_CANDIDATE;
  assert(d.artifact.weightSha256===p.weightSha256&&d.artifact.sizeBytes===p.weightBytes&&
    d.engine.kind==='ollama-macos-signed'&&d.engine.version==='0.40.26'&&
    d.limits.contextTokens===p.contextTokens&&d.limits.maxOutputTokens===p.maxOutputTokens&&d.limits.requestTimeoutMs===p.requestTimeoutMs,
    'prepared model is not the explicit 7B candidate');
  return p;
}

// Strict read-only vm_stat output parser. Use conservative free+inactive only,
// never memory_pressure percentage, swap, cached/disk space or guesses.
// No resource override / injectable production sampler is defined here.
export function parseMacCandidateMemory(vmStat,totalBytes){
  assert(typeof vmStat==='string'&&vmStat.length<=16384&&Number.isSafeInteger(totalBytes)&&totalBytes>0,'invalid candidate memory observation');
  const lines=vmStat.split('\n'), header=/^Mach Virtual Memory Statistics: \(page size of ([0-9]+) bytes\)$/.exec(lines[0]);
  assert(header,'invalid candidate vm_stat header');
  const pageBytes=Number(header[1]);
  assert([4096,16384].includes(pageBytes)&&String(pageBytes)===header[1]&&totalBytes%pageBytes===0,'invalid candidate page size');
  const count=label=>{
    const matches=lines.filter(line=>line.startsWith(label+':'));
    assert(matches.length===1,'missing or duplicate candidate memory counter');
    const m=/^[^:]+:[ \t]+(0|[1-9][0-9]*)\.$/.exec(matches[0]);
    assert(m&&m[0]===matches[0],'invalid candidate memory counter');
    const n=Number(m[1]);
    assert(Number.isSafeInteger(n)&&n>=0&&n<=totalBytes/pageBytes,'invalid candidate memory counter');
    return n;
  };
  const free=count('Pages free'),inactive=count('Pages inactive');
  const availableBytes=(free+inactive)*pageBytes;
  assert(Number.isSafeInteger(availableBytes)&&availableBytes<=totalBytes,'invalid candidate memory total');
  return Object.freeze({totalBytes,pageBytes,availableBytes});
}
export function hasRegistered7BMemory(observation){
  if(!exact(observation,['totalBytes','pageBytes','availableBytes']))return false;
  const {totalBytes,pageBytes,availableBytes}=observation;
  return Number.isSafeInteger(totalBytes)&&Number.isSafeInteger(availableBytes)&&[4096,16384].includes(pageBytes)&&
    totalBytes%pageBytes===0&&availableBytes%pageBytes===0&&availableBytes>=REGISTERED_7B_CANDIDATE.requiredAvailableBytes&&availableBytes<=totalBytes;
}
export function hasRegistered7BDisk(availableBlocks,blockBytes,stage){
  if(typeof availableBlocks!=='bigint'||typeof blockBytes!=='bigint'||availableBlocks<0n||blockBytes<=0n)return false;
  const threshold=stage==='before_copy'?REGISTERED_7B_CANDIDATE.requiredInitialDiskBytes:
    stage==='before_import'?REGISTERED_7B_CANDIDATE.requiredImportDiskBytes:null;
  return threshold!==null&&availableBlocks*blockBytes>=BigInt(threshold);
}

// Minimal header gate only. Digest of exact approved artifact remains the
// actual identity; a well-shaped header never grants parsing/launch authority.
export function validRegistered7BGGUFHeader(bytes){
  if(!Buffer.isBuffer(bytes)||bytes.length!==24||!bytes.subarray(0,4).equals(Buffer.from('GGUF')))return false;
  const version=bytes.readUInt32LE(4),tensors=bytes.readBigUInt64LE(8),metadata=bytes.readBigUInt64LE(16);
  return [2,3].includes(version)&&tensors>=1n&&tensors<=1000000n&&metadata>=1n&&metadata<=1000000n;
}
