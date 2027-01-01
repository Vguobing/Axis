import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes, randomUUID } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { once } from 'node:events';
import net from 'node:net';
import https from 'node:https';
import { AxisStore } from '../services/host/store.mjs';
import { createServer } from '../services/host/server.mjs';
import { createRemoteListenerManager } from '../services/host/remote_listener.mjs';
import { pinnedRemoteRequest } from '../services/host/remote_transport.mjs';
import { loadOrCreateRemoteCertificate } from '../services/host/remote_certificate.mjs';

const token=()=>randomBytes(32).toString('base64url');
const validBinding=Object.freeze({interfaceName:'lo-test',address:'127.0.0.1',port:0});
const syntheticLoopback=()=>({'lo-test':[{address:'127.0.0.1',family:'IPv4',internal:true,mac:'00:00:00:00:00:00',netmask:'255.0.0.0',cidr:'127.0.0.1/8'}]});
const privateEntry=address=>({address,family:'IPv4',internal:false,mac:'00:11:22:33:44:55',netmask:'255.255.255.0',cidr:address+'/24'});
function certificate(dir,ip='127.0.0.1',serverAuth=true){
  const path=join(dir,randomUUID()),key=path+'.key',cert=path+'.pem';
  execFileSync('openssl',['req','-x509','-newkey','rsa:2048','-sha256','-nodes','-days','1','-subj','/CN=Axis synthetic listener','-addext',`subjectAltName=IP:${ip}`,'-addext','basicConstraints=critical,CA:FALSE',...(serverAuth?['-addext','extendedKeyUsage=serverAuth']:[]),'-keyout',key,'-out',cert],{stdio:'ignore'});
  return {key:readFileSync(key),certificate:readFileSync(cert)};
}
function fixture(t,{provider,interfaces,allowTestLoopback=true,checkIntervalMs=25,certificateTimeoutMs=3000,closeShouldFail=false}={}){
  const dir=mkdtempSync(join(tmpdir(),'axis-remote-listener-')),admin=token(),store=new AxisStore(join(dir,'synthetic.sqlite'),admin);
  let snapshot=interfaces??syntheticLoopback(),readCount=0,providerCount=0;
  const cert=certificate(dir);
  const manager=createRemoteListenerManager({store,allowTestLoopback,checkIntervalMs,certificateTimeoutMs,
    networkInterfaces:()=>{readCount++;return snapshot;},certificateProvider:binding=>{providerCount++;return provider?provider(binding,cert):cert;}});
  t.after(async()=>{try{if(closeShouldFail)await assert.rejects(manager.close(),fault('remote_close_unconfirmed'));else await manager.close();}finally{store.close();rmSync(dir,{recursive:true,force:true});}});
  return {dir,admin,store,cert,manager,setInterfaces:x=>snapshot=x,counts:()=>({readCount,providerCount}),start:(binding=validBinding)=>manager.start(admin,binding),status:()=>manager.status(admin),stop:()=>manager.stop(admin)};
}
const fault=code=>e=>e?.code===code;
async function listen(server){server.listen(0,'127.0.0.1');await once(server,'listening');return server.address().port;}
function stopServer(server){return new Promise((resolve,reject)=>server.close(error=>error?reject(error):resolve()));}
async function until(predicate){const deadline=Date.now()+2000;while(!predicate()){if(Date.now()>deadline)throw Error('fixture wait timed out');await new Promise(r=>setTimeout(r,10));}}
const decision=(a,choice)=>({decisionId:randomUUID(),revision:a.revision,digest:a.digest,choice});
function remote(f,scope,method,path,options={}){return pinnedRemoteRequest(scope,{certificate:f.cert.certificate,method,path,allowTestLoopback:true,...options});}

test('default closed; admin-only safe interface listing, invalid/ambiguous binding never calls certificate provider',async t=>{
  const snapshot={...syntheticLoopback(),enTest:[privateEntry('192.168.2.3'),privateEntry('10.0.0.2'),privateEntry('8.8.8.8')],alias:[privateEntry('10.0.0.2')]};
  const f=fixture(t,{interfaces:snapshot,allowTestLoopback:false});
  assert.deepEqual(f.counts(),{readCount:0,providerCount:0});
  assert.deepEqual(f.status(),{state:'closed',reason:'not_started'});assert.deepEqual(f.counts(),{readCount:0,providerCount:0});
  assert.throws(()=>f.manager.status('bad'),fault('unauthorized'));
  assert.throws(()=>f.manager.interfaces('bad'),fault('unauthorized'));
  assert.throws(()=>f.manager.start('bad',validBinding),fault('unauthorized'));
  assert.throws(()=>f.manager.stop('bad'),fault('unauthorized'));
  assert.throws(()=>f.manager.issueInvitation('bad'),fault('unauthorized'));
  assert.throws(()=>f.manager.revoke('bad','remote-'+randomUUID()),fault('unauthorized'));
  assert.throws(()=>f.manager.issueInvitation(f.admin),fault('remote_scope_unavailable'));
  assert.deepEqual(f.manager.interfaces(f.admin),[{interfaceName:'enTest',address:'192.168.2.3'}]);
  for(const bad of [validBinding,{...validBinding,address:'0.0.0.0'}, {interfaceName:'enTest',address:'192.168.2.3',port:0},
    {interfaceName:'enTest',address:'192.168.2.3',port:443},{interfaceName:'enTest',address:'192.168.02.3',port:8789},
    {interfaceName:'enTest',address:'192.168.2.3',port:8789,extra:true}])assert.throws(()=>f.manager.start(f.admin,bad),fault('invalid_remote_binding'));
  for(const bad of [{interfaceName:'enTest',address:'10.0.0.2',port:8789},{interfaceName:'wrong',address:'192.168.2.3',port:8789},{interfaceName:'enTest',address:'192.168.9.9',port:8789}])assert.throws(()=>f.manager.start(f.admin,bad),fault('remote_scope_unavailable'));
  assert.equal(f.counts().providerCount,0);assert.equal(f.status().state,'closed');
});

test('explicit loopback fixture same actual SQLite and HTTPS A0 B1; stop local host untouched, same-scope restart no stale invite or retry',async t=>{
  const f=fixture(t),local=createServer(f.store),localPort=await listen(local);t.after(()=>stopServer(local));
  const localApi=async(method,path,body)=>{const r=await fetch(`http://127.0.0.1:${localPort}${path}`,{method,headers:{authorization:'Bearer '+f.admin,...(body?{'content-type':'application/json'}:{})},body:body?JSON.stringify(body):undefined});return{status:r.status,body:await r.json()};};
  const first=f.start(),second=f.start();assert.equal(first,second);
  const started=await first;assert.equal(started.state,'active');assert.match(started.scope.endpoint,/^https:\/\/127\.0\.0\.1:\d+$/);assert.equal(started.scope.journalId,f.store.journalId);assert.equal(started.scope.runtimeId,f.store.runtimeId);
  assert.equal(f.counts().providerCount,1);assert.deepEqual(await f.start(),started);
  assert.throws(()=>f.start({...validBinding,port:8789}),fault('remote_listener_busy'));
  const scope=started.scope,invite=f.manager.issueInvitation(f.admin);
  const joined=await remote(f,scope,'POST','/api/remote/pair',{body:{invitation:invite,name:'synthetic phone'}});assert.equal(joined.status,201);const phone=joined.body;
  assert.throws(()=>f.manager.issueInvitation(phone.token),fault('unauthorized'));
  assert.throws(()=>f.manager.stop(phone.token),fault('unauthorized'));
  const demo=(await localApi('POST','/api/demo',{})).body,[a,b]=demo.actions,reject=decision(a,'reject'),approve=decision(b,'approve');
  const da=await remote(f,scope,'POST',`/api/actions/${a.id}/decisions`,{token:phone.token,body:reject});
  const db=await remote(f,scope,'POST',`/api/actions/${b.id}/decisions`,{token:phone.token,body:approve});
  assert.equal(da.body.effectCount,0);assert.equal(db.body.effectCount,1);
  const pendingInvite=f.manager.issueInvitation(f.admin);
  const visible=JSON.stringify(f.status());for(const secret of [f.admin,phone.token,pendingInvite.code,'PRIVATE KEY','CERTIFICATE'])assert.ok(!visible.includes(secret));
  const stop1=f.stop(),stop2=f.stop();assert.equal(stop1,stop2);assert.equal((await stop1).state,'closed');assert.equal((await f.stop()).state,'closed');
  assert.equal((await localApi('GET','/api/state')).status,200);assert.equal(local.listening,true);
  await assert.rejects(remote(f,scope,'GET','/api/state',{token:phone.token}));
  const reopened=await f.start({...validBinding,port:started.port});assert.deepEqual(reopened.scope,scope);
  assert.equal((await remote(f,scope,'POST','/api/remote/pair',{body:{invitation:pendingInvite,name:'stale phone'}})).status,401);
  const receipt=await remote(f,scope,'POST','/api/recovery/lookup',{token:phone.token,body:{type:'decision',actionId:b.id,...approve}});
  assert.equal(receipt.body.state,'committed');assert.equal(receipt.body.result.effectCount,1);assert.equal(f.store.effectCount(a.id),0);assert.equal(f.store.effectCount(b.id),1);
  await f.stop();assert.equal(f.manager.revoke(f.admin,phone.device.id).id,phone.device.id);
  const again=await f.start({...validBinding,port:started.port});assert.equal((await remote(f,again.scope,'GET','/api/state',{token:phone.token})).status,401);await f.stop();
});

test('periodic interface change invalidates active scope, destroys remote pending sockets, no automatic rebind',async t=>{
  const f=fixture(t);const initial=await f.start();const invite=f.manager.issueInvitation(f.admin);
  const socket=net.createConnection({host:'127.0.0.1',port:initial.port});await once(socket,'connect');const ended=once(socket,'close');socket.on('error',()=>{});
  const changed=syntheticLoopback();changed['lo-test'][0].netmask='255.255.0.0';f.setInterfaces(changed);
  // Do not call status until after periodic check; no traffic-triggered check needed.
  await Promise.race([ended,new Promise((_,reject)=>{const timer=setTimeout(()=>reject(Error('remote socket did not close')),1000);timer.unref();})]);
  await until(()=>f.status().state==='closed');assert.equal(f.status().reason,'interface_or_identity_changed');
  f.setInterfaces(syntheticLoopback());assert.equal(f.status().state,'closed');assert.equal(f.counts().providerCount,1);
  const restarted=await f.start({...validBinding,port:initial.port});assert.equal((await remote(f,restarted.scope,'POST','/api/remote/pair',{body:{invitation:invite,name:'stale phone'}})).status,401);
});

test('fresh request interface check rejects old scope before any mutation, even with long periodic interval',async t=>{
  const f=fixture(t,{checkIntervalMs:5000}),started=await f.start();const invitation=f.manager.issueInvitation(f.admin);
  const pair=await remote(f,started.scope,'POST','/api/remote/pair',{body:{invitation,name:'phone'}});assert.equal(pair.status,201);
  const demo=f.store.createDemo(f.store.auth(f.admin)),action=demo.actions[1];
  f.setInterfaces({'other-lo':syntheticLoopback()['lo-test']});
  try{const response=await remote(f,started.scope,'POST',`/api/actions/${action.id}/decisions`,{token:pair.body.token,body:decision(action,'approve')});assert.ok(response.status>=400);}catch{/* immediate active socket cancellation */}
  assert.equal(f.store.effectCount(action.id),0);await until(()=>f.status().state==='closed');assert.equal(f.status().reason,'interface_or_identity_changed');
});

test('start cancellation and changed interface while certificate material pending cannot bind',async t=>{
  let resolve;const delayed=new Promise(r=>resolve=r);const f=fixture(t,{provider:()=>delayed});
  const pending=f.start();const rejected=assert.rejects(pending,fault('remote_scope_unavailable'));assert.equal(f.status().state,'starting');
  const stopping=f.stop();assert.equal(stopping,f.stop());assert.equal(f.status().state,'stopping');
  assert.throws(()=>f.start(),fault('remote_listener_busy'));resolve(f.cert);await rejected;assert.equal((await stopping).state,'closed');
  assert.equal(f.store.devices(f.store.auth(f.admin)).length,0);
  let resolve2;const another=new Promise(r=>resolve2=r),g=fixture(t,{provider:()=>another});
  const start=g.start(),failure=assert.rejects(start,fault('remote_scope_unavailable'));g.setInterfaces({});resolve2(g.cert);await failure;assert.equal(g.status().state,'closed');
});

test('occupied port never stopped/taken over; invalid cert never bind; retired manager cannot restart',async t=>{
  const f=fixture(t),other=net.createServer(socket=>socket.end('synthetic unknown service'));const port=await listen(other);t.after(()=>stopServer(other));
  await assert.rejects(f.start({...validBinding,port}),fault('remote_listen_failed'));assert.equal(other.listening,true);assert.equal(f.status().state,'closed');
  const g=fixture(t,{provider:(_binding,cert)=>({...cert,tlsFingerprint:'0'.repeat(64)})});await assert.rejects(g.start(),fault('remote_certificate_unavailable'));assert.equal(g.status().state,'closed');
  const h=fixture(t,{provider:()=>certificate(h.dir,'127.0.0.2')});await assert.rejects(h.start(),fault('remote_certificate_unavailable'));assert.equal(h.status().state,'closed');
  const i=fixture(t,{provider:()=>certificate(i.dir,'127.0.0.1',false)});await assert.rejects(i.start(),fault('remote_certificate_unavailable'));
  await f.manager.close();assert.throws(()=>f.start(),fault('remote_scope_unavailable'));assert.equal(other.listening,true);
});


test('stalled certificate provider stop and deadline bounded; late result never binds or permits concurrent provider',async t=>{
  let release;const material=new Promise(resolve=>release=resolve);
  const f=fixture(t,{provider:()=>material,certificateTimeoutMs:500});
  const pending=f.start(),failure=assert.rejects(pending,fault('remote_scope_unavailable'));
  await until(()=>f.counts().providerCount===1);const start=Date.now();
  assert.equal((await f.stop()).state,'closed');await failure;assert.ok(Date.now()-start<250,'stop must not wait unresolved provider');
  assert.throws(()=>f.start(),fault('remote_listener_busy'));release(f.cert);
  await new Promise(resolve=>setImmediate(resolve));const reopened=await f.start();assert.equal(reopened.state,'active');await f.stop();
  let finish;const stalled=new Promise(resolve=>finish=resolve);const g=fixture(t,{provider:()=>stalled,certificateTimeoutMs:80});
  const before=Date.now();await assert.rejects(g.start(),fault('remote_certificate_unavailable'));assert.ok(Date.now()-before<500);assert.equal(g.status().state,'closed');
  assert.throws(()=>g.start(),fault('remote_listener_busy'));finish(g.cert);await new Promise(resolve=>setImmediate(resolve));assert.equal(g.status().state,'closed');assert.equal(g.counts().providerCount,1);
});


test('generated persisted private certificate provider integrates with managed synthetic loopback listener',async t=>{
  const f=fixture(t,{provider:binding=>loadOrCreateRemoteCertificate({runtime:f.dir,host:binding.address,allowTestLoopback:true})});
  const started=await f.start(),material=loadOrCreateRemoteCertificate({runtime:f.dir,host:'127.0.0.1',allowTestLoopback:true});
  assert.equal(started.scope.tlsFingerprint,material.tlsFingerprint);
  const safe=await pinnedRemoteRequest(started.scope,{certificate:material.certificate,method:'GET',path:'/api/remote/identity',allowTestLoopback:true});
  assert.equal(safe.status,200);assert.equal(safe.body.journalId,f.store.journalId);
  await f.stop();const again=await f.start({...validBinding,port:started.port});assert.deepEqual(again.scope,started.scope);await f.stop();
});

test('retiring manager cannot confirm close while underlying certificate acquisition is unresolved',async t=>{
  let release;const material=new Promise(resolve=>release=resolve);
  const f=fixture(t,{provider:()=>material,certificateTimeoutMs:500});
  const pending=f.start(),failure=assert.rejects(pending,fault('remote_scope_unavailable'));
  await until(()=>f.counts().providerCount===1);
  try{await assert.rejects(f.manager.close(),fault('remote_close_unconfirmed'));await failure;assert.equal(f.status().state,'closed');}
  finally{release(f.cert);await new Promise(resolve=>setImmediate(resolve));}
  assert.equal((await f.manager.close()).state,'closed');
});


test('failed actual temporary HTTPS socket close is sticky unknown, never closed or reopened',async t=>{
  const f=fixture(t,{closeShouldFail:true}),started=await f.start();
  const invite=f.manager.issueInvitation(f.admin);
  const original= https.Server.prototype.close;
  let exactServer,attempts=0;
  const mock=t.mock.method(https.Server.prototype,'close',function(callback){
    if(this.address()?.port!==started.port)return original.call(this,callback);
    exactServer=this;attempts++;
    // Exercise the actual transport with a refused close acknowledgment.
    // Only the exact isolated listener is affected; leave it genuinely bound.
    queueMicrotask(()=>callback(new Error('synthetic close callback rejection')));return this;
  });
  try{
    const rejected=f.stop();assert.equal(f.status().state,'stopping');
    assert.throws(()=>f.manager.issueInvitation(f.admin),fault('remote_scope_unavailable'));
    await assert.rejects(rejected,fault('remote_close_unconfirmed'));
    assert.ok(exactServer?.listening,'failed close must leave a genuinely bound control');
    const unknown={state:'unknown',reason:'remote_close_unconfirmed'};
    assert.deepEqual(f.status(),unknown);assert.deepEqual(await f.stop(),unknown);
    assert.equal(attempts,1);assert.throws(()=>f.start(),fault('remote_scope_unavailable'));
    await assert.rejects(remote(f,started.scope,'POST','/api/remote/pair',{body:{invitation:invite,name:'stale phone'}}));
    await assert.rejects(f.manager.close(),fault('remote_close_unconfirmed'));
  }finally{
    mock.mock.restore();
    if(exactServer?.listening)await new Promise((resolve,reject)=>original.call(exactServer,error=>error?reject(error):resolve()));
  }
  assert.deepEqual(f.status(),{state:'unknown',reason:'remote_close_unconfirmed'});
});
