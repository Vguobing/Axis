// Reusable relay component; only explicit private loopback fixture activation.
// No CLI, startup import, external bind, inner certificate/key or device bearer.
import net from 'node:net';
import tls from 'node:tls';
import {performance} from 'node:perf_hooks';
import {createWANPolicy,wanRelayRegistrationMAC} from './wan_scope_contract.mjs';
import {createWANClientHelloRouteParser} from './wan_client_hello_route.mjs';
import {createGatedRelayPump} from '../host/relay_outbound_connector.mjs';
import {id,pin,hex,equal,exact,fail,REQUEST,RESPONSE,PENDING_MS,STREAM_MS,MAX_BYTES,MAX_ROUTE,MAX_TOTAL,send,line,listen,tracked,closeServer,attachMAC,heartbeatMAC,exactDNSLeaf} from './wan_outer_protocol.mjs';
export function createWANRelayIngress(options={}){
  let instance=null,starting=false,retired=false,flight=null,closeFlight=null;
  return Object.freeze({status:()=>instance?instance.status():Object.freeze({state:retired?'closed':'disabled'}),
    async start(){if(retired||starting||instance||options.profile!=='fixture-loopback-v1'||options.fixtureOnly!==true)throw fail();starting=true;
      flight=startLoopbackRelay(options);try{const s=await flight;if(retired){await s.close();throw fail();}instance=s;return s;}finally{starting=false;}},
    close(){if(closeFlight)return closeFlight;retired=true;closeFlight=(async()=>{let pending;try{pending=await flight;}catch{}if(pending)await pending.close();if(instance&&instance!==pending)await instance.close();})();return closeFlight;}});
}
async function startLoopbackRelay({fixtureOnly,policy:raw,certificate,key,registrations}){
  if(fixtureOnly!==true)throw fail();const policy=createWANPolicy(raw);
  if(!exactDNSLeaf(certificate,policy.controlHost,policy.outerTlsFingerprint,key)||!Array.isArray(registrations)||registrations.length<1||registrations.length>4)throw fail();
  const allowed=new Map();for(const r of registrations){if(!exact(r,['routeId','registrationId','secret'])||!hex(r.routeId,32)||!hex(r.registrationId)||!hex(r.secret)||allowed.has(r.routeId))throw fail();allowed.set(r.routeId,Object.freeze({...r}));}
  let closed=false,markerSeen=false,bytesSeen=0,attached=0,denied=0,heartbeats=0,shutdown=null;const sockets=new Set(),controls=new Map(),pending=new Map(),active=new Set(),nonces=new Set();
  function current(c){return !closed&&!c.socket.destroyed&&controls.get(c.routeId)===c&&Date.now()<c.expiresAt&&performance.now()<c.monoDeadline;}
  function end(p){if(p.ended)return;p.ended=true;clearTimeout(p.timer);pending.delete(p.ticket);active.delete(p);p.pump?.stop();p.replay?.fill(0);p.replay=null;p.phone.destroy();p.host?.destroy();}
  function drop(c){if(controls.get(c.routeId)!==c)return;controls.delete(c.routeId);clearTimeout(c.timer);clearInterval(c.heartbeat);for(const p of [...pending.values(),...active])if(p.control===c)end(p);c.socket.destroy();}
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
        nonces.add(r.nonce);const c={routeId:r.routeId,registrationId:r.registrationId,expiresAt:r.expiresAt,monoDeadline:performance.now()+r.expiresAt-now,generation:id(),socket,timer:null,heartbeat:null,challenge:null};controls.set(c.routeId,c);
        c.timer=setTimeout(()=>drop(c),r.expiresAt-now);socket.once('close',()=>drop(c));send(socket,{type:'registered',generation:c.generation});
        // Short synthetic heartbeat budget only; production interval/lease is
        // a separate operating policy. Exactly one challenge outstanding.
        c.heartbeat=setInterval(()=>{if(!current(c)){drop(c);return;}const now=Date.now();if(c.challenge){if(now>=c.challenge.expiresAt)drop(c);return;}
          c.challenge=Object.freeze({challenge:id(),expiresAt:Math.min(now+500,c.expiresAt)});send(socket,{type:'ping',generation:c.generation,...c.challenge});},200);
        void(async()=>{try{while(current(c)){
          const pong=await line(socket,1200),ch=c.challenge;
          if(!current(c)||!ch||!exact(pong,['type','generation','challenge','expiresAt','mac'])||pong.type!=='pong'||pong.generation!==c.generation||pong.challenge!==ch.challenge||pong.expiresAt!==ch.expiresAt||Date.now()>=ch.expiresAt||!equal(pong.mac,heartbeatMAC(policy,a,c.generation,ch.challenge,ch.expiresAt,a.secret)))throw fail();
          c.challenge=null;heartbeats++;
        }}catch{drop(c);}})();return;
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
  function close(){if(shutdown)return shutdown;closed=true;shutdown=(async()=>{for(const c of [...controls.values()])drop(c);for(const p of [...pending.values(),...active])end(p);for(const s of sockets)s.destroy();await Promise.all([closeServer(outer),closeServer(ingress)]);})();return shutdown;}
  try{const outerPort=await listen(outer),ingressPort=await listen(ingress);return Object.freeze({outerPort,ingressPort,status:()=>Object.freeze({controls:controls.size,pending:pending.size,active:active.size,attached,denied,bytesSeen,markerSeen,heartbeats}),close});}catch(e){await close();throw e;}
}
