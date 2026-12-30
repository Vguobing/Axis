import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import tls from 'node:tls';
import {once} from 'node:events';
import {createWANIngressHelloClassifier,createWANClientHelloRouteParser} from '../services/relay/wan_client_hello_route.mjs';
const routeId='0123456789abcdef'.repeat(2),policy={routeDomain:'route.example',controlHost:'control.example',outerTlsFingerprint:'a'.repeat(64)},route=routeId+'.'+policy.routeDomain;
const parser=options=>createWANIngressHelloClassifier({policy,routes:[routeId],...options});
async function capture(servername){let peer,client,timer;const server=net.createServer();server.listen(0,'127.0.0.1');await once(server,'listening');
  try{return await new Promise((resolve,reject)=>{timer=setTimeout(()=>reject(Error('capture timeout')),2000);server.once('connection',socket=>{peer=socket;let bytes=Buffer.alloc(0);socket.on('error',reject);socket.on('data',b=>{bytes=Buffer.concat([bytes,b]);if(bytes.length>=5&&bytes.length>=5+bytes.readUInt16BE(3))resolve(bytes);});});client=tls.connect({host:'127.0.0.1',port:server.address().port,servername,minVersion:'TLSv1.3',maxVersion:'TLSv1.3'});client.on('error',()=>{});});}finally{clearTimeout(timer);peer?.destroy();client?.destroy();await new Promise(r=>server.close(r));}}
function u16(n){const b=Buffer.alloc(2);b.writeUInt16BE(n);return b;}
function synthetic(host,extra=[]){const name=Buffer.from(host),entry=Buffer.concat([Buffer.from([0]),u16(name.length),name]),sni=Buffer.concat([u16(entry.length),entry]);
  const all=[[0,sni],...extra],ext=Buffer.concat(all.map(([t,b])=>Buffer.concat([u16(t),u16(b.length),b])));
  const body=Buffer.concat([u16(0x0303),Buffer.alloc(32),Buffer.from([0]),u16(2),u16(0x1301),Buffer.from([1,0]),u16(ext.length),ext]),h=Buffer.alloc(4);h[0]=1;h.writeUIntBE(body.length,1,3);const payload=Buffer.concat([h,body]);return Buffer.concat([Buffer.from([0x16,3,3]),u16(payload.length),payload]);}
test('one-port classifier actual control vs inner TLS prelude, unchanged bytes once; original route-only denies control',async()=>{
  const ctrl=await capture(policy.controlHost),inner=await capture(route);
  const old=createWANClientHelloRouteParser({policy,routes:[routeId]});assert.deepEqual(old.feed(ctrl),{state:'denied'});assert.equal(old.takeReplay(),null);
  for(const [bytes,wanted] of [[ctrl,{state:'control'}],[inner,{state:'route',routeId}]]){const d=parser();let hint;for(let i=0;i<bytes.length;i++)hint=d.feed(bytes.subarray(i,i+1));assert.deepEqual(hint,wanted);assert.deepEqual(d.takeReplay(),bytes);assert.equal(d.takeReplay(),null);}
});
test('front classifier rejects unknown aliases, SNI duplicates/control ambiguity, ECH/early data and stale replay',()=>{
  const control=synthetic(policy.controlHost),r=parser();assert.deepEqual(r.feed(control),{state:'control'});assert.deepEqual(r.takeReplay(),control);
  for(const host of ['Control.example','control.example.','*.example','control.example.evil','127.0.0.1',route.toUpperCase(),'4'.repeat(32)+'.'+policy.routeDomain,'control.'+policy.routeDomain]){const p=parser();assert.deepEqual(p.feed(synthetic(host)),{state:'denied'});assert.equal(p.takeReplay(),null);}
  for(const extra of [[[0,Buffer.from([0,0])]],[[0xfe0d,Buffer.alloc(0)]],[[0xffce,Buffer.alloc(0)]],[[0x002a,Buffer.alloc(0)]],[[43,Buffer.from([2,3,2])]]]){const p=parser();assert.deepEqual(p.feed(synthetic(policy.controlHost,extra)),{state:'denied'});assert.equal(p.takeReplay(),null);}
  let now=10;const stale=parser({clock:()=>now,timeoutMs:10});assert.deepEqual(stale.feed(control),{state:'control'});now=20;assert.equal(stale.takeReplay(),null);
});
