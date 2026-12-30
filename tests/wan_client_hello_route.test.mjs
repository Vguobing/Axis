import test from 'node:test';
import assert from 'node:assert/strict';
import net from 'node:net';
import tls from 'node:tls';
import {once} from 'node:events';
import {createWANClientHelloRouteParser,WAN_CLIENT_HELLO_LIMITS as L} from '../services/relay/wan_client_hello_route.mjs';
const policy={routeDomain:'route.example',controlHost:'control.example',outerTlsFingerprint:'a'.repeat(64)},routeId='0123456789abcdef'.repeat(2),host=routeId+'.route.example';
const newParser=options=>createWANClientHelloRouteParser({policy,routes:[routeId],...options});
// Real client creates actual TLS ClientHello addressed only to a disposable
// literal loopback TCP receiver. No DNS resolution, cert, TLS handshake response
// or application data. Receiver and client are always torn down.
async function capture(version,servername=host){
  let client,peer,timer;
  const server=net.createServer();server.listen(0,'127.0.0.1');await once(server,'listening');
  const result=new Promise((resolve,reject)=>{
    timer=setTimeout(()=>reject(Error('synthetic capture deadline')),3000);
    server.once('connection',socket=>{peer=socket;let bytes=Buffer.alloc(0),at=0,n=0;socket.on('error',reject);socket.on('data',chunk=>{
      if(bytes.length+chunk.length>L.rawBytes){reject(Error('capture bound'));return;}
      bytes=Buffer.concat([bytes,chunk]);while(bytes.length-at>=5){const len=bytes.readUInt16BE(at+3);if(bytes.length-at<5+len)break;n+=len;at+=5+len;if(n>=4){const first=bytes.subarray(5);if(n>=4+first.readUIntBE(1,3)){resolve(Buffer.from(bytes));return;}}}
    });});
    client=tls.connect({host:'127.0.0.1',port:server.address().port,servername,minVersion:version,maxVersion:version});client.on('error',()=>{});
  });
  try{return await result;}finally{clearTimeout(timer);client?.destroy();peer?.destroy();await new Promise(r=>server.close(r));}
}
function record(payload,version=0x0303,type=0x16){const h=Buffer.alloc(5);h[0]=type;h.writeUInt16BE(version,1);h.writeUInt16BE(payload.length,3);return Buffer.concat([h,payload]);}
function helloFrom(bytes){let at=0,pieces=[];while(at<bytes.length){const len=bytes.readUInt16BE(at+3);pieces.push(bytes.subarray(at+5,at+5+len));at+=5+len;}return Buffer.concat(pieces);}
function parseParts(hello){const body=hello.subarray(4),headAt=34;let i=headAt;i+=1+body[i];i+=2+body.readUInt16BE(i);i+=1+body[i];const end=i+2+body.readUInt16BE(i);assert.equal(end,body.length);const head=body.subarray(0,i);i+=2;const extensions=[];while(i<end){const type=body.readUInt16BE(i),n=body.readUInt16BE(i+2);extensions.push([type,Buffer.from(body.subarray(i+4,i+4+n))]);i+=4+n;}return {head,extensions};}
function u16(n){const b=Buffer.alloc(2);b.writeUInt16BE(n);return b;}
function extBytes(exts){return Buffer.concat(exts.map(([t,v])=>Buffer.concat([u16(t),u16(v.length),v])));}
function build({head,extensions},override=null){const extension=extBytes(extensions),body=Buffer.concat([head,u16(override??extension.length),extension]),h=Buffer.alloc(4);h[0]=1;h.writeUIntBE(body.length,1,3);return Buffer.concat([h,body]);}
function sniBytes(name,type=0){const bytes=Buffer.from(name),entry=Buffer.concat([Buffer.from([type]),u16(bytes.length),bytes]);return Buffer.concat([u16(entry.length),entry]);}
function assertDenied(bytes){const p=newParser();assert.deepEqual(p.feed(bytes),{state:'denied'});assert.equal(p.takeReplay(),null);assert.deepEqual(p.status(),{state:'denied'});}
function assertReplay(bytes,fragments=[bytes]){const p=newParser();let result;for(const chunk of fragments)result=p.feed(chunk);assert.deepEqual(result,{state:'route',routeId});assert.deepEqual(p.takeReplay(),bytes);assert.equal(p.takeReplay(),null);}

test('actual TLS1.2/1.3 ClientHello literal loopback: exact original replay once; no server handshake',async()=>{
  for(const version of ['TLSv1.2','TLSv1.3']){
    const bytes=await capture(version);assertReplay(bytes);
    // Split every TCP byte (including the 5-byte TLS header) and every TLS
    // handshake field. The output is the exact actual bytes, not a rebuild.
    assertReplay(bytes,Array.from(bytes,(_,i)=>bytes.subarray(i,i+1)));
    const hello=helloFrom(bytes),cuts=[1,2,1,20,hello.length-24];let offset=0;
    const records=cuts.map((n,i)=>{const part=hello.subarray(offset,offset+n);offset+=n;return record(part,i===0?0x0301:0x0303);});
    const combined=Buffer.concat(records);assertReplay(combined,records);
    // Captured trailing bytes in the same TCP packet belong to future TLS
    // stream, not to the router. Replay them verbatim (not semantically valid TLS).
    const extra=Buffer.concat([bytes,Buffer.from([0x16,0x03,0x03,0,2,0,1])]);assertReplay(extra);
  }
});
test('reject unknown/missing/ambiguous SNI, ECH/ESNI, early data, wrong versions and malformed lengths',async()=>{
  const actual=await capture('TLSv1.3'),hello=helloFrom(actual),parts=parseParts(hello),base=parts.extensions,replace=(type,val)=>base.map(([t,v])=>[t,t===type?val:v]);
  for(const name of ['wrong.route.example',host.toUpperCase(),host+'.','*.'+policy.routeDomain,host+'\0','127.0.0.1',host.replace('route.example','evil.example'),'4'.repeat(32)+'.route.example','x'+host])assertDenied(record(build({...parts,extensions:replace(0,sniBytes(name))})));
  assertDenied(await capture('TLSv1.2','foreign.route.example'));
  const first=sniBytes(host),double=Buffer.concat([u16((first.length-2)*2),first.subarray(2),first.subarray(2)]);
  for(const extensions of [base.filter(([t])=>t!==0),[...base,[0,first]],replace(0,double),replace(0,sniBytes(host,1)),replace(0,Buffer.concat([first,Buffer.from([0])])),
    [...base,[0xfe0d,Buffer.alloc(0)]],[...base,[0xffce,Buffer.from([1])]], [...base,[0x002a,Buffer.alloc(0)]], replace(43,Buffer.from([2,3,2])),replace(43,Buffer.from([4,3,4,3,4])),replace(43,Buffer.from([3,3,4,0])),replace(43,Buffer.alloc(0)),[...base,[base[1][0],base[1][1]]]])assertDenied(record(build({...parts,extensions})));
  const badVersion=Buffer.from(parts.head);badVersion.writeUInt16BE(0x0302);assertDenied(record(build({...parts,head:badVersion})));assertDenied(record(hello,0x0302));assertDenied(record(hello,0x0300));assertDenied(record(hello,0x0303,0x17));
  const wrongType=Buffer.from(hello);wrongType[0]=2;assertDenied(record(wrongType));
  const tooLarge=Buffer.from(hello);tooLarge.writeUIntBE(L.helloBytes+1,1,3);assertDenied(record(tooLarge));
  assertDenied(record(build(parts,extBytes(base).length-1)));assertDenied(record(build(parts,extBytes(base).length+1)));
  assertDenied(record(Buffer.concat([hello,Buffer.from([2,0,0,0])])));
});
test('strict memory/record/deadline/one-shot lifecycle, no unknown route authorization',async()=>{
  const bytes=await capture('TLSv1.2'),hello=helloFrom(bytes);let now=100;const p=newParser({timeoutMs:20,clock:()=>now});
  assert.deepEqual(p.feed(bytes.subarray(0,4)),{state:'need_more'});now=120;assert.deepEqual(p.status(),{state:'denied'});assert.equal(p.takeReplay(),null);
  now=100;const q=newParser({timeoutMs:20,clock:()=>now});assert.deepEqual(q.feed(bytes),{state:'route',routeId});now=120;assert.equal(q.takeReplay(),null);
  now=100;const r=newParser({clock:()=>now});assert.deepEqual(r.feed(bytes.subarray(0,4)),{state:'need_more'});now=99;assert.deepEqual(r.feed(bytes.subarray(4)),{state:'denied'});
  const z=newParser();assert.deepEqual(z.feed(bytes),{state:'route',routeId});assert.deepEqual(z.feed(Buffer.from([1])),{state:'denied'});assert.equal(z.takeReplay(),null);
  const overflow=Buffer.alloc(L.rawBytes+1);bytes.copy(overflow);assertDenied(overflow);
  const recordLarge=Buffer.alloc(5);recordLarge[0]=0x16;recordLarge.writeUInt16BE(0x0303,1);recordLarge.writeUInt16BE(L.recordBytes+1,3);assertDenied(recordLarge);
  const fragments=[];for(let i=0;i<L.records;i++)fragments.push(record(hello.subarray(i,i+1)));fragments.push(record(hello.subarray(L.records)));assertDenied(Buffer.concat(fragments));
  const mutable=Buffer.from(bytes),saved=Buffer.from(mutable),copy=newParser();assert.deepEqual(copy.feed(mutable),{state:'route',routeId});mutable.fill(0);assert.deepEqual(copy.takeReplay(),saved);
  assert.throws(()=>newParser({routes:[]}));assert.throws(()=>newParser({routes:[routeId,routeId]}));assert.throws(()=>newParser({routes:['0'.repeat(32)]}));assert.throws(()=>newParser({timeoutMs:L.maxDeadlineMs+1}));
  const unknown=newParser({routes:['4'.repeat(32)]});assert.deepEqual(unknown.feed(bytes),{state:'denied'});assert.equal(unknown.takeReplay(),null);
});
