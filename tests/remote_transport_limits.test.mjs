import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { once } from 'node:events';
import net from 'node:net';
import tls from 'node:tls';
import http from 'node:http';
import { performance } from 'node:perf_hooks';
import { certificateFingerprint, closeRemoteTransport, createRemoteTransport, pinnedRemoteRequest, remoteSourceAllowed } from '../services/host/remote_transport.mjs';

const runtimeId='a'.repeat(64), journalId='b'.repeat(64), token='A'.repeat(43);
const delay=ms=>new Promise(resolve=>setTimeout(resolve,ms));
function bounded(promise,ms=2500){
  let timer;
  return Promise.race([promise,new Promise((_,reject)=>{timer=setTimeout(()=>reject(Error('synthetic peer did not finish')),ms);})]).finally(()=>clearTimeout(timer));
}
async function fixture(t,limits={},responseBody={accepted:true}){
  const dir=mkdtempSync(join(tmpdir(),'axis-remote-capacity-'));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const keyPath=join(dir,'key.pem'),certPath=join(dir,'cert.pem');
  execFileSync('openssl',['req','-x509','-newkey','rsa:2048','-sha256','-nodes','-days','1',
    '-subj','/CN=Axis capacity fixture','-addext','subjectAltName=IP:127.0.0.1','-keyout',keyPath,'-out',certPath],{stdio:'ignore'});
  const key=readFileSync(keyPath),certificate=readFileSync(certPath);
  let scope, pairs=0, approvers=0;
  const accepted=new Set();
  const server=createRemoteTransport({key,certificate,getScope:()=>scope,allowTestLoopback:true,limits,
    authorize: value=>value===token?{id:'fixture-phone',role:'approver'}:null,
    onPairRequest:()=>{pairs++;return {accepted:true};},
    onApproverRequest:()=>{approvers++;return {status:200,body:responseBody};},
  });
  server.on('connection',socket=>{accepted.add(socket);socket.once('close',()=>accepted.delete(socket));});
  server.listen(0,'127.0.0.1');await once(server,'listening');
  const port=server.address().port;
  scope=Object.freeze({endpoint:'https://127.0.0.1:'+port,runtimeId,journalId,tlsFingerprint:certificateFingerprint(certificate)});
  t.after(()=>closeRemoteTransport(server));
  const send=(method,path,options={})=>pinnedRemoteRequest(scope,{certificate,method,path,allowTestLoopback:true,...options});
  return {server,port,certificate,scope,send,accepted,pairs:()=>pairs,approvers:()=>approvers,host:new URL(scope.endpoint).host};
}
function watch(socket){
  const started=performance.now();
  let closedAt;
  const done=new Promise(resolve=>socket.once('close',()=>{closedAt=performance.now();resolve(closedAt-started);}));
  socket.on('error',()=>{}); // deliberately stalled/rejected peer
  return {socket,done,closed:()=>closedAt!==undefined,elapsed:()=>closedAt-started};
}
async function rawTCP(f){
  const p=watch(net.createConnection({host:'127.0.0.1',port:f.port}));
  await bounded(once(p.socket,'connect'));
  return p;
}
async function rawTLS(f){
  const p=watch(tls.connect({host:'127.0.0.1',port:f.port,ca:f.certificate,rejectUnauthorized:true,minVersion:'TLSv1.2'}));
  await bounded(once(p.socket,'secureConnect'));
  return p;
}
function collect(p){
  const chunks=[];
  p.socket.on('data',b=>chunks.push(b));
  return p.done.then(()=>Buffer.concat(chunks).toString('utf8'));
}
function status(text){return Number(/^HTTP\/1\.1 (\d{3})/.exec(text)?.[1]??0);}
function requestHead(f,path,extra=''){
  return 'GET '+path+' HTTP/1.1\r\nHost: '+f.host+'\r\n'+extra+'\r\n';
}
async function waitUntil(predicate){
  for(let i=0;i<100;i++){if(predicate())return;await delay(5);}
  assert.fail('fixture state did not settle');
}
test('absolute TLS handshake closes silent peer while another request works',async t=>{
  const f=await fixture(t,{handshakeMs:250});
  const stalled=await rawTCP(f);
  assert.equal((await f.send('GET','/api/health')).status,200);
  const elapsed=await bounded(stalled.done);
  assert.ok(elapsed>=180&&elapsed<1200,'real peer close within absolute handshake limit');
  assert.equal((await f.send('GET','/api/health')).status,200);
});
test('slow TLS HTTP headers are bounded absolutely, not extended by drip data',async t=>{
  const f=await fixture(t,{headersMs:280});
  const p=await rawTLS(f);
  p.socket.write('GET /api/health HTTP/1.1\r\nHost: '+f.host+'\r\nX-Slow: ');
  const drip=setInterval(()=>{if(!p.closed())p.socket.write('x');},40);
  try {
    assert.equal((await f.send('GET','/api/health')).status,200);
    const elapsed=await bounded(p.done);
    assert.ok(elapsed>=200&&elapsed<1200);
    assert.equal(f.approvers(),0);
  }finally{clearInterval(drip);}
});
test('slow body never dispatches a mutation after deadline; other peer works',async t=>{
  const f=await fixture(t,{requestMs:300});
  const p=await rawTLS(f);
  p.socket.write('POST /api/sessions/synthetic/messages HTTP/1.1\r\nHost: '+f.host+
    '\r\nAuthorization: Bearer '+token+'\r\nX-Axis-Journal-Id: '+journalId+
    '\r\nContent-Type: application/json\r\nContent-Length: 100\r\n\r\n{');
  const drip=setInterval(()=>{if(!p.closed())p.socket.write(' ');},40);
  try {
    assert.equal((await f.send('GET','/api/health')).status,200);
    const elapsed=await bounded(p.done);
    assert.ok(elapsed>=220&&elapsed<1200);
    assert.equal(f.approvers(),0);
    assert.equal((await f.send('POST','/api/sessions/synthetic/messages',{token,body:{ok:true}})).status,200);
    assert.equal(f.approvers(),1);
  }finally{clearInterval(drip);}
});
test('non-reading peer cannot retain remote socket beyond response deadline',async t=>{
  const f=await fixture(t,{requestMs:300},{large:'x'.repeat(900000)});
  const stalled=await rawTLS(f);
  stalled.socket.pause();
  try {
    stalled.socket.write(requestHead(f,'/api/state','Authorization: Bearer '+token+'\r\nX-Axis-Journal-Id: '+journalId+'\r\n'));
    await waitUntil(()=>f.approvers()===1);
    assert.equal((await f.send('GET','/api/health')).status,200);
    // Whether the OS buffers all bytes or the response deadline interrupts a
    // blocked write, the accepted raw socket must release while peer paused.
    await waitUntil(()=>f.accepted.size===0);
  } finally { stalled.socket.destroy(); }
});
test('per-source and global concurrent socket caps shed additional TCP connections and recover',async t=>{
  for(const limits of [{maxPerSource:1,maxSockets:4},{maxPerSource:4,maxSockets:1}]){
    const f=await fixture(t,{...limits,handshakeMs:1200});
    const held=await rawTCP(f);
    const excess=watch(net.createConnection({host:'127.0.0.1',port:f.port}));
    const elapsed=await bounded(excess.done);
    assert.ok(elapsed<700,'excess socket dropped before TLS');
    assert.equal(held.closed(),false);
    held.socket.destroy();await bounded(held.done);
    await waitUntil(()=>f.accepted.size===0);
    assert.equal((await f.send('GET','/api/health')).status,200);
  }
});
test('connection source/global budgets bound invalid attempts and refill; pair budget is separate',async t=>{
  for(const limits of [{sourceBurst:2,sourcePerSecond:2},{globalBurst:2,globalPerSecond:2}]){
    const f=await fixture(t,limits);
    assert.equal((await f.send('GET','/api/health')).status,200);
    const p=await rawTLS(f);const response=collect(p);
    p.socket.write(requestHead(f,'/api/forbidden'));
    assert.equal(status(await bounded(response)),403);
    await assert.rejects(f.send('GET','/api/health'));
    await delay(650);
    assert.equal((await f.send('GET','/api/health')).status,200);
  }
  const f=await fixture(t,{pairBurst:1});
  assert.equal((await f.send('POST','/api/remote/pair',{body:{synthetic:true}})).status,201);
  assert.equal((await f.send('POST','/api/remote/pair',{body:{synthetic:true}})).status,429);
  assert.equal(f.pairs(),1);
  assert.equal((await f.send('GET','/api/health')).status,200);
});
test('source admission is canonical private IPv4 only, with explicit exact loopback test exception',()=>{
  for(const source of ['10.1.2.3','172.16.0.1','172.31.255.254','192.168.1.1','::ffff:192.168.1.1']) {
    assert.equal(remoteSourceAllowed(source),true);
  }
  for(const source of ['8.8.8.8','172.15.0.1','172.32.0.1','192.168.01.1','192.168.1.256','0.0.0.0',
    '127.0.0.1','127.0.0.2','::1','2001:db8::1','::ffff:8.8.8.8','10.1','10.1.2.3\n','host.local',null]) {
    assert.equal(remoteSourceAllowed(source),false);
  }
  assert.equal(remoteSourceAllowed('127.0.0.1',{allowTestLoopback:true}),true);
  assert.equal(remoteSourceAllowed('127.0.0.2',{allowTestLoopback:true}),false);
});
test('duplicate sensitive headers, ambiguous framing and Expect cannot cause authorization or mutation',async t=>{
  const f=await fixture(t);
  for(const text of [
    requestHead(f,'/api/state','Host: '+f.host+'\r\nAuthorization: Bearer '+token+'\r\nX-Axis-Journal-Id: '+journalId+'\r\n'),
    requestHead(f,'/api/state','Authorization: Bearer '+token+'\r\nAuthorization: Bearer '+token+'\r\nX-Axis-Journal-Id: '+journalId+'\r\n'),
    requestHead(f,'/api/state','Authorization: Bearer '+token+'\r\nX-Axis-Journal-Id: '+journalId+'\r\nX-Axis-Journal-Id: '+journalId+'\r\n'),
    'POST /api/remote/pair HTTP/1.1\r\nHost: '+f.host+'\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n2\r\n{}\r\n0\r\n\r\n',
    'POST /api/remote/pair HTTP/1.1\r\nHost: '+f.host+'\r\nContent-Type: application/json\r\nContent-Length: 2\r\nContent-Length: 2\r\n\r\n{}',
    'POST /api/remote/pair HTTP/1.1\r\nHost: '+f.host+'\r\nContent-Type: application/json\r\nContent-Length: 2\r\nExpect: 100-continue\r\n\r\n{}',
  ]){
    const p=await rawTLS(f);const response=collect(p);p.socket.write(text);
    const code=status(await bounded(response));
    assert.ok(code===0||code===400||code===403,'rejected or disconnected before dispatch');
  }
  assert.equal(f.pairs(),0);assert.equal(f.approvers(),0);
  assert.equal((await f.send('GET','/api/health')).status,200);
});
test('duplicate decoded JSON fields, ambiguous numbers, lone surrogate and excessive nesting denied; Swift escaped slash works',async t=>{
  const f=await fixture(t);
  const requests=[
    '{"name":"first","name":"second"}',
    '{"invitation":{"code":"first","\\u0063ode":"second"}}',
    '{"revision":1.0}',
    '{"revision":1e0}',
    '{"revision":-0}',
    '{"name":"\\ud800"}',
    '{"x":'+'['.repeat(35)+'0'+']'.repeat(35)+'}',
  ];
  async function post(body) {
    const p=await rawTLS(f);const response=collect(p);
    p.socket.write('POST /api/remote/pair HTTP/1.1\r\nHost: '+f.host+
      '\r\nContent-Type: application/json\r\nContent-Length: '+Buffer.byteLength(body)+'\r\n\r\n'+body);
    return status(await bounded(response));
  }
  for(const body of requests) assert.equal(await post(body),400);
  assert.equal(f.pairs(),0);
  // Keep compatibility with native Swift JSONSerialization default escaped
  // slash and valid Unicode; don't silently normalize invalid intents.
  // Separate fixture keeps the pair rate budget independent of negative tests.
  const good=await fixture(t);
  const p=await rawTLS(good);const response=collect(p);
  const body='{"endpoint":"https:\\/\\/127.0.0.1:8789","name":"😀"}';
  p.socket.write('POST /api/remote/pair HTTP/1.1\r\nHost: '+good.host+
    '\r\nContent-Type: application/json\r\nContent-Length: '+Buffer.byteLength(body)+'\r\n\r\n'+body);
  assert.equal(status(await bounded(response)),201);
  assert.equal(good.pairs(),1);
});
test('pipelined request never executes second operation; response closes connection',async t=>{
  const f=await fixture(t);
  const p=await rawTLS(f);const response=collect(p);
  const post='POST /api/remote/pair HTTP/1.1\r\nHost: '+f.host+'\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}';
  p.socket.write(requestHead(f,'/api/health')+post);
  const text=await bounded(response);
  assert.equal(status(text),200);
  assert.match(text,/connection: close/i);
  assert.equal(f.pairs(),0);
  assert.equal((await f.send('GET','/api/health')).status,200);
});
test('close helper destroys only owned raw and TLS sockets, idempotently, not unrelated listener',async t=>{
  const f=await fixture(t,{handshakeMs:1200,headersMs:1200});
  const plain=await rawTCP(f), encrypted=await rawTLS(f);
  const local=http.createServer((_req,res)=>res.end('synthetic local'));
  local.listen(0,'127.0.0.1');await once(local,'listening');
  t.after(()=>new Promise(resolve=>local.close(resolve)));
  await assert.rejects(closeRemoteTransport(local),/Unknown remote transport/);
  assert.equal(local.listening,true);
  const a=closeRemoteTransport(f.server),b=closeRemoteTransport(f.server);
  assert.equal(a,b);
  await bounded(Promise.all([a,plain.done,encrypted.done]));
  assert.equal(f.server.listening,false);
  assert.equal(local.listening,true);
  assert.equal(await (await fetch('http://127.0.0.1:'+local.address().port)).text(),'synthetic local');
});
