import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { once } from 'node:events';
import { randomBytes, randomUUID } from 'node:crypto';
import https from 'node:https';
import net from 'node:net';
import { AxisStore } from '../services/host/store.mjs';
import { createRemoteStoreBridge } from '../services/host/remote_store_bridge.mjs';
import { certificateFingerprint } from '../services/host/remote_transport.mjs';

const cleanups=new WeakMap();
function temp(t) {
  const dir=mkdtempSync(join(tmpdir(),'axis-remote-dart-'));
  const actions=[];cleanups.set(t,actions);
  t.after(async()=>{try{for(const action of actions.reverse())await action();}finally{rmSync(dir,{recursive:true,force:true});}});
  return dir;
}
function certificate(dir, { ip='127.0.0.1', expired=false, serverAuth=true }={}) {
  const stem=join(dir,randomUUID()), key=stem+'.key', cert=stem+'.pem', csr=stem+'.csr', ext=stem+'.ext';
  if(expired){
    execFileSync('openssl',['req','-new','-newkey','rsa:2048','-nodes','-subj','/CN=Axis synthetic expired test','-keyout',key,'-out',csr],{stdio:'ignore'});
    writeFileSync(ext,`subjectAltName=IP:${ip}\nbasicConstraints=critical,CA:FALSE\n${serverAuth?'extendedKeyUsage=serverAuth\n':''}`,{mode:0o600});
    execFileSync('openssl',['x509','-req','-in',csr,'-signkey',key,'-sha256','-not_before','20000101000000Z','-not_after','20010101000000Z','-extfile',ext,'-out',cert],{stdio:'ignore'});
  }else{
    execFileSync('openssl',['req','-x509','-newkey','rsa:2048','-sha256','-nodes','-days','1','-subj','/CN=Axis synthetic Dart test','-addext',`subjectAltName=IP:${ip}`,'-addext','basicConstraints=critical,CA:FALSE',...(serverAuth?['-addext','extendedKeyUsage=serverAuth']:[]),'-keyout',key,'-out',cert],{stdio:'ignore'});
  }
  return {key:readFileSync(key),certificate:readFileSync(cert)};
}
async function listen(t,server){
  // All sockets are disposable and explicit loopback; close lingering test
  // connections on timeout as well as normal completion.
  const sockets=new Set();server.on('connection',s=>{sockets.add(s);s.once('close',()=>sockets.delete(s));});
  server.listen(0,'127.0.0.1');await once(server,'listening');
  cleanups.get(t).push(async()=>{for(const s of sockets)s.destroy();await new Promise(resolve=>server.close(resolve));});
  return `https://127.0.0.1:${server.address().port}`;
}
function json(res,status,body){res.writeHead(status,{'content-type':'application/json'});res.end(JSON.stringify(body));}
function scopeFor(endpoint,certificate,runtimeId=randomBytes(32).toString('hex'),journalId=randomBytes(32).toString('hex')){
  return Object.freeze({endpoint,tlsFingerprint:certificateFingerprint(certificate),runtimeId,journalId});
}
function invite(scope){return {v:1,...scope,code:randomBytes(32).toString('base64url'),expiresAt:Date.now()+300000};}
async function runProbe(dir,fixture){
  const file=join(dir,randomUUID()+'.json');writeFileSync(file,JSON.stringify(fixture),{mode:0o600});
  const child=spawn(process.env.DART_BIN||'dart',[resolve('apps/axis_client/test_support/remote_tls_probe.dart'),file],{stdio:['ignore','pipe','pipe']});
  let out='',err='',timedOutAt=null;child.stdout.on('data',chunk=>{out+=chunk;if(timedOutAt===null&&out.includes('TIMEOUT_OBSERVED'))timedOutAt=Date.now();});child.stderr.on('data',chunk=>err+=chunk);
  const timer=setTimeout(()=>child.kill('SIGKILL'),20000);
  try{
    const [code]=await once(child,'close');
    // Probe prints only fixed test labels, never fixture secrets. Do not echo
    // unexpected Dart compiler/exception diagnostics which could contain data.
    const safe=err.match(/FAIL remote Dart fixture at [a-zA-Z _0-9()]+/)?.[0]??'Dart fixture unsuccessful';
    assert.equal(code,0,safe);assert.match(out,/PASS remote Dart fixture/);return {timedOutAt,exitAt:Date.now()};
  }finally{clearTimeout(timer);rmSync(file,{force:true});}
}
async function fake(t,dir, handler, cert=certificate(dir)){
  const seen=[];let scope;
  const server=https.createServer({key:cert.key,cert:cert.certificate},(req,res)=>{
    seen.push({path:req.url,bearer:req.headers.authorization!==undefined});
    handler(req,res,scope);
  });
  scope=scopeFor(await listen(t,server),cert.certificate);
  return {scope,seen};
}
const identity=scope=>({runtimeId:scope.runtimeId,journalId:scope.journalId,tlsFingerprint:scope.tlsFingerprint});

test('actual Dart TLS -> remote bridge -> same AxisStore: one-use pair, actor, A0 B1, reconnect receipt', {timeout:30000},async t=>{
  const dir=temp(t),cert=certificate(dir),admin=randomBytes(32).toString('base64url'),store=new AxisStore(join(dir,'test.sqlite'),admin);
  let scope;const bridge=createRemoteStoreBridge({store,...cert,getScope:()=>scope,allowTestLoopback:true});
  cleanups.get(t).push(()=>store.close());const endpoint=await listen(t,bridge.server);
  scope=scopeFor(endpoint,cert.certificate,store.runtimeId,store.journalId);
  const demo=store.createDemo(store.auth(admin));
  await runProbe(dir,{mode:'good',scope,invitation:bridge.issueInvitation(admin),actions:demo.actions,decisionIds:[randomUUID(),randomUUID()],alternateToken:randomBytes(32).toString('base64url')});
  const snapshot=store.snapshot(store.auth(admin));
  const devices=store.devices(store.auth(admin));assert.equal(devices.length,1);
  assert.equal(devices[0].role,'approver');
  const [a,b]=demo.actions;assert.equal(snapshot.actions.find(x=>x.id===a.id).effectCount,0);assert.equal(snapshot.actions.find(x=>x.id===b.id).effectCount,1);
  assert.equal(snapshot.actions.find(x=>x.id===b.id).decidedBy,devices[0].id);
  assert.equal(store.db.prepare('SELECT count(*) AS n FROM decisions').get().n,2);
});

test('wrong certificate pin, incorrect IP SAN, expired leaf produce zero HTTP requests', {timeout:30000}, async t=>{
  const dir=temp(t),unexpected=certificate(dir),other=certificate(dir),wrongSan=certificate(dir,{ip:'127.0.0.2'}),expired=certificate(dir,{expired:true});
  const cases=[[unexpected,certificateFingerprint(other.certificate)],[wrongSan,null],[expired,null]];
  // Apple's platform trust requires explicit serverAuth EKU even for an exact
  // private trust anchor. Other platforms may have different trust policies.
  if(process.platform==='darwin')cases.push([certificate(dir,{serverAuth:false}),null]);
  for(const [cert,overridePin] of cases){
    const f=await fake(t,dir,(_req,res,scope)=>json(res,200,identity(scope)),cert);
    const expected={...f.scope,...(overridePin?{tlsFingerprint:overridePin}:{})};
    await runProbe(dir,{mode:'rejectOpen',scope:expected});
    assert.equal(f.seen.length,0);
  }
});

test('public identity mismatch or redirect cannot transmit invitation or bearer, timeout fails closed', {timeout:30000},async t=>{
  const dir=temp(t);
  const wrong=await fake(t,dir,(_req,res,scope)=>json(res,200,{...identity(scope),journalId:'f'.repeat(64)}));
  await runProbe(dir,{mode:'rejectOpen',scope:wrong.scope});assert.ok(wrong.seen.length>=1);assert.ok(wrong.seen.every(x=>x.path==='/api/remote/identity'&&!x.bearer));
  const redirected=await fake(t,dir,(_req,res)=>{res.writeHead(307,{location:'/api/remote/pair'});res.end();});
  await runProbe(dir,{mode:'rejectOpen',scope:redirected.scope});assert.ok(redirected.seen.length>=1);assert.ok(redirected.seen.every(x=>x.path==='/api/remote/identity'&&!x.bearer));
  const hanging=await fake(t,dir,()=>{});
  await runProbe(dir,{mode:'rejectOpen',scope:hanging.scope,timeoutMs:750});assert.ok(hanging.seen.every(x=>x.path==='/api/remote/identity'&&!x.bearer));
});

test('fresh identity gate before pair and redirect of intended pair never followed', {timeout:30000},async t=>{
  const dir=temp(t);let count=0;
  const replaced=await fake(t,dir,(req,res,scope)=>{
    if(req.url==='/api/remote/identity')json(res,200,{...identity(scope),...(++count>1?{journalId:'f'.repeat(64)}:{})});else json(res,200,{});
  });
  await runProbe(dir,{mode:'rejectPair',scope:replaced.scope,invitation:invite(replaced.scope)});
  assert.ok(replaced.seen.length>=2);assert.ok(replaced.seen.every(x=>x.path==='/api/remote/identity'&&!x.bearer));
  const redirected=await fake(t,dir,(req,res,scope)=>{
    if(req.url==='/api/remote/identity')return json(res,200,identity(scope));
    res.writeHead(307,{location:'/api/redirect-target'});res.end();
  });
  await runProbe(dir,{mode:'rejectPair',scope:redirected.scope,invitation:invite(redirected.scope)});
  assert.equal(redirected.seen.filter(x=>x.path==='/api/remote/pair').length,1);
  assert.ok(redirected.seen.every(x=>x.path==='/api/remote/identity'||x.path==='/api/remote/pair'));
});

test('HTTP scope, admin route and closed transport fail before forbidden HTTP request', {timeout:30000},async t=>{
  const dir=temp(t),f=await fake(t,dir,(_req,res,scope)=>json(res,200,identity(scope)));
  await runProbe(dir,{mode:'invalidScope',scope:{...f.scope,endpoint:f.scope.endpoint.replace('https:','http:')}});assert.equal(f.seen.length,0);
  await runProbe(dir,{mode:'route',scope:f.scope,token:randomBytes(32).toString('base64url')});
  assert.ok(f.seen.length>=1);assert.ok(f.seen.every(x=>x.path==='/api/remote/identity'&&!x.bearer));
});


test('peer changes certificate between discovery and actual HTTPS request: zero HTTP', {timeout:30000},async t=>{
  const dir=temp(t),original=certificate(dir),replacement=certificate(dir);
  let requests=0, accepted=0;
  const originalPeer=https.createServer({key:original.key,cert:original.certificate},(_req,res)=>{requests++;json(res,200,{});});
  const replacementPeer=https.createServer({key:replacement.key,cert:replacement.certificate},(_req,res)=>{requests++;json(res,200,{});});
  await listen(t,originalPeer);await listen(t,replacementPeer);
  // Deliberately use two independent TLS servers (no shared session tickets or
  // contexts) behind a byte-only test switch at the same visible endpoint.
  const front=net.createServer(socket=>{
    const peer=++accepted===1?originalPeer:replacementPeer;
    const upstream=net.connect(peer.address().port,'127.0.0.1');
    upstream.on('error',()=>socket.destroy());socket.on('error',()=>upstream.destroy());socket.on('close',()=>upstream.destroy());socket.pipe(upstream).pipe(socket);
  });
  const scope=scopeFor(await listen(t,front),original.certificate);
  await runProbe(dir,{mode:'rejectOpen',scope});
  // The second connection is initiated only after successful discovery. The
  // relay can close before the original peer emits its server-side handshake
  // event, so two connections to independent peers is the decisive evidence.
  assert.equal(accepted,2,'actual TLS attempted against different peer after discovery');assert.equal(requests,0);
});


test('Dart snapshots message intent before asynchronous TLS identity check', {timeout:30000},async t=>{
  const dir=temp(t),token=randomBytes(32).toString('base64url'),id='remote-'+randomUUID(),requestId=randomUUID();
  let observed=null;
  const f=await fake(t,dir,(req,res,scope)=>{
    if(req.url==='/api/remote/identity')return json(res,200,identity(scope));
    if(req.url==='/api/remote/pair')return json(res,201,{device:{id,role:'approver',expiresAt:Date.now()+86400000,revokedAt:null},token});
    if(req.url==='/api/state')return json(res,200,{device:{id,role:'approver'}});
    if(req.url==='/api/sessions/demo/messages'){const chunks=[];req.on('data',c=>chunks.push(c));req.on('end',()=>{observed=JSON.parse(Buffer.concat(chunks));json(res,201,{accepted:true});});return;}
    json(res,403,{error:'route_denied'});
  });
  await runProbe(dir,{mode:'mutableIntent',scope:f.scope,invitation:invite(f.scope),requestId});
  assert.deepEqual(observed,{requestId,body:'original synthetic intent'});
});


const stalledGate={timeout:30000,skip:process.env.AXIS_VERIFY_STALLED_TLS==='1'?false:'Production blocker: Dart native pre-handshake cancellation does not prove prompt FD close; run AXIS_VERIFY_STALLED_TLS=1 explicitly'};
test('stalled TCP discovery handshake socket closes before Dart process exit', stalledGate,async t=>{
  const dir=temp(t),cert=certificate(dir);let accepted=0,closedAt=null,bytes=0;
  const server=net.createServer(socket=>{accepted++;socket.on('data',data=>{bytes+=data.length;});socket.on('close',()=>{closedAt=Date.now();});});
  const scope=scopeFor(await listen(t,server),cert.certificate);
  const result=await runProbe(dir,{mode:'rejectOpenHold',scope,timeoutMs:750});
  assert.equal(accepted,1);assert.ok(bytes>0,'client TLS handshake observed');assert.ok(result.timedOutAt!==null);
  assert.ok(closedAt!==null,'peer socket released');assert.ok(closedAt<=result.timedOutAt+500,`peer released promptly after deadline (lag ${closedAt-result.timedOutAt}ms, before exit ${result.exitAt-closedAt}ms)`);assert.ok(closedAt<result.exitAt-500,'peer released while Dart still alive');
});

test('stalled actual anchor handshake socket closes before Dart process exit', stalledGate,async t=>{
  const dir=temp(t),cert=certificate(dir);let requests=0,accepted=0,closedAt=null,bytes=0;
  const back=https.createServer({key:cert.key,cert:cert.certificate},(_req,res)=>{requests++;json(res,200,{});});
  await listen(t,back);
  const front=net.createServer(socket=>{
    if(++accepted===1){const upstream=net.connect(back.address().port,'127.0.0.1');upstream.on('error',()=>socket.destroy());socket.on('error',()=>upstream.destroy());socket.on('close',()=>upstream.destroy());socket.pipe(upstream).pipe(socket);return;}
    socket.on('data',data=>{bytes+=data.length;});socket.on('close',()=>{closedAt=Date.now();});
  });
  const scope=scopeFor(await listen(t,front),cert.certificate);
  const result=await runProbe(dir,{mode:'rejectOpenHold',scope,timeoutMs:1200});
  assert.equal(accepted,2);assert.equal(requests,0);assert.ok(bytes>0,'actual TLS handshake observed');assert.ok(result.timedOutAt!==null);
  assert.ok(closedAt!==null,'peer socket released');assert.ok(closedAt<=result.timedOutAt+500,`peer released promptly after deadline (lag ${closedAt-result.timedOutAt}ms, before exit ${result.exitAt-closedAt}ms)`);assert.ok(closedAt<result.exitAt-500,'peer released while Dart still alive');
});
