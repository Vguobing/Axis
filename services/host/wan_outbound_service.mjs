// Reusable Mac outbound component, no default I/O or production activation.
// Explicit fixture-only start, trusted owned bridge object; never target URI.
import net from 'node:net';
import tls from 'node:tls';
import {once} from 'node:events';
import {wanRelayRegistrationMAC} from '../relay/wan_scope_contract.mjs';
import {createGatedRelayPump} from './relay_outbound_connector.mjs';
import {id,hex,exact,fail,send,line,pinned,attachMAC,heartbeatMAC,MAX_BYTES} from '../relay/wan_outer_protocol.mjs';
export async function fixtureRegister({relay,policy,certificate,registration,secret=registration.secret,nonce=id(),ttl=10000,respondHeartbeat=true}){
  const s=await pinned({port:relay.outerPort,host:policy.controlHost,certificate,fingerprint:policy.outerTlsFingerprint});
  const issuedAt=Date.now(),r={routeId:registration.routeId,controlEndpoint:`https://${policy.controlHost}:443`,registrationId:registration.registrationId,nonce,issuedAt,expiresAt:issuedAt+ttl};
  try{send(s,{type:'register',registration:r,mac:wanRelayRegistrationMAC(policy,r,secret,{now:issuedAt})});const result=await line(s);if(!exact(result,['type','generation'])||result.type!=='registered'||!hex(result.generation))throw fail();
    const generation=result.generation,queue=[];let waiter=null,closed=false,heartbeats=0;
    function terminate(){if(closed)return;closed=true;s.destroy();if(waiter){clearTimeout(waiter.timer);waiter.reject(fail());waiter=null;}queue.length=0;}
    s.once('close',terminate);
    void(async()=>{try{while(!closed){const m=await line(s,1200);
      if(exact(m,['type','generation','challenge','expiresAt'])&&m.type==='ping'){
        const now=Date.now();if(m.generation!==generation||!hex(m.challenge)||!Number.isSafeInteger(m.expiresAt)||m.expiresAt<=now||m.expiresAt-now>500)throw fail();
        if(respondHeartbeat){send(s,{type:'pong',generation,challenge:m.challenge,expiresAt:m.expiresAt,mac:heartbeatMAC(policy,registration,generation,m.challenge,m.expiresAt,secret)});heartbeats++;}continue;
      }
      if(!exact(m,['type','ticket','expiresAt'])||m.type!=='stream'||!hex(m.ticket)||!Number.isSafeInteger(m.expiresAt)||Date.now()>=m.expiresAt)throw fail();
      if(waiter){clearTimeout(waiter.timer);const w=waiter;waiter=null;w.resolve(m);}else{if(queue.length>=4)throw fail();queue.push(m);}
    }}catch{terminate();}})();
    function next(waitMs=2000){if(closed||waiter||!Number.isSafeInteger(waitMs)||waitMs<1||waitMs>15000)return Promise.reject(fail());if(queue.length)return Promise.resolve(queue.shift());return new Promise((resolve,reject)=>{waiter={resolve,reject,timer:setTimeout(()=>{waiter=null;reject(fail());},waitMs)};});}
    return Object.freeze({socket:s,generation,next,heartbeats:()=>heartbeats,close:terminate});}catch(e){s.destroy();throw e;}
}
export async function fixtureAttach({relay,policy,certificate,registration,control,ticket,secret=registration.secret}){
  const s=await pinned({port:relay.outerPort,host:policy.controlHost,certificate,fingerprint:policy.outerTlsFingerprint});
  try{send(s,{type:'attach',routeId:registration.routeId,registrationId:registration.registrationId,generation:control.generation,ticket:ticket.ticket,expiresAt:ticket.expiresAt,mac:attachMAC(policy,registration,ticket.ticket,control.generation,ticket.expiresAt,secret)});const r=await line(s);if(!exact(r,['type'])||r.type!=='attached')throw fail();return s;}catch(e){s.destroy();throw e;}
}
export function createWANOutboundService(options={}){
  let closed=false,starting=false,control=null,flight=null,closeFlight=null,bridge=null,port=null;const sockets=new Set(),attaching=new Set();let attached=0;
  function current(){const a=bridge?.address();return !closed&&control&&!control.socket.destroyed&&bridge.listening&&a?.address==='127.0.0.1'&&a.port===port;}
  async function attach(ticket){let out,local;try{if(!current()||sockets.size>=4)throw fail();out=await fixtureAttach({...options,certificate:options.outerCertificate,control,ticket});if(!current())throw fail();sockets.add(out);
      local=net.connect(port,'127.0.0.1');local.on('error',()=>{});sockets.add(local);await once(local,'connect');if(!current())throw fail();attached++;
      const end=()=>{out.destroy();local.destroy();sockets.delete(out);sockets.delete(local);};out.once('close',end);local.once('close',end);
      createGatedRelayPump({left:out,right:local,isAllowed:()=>current(),maxBytes:MAX_BYTES,onReject:end});
    }catch{out?.destroy();local?.destroy();sockets.delete(out);sockets.delete(local);}}
  async function start(){if(closed||starting||control||options.fixtureOnly!==true||options.profile!=='fixture-loopback-v1')throw fail();starting=true;
    bridge=options.ownedBridge;const a=bridge?.address();if(!(bridge instanceof tls.Server)||!bridge.listening||a?.address!=='127.0.0.1'||!Number.isInteger(a.port)){starting=false;throw fail();}port=a.port;
    try{flight=fixtureRegister({...options,certificate:options.outerCertificate});const c=await flight;if(closed){c.close();throw fail();}control=c;
      control.socket.once('close',()=>{for(const s of sockets)s.destroy();});
      if(options.autoAttach!==false)void(async()=>{try{while(current()){const t=await control.next(15000);const p=attach(t);attaching.add(p);try{await p;}finally{attaching.delete(p);}}}catch{control.close();for(const s of sockets)s.destroy();}})();
      return control;
    }finally{starting=false;}}
  function close(){if(closeFlight)return closeFlight;closed=true;closeFlight=(async()=>{try{const pending=await flight;pending?.close();}catch{}control?.close();for(const s of sockets)s.destroy();await Promise.allSettled([...attaching]);})();return closeFlight;}
  return Object.freeze({status:()=>Object.freeze({state:closed?'closed':current()?'active':control?'offline':'disabled',attached,heartbeats:control?.heartbeats()??0}),start,close});
}
