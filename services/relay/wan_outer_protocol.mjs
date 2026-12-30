// Explicit loopback fixture protocol utilities only. No I/O on import.
import tls from 'node:tls';
import {once} from 'node:events';
import {createHash,createHmac,createPrivateKey,randomBytes,timingSafeEqual,X509Certificate} from 'node:crypto';
export const id=()=>randomBytes(32).toString('hex'),pin=cert=>createHash('sha256').update(new X509Certificate(cert).raw).digest('hex');
export const hex=(v,n=64)=>typeof v==='string'&&v.length===n&&/^[a-f0-9]+$/.exec(v)?.[0]===v;
export const equal=(a,b)=>hex(a)&&hex(b)&&timingSafeEqual(Buffer.from(a,'hex'),Buffer.from(b,'hex'));
export const exact=(v,ks)=>v&&Object.getPrototypeOf(v)===Object.prototype&&Object.keys(v).length===ks.length&&ks.every(k=>Object.hasOwn(v,k));
export const fail=()=>new Error('synthetic_wan_denied');
export const REQUEST='AXIS_SYNTHETIC_WAN_REQUEST_V1',RESPONSE='AXIS_SYNTHETIC_WAN_RESPONSE_V1';
export const PENDING_MS=900,STREAM_MS=5000,MAX_BYTES=1024*1024,MAX_ROUTE=2,MAX_TOTAL=4,MAX_SOCKET=16;
export const send=(s,obj)=>s.write(JSON.stringify(obj)+'\n');
export function line(s,ms=1000){return new Promise((resolve,reject)=>{
  let chunks=Buffer.alloc(0),done=false;const settle=(value,remainder)=>{if(done)return;done=true;clearTimeout(timer);s.pause();s.removeListener('data',data);s.removeListener('close',bad);s.removeListener('error',bad);if(value===null){reject(fail());return;}try{if(remainder?.length)s.unshift(remainder);resolve(value);}catch{reject(fail());}};
  const bad=()=>settle(null),timer=setTimeout(bad,ms);
  const data=b=>{if(chunks.length+b.length>32768){bad();return;}chunks=Buffer.concat([chunks,b]);const n=chunks.indexOf(10);if(n<0){if(chunks.length>2048)bad();return;}if(n>2048){bad();return;}try{const text=chunks.subarray(0,n).toString('utf8'),v=JSON.parse(text);if(JSON.stringify(v)!==text)throw fail();settle(v,chunks.subarray(n+1));}catch{bad();}};
  s.on('data',data);s.once('close',bad);s.once('error',bad);if(s.destroyed)bad();else s.resume();
});}
export async function listen(server){server.listen(0,'127.0.0.1');await once(server,'listening');return server.address().port;}
export function tracked(server,set){server.on('connection',s=>{s.on('error',()=>{});if(set.size>=MAX_SOCKET){s.destroy();return;}set.add(s);s.once('close',()=>set.delete(s));});}
export function closeServer(server){return new Promise(r=>server.close(()=>r()));}
export function attachMAC(policy,registration,ticket,generation,expiresAt,secret){return createHmac('sha256',Buffer.from(secret,'hex')).update(JSON.stringify(['axis/wan-fixture-attach/v1',registration.routeId,registration.registrationId,policy.controlHost,policy.outerTlsFingerprint,generation,ticket,expiresAt])).digest('hex');}
export function exactDNSLeaf(certificate,host,fingerprint,key=null){
  try{const leaf=new X509Certificate(certificate),now=Date.now();return pin(certificate)===fingerprint&&!leaf.ca&&leaf.subjectAltName==='DNS:'+host&&leaf.checkHost(host,{subject:'never',wildcards:false})===host&&leaf.keyUsage?.length===1&&leaf.keyUsage[0]==='1.3.6.1.5.5.7.3.1'&&Date.parse(leaf.validFrom)<=now&&now<Date.parse(leaf.validTo)&&(key===null||leaf.checkPrivateKey(createPrivateKey(key)));}catch{return false;}
}
export async function pinned({port,host,certificate,fingerprint}){
  if(!Number.isInteger(port)||port<1024||port>65535||!exactDNSLeaf(certificate,host,fingerprint))throw fail();const s=tls.connect({host:'127.0.0.1',port,servername:host,ca:certificate,rejectUnauthorized:true,minVersion:'TLSv1.2',allowPartialTrustChain:true,
    checkServerIdentity:(_name,peer)=>tls.checkServerIdentity(host,peer)||(!equal(createHash('sha256').update(peer.raw).digest('hex'),fingerprint)?fail():undefined)});s.on('error',()=>{});const timer=setTimeout(()=>s.destroy(fail()),1500);
  try{await once(s,'secureConnect');if(!s.authorized||!equal(createHash('sha256').update(s.getPeerCertificate().raw).digest('hex'),fingerprint))throw fail();return s;}catch(e){s.destroy();throw e;}finally{clearTimeout(timer);}
}
export function heartbeatMAC(policy,registration,generation,challenge,expiresAt,secret){return createHmac('sha256',Buffer.from(secret,'hex')).update(JSON.stringify(['axis/wan-fixture-heartbeat/v1',registration.routeId,registration.registrationId,policy.outerTlsFingerprint,generation,challenge,expiresAt])).digest('hex');}
