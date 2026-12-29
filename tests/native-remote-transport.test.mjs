import test, { before, after } from 'node:test';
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

// Compile the exact isolated iOS transport source as a macOS CLI. Apple TLS
// runtime only; no production app build, no code signing or device activation.
let buildDir,probe;
before(()=>{
  if(process.platform!=='darwin')return;
  buildDir=mkdtempSync(join(tmpdir(),'axis-native-remote-probe-'));probe=join(buildDir,'remote-probe');
  execFileSync('swiftc',['-parse-as-library',resolve('apps/axis_client/ios/Runner/AxisPinnedRemoteTransport.swift'),resolve('tests/native-remote-transport-probe.swift'),'-o',probe],{stdio:'inherit'});
});
after(()=>{if(buildDir)rmSync(buildDir,{recursive:true,force:true});});
const gate={timeout:30000,skip:process.platform==='darwin'?false:'Requires Apple Security/URLSession runtime (macOS)'};
const cleanups=new WeakMap();
function temp(t) {
  const dir=mkdtempSync(join(tmpdir(),'axis-remote-native-'));
  const actions=[];cleanups.set(t,actions);
  t.after(async()=>{try{for(const action of actions.reverse())await action();}finally{rmSync(dir,{recursive:true,force:true});}});
  return dir;
}
function certificate(dir, { ip='127.0.0.1', expired=false, serverAuth=true, eku=serverAuth?'serverAuth':null }={}) {
  const stem=join(dir,randomUUID()), key=stem+'.key', cert=stem+'.pem', csr=stem+'.csr', ext=stem+'.ext';
  if(expired){
    execFileSync('openssl',['req','-new','-newkey','rsa:2048','-nodes','-subj','/CN=Axis synthetic expired test','-keyout',key,'-out',csr],{stdio:'ignore'});
    writeFileSync(ext,`subjectAltName=IP:${ip}\nbasicConstraints=critical,CA:FALSE\n${eku?`extendedKeyUsage=${eku}\n`:''}`,{mode:0o600});
    execFileSync('openssl',['x509','-req','-in',csr,'-signkey',key,'-sha256','-not_before','20000101000000Z','-not_after','20010101000000Z','-extfile',ext,'-out',cert],{stdio:'ignore'});
  }else{
    execFileSync('openssl',['req','-x509','-newkey','rsa:2048','-sha256','-nodes','-days','1','-subj','/CN=Axis synthetic native test','-addext',`subjectAltName=IP:${ip}`,'-addext','basicConstraints=critical,CA:FALSE',...(eku?['-addext',`extendedKeyUsage=${eku}`]:[]),'-keyout',key,'-out',cert],{stdio:'ignore'});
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
function json(res,status,body){res.writeHead(status,{'content-type':'application/json',connection:'close'});res.end(JSON.stringify(body));}
function scopeFor(endpoint,certificate,runtimeId=randomBytes(32).toString('hex'),journalId=randomBytes(32).toString('hex')){
  return Object.freeze({endpoint,tlsFingerprint:certificateFingerprint(certificate),runtimeId,journalId});
}
function invite(scope){return {v:1,...scope,code:randomBytes(32).toString('base64url'),expiresAt:Date.now()+300000};}
async function runProbe(dir,fixture,env={}){
  const file=join(dir,randomUUID()+'.json');writeFileSync(file,JSON.stringify(fixture),{mode:0o600});
  const child=spawn(probe,[file],{stdio:['ignore','pipe','pipe'],env:{...process.env,...env}});
  let out='',err='',timedOutAt=null;child.stdout.on('data',chunk=>{out+=chunk;if(timedOutAt===null&&out.includes('TERMINATION_OBSERVED'))timedOutAt=Date.now();});child.stderr.on('data',chunk=>err+=chunk);
  const timer=setTimeout(()=>child.kill('SIGKILL'),20000);
  try{
    const [code]=await once(child,'close');
    // Probe prints only fixed test labels, never fixture secrets. Do not echo
    // unexpected native exception diagnostics which could contain data.
    const safe=err.match(/FAIL native transport fixture at [a-zA-Z _0-9()]+/)?.[0]??'Native fixture unsuccessful';
    assert.equal(code,0,safe);assert.match(out,/PASS native transport fixture/);return {timedOutAt,exitAt:Date.now()};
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


test('actual native Swift TLS -> same AxisStore: actor enrollment, message, A0 B1, reconnect receipts',gate,async t=>{
  const dir=temp(t),cert=certificate(dir),admin=randomBytes(32).toString('base64url'),store=new AxisStore(join(dir,'test.sqlite'),admin);
  let scope;const bridge=createRemoteStoreBridge({store,...cert,getScope:()=>scope,allowTestLoopback:true});
  cleanups.get(t).push(()=>store.close());const endpoint=await listen(t,bridge.server);
  scope=scopeFor(endpoint,cert.certificate,store.runtimeId,store.journalId);
  const actor=store.auth(admin), project=store.workbench.createProject(actor,{requestId:randomUUID(),name:'synthetic project'}),session=store.workbench.createSession(actor,project.projectId,{requestId:randomUUID(),title:'synthetic session'});
  store.workbench.send(actor,session.sessionId,{requestId:randomUUID(),body:'Mac synthetic message'});
  const demo=store.createDemo(actor),message={requestId:randomUUID(),body:'Native synthetic message'};
  const {createHash}=await import('node:crypto');const messageDigest=createHash('sha256').update(JSON.stringify(message.body)).digest('hex');
  await runProbe(dir,{mode:'good',scope,invitation:bridge.issueInvitation(admin),actions:demo.actions,decisionIds:[randomUUID(),randomUUID()],sessionId:session.sessionId,message,messageDigest});
  const snapshot=store.snapshot(actor,session.sessionId),devices=store.devices(actor);assert.equal(devices.length,1);
  assert.ok(snapshot.workbench.messages.some(m=>m.body===message.body));
  const [a,b]=demo.actions;assert.equal(snapshot.actions.find(x=>x.id===a.id).effectCount,0);assert.equal(snapshot.actions.find(x=>x.id===b.id).effectCount,1);
  assert.equal(snapshot.actions.find(x=>x.id===b.id).decidedBy,devices[0].id);assert.equal(store.db.prepare('SELECT count(*) AS n FROM decisions').get().n,2);
});

test('actual native Swift TLS reads exact scoped history in the same AxisStore, rejects unsafe routes before I/O',gate,async t=>{
  const dir=temp(t),cert=certificate(dir),admin=randomBytes(32).toString('base64url'),store=new AxisStore(join(dir,'test.sqlite'),admin);
  let scope;const bridge=createRemoteStoreBridge({store,...cert,getScope:()=>scope,allowTestLoopback:true});
  cleanups.get(t).push(()=>store.close());const endpoint=await listen(t,bridge.server);
  scope=scopeFor(endpoint,cert.certificate,store.runtimeId,store.journalId);
  const actor=store.auth(admin),project=store.workbench.createProject(actor,{requestId:randomUUID(),name:'synthetic history project'});
  const a=store.workbench.createSession(actor,project.projectId,{requestId:randomUUID(),title:'synthetic history A'}).sessionId;
  const b=store.workbench.createSession(actor,project.projectId,{requestId:randomUUID(),title:'synthetic history B'}).sessionId;
  for(let i=0;i<56;i++){
    store.workbench.send(actor,a,{requestId:randomUUID(),body:'synthetic A '+i});
    if(i%3===0)store.workbench.send(actor,b,{requestId:randomUUID(),body:'synthetic B '+i});
  }
  const historyReads=[];
  bridge.server.on('request',req=>{
    if(req.url.includes('/history')){
      historyReads.push({method:req.method,scope: req.headers['x-axis-journal-id']===scope.journalId,
        auth: /^Bearer [A-Za-z0-9_-]{43}$/.test(req.headers.authorization??''),
        noBody: (req.headers['content-length']===undefined||req.headers['content-length']==='0') &&
          req.headers['transfer-encoding']===undefined});
    }
  });
  const before=store.snapshot(actor,a).workbench;
  await runProbe(dir,{mode:'history',scope,invitation:bridge.issueInvitation(admin),sessionId:a});
  const after=store.snapshot(actor,a).workbench;
  assert.deepEqual(after,before); // enrollment is an event, no workbench read mutation.
  assert.equal(historyReads.length,6);
  assert.ok(historyReads.every(r=>r.method==='GET'&&r.scope&&r.auth&&r.noBody));
});

test('wrong pin, wrong IP SAN, expired or missing EKU fail before secret HTTP request',gate,async t=>{
  const dir=temp(t),unexpected=certificate(dir),other=certificate(dir),wrongSan=certificate(dir,{ip:'127.0.0.2'}),expired=certificate(dir,{expired:true}),missingEku=certificate(dir,{serverAuth:false}),wrongEku=certificate(dir,{eku:'clientAuth'});
  for(const [cert,overridePin] of [[unexpected,certificateFingerprint(other.certificate)],[wrongSan,null],[expired,null],[missingEku,null],[wrongEku,null]]){
    const f=await fake(t,dir,(_req,res)=>json(res,201,{}),cert);
    const expected={...f.scope,...(overridePin?{tlsFingerprint:overridePin}:{})};
    await runProbe(dir,{mode:'rejectDirectPair',scope:expected,invitation:invite(expected)});
    assert.equal(f.seen.length,0);
  }
});

test('scope/identity mismatch and redirects do not forward invitation or bearer',gate,async t=>{
  const dir=temp(t);
  const wrong=await fake(t,dir,(_req,res,scope)=>json(res,200,{...identity(scope),journalId:'f'.repeat(64)}));
  await runProbe(dir,{mode:'rejectPair',scope:wrong.scope,invitation:invite(wrong.scope)});assert.ok(wrong.seen.length>=1);assert.ok(wrong.seen.every(x=>x.path==='/api/remote/identity'&&!x.bearer));
  const initialRedirect=await fake(t,dir,(_req,res)=>{res.writeHead(307,{location:'/api/remote/pair',connection:'close'});res.end();});
  await runProbe(dir,{mode:'rejectPair',scope:initialRedirect.scope,invitation:invite(initialRedirect.scope)});assert.ok(initialRedirect.seen.length>=1);assert.ok(initialRedirect.seen.every(x=>x.path==='/api/remote/identity'&&!x.bearer));
  let identityCount=0;
  const replaced=await fake(t,dir,(req,res,scope)=>{
    if(req.url==='/api/remote/identity')json(res,200,{...identity(scope),...(++identityCount>1?{journalId:'f'.repeat(64)}:{})});else json(res,201,{});
  });
  await runProbe(dir,{mode:'rejectPair',scope:replaced.scope,invitation:invite(replaced.scope),freshIdentity:true});assert.equal(identityCount,2);assert.ok(replaced.seen.every(x=>x.path==='/api/remote/identity'&&!x.bearer));
  const pairRedirect=await fake(t,dir,(req,res,scope)=>{
    if(req.url==='/api/remote/identity')return json(res,200,identity(scope));
    res.writeHead(307,{location:'/api/redirect-target',connection:'close'});res.end();
  });
  await runProbe(dir,{mode:'rejectPair',scope:pairRedirect.scope,invitation:invite(pairRedirect.scope)});
  assert.equal(pairRedirect.seen.filter(x=>x.path==='/api/remote/pair').length,1);assert.ok(pairRedirect.seen.every(x=>x.path==='/api/remote/identity'||x.path==='/api/remote/pair'));
});

test('native rejects HTTP endpoint, admin route, and closed transport before unsafe HTTP',gate,async t=>{
  const dir=temp(t),f=await fake(t,dir,(_req,res,scope)=>json(res,200,identity(scope)));
  await runProbe(dir,{mode:'invalidScope',scope:{...f.scope,endpoint:f.scope.endpoint.replace('https:','http:')}});assert.equal(f.seen.length,0);
  await runProbe(dir,{mode:'route',scope:f.scope,token:randomBytes(32).toString('base64url')});assert.ok(f.seen.length>=1);assert.ok(f.seen.every(x=>x.path==='/api/remote/identity'&&!x.bearer));
});

// Byte-only loopback switch uses separate TLS peers with unrelated session keys.
function forward(socket,peer){const upstream=net.connect(peer.address().port,'127.0.0.1');upstream.on('error',()=>socket.destroy());socket.on('error',()=>upstream.destroy());socket.on('close',()=>upstream.destroy());socket.pipe(upstream).pipe(socket);}
test('native certificate replacement after safe identity: no credential HTTP to replacement peer',gate,async t=>{
  const dir=temp(t),good=certificate(dir),replacement=certificate(dir);let scope,accepted=0;
  const seen=[],wrongSeen=[];
  const originalPeer=https.createServer({key:good.key,cert:good.certificate},(req,res)=>{seen.push(req.url);json(res,200,identity(scope));});
  const replacementPeer=https.createServer({key:replacement.key,cert:replacement.certificate},(req,res)=>{wrongSeen.push(req.url);json(res,201,{});});
  await listen(t,originalPeer);await listen(t,replacementPeer);
  const front=net.createServer(socket=>forward(socket,++accepted===1?originalPeer:replacementPeer));
  scope=scopeFor(await listen(t,front),good.certificate);
  await runProbe(dir,{mode:'rejectPair',scope,invitation:invite(scope)});
  assert.ok(accepted>=2);assert.deepEqual(seen,['/api/remote/identity']);assert.equal(wrongSeen.length,0);
});

for(const phase of ['initial','afterIdentity'])for(const mode of ['stallTimeout','stallCancel']){
  test(`native ${phase} TLS stall ${mode}: peer closes promptly while probe alive`,gate,async t=>{
    const dir=temp(t),cert=certificate(dir);let accepted=0,scope,back,requests=[];
    if(phase==='afterIdentity'){
      back=https.createServer({key:cert.key,cert:cert.certificate},(req,res)=>{requests.push({path:req.url,bearer:req.headers.authorization!==undefined});json(res,200,identity(scope));});await listen(t,back);
    }
    const stalled=[];
    const front=net.createServer(socket=>{
      accepted++;
      if(back&&accepted===1){forward(socket,back);return;}
      const record={bytes:0,closedAt:null};stalled.push(record);
      socket.on('data',data=>{record.bytes+=data.length;});socket.on('close',()=>{record.closedAt=Date.now();});
    });
    scope=scopeFor(await listen(t,front),cert.certificate);
    const result=await runProbe(dir,{mode,scope,invitation:invite(scope),afterIdentity:phase==='afterIdentity',timeoutMs:900});
    assert.ok(stalled.length>=1,'actual TCP stall observed');assert.ok(result.timedOutAt!==null,'probe observed termination and stayed alive');
    for(const record of stalled){
      assert.ok(record.bytes>0,'TLS handshake bytes received, not an unused socket');assert.ok(record.closedAt!==null,'peer socket released');
      assert.ok(record.closedAt<=result.timedOutAt+500,`peer released promptly (lag ${record.closedAt-result.timedOutAt}ms)`);assert.ok(record.closedAt<result.exitAt-500,'peer closed while probe remained alive');
    }
    assert.deepEqual(requests,phase==='afterIdentity'?[{path:'/api/remote/identity',bearer:false}]:[]);
    t.diagnostic(`peer close lag after detected termination: ${Math.max(...stalled.map(x=>x.closedAt-result.timedOutAt))} ms; shortest interval before probe exit: ${Math.min(...stalled.map(x=>result.exitAt-x.closedAt))} ms`);
  });
}


test('native direct request ignores synthetic HTTP_PROXY and HTTPS_PROXY environment trap',gate,async t=>{
  const dir=temp(t),f=await fake(t,dir,(_req,res,scope)=>json(res,200,identity(scope)));let proxyConnections=0;
  const trap=net.createServer(socket=>{proxyConnections++;socket.destroy();});
  const proxy=(await listen(t,trap)).replace('https:','http:');
  await runProbe(dir,{mode:'route',scope:f.scope,token:randomBytes(32).toString('base64url')},{HTTP_PROXY:proxy,HTTPS_PROXY:proxy,http_proxy:proxy,https_proxy:proxy,ALL_PROXY:proxy,all_proxy:proxy,NO_PROXY:'',no_proxy:''});
  assert.equal(proxyConnections,0);assert.ok(f.seen.some(x=>x.path==='/api/remote/identity'));
});


test('native lost pairing response after full POST does not transparently replay body',gate,async t=>{
  const dir=temp(t);let pairBodies=0;
  const f=await fake(t,dir,(req,res,scope)=>{
    if(req.url==='/api/remote/identity')return json(res,200,identity(scope));
    if(req.url==='/api/remote/pair'){
      const chunks=[];req.on('data',chunk=>chunks.push(chunk));req.on('end',()=>{
        const body=JSON.parse(Buffer.concat(chunks));
        if(body?.invitation?.runtimeId===scope.runtimeId&&typeof body.name==='string')pairBodies++;
        req.socket.destroy(); // committed/unknown-type lost response simulation
      });return;
    }
    json(res,403,{error:'route_denied'});
  });
  await runProbe(dir,{mode:'rejectPair',scope:f.scope,invitation:invite(f.scope)});
  assert.equal(pairBodies,1);assert.equal(f.seen.filter(x=>x.path==='/api/remote/pair').length,1);
});
