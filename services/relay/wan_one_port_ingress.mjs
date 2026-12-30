// Independent explicit fixture-only single-port front. Simulates a future 443
// demux using only literal 127.0.0.1 ephemeral sockets. No TLS termination,
// DNS, credentials forwarded to parser, public listen, CLI or startup wiring.
import net from 'node:net';
import {once} from 'node:events';
import {performance} from 'node:perf_hooks';
import {createWANPolicy} from './wan_scope_contract.mjs';
import {createWANIngressHelloClassifier} from './wan_client_hello_route.mjs';
import {createWANRelayIngress} from './wan_relay_ingress.mjs';
import {createGatedRelayPump} from '../host/relay_outbound_connector.mjs';
const MAX_CLIENTS=16,MAX_BYTES=2*1024*1024,CLASSIFY_MS=1000,CONNECT_MS=750,STREAM_MS=18000;
const fail=()=>new Error('synthetic_front_denied');
export function createWANOnePortIngress(options={}){
  let backend=null,front=null,ports=null,starting=false,retired=false,shutdown=null,startFlight=null,cleanupFlight=null;
  let controlHints=0,routeHints=0,denied=0;const slots=new Set();
  function closeSlot(x){if(x.closed)return;x.closed=true;slots.delete(x);clearTimeout(x.timer);x.classifier?.close();x.pump?.stop();x.client.destroy();x.target?.destroy();}
  const current=x=>!retired&&!x.closed&&slots.has(x)&&front?.listening&&performance.now()<x.deadline;
  function arm(x,ms){clearTimeout(x.timer);x.deadline=performance.now()+ms;x.timer=setTimeout(()=>closeSlot(x),ms);}
  function status(){return Object.freeze({...(ports&&backend?backend.status():{}),state:retired?'closed':front?.listening?'active':'disabled',frontClients:slots.size,controlHints,routeHints,frontDenied:denied});}
  function start(){
    if(retired||starting||front||options.fixtureOnly!==true||options.profile!=='fixture-loopback-v1')return Promise.reject(fail());starting=true;
    startFlight=(async()=>{
    try{
    const policy=createWANPolicy(options.policy),routes=options.registrations.map(r=>r.routeId);
    // Construct and own both backend endpoints; no target supplied by a peer
    // or caller from the network. Backend itself rechecks TLS/SNI/auth/scope.
    backend=createWANRelayIngress(options);
      ports=await backend.start();if(retired)throw fail();
      front=net.createServer(client=>{
        client.on('error',()=>{});if(retired||client.remoteAddress!=='127.0.0.1'||slots.size>=MAX_CLIENTS){denied++;client.destroy();return;}
        const x={client,target:null,classifier:createWANIngressHelloClassifier({policy,routes,timeoutMs:CLASSIFY_MS}),timer:null,deadline:0,pump:null,closed:false};slots.add(x);arm(x,CLASSIFY_MS);
        client.once('close',()=>closeSlot(x));
        async function data(chunk){
          if(!current(x)){closeSlot(x);return;}
          const hint=x.classifier.feed(chunk);if(hint.state==='need_more')return;
          client.pause();client.removeListener('data',data);
          if(!current(x)||!['control','route'].includes(hint.state)){denied++;closeSlot(x);return;}
          const original=x.classifier.takeReplay();if(!original){denied++;closeSlot(x);return;}
          x.classifier=null;
          if(hint.state==='control')controlHints++;else routeHints++;
          // Exactly the private ports just bound by the owned backend. Its
          // current instance is not replaceable or selectable by SNI input.
          const port=hint.state==='control'?ports.outerPort:ports.ingressPort;arm(x,CONNECT_MS);
          try{
            x.target=net.connect({host:'127.0.0.1',port,family:4});x.target.on('error',()=>{});x.target.once('close',()=>closeSlot(x));await once(x.target,'connect');
            if(!current(x))throw fail();await new Promise((resolve,reject)=>x.target.write(original,e=>e?reject(e):resolve()));
            if(!current(x))throw fail();arm(x,STREAM_MS);
            x.pump=createGatedRelayPump({left:client,right:x.target,isAllowed:()=>current(x),maxBytes:MAX_BYTES-original.length,onReject:()=>closeSlot(x)});
          }catch{denied++;closeSlot(x);}
        }
        client.on('data',data);
      });
      front.listen(0,'127.0.0.1');await once(front,'listening');if(retired)throw fail();
      const addr=front.address();if(addr.address!=='127.0.0.1'||addr.port===ports.outerPort||addr.port===ports.ingressPort)throw fail();
      return Object.freeze({outerPort:addr.port,ingressPort:addr.port,status,close});
    }catch(e){retired=true;await cleanup();throw e;}finally{starting=false;}
    })();return startFlight;
  }
  function cleanup(){if(cleanupFlight)return cleanupFlight;cleanupFlight=(async()=>{for(const x of [...slots])closeSlot(x);if(front)await new Promise(r=>front.close(()=>r()));await backend?.close();})();return cleanupFlight;}
  function close(){if(shutdown)return shutdown;retired=true;shutdown=(async()=>{try{await startFlight;}catch{}await cleanup();})();return shutdown;}
  return Object.freeze({status,start,close});
}
