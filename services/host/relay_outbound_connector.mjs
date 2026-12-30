// Opt-in host-owned outbound connector slice; never invoked by server startup.
// Only the fixture profile can start. The production candidate validates
// explicit DNS:443/pin/credential syntax but cannot connect: LAN V1 transport
// scopes cannot safely represent a stable relay route/DNS identity yet.
// Target is a module-owned dedicated existing remoteTransport, never an
// arbitrary port, admin listener, HTTP proxy, user filesystem or command.
// No automatic reconnect, replay, endpoint discovery or credential logging.
// Future host manager must bind this lifecycle to its exclusive runtime lock,
// authoritative V2 scope, and explicit local-admin control before activating
// any real deployment. Close it before draining the journal/host lock.
import tls from 'node:tls';
import net from 'node:net';
import {createHash,createPrivateKey,X509Certificate,timingSafeEqual} from 'node:crypto';
import {types} from 'node:util';
import {createRemoteTransport,closeRemoteTransport} from './remote_transport.mjs';

const HEX32=/^[a-f0-9]{32}$/, HEX64=/^[a-f0-9]{64}$/;
const valid=(v,re)=>typeof v==='string'&&re.exec(v)?.[0]===v;
const hash=v=>createHash('sha256').update(v).digest('hex');
const equal=(a,b)=>valid(a,HEX64)&&valid(b,HEX64)&&timingSafeEqual(Buffer.from(a,'hex'),Buffer.from(b,'hex'));
const SERVER_AUTH='1.3.6.1.5.5.7.3.1';
const MAX_STREAMS=4, MAX_TICKETS=64, MAX_BYTES=2*1024*1024;
const HANDSHAKE=1500, CONTROL_IDLE=30000, STREAM_LIFETIME=12000;

export class RelayOutboundError extends Error {
  constructor(code){super(code);this.name='RelayOutboundError';this.code=code;}
}
const fail=code=>{throw new RelayOutboundError(code);};
function fields(v,keys){
  try{
    if(!v||typeof v!=='object'||![Object.prototype,null].includes(Object.getPrototypeOf(v)))return null;
    const d=Object.getOwnPropertyDescriptors(v);
    if(Reflect.ownKeys(d).length!==keys.length||keys.some(k=>!Object.hasOwn(d,k)||!Object.hasOwn(d[k],'value')))return null;
    return Object.fromEntries(keys.map(k=>[k,d[k].value]));
  }catch{return null;}
}
function trueOnly(fn,...args){
  try{const value=fn(...args);if(value===true)return true;
    if(types.isPromise(value))Promise.prototype.then.call(value,undefined,()=>{});
  }catch{}
  return false;
}
function dnsName(v){
  return typeof v==='string'&&v.length<=253&&v.includes('.')&&!net.isIP(v)&&
    v.split('.').every(s=>s.length>=1&&s.length<=63&&/^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$/.test(s))&&
    /^[a-z]/.test(v.split('.').at(-1));
}
function certInfo(raw,fingerprint,servername,{inner=false,key}={}){
  try{
    const pem=Buffer.isBuffer(raw)?Buffer.from(raw):typeof raw==='string'?Buffer.from(raw,'utf8'):null;
    if(!pem||pem.length>16384||!/^-----BEGIN CERTIFICATE-----\r?\n[A-Za-z0-9+/=\r\n]+-----END CERTIFICATE-----\r?\n?$/.test(pem.toString('ascii')))throw Error();
    const cert=new X509Certificate(pem),from=Date.parse(cert.validFrom),until=Date.parse(cert.validTo);
    if(!Number.isFinite(from)||!Number.isFinite(until)||Date.now()<from||Date.now()>=until||cert.ca||
       !cert.keyUsage?.includes(SERVER_AUTH)||!equal(hash(cert.raw),fingerprint))throw Error();
    if(inner){
      if(cert.checkIP('127.0.0.1')!=='127.0.0.1'||!cert.checkPrivateKey(key))throw Error();
    }else if(cert.checkHost(servername,{subject:'never',wildcards:false})!==servername)throw Error();
    return {pem,from,until};
  }catch{fail('invalid_certificate');}
}
function configuration(raw){
  if(raw===undefined||fields(raw,['enabled'])?.enabled===false)return null;
  const c=fields(raw,['enabled','profile','host','port','servername','routeId','credential','credentialExpiresAt',
    'relayCertificate','relayFingerprint','runtimeId','journalId','innerFingerprint']);
  if(!c||c.enabled!==true||!['fixture-loopback-v0','relay-tls-v1'].includes(c.profile)||
    !valid(c.routeId,HEX32)||![c.credential,c.relayFingerprint,c.runtimeId,c.journalId,c.innerFingerprint].every(v=>valid(v,HEX64))||
    c.relayFingerprint===c.innerFingerprint||!dnsName(c.servername)||!Number.isSafeInteger(c.credentialExpiresAt)||
    c.credentialExpiresAt<=Date.now()||c.credentialExpiresAt>Date.now()+15*60*1000)fail('invalid_relay_configuration');
  if(c.profile==='fixture-loopback-v0'){
    if(c.host!=='127.0.0.1'||!Number.isSafeInteger(c.port)||c.port<32768||c.port>65535)fail('invalid_relay_configuration');
  }else{
    if(c.host!==c.servername||c.port!==443||/(?:^|\.)(?:localhost|local|test|invalid)$/.test(c.host))fail('invalid_relay_configuration');
  }
  const cert=certInfo(c.relayCertificate,c.relayFingerprint,c.servername);
  return Object.freeze({...c,relayCertificate:cert.pem,relayValidFrom:cert.from,relayValidUntil:cert.until});
}
// Safe metadata-only validation. No filesystem, DNS, socket or secret output.
export function inspectRelayOutboundConfiguration(raw){
  const c=configuration(raw);
  return c?Object.freeze({enabled:true,profile:c.profile,activation:c.profile==='fixture-loopback-v0'?'fixture_only':'blocked_new_scope_required'}):
    Object.freeze({enabled:false,activation:'disabled'});
}
function waitEvent(socket,event,ms){
  return new Promise((resolve,reject)=>{
    let done=false;
    const finish=ok=>{if(done)return;done=true;clearTimeout(timer);socket.removeListener(event,good);
      socket.removeListener('close',bad);socket.removeListener('error',bad);ok?resolve():reject(new RelayOutboundError('connection_failed'));};
    const good=()=>finish(true),bad=()=>finish(false);
    const timer=setTimeout(bad,ms);
    socket.once(event,good);socket.once('close',bad);socket.once('error',bad);
    if(socket.destroyed)bad();
  });
}
function line(socket,ms){
  return new Promise((resolve,reject)=>{
    let done=false,bytes=Buffer.alloc(0);
    const finish=(value,remainder)=>{
      if(done)return;done=true;clearTimeout(timer);socket.pause();socket.removeListener('data',data);
      socket.removeListener('close',bad);socket.removeListener('error',bad);
      if(value===null){reject(new RelayOutboundError('relay_protocol_failed'));return;}
      try{if(remainder?.length)socket.unshift(remainder);resolve(value);}
      catch{reject(new RelayOutboundError('relay_protocol_failed'));}
    };
    const bad=()=>finish(null),timer=setTimeout(bad,ms);
    const data=chunk=>{
      if(bytes.length+chunk.length>65536){bad();return;}
      bytes=Buffer.concat([bytes,chunk]);const end=bytes.indexOf(10);
      if(end<0){if(bytes.length>512)bad();return;}
      const value=bytes.subarray(0,end);
      if(end>512||value.some(x=>x<32||x>126)){bad();return;}
      finish(value.toString('ascii'),bytes.subarray(end+1));
    };
    socket.on('data',data);socket.once('close',bad);socket.once('error',bad);
    if(socket.destroyed)bad();else socket.resume();
  });
}
function bindLoopback(server){
  return new Promise((resolve,reject)=>{
    const good=()=>{server.removeListener('error',bad);resolve();};
    const bad=()=>{server.removeListener('listening',good);reject(new RelayOutboundError('bridge_bind_failed'));};
    server.once('listening',good);server.once('error',bad);
    try{server.listen({host:'127.0.0.1',port:0,exclusive:true});}catch{server.removeListener('listening',good);server.removeListener('error',bad);bad();}
  });
}

// Internal byte pump, exported for deterministic stream-double tests. No
// endpoint creation or I/O except writing the two already-owned streams.
// Check immediately before *each* downstream write, rather than a sibling
// data listener next to pipe(): destroying there does not prove that pipe's
// listener won't still write the rejected chunk in the same emit turn.
// Pause on writable backpressure, check again on drain before reading more.
// Bytes accepted earlier into kernel/TLS/writable buffers cannot be recalled.
export function createGatedRelayPump({left,right,isAllowed,maxBytes,onReject}){
  let stopped=false,total=0;
  const cleanup=[];
  function stop(){
    if(stopped)return;
    stopped=true;
    for(const remove of cleanup)remove();
    left.pause();right.pause();
  }
  function reject(){
    if(stopped)return;
    stop();onReject();
  }
  function allowed(){
    return !stopped&&!left.destroyed&&!right.destroyed&&
      trueOnly(isAllowed)&&!stopped&&!left.destroyed&&!right.destroyed;
  }
  function listen(socket,event,handler){
    socket.on(event,handler);cleanup.push(()=>socket.removeListener(event,handler));
  }
  function wire(source,dest){
    let blocked=false,ended=false;
    listen(source,'data',chunk=>{
      if(stopped)return;
      // No pipe or separate forwarding listener exists.
      if(blocked||ended||!Buffer.isBuffer(chunk)||chunk.length>maxBytes-total||!allowed()){
        reject();return;
      }
      total+=chunk.length;
      try{
        if(!dest.write(chunk)){
          blocked=true;source.pause();
        }
      }catch{reject();}
    });
    listen(dest,'drain',()=>{
      if(stopped||!blocked||ended)return;
      blocked=false;
      if(!allowed()){reject();return;}
      source.resume();
    });
    listen(source,'end',()=>{
      if(stopped||ended)return;
      ended=true;
      if(!allowed()){reject();return;}
      try{dest.end();}catch{reject();}
    });
  }
  left.pause();right.pause();
  wire(left,right);wire(right,left);
  if(!allowed())reject();
  else{left.resume();right.resume();}
  return Object.freeze({stop});
}

export function createRelayOutboundConnector(options={}){
  const o=fields(options,['configuration','fixtureBridge','authorizeLocal','isCurrent'])??fields(options,['configuration'])??fields(options,[]);
  if(!o)fail('invalid_relay_configuration');
  const c=configuration(o.configuration);
  if(!c){
    const observed=()=>Object.freeze({state:'disabled',reason:'not_enabled'});
    return Object.freeze({status:observed,start:async()=>fail('relay_disabled'),stop:async()=>observed(),close:async()=>observed()});
  }
  if(typeof o.authorizeLocal!=='function'||typeof o.isCurrent!=='function')fail('invalid_relay_configuration');
  const identity=Object.freeze({profile:c.profile,host:c.host,port:c.port,servername:c.servername,
    routeId:c.routeId,credentialDigest:hash(c.credential),credentialExpiresAt:c.credentialExpiresAt,
    relayFingerprint:c.relayFingerprint,innerFingerprint:c.innerFingerprint,runtimeId:c.runtimeId,journalId:c.journalId});
  let material=null;
  if(c.profile==='fixture-loopback-v0'){
    const m=fields(o.fixtureBridge,['key','certificate','authorize','onApproverRequest']);
    if(!m||typeof m.authorize!=='function'||typeof m.onApproverRequest!=='function')fail('invalid_bridge');
    try{
      const key=createPrivateKey(m.key);
      const cert=certInfo(m.certificate,c.innerFingerprint,null,{inner:true,key});
      material=Object.freeze({...m,key:key.export({type:'pkcs8',format:'pem'}),certificate:cert.pem,validFrom:cert.from,validUntil:cert.until});
    }catch{fail('invalid_bridge');}
  }else if(o.fixtureBridge!==null)fail('invalid_relay_configuration');
  let slot=null,retired=false,shutdownUnknown=false,lastReason='not_started';
  const status=()=>Object.freeze(slot?{state:slot.phase,...(slot.phase==='active'?{fixtureEndpoint:slot.scope.endpoint}:{}),streams:slot.streams.size}:
    {state:shutdownUnknown?'shutdown_unknown':retired?'closed':'idle',reason:lastReason});
  function intent(operation){return Object.freeze({operation,binding:identity});}
  function authority(context,operation){
    if(!trueOnly(o.authorizeLocal,context,intent(operation)))fail('relay_authority_required');
  }
  function current(s){
    const now=Date.now();
    return slot===s&&!s.cancelled&&!retired&&now<c.credentialExpiresAt&&now>=c.relayValidFrom&&now<c.relayValidUntil&&
      now>=material.validFrom&&now<material.validUntil&&trueOnly(o.isCurrent,s.context,intent('relay-outbound-current'))&&slot===s&&!s.cancelled&&!retired;
  }
  function requireCurrent(s){if(!current(s))fail('relay_scope_changed');}
  function tracked(s,socket){
    socket.on('error',()=>{});s.sockets.add(socket);
    socket.once('close',()=>s.sockets.delete(socket));
    if(s.cancelled)socket.destroy();
    return socket;
  }
  async function outer(s){
    requireCurrent(s);
    const socket=tracked(s,tls.connect({host:c.host,port:c.port,servername:c.servername,ca:c.relayCertificate,
      rejectUnauthorized:true,minVersion:'TLSv1.2',allowPartialTrustChain:true,
      checkServerIdentity:(_hostname,peer)=>tls.checkServerIdentity(c.servername,peer)||
        (peer.raw&&equal(hash(peer.raw),c.relayFingerprint)?undefined:new RelayOutboundError('relay_identity_denied'))}));
    try{
      await waitEvent(socket,'secureConnect',HANDSHAKE);
      requireCurrent(s);
      if(!socket.authorized||!equal(hash(socket.getPeerCertificate().raw),c.relayFingerprint))fail('relay_identity_denied');
      return socket;
    }catch{socket.destroy();fail('relay_connection_failed');}
  }
  function terminate(s,reason){
    if(s.cleanup)return s.cleanup;
    s.cancelled=true;s.phase='stopping';clearInterval(s.poll);
    for(const socket of s.sockets)socket.destroy();
    for(const stream of s.streams){stream.pump?.stop();clearTimeout(stream.timer);}
    s.streams.clear();
    s.cleanup=(async()=>{
      try{await s.bindFlight?.catch(()=>{});if(s.bridge)await closeRemoteTransport(s.bridge);}
      catch{shutdownUnknown=true;retired=true;fail('relay_shutdown_unknown');}
      finally{if(slot===s){slot=null;lastReason=shutdownUnknown?'bridge_close_unconfirmed':reason;}}
      return status();
    })();
    return s.cleanup;
  }
  function halt(s,reason){void terminate(s,reason).catch(()=>{});}
  function endStream(s,p){
    p.ended=true;p.pump?.stop();clearTimeout(p.timer);s.streams.delete(p);
    p.outer?.destroy();p.local?.destroy();
  }
  async function attach(s,p){
    try{
      requireCurrent(s);p.outer=await outer(s);requireCurrent(s);if(p.ended)fail('attach_expired');
      // The caller did not supply a port. The only target is the exact server
      // this slot created and bound exclusively to literal IPv4 loopback.
      const address=s.bridge.address();
      if(!s.bridge.listening||address?.address!=='127.0.0.1'||address.port!==s.bridgePort)fail('bridge_changed');
      p.local=tracked(s,net.createConnection({host:'127.0.0.1',port:s.bridgePort,family:4}));
      await waitEvent(p.local,'connect',HANDSHAKE);requireCurrent(s);if(p.ended)fail('attach_expired');
      if(!s.bridge.listening||s.bridge.address()?.port!==s.bridgePort)fail('bridge_changed');
      p.outer.write(`ATTACH ${c.routeId} ${c.credential} ${p.ticket}\n`);
      if(await line(p.outer,HANDSHAKE)!=='OK')fail('attach_denied');
      requireCurrent(s);if(p.ended)fail('attach_expired');
      p.local.once('close',()=>endStream(s,p));p.outer.once('close',()=>endStream(s,p));
      p.pump=createGatedRelayPump({left:p.outer,right:p.local,
        isAllowed:()=>!p.ended&&current(s)&&!p.ended,maxBytes:MAX_BYTES,
        onReject:()=>endStream(s,p)});
    }catch{endStream(s,p);}
  }
  async function control(s){
    try{
      while(current(s)){
        const raw=await line(s.control,CONTROL_IDLE);requireCurrent(s);
        const match=/^STREAM ([a-f0-9]{64})$/.exec(raw);
        if(!match||match[0]!==raw||s.tickets.has(match[1])||s.tickets.size>=MAX_TICKETS||s.streams.size>=MAX_STREAMS)
          fail('relay_protocol_failed');
        const p={ticket:match[1],outer:null,local:null,timer:null,ended:false,pump:null};
        s.tickets.add(p.ticket);s.streams.add(p);
        p.timer=setTimeout(()=>endStream(s,p),STREAM_LIFETIME);
        void attach(s,p);
      }
      halt(s,'scope_changed');
    }catch{if(!s.cancelled)halt(s,'control_lost_or_invalid');}
  }
  async function start(context){
    authority(context,'start-relay-outbound');
    if(c.profile!=='fixture-loopback-v0')fail('relay_scope_not_implemented');
    if(retired||slot)fail('relay_busy');
    const s={context,phase:'starting',cancelled:false,sockets:new Set(),streams:new Set(),tickets:new Set(),
      bridge:null,bindFlight:null,scope:null,poll:null,cleanup:null,control:null,bridgePort:null};
    slot=s;
    try{
      requireCurrent(s);
      s.bridge=createRemoteTransport({key:material.key,certificate:material.certificate,allowTestLoopback:true,
        getScope:()=>s.phase==='active'&&current(s)?s.scope:null,
        getInvitations:()=>null,authorize:material.authorize,onApproverRequest:material.onApproverRequest});
      s.bindFlight=bindLoopback(s.bridge);await s.bindFlight;requireCurrent(s);
      const address=s.bridge.address();
      if(address?.address!=='127.0.0.1'||!Number.isInteger(address.port))fail('bridge_changed');
      s.bridgePort=address.port;
      s.scope=Object.freeze({endpoint:`https://127.0.0.1:${address.port}`,tlsFingerprint:c.innerFingerprint,
        runtimeId:c.runtimeId,journalId:c.journalId});
      s.poll=setInterval(()=>{if(!current(s))halt(s,'scope_changed');},50);
      s.control=await outer(s);requireCurrent(s);
      s.control.write(`REGISTER ${c.routeId} ${c.credential}\n`);
      if(await line(s.control,HANDSHAKE)!=='OK')fail('registration_denied');
      requireCurrent(s);if(s.control.destroyed)fail('registration_denied');s.phase='active';
      s.control.once('close',()=>{if(!s.cancelled)halt(s,'control_lost_or_invalid');});
      void control(s);return status();
    }catch{
      await terminate(s,'start_failed').catch(()=>{});
      fail('relay_start_failed');
    }
  }
  async function stop(context){
    authority(context,'stop-relay-outbound');
    return slot?terminate(slot,'explicit_stop'):status();
  }
  async function close(){
    retired=true;
    return slot?terminate(slot,'host_shutdown'):status();
  }
  return Object.freeze({status,start,stop,close});
}
