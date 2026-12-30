// Test fixture only: wraps independently reusable explicit loopback modules.
import tls from 'node:tls';
import {createWANRelayIngress} from '../services/relay/wan_relay_ingress.mjs';
import {createWANOutboundService,fixtureRegister,fixtureAttach} from '../services/host/wan_outbound_service.mjs';
import {pin,hex,exact,fail,REQUEST,RESPONSE,send,line,pinned,listen,tracked,closeServer} from '../services/relay/wan_outer_protocol.mjs';
export {fixtureRegister,fixtureAttach};
export async function createWANPassthroughRelay(options){return createWANRelayIngress({...options,profile:'fixture-loopback-v1'}).start();}
export async function createWANPassthroughHost({fixtureOnly,relay,policy,outerCertificate,registration,innerCertificate,innerKey,scope,autoAttach=true,innerToken=null,holdResponse=false}){
  if(fixtureOnly!==true||scope.routeId!==registration.routeId||pin(innerCertificate)!==scope.innerTlsFingerprint||(innerToken!==null&&!hex(innerToken)))throw fail();const endpointSockets=new Set();let requests=0,closed=false;
  const endpoint=tls.createServer({key:innerKey,cert:innerCertificate,minVersion:'TLSv1.2',handshakeTimeout:1500},async socket=>{socket.on('error',()=>{});try{if(socket.servername!==scope.routeId+'.'+policy.routeDomain)throw fail();const r=await line(socket);if(!exact(r,innerToken===null?['request']:['request','innerToken'])||r.request!==REQUEST||(innerToken!==null&&r.innerToken!==innerToken))throw fail();requests++;if(!holdResponse){send(socket,{response:RESPONSE});socket.end();}}catch{socket.destroy();}});
  tracked(endpoint,endpointSockets);await listen(endpoint);
  const native=createWANOutboundService({fixtureOnly:true,profile:'fixture-loopback-v1',relay,policy,outerCertificate,registration,ownedBridge:endpoint,autoAttach});
  async function close(){if(closed)return;closed=true;await native.close();for(const s of endpointSockets)s.destroy();await closeServer(endpoint);}
  try{const control=await native.start();return Object.freeze({control,requests:()=>requests,status:native.status,close});}catch(e){await close();throw e;}
}
export async function fixturePhone({relay,policy,scope,certificate,request=true,servername=scope.routeId+'.'+policy.routeDomain,innerToken=null}){
  const s=await pinned({port:relay.ingressPort,host:servername,certificate,fingerprint:scope.innerTlsFingerprint});
  try{if(!request)return true;send(s,{request:REQUEST,...(innerToken===null?{}:{innerToken})});const result=await line(s);if(!exact(result,['response'])||result.response!==RESPONSE)throw fail();return true;}finally{s.destroy();}
}
