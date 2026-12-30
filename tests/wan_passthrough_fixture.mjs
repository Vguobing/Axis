// TEST ONLY: literal loopback, independent outer TLS registration and raw
// inner TLS passthrough. No production host, DNS, user token or arbitrary
// target. Relay component never receives the inner endpoint's private key.
import net from 'node:net';
import tls from 'node:tls';
import {once} from 'node:events';
import {createHash,createHmac,randomBytes,timingSafeEqual,X509Certificate} from 'node:crypto';
import {createWANPolicy,wanRelayRegistrationMAC} from '../services/relay/wan_scope_contract.mjs';
import {createWANClientHelloRouteParser} from '../services/relay/wan_client_hello_route.mjs';
import {createGatedRelayPump} from '../services/host/relay_outbound_connector.mjs';
const id=()=>randomBytes(32).toString('hex'),pin=cert=>createHash('sha256').update(new X509Certificate(cert).raw).digest('hex');
const hex=(v,n=64)=>typeof v==='string'&&v.length===n&&/^[a-f0-9]+$/.exec(v)?.[0]===v;
const equal=(a,b)=>hex(a)&&hex(b)&&timingSafeEqual(Buffer.from(a,'hex'),Buffer.from(b,'hex'));
const exact=(v,ks)=>v&&Object.getPrototypeOf(v)===Object.prototype&&Object.keys(v).length===ks.length&&ks.every(k=>Object.hasOwn(v,k));
const fail=()=>new Error('synthetic_wan_denied');
const REQUEST='AXIS_SYNTHETIC_WAN_REQUEST_V1',RESPONSE='AXIS_SYNTHETIC_WAN_RESPONSE_V1';
const PENDING_MS=900,STREAM_MS=5000,MAX_BYTES=1024*1024,MAX_ROUTE=2,MAX_TOTAL=4,MAX_SOCKET=16;
const send=(s,obj)=>s.write(JSON.stringify(obj)+'\n');
function line(s,ms=1000){return new Promise((resolve,reject)=>{
  let chunks=Buffer.alloc(0),done=false;const settle=(value,remainder)=>{if(done)return;done=true;clearTimeout(timer);s.pause();s.removeListener('data',data);s.removeListener('close',bad);s.removeListener('error',bad);if(value===null){reject(fail());return;}try{if(remainder?.length)s.unshift(remainder);resolve(value);}catch{reject(fail());}};
  const bad=()=>settle(null),timer=setTimeout(bad,ms);
  const data=b=>{if(chunks.length+b.length>32768){bad();return;}chunks=Buffer.concat([chunks,b]);const n=chunks.indexOf(10);if(n<0){if(chunks.length>2048)bad();return;}if(n>2048){bad();return;}try{const text=chunks.subarray(0,n).toString('utf8'),v=JSON.parse(text);if(JSON.stringify(v)!==text)throw fail();settle(v,chunks.subarray(n+1));}catch{bad();}};
  s.on('data',data);s.once('close',bad);s.once('error',bad);if(s.destroyed)bad();else s.resume();
});}
async function listen(server){server.listen(0,'127.0.0.1');await once(server,'listening');return server.address().port;}
function tracked(server,set){server.on('connection',s=>{s.on('error',()=>{});if(set.size>=MAX_SOCKET){s.destroy();return;}set.add(s);s.once('close',()=>set.delete(s));});}
function closeServer(server){return new Promise(r=>server.close(()=>r()));}
function attachMAC(policy,registration,ticket,generation,expiresAt,secret){return createHmac('sha256',Buffer.from(secret,'hex')).update(JSON.stringify(['axis/wan-fixture-attach/v1',registration.routeId,registration.registrationId,policy.controlHost,policy.outerTlsFingerprint,generation,ticket,expiresAt])).digest('hex');}
export async function createWANPassthroughRelay({fixtureOnly,policy:raw,certificate,key,registrations}){
  if(fixtureOnly!==true)throw fail();const policy=createWANPolicy(raw);
  if(pin(certificate)!==policy.outerTlsFingerprint||!Array.isArray(registrations)||registrations.length<1||registrations.length>4)throw fail();
  const allowed=new Map();for(const r of registrations){if(!exact(r,['routeId','registrationId','secret'])||!hex(r.routeId,32)||!hex(r.registrationId)||!hex(r.secret)||allowed.has(r.routeId))throw fail();allowed.set(r.routeId,Object.freeze({...r}));}
  let closed=false,markerSeen=false,bytesSeen=0,attached=0,denied=0;const sockets=new Set(),controls=new Map(),pending=new Map(),active=new Set(),nonces=new Set();
  function current(c){return !closed&&!c.socket.destroyed&&controls.get(c.routeId)===c&&Date.now()<c.expiresAt;}
  function end(p){if(p.ended)return;p.ended=true;clearTimeout(p.timer);pending.delete(p.ticket);active.delete(p);p.pump?.stop();p.replay?.fill(0);p.replay=null;p.phone.destroy();p.host?.destroy();}
  function drop(c){if(controls.get(c.routeId)!==c)return;controls.delete(c.routeId);clearTimeout(c.timer);for(const p of [...pending.values(),...active])if(p.control===c)end(p);c.socket.destroy();}
  function budget(c){return [...pending.values(),...active].filter(p=>p.control===c).length<MAX_ROUTE&&pending.size+active.size<MAX_TOTAL;}
  // Observe only declared synthetic marker presence and byte count. No
  // content, packet dumps or callback returning bytes. Keep bounded suffix
  // temporarily to test markers fragmented across data events.
  function watch(s){let suffix=Buffer.alloc(0);const observed=b=>{bytesSeen+=b.length;const data=Buffer.concat([suffix,b]);if(data.includes(REQUEST)||data.includes(RESPONSE))markerSeen=true;suffix=Buffer.from(data.subarray(Math.max(0,data.length-REQUEST.length)));};s.on('data',observed);s.once('close',()=>{suffix.fill(0);s.removeListener('data',observed);});return observed;}
  const outer=tls.createServer({key,cert:certificate,minVersion:'TLSv1.2',handshakeTimeout:1000},async socket=>{
    socket.on('error',()=>{});let p;
    try{
      if(closed||socket.remoteAddress!=='127.0.0.1'||socket.servername!==policy.controlHost)throw fail();const msg=await line(socket);
      if(exact(msg,['type','registration','mac'])&&msg.type==='register'){
        const r=msg.registration,a=allowed.get(r?.routeId),now=Date.now();if(!a||r.registrationId!==a.registrationId||controls.has(a.routeId)||r.expiresAt-now>15000||nonces.size>=64||nonces.has(r.nonce)||!equal(msg.mac,wanRelayRegistrationMAC(policy,r,a.secret,{now})))throw fail();
        nonces.add(r.nonce);const c={routeId:r.routeId,registrationId:r.registrationId,expiresAt:r.expiresAt,generation:id(),socket,timer:null};controls.set(c.routeId,c);
        c.timer=setTimeout(()=>drop(c),r.expiresAt-now);socket.once('close',()=>drop(c));send(socket,{type:'registered',generation:c.generation});socket.on('data',()=>drop(c));socket.resume();return;
      }
      if(!exact(msg,['type','routeId','registrationId','generation','ticket','expiresAt','mac'])||msg.type!=='attach'||!hex(msg.ticket)||!hex(msg.generation))throw fail();
      p=pending.get(msg.ticket);const c=p?.control,a=allowed.get(msg.routeId);
      if(!p||!a||!current(c)||p.ended||Date.now()>=p.expiresAt||msg.routeId!==c.routeId||msg.registrationId!==c.registrationId||msg.generation!==c.generation||msg.expiresAt!==p.expiresAt||!equal(msg.mac,attachMAC(policy,a,msg.ticket,msg.generation,msg.expiresAt,a.secret)))throw fail();
      // Burn before sending ACK or bytes; no second attach/replay on any loss.
      pending.delete(p.ticket);active.add(p);clearTimeout(p.timer);p.host=socket;attached++;
      p.timer=setTimeout(()=>end(p),STREAM_MS);socket.once('close',()=>end(p));
      send(socket,{type:'attached'});const replay=p.replay;p.replay=null;
      const observed=watch(socket);watch(p.phone);observed(replay); // same synthetic opaque bytes, no content output
      if(!current(c)||p.ended||replay.length>MAX_BYTES)throw fail();
      await new Promise((resolve,reject)=>socket.write(replay,e=>e?reject(e):resolve()));
      if(!current(c)||p.ended)throw fail();
      p.pump=createGatedRelayPump({left:p.phone,right:socket,isAllowed:()=>current(c)&&!p.ended,maxBytes:MAX_BYTES-replay.length,onReject:()=>end(p)});
    }catch{denied++;if(p?.host===socket)end(p);socket.destroy();}
  });
  const ingress=net.createServer(phone=>{
    phone.on('error',()=>{});if(closed||phone.remoteAddress!=='127.0.0.1'){phone.destroy();return;}
    const parser=createWANClientHelloRouteParser({policy,routes:[...allowed.keys()],timeoutMs:1000});let p=null;
    const timer=setTimeout(()=>{denied++;parser.close();phone.destroy();},1000);
    const data=chunk=>{
      const r=parser.feed(chunk);if(r.state==='need_more')return;
      clearTimeout(timer);phone.pause();phone.removeListener('data',data);
      const c=r.state==='route'?controls.get(r.routeId):null;
      if(!c||!current(c)||!budget(c)){denied++;parser.close();phone.destroy();return;}
      const replay=parser.takeReplay();if(!replay){denied++;phone.destroy();return;}
      const ticket=id(),expiresAt=Math.min(Date.now()+PENDING_MS,c.expiresAt);p={phone,control:c,ticket,expiresAt,replay,host:null,ended:false,pump:null,timer:null};
      pending.set(ticket,p);p.timer=setTimeout(()=>end(p),Math.max(0,expiresAt-Date.now()));phone.once('close',()=>end(p));
      send(c.socket,{type:'stream',ticket,expiresAt});
    };
    phone.on('data',data);phone.once('close',()=>{clearTimeout(timer);parser.close();if(p)end(p);});
  });
  tracked(outer,sockets);tracked(ingress,sockets);
  async function close(){if(closed)return;closed=true;for(const c of [...controls.values()])drop(c);for(const p of [...pending.values(),...active])end(p);for(const s of sockets)s.destroy();await Promise.all([closeServer(outer),closeServer(ingress)]);}
  try{const outerPort=await listen(outer),ingressPort=await listen(ingress);return Object.freeze({outerPort,ingressPort,status:()=>Object.freeze({controls:controls.size,pending:pending.size,active:active.size,attached,denied,bytesSeen,markerSeen}),close});}catch(e){await close();throw e;}
}
async function pinned({port,host,certificate,fingerprint}){
  if(pin(certificate)!==fingerprint)throw fail();const s=tls.connect({host:'127.0.0.1',port,servername:host,ca:certificate,rejectUnauthorized:true,minVersion:'TLSv1.2',allowPartialTrustChain:true,
    checkServerIdentity:(_name,peer)=>tls.checkServerIdentity(host,peer)||(!equal(createHash('sha256').update(peer.raw).digest('hex'),fingerprint)?fail():undefined)});s.on('error',()=>{});const timer=setTimeout(()=>s.destroy(fail()),1500);
  try{await once(s,'secureConnect');if(!s.authorized||!equal(createHash('sha256').update(s.getPeerCertificate().raw).digest('hex'),fingerprint))throw fail();return s;}catch(e){s.destroy();throw e;}finally{clearTimeout(timer);}
}
export async function fixtureRegister({relay,policy,certificate,registration,secret=registration.secret,nonce=id(),ttl=10000}){
  const s=await pinned({port:relay.outerPort,host:policy.controlHost,certificate,fingerprint:policy.outerTlsFingerprint});
  const issuedAt=Date.now(),r={routeId:registration.routeId,controlEndpoint:`https://${policy.controlHost}:443`,registrationId:registration.registrationId,nonce,issuedAt,expiresAt:issuedAt+ttl};
  try{send(s,{type:'register',registration:r,mac:wanRelayRegistrationMAC(policy,r,secret,{now:issuedAt})});const result=await line(s);if(!exact(result,['type','generation'])||result.type!=='registered'||!hex(result.generation))throw fail();
    return Object.freeze({socket:s,generation:result.generation,next:()=>line(s,2000),close:()=>s.destroy()});}catch(e){s.destroy();throw e;}
}
export async function fixtureAttach({relay,policy,certificate,registration,control,ticket,secret=registration.secret}){
  const s=await pinned({port:relay.outerPort,host:policy.controlHost,certificate,fingerprint:policy.outerTlsFingerprint});
  try{send(s,{type:'attach',routeId:registration.routeId,registrationId:registration.registrationId,generation:control.generation,ticket:ticket.ticket,expiresAt:ticket.expiresAt,mac:attachMAC(policy,registration,ticket.ticket,control.generation,ticket.expiresAt,secret)});const r=await line(s);if(!exact(r,['type'])||r.type!=='attached')throw fail();return s;}catch(e){s.destroy();throw e;}
}
export async function createWANPassthroughHost({fixtureOnly,relay,policy,outerCertificate,registration,innerCertificate,innerKey,scope,autoAttach=true}){
  if(fixtureOnly!==true||scope.routeId!==registration.routeId||pin(innerCertificate)!==scope.innerTlsFingerprint)throw fail();const endpointSockets=new Set(),dataSockets=new Set();let requests=0,closed=false,control=null;
  const endpoint=tls.createServer({key:innerKey,cert:innerCertificate,minVersion:'TLSv1.2',handshakeTimeout:1500},async socket=>{socket.on('error',()=>{});try{if(socket.servername!==scope.routeId+'.'+policy.routeDomain)throw fail();const r=await line(socket);if(!exact(r,['request'])||r.request!==REQUEST)throw fail();requests++;send(socket,{response:RESPONSE});socket.end();}catch{socket.destroy();}});
  tracked(endpoint,endpointSockets);const port=await listen(endpoint);
  async function attach(ticket){let out,local;try{out=await fixtureAttach({relay,policy,certificate:outerCertificate,registration,control,ticket});if(closed)throw fail();dataSockets.add(out);
      // Only target is the private endpoint this fixture created itself.
      local=net.connect(port,'127.0.0.1');local.on('error',()=>{});dataSockets.add(local);await once(local,'connect');if(closed)throw fail();
      const end=()=>{out.destroy();local.destroy();dataSockets.delete(out);dataSockets.delete(local);};out.once('close',end);local.once('close',end);
      createGatedRelayPump({left:out,right:local,isAllowed:()=>!closed&&!control.socket.destroyed,maxBytes:MAX_BYTES,onReject:end});
    }catch{out?.destroy();local?.destroy();dataSockets.delete(out);dataSockets.delete(local);}}
  async function close(){if(closed)return;closed=true;control?.close();for(const s of dataSockets)s.destroy();for(const s of endpointSockets)s.destroy();await closeServer(endpoint);}
  try{control=await fixtureRegister({relay,policy,certificate:outerCertificate,registration});if(autoAttach)void(async()=>{try{while(!closed){const ticket=await line(control.socket,10000);if(!exact(ticket,['type','ticket','expiresAt'])||ticket.type!=='stream'||!hex(ticket.ticket))throw fail();void attach(ticket);}}catch{control.close();for(const s of dataSockets)s.destroy();}})();
    return Object.freeze({control,requests:()=>requests,close});}catch(e){await close();throw e;}
}
export async function fixturePhone({relay,policy,scope,certificate,request=true,servername=scope.routeId+'.'+policy.routeDomain}){
  const s=await pinned({port:relay.ingressPort,host:servername,certificate,fingerprint:scope.innerTlsFingerprint});
  try{if(!request)return true;send(s,{request:REQUEST});const result=await line(s);if(!exact(result,['response'])||result.response!==RESPONSE)throw fail();return true;}finally{s.destroy();}
}
