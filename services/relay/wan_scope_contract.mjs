// Pure WAN v1 scope and transcript contract. No DNS, socket, certificate,
// production listener or credentials read. Not a proof of possession itself.
// Caller-supplied trusted policy is a separate provisioning input, never QR.
import {createHash,createHmac,randomBytes} from 'node:crypto';
const VERSION=1,HEX32=/^[0-9a-f]{32}$/,HEX64=/^[0-9a-f]{64}$/,ACTOR=/^remote-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const exactRE=(v,re)=>typeof v==='string'&&re.exec(v)?.[0]===v;
const deny=()=>{throw Object.assign(Error('wan_scope_denied'),{code:'wan_scope_denied'});};
function fields(v,ks){try{if(!v||![Object.prototype,null].includes(Object.getPrototypeOf(v))||Reflect.ownKeys(v).length!==ks.length||ks.some(k=>!Object.hasOwn(Object.getOwnPropertyDescriptor(v,k)??{},'value')))return deny();return Object.fromEntries(ks.map(k=>[k,v[k]]));}catch{deny();}}
function dns(v){return typeof v==='string'&&v.length<=253&&v.includes('.')&&v.split('.').every(x=>x.length>=1&&x.length<=63&&!x.startsWith('xn--')&&/^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/.exec(x)?.[0]===x)&&/^[a-z]{2,63}$/.test(v.split('.').at(-1))&&!['local','localhost','onion'].includes(v.split('.').at(-1));}
const routeId=v=>exactRE(v,HEX32)&&v!=='0'.repeat(32);
const hex=v=>exactRE(v,HEX64);
const endpoint=host=>`https://${host}:443`;
export function createWANPolicy(raw){
  const p=fields(raw,['routeDomain','controlHost','outerTlsFingerprint']);
  if(!dns(p.routeDomain)||!dns(p.controlHost)||p.routeDomain===p.controlHost||p.controlHost.endsWith('.'+p.routeDomain)||!hex(p.outerTlsFingerprint)||p.routeDomain.length+33>253)deny();
  return Object.freeze(p);
}
export function randomWANRouteId(){let value;do{value=randomBytes(16).toString('hex');}while(!routeId(value));return value;}
// innerTlsFingerprint is exact leaf SHA256; expectedDnsSAN is derived, never
// accepted from a request. Actual certificate/trust evaluation is separate.
export function canonicalWANScope(raw,policy){
  const p=createWANPolicy(policy),s=fields(raw,['v','routeId','endpoint','innerTlsFingerprint','runtimeId','journalId']);
  const host=s.routeId+'.'+p.routeDomain;
  if(s.v!==VERSION||!routeId(s.routeId)||!dns(host)||s.endpoint!==endpoint(host)||![s.innerTlsFingerprint,s.runtimeId,s.journalId].every(hex)||s.innerTlsFingerprint===p.outerTlsFingerprint)deny();
  return Object.freeze(s);
}
export function expectedWANInnerDNS(scope,policy){const p=createWANPolicy(policy),s=canonicalWANScope(scope,p);return s.routeId+'.'+p.routeDomain;}
const safeTime=t=>Number.isSafeInteger(t)&&t>0;
function time(now,issued,expires,max){if(![now,issued,expires].every(safeTime)||issued>now||now>=expires||expires<=issued||expires-issued>max)deny();}
const encode=parts=>Buffer.from(JSON.stringify(parts),'utf8');
// Inner actor challenge: P-256 signature and atomic nonce consumption are
// deliberately not implemented; caller must not treat this transcript/digest
// as an authorization. Host nonce and actor/installation binding are exact.
export function wanDeviceTranscript(scope,policy,raw,{now}={}){
  const s=canonicalWANScope(scope,policy),d=fields(raw,['actorId','installationFingerprint','intent','nonce','issuedAt','expiresAt']);
  if(!exactRE(d.actorId,ACTOR)||!hex(d.installationFingerprint)||!['authenticate','renew'].includes(d.intent)||!hex(d.nonce))deny();
  time(now,d.issuedAt,d.expiresAt,60000);
  return encode(['axis/wan-device-proof/v1',s.v,s.routeId,s.endpoint,s.innerTlsFingerprint,s.runtimeId,s.journalId,d.actorId,d.installationFingerprint,d.intent,d.nonce,d.issuedAt,d.expiresAt]);
}
// Outer relay learns route + registration identifier, not inner actor,
// bearer, installation fingerprint, runtime or journal. Different key/domain.
export function wanRelayRegistrationTranscript(policy,raw,{now}={}){
  const p=createWANPolicy(policy),d=fields(raw,['routeId','controlEndpoint','registrationId','nonce','issuedAt','expiresAt']);
  if(!routeId(d.routeId)||d.controlEndpoint!==endpoint(p.controlHost)||!hex(d.registrationId)||!hex(d.nonce))deny();
  time(now,d.issuedAt,d.expiresAt,30000);
  return encode(['axis/wan-relay-registration/v1',VERSION,d.routeId,d.controlEndpoint,p.outerTlsFingerprint,d.registrationId,d.nonce,d.issuedAt,d.expiresAt]);
}
// A provisioned relay-only key must not be an admin or device bearer. API
// accepts exact 32-byte hex rather than the existing base64url bearer format;
// format alone does not prove key independence, which is a provisioning gate.
export function wanRelayRegistrationMAC(policy,raw,relayKey,clock){
  if(!hex(relayKey))deny();return createHmac('sha256',Buffer.from(relayKey,'hex')).update(wanRelayRegistrationTranscript(policy,raw,clock)).digest('hex');
}
export const wanTranscriptDigest=bytes=>createHash('sha256').update(bytes).digest('hex');
