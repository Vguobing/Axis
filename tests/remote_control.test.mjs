// Local administrator gate: all tests use random 127.0.0.1 ports, synthetic
// tokens/temp SQLite, and a fake manager for private-interface operations.
import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { mkdtempSync,readFileSync,rmSync,existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import http from 'node:http';
import { AxisStore } from '../services/host/store.mjs';
import { createServer,start } from '../services/host/server.mjs';
import { challenge,makeHostIdentity,makeStopProof,verifyJournalProof } from '../services/host/lifecycle.mjs';
import { makeRemoteControlProof,createRemoteControlGate } from '../services/host/remote_control.mjs';
import { createRemoteListenerManager } from '../services/host/remote_listener.mjs';
import { loadOrCreateRemoteCertificate } from '../services/host/remote_certificate.mjs';
import { pinnedRemoteRequest } from '../services/host/remote_transport.mjs';

const now=Date.now(), admin=()=>randomBytes(32).toString('base64url');
const privateBinding={interfaceName:'test-en0',address:'192.168.20.9',port:8799,confirm:true};
const remoteDevice='remote-01234567-89ab-4cde-8fab-0123456789ab';
const close=server=>new Promise(resolve=>server.close(resolve));
function history(t){const dir=mkdtempSync(join(tmpdir(),'axis-control-test-'));t.after(()=>rmSync(dir,{recursive:true,force:true}));return dir;}
async function fixture(t){
  const token=admin(),store=new AxisStore(join(history(t),'fixture.sqlite'),token),calls=[];
  const manager={
    status(v){assert.equal(v,token);calls.push(['status']);return {state:'closed'};},
    interfaces(v){assert.equal(v,token);calls.push(['interfaces']);return [{interfaceName:privateBinding.interfaceName,address:privateBinding.address}];},
    start(v,binding){assert.equal(v,token);calls.push(['start',binding]);return {state:'active'};},
    stop(v){assert.equal(v,token);calls.push(['stop']);return {state:'closed'};},
    issueInvitation(v){assert.equal(v,token);calls.push(['invite']);return {synthetic:true};},
    revoke(v,id){assert.equal(v,token);calls.push(['revoke',id]);return {id,revoked:true};},
  };
  let identity=null,providerCalls=0;
  const server=createServer(store,{identity:()=>identity,remoteManager:()=>{providerCalls++;return manager;},remoteClock:()=>now});
  server.listen(0,'127.0.0.1');await once(server,'listening');
  const port=server.address().port;identity=makeHostIdentity(token,port,undefined,store.journalId);
  t.after(async()=>{await close(server);store.close();});
  const proof=(action,params={},options={})=>makeRemoteControlProof(token,identity,action,params,{now,...options});
  const send=(action,data,opts={})=>new Promise((resolve,reject)=>{
    const payload=opts.raw??JSON.stringify(data),headers={'content-type':'application/json','content-length':Buffer.byteLength(payload),authorization:`Bearer ${opts.token??token}`,'x-axis-journal-id':store.journalId,...opts.headers};
    const req=http.request({hostname:'127.0.0.1',port,path:opts.path??`/api/host/remote/${action}`,method:'POST',headers},res=>{
      const chunks=[];res.on('data',b=>chunks.push(b));res.on('end',()=>resolve({status:res.statusCode,body:JSON.parse(Buffer.concat(chunks))}));
    });req.on('error',reject);req.end(payload);
  });
  return {token,store,calls,proof,send,identity,get providerCalls(){return providerCalls;}};
}

test('exact local administrator action proofs bound to instance/journal/nonce and confirmation',async t=>{
  const f=await fixture(t);
  assert.equal((await f.send('status',f.proof('status'))).status,200);
  const startProof=f.proof('start',privateBinding);
  assert.equal((await f.send('start',startProof)).status,200);
  assert.deepEqual(f.calls.at(-1),['start',{interfaceName:'test-en0',address:'192.168.20.9',port:8799}]);
  assert.equal((await f.send('start',startProof)).status,403);
  assert.equal((await f.send('interfaces',f.proof('interfaces'))).status,200);
  assert.equal((await f.send('invite',f.proof('invite',{confirm:true}))).body.invitation.synthetic,true);
  assert.equal((await f.send('revoke',f.proof('revoke',{deviceId:remoteDevice,confirm:true}))).body.device.id,remoteDevice);
  assert.equal((await f.send('stop',f.proof('stop',{confirm:true}))).status,200);
  assert.equal(f.providerCalls,6);assert.equal(f.calls.length,6);
});

test('tampered actions, exact parameters, replay/expiry/host origin and non-admin never invoke manager',async t=>{
  const f=await fixture(t);
  const proof=f.proof('start',privateBinding);
  for(const bad of [
    {...proof,params:{...proof.params,address:'192.168.20.10'}},
    {...proof,params:{...proof.params,confirm:false}},
    {...proof,params:{...proof.params,interfaceName:'test-en0\n'}},
    {...proof,action:'stop'}, {...proof,instanceId:'a'.repeat(64)},
    {...proof,journalId:'b'.repeat(64)}, {...proof,port:55555},
    {...proof,nonce:'c'.repeat(64)}, {...proof,proof:'d'.repeat(64)},
    {...proof,extra:true}, f.proof('start',privateBinding,{now:now-30_001}),
    f.proof('start',privateBinding,{now:now+5_001}),
  ])assert.equal((await f.send('start',bad)).status,403);
  const code=f.store.pairCode(f.store.auth(f.token));const paired=f.store.pair({code:code.code,name:'Synthetic legacy approver'});
  for(const opts of [
    {token:paired.token},{token:admin()},{headers:{'x-axis-journal-id':'e'.repeat(64)}},
    {headers:{host:'127.0.0.1:9999'}},{headers:{origin:'http://example.test'}},
    {headers:{'sec-fetch-site':'same-origin'}},{path:'/api/host/remote/start?x=1'},
    {path:'/api/host/remote/%73tart'}, {raw:JSON.stringify(proof).replace('"confirm":true','"confirm":false,"confirm":true')},
  ])assert.ok([400,401,403].includes((await f.send('start',proof,opts)).status));
  assert.equal(f.providerCalls,0);assert.deepEqual(f.calls,[]);
  // Failed verification does not consume a correct proof. A valid manager
  // request consumes it before dispatch, not once the response is delivered.
  assert.equal((await f.send('start',proof)).status,200);
  assert.equal((await f.send('start',proof)).status,403);
  assert.equal(f.providerCalls,1);
  for(const params of [{...privateBinding,address:'8.8.8.8'},{...privateBinding,address:'0.0.0.0'},{...privateBinding,address:'127.0.0.1'},{...privateBinding,port:80},{...privateBinding,confirm:false},{...privateBinding,extra:1}])
    assert.throws(()=>f.proof('start',params));
  assert.throws(()=>f.proof('invite',{}));assert.throws(()=>f.proof('revoke',{deviceId:'host-admin',confirm:true}));
});

test('nonce capacity/clock rollback fails closed, expired entries pruned',()=>{
  const token=admin(), store={journalId:'a'.repeat(64),auth(v){assert.equal(v,token);return {role:'admin'};},admin(v){assert.equal(v.role,'admin');}};
  const identity=makeHostIdentity(token,8788,undefined,store.journalId);store.runtimeId=identity.runtimeId;
  let t=now;const gate=createRemoteControlGate({clock:()=>t});
  const accept=(data)=>gate.authorize({token,identity,store,action:'status',data});
  for(let i=0;i<1024;i++){const nonce=i.toString(16).padStart(64,'0');accept(makeRemoteControlProof(token,identity,'status',{},{nonce,now:t}));}
  assert.throws(()=>accept(makeRemoteControlProof(token,identity,'status',{},{now:t})));t+=30_001;
  const signed=makeRemoteControlProof(token,identity,'status',{},{now:t});accept(signed);assert.throws(()=>accept(signed));
  t-=1;assert.throws(()=>accept(makeRemoteControlProof(token,identity,'status',{},{now:t})));
});

test('production host ordinary startup and authorized status never create remote TLS materials or listen remotely',async t=>{
  const dir=history(t),host=start({runtimeDir:dir,port:0});await once(host.server,'axis-ready');
  t.after(async()=>{if(host.server.listening){const done=once(host.server,'axis-closed');host.server.close();await done;}});
  const port=host.server.address().port;assert.equal(host.server.address().address,'127.0.0.1');
  assert.equal(existsSync(join(dir,'remote-tls-v1')),false);
  const health=await(await fetch(`http://127.0.0.1:${port}/api/health`)).json();assert.ok(health.capabilities.includes('remote-control-v1'));
  const token=readFileSync(join(dir,'admin-token'),'utf8').trim(),nonce=challenge();
  const identity=await(await fetch(`http://127.0.0.1:${port}/api/host/identity?challenge=${nonce}`)).json();assert.equal(verifyJournalProof(token,port,nonce,identity),true);
  const response=await fetch(`http://127.0.0.1:${port}/api/host/remote/status`,{method:'POST',headers:{'content-type':'application/json','authorization':`Bearer ${token}`,'x-axis-journal-id':identity.journalId},body:JSON.stringify(makeRemoteControlProof(token,identity,'status',{}))});
  assert.equal(response.status,200);assert.equal((await response.json()).status.state,'closed');assert.equal(existsSync(join(dir,'remote-tls-v1')),false);
});


test('real local proof issues/revokes on an isolated remote listener and stops only that listener',async t=>{
  const dir=history(t),token=admin(),store=new AxisStore(join(dir,'fixture.sqlite'),token);
  const provider=()=>loadOrCreateRemoteCertificate({runtime:dir,host:'127.0.0.1',allowTestLoopback:true});
  const manager=createRemoteListenerManager({store,certificateProvider:provider,
    networkInterfaces:()=>({lo0:[{address:'127.0.0.1',family:'IPv4',internal:true,netmask:'255.0.0.0',cidr:'127.0.0.1/8'}]}),allowTestLoopback:true});
  // The production local start proof deliberately disallows loopback even in
  // a fixture. Bind this one directly using the test-only constructor;
  // status/invite/revoke/stop use the real authenticated local HTTP route.
  const active=await manager.start(token,{interfaceName:'lo0',address:'127.0.0.1',port:0});
  const scope=active.scope,certificate=provider().certificate;
  let identity;const server=createServer(store,{identity:()=>identity,remoteManager:()=>manager});
  server.listen(0,'127.0.0.1');await once(server,'listening');const port=server.address().port;
  identity=makeHostIdentity(token,port,undefined,store.journalId);
  t.after(async()=>{await manager.close();await close(server);store.close();});
  const local=async(action,params)=>{
    const response=await fetch(`http://127.0.0.1:${port}/api/host/remote/${action}`,{method:'POST',headers:{'content-type':'application/json','authorization':`Bearer ${token}`,'x-axis-journal-id':store.journalId},body:JSON.stringify(makeRemoteControlProof(token,identity,action,params))});
    assert.equal(response.status,200);return response.json();
  };
  const request=(method,path,body,token)=>pinnedRemoteRequest(scope,{certificate,method,path,body,token,allowTestLoopback:true});
  assert.equal((await local('status',{})).status.state,'active');
  const invitation=(await local('invite',{confirm:true})).invitation;
  assert.deepEqual(invitation.endpoint,scope.endpoint);
  const pair=await request('POST','/api/remote/pair',{invitation,name:'Synthetic phone'});assert.equal(pair.status,201);
  assert.equal((await request('GET','/api/state',undefined,pair.body.token)).status,200);
  const revoked=await local('revoke',{deviceId:pair.body.device.id,confirm:true});assert.equal(revoked.device.id,pair.body.device.id);
  assert.equal((await request('GET','/api/state',undefined,pair.body.token)).status,401);
  assert.equal((await local('stop',{confirm:true})).status.state,'closed');
  await assert.rejects(request('GET','/api/remote/identity'));
  assert.equal((await(await fetch(`http://127.0.0.1:${port}/api/health`)).json()).ok,true);
});


test('verified local host stop invalidates remote before an unrelated local HTTP drain completes',async t=>{
  const dir=history(t),token=admin(),store=new AxisStore(join(dir,'fixture.sqlite'),token);
  const provider=()=>loadOrCreateRemoteCertificate({runtime:dir,host:'127.0.0.1',allowTestLoopback:true});
  const manager=createRemoteListenerManager({store,certificateProvider:provider,networkInterfaces:()=>({lo0:[{address:'127.0.0.1',family:'IPv4',internal:true}]}),allowTestLoopback:true});
  const {scope}=await manager.start(token,{interfaceName:'lo0',address:'127.0.0.1',port:0});
  let identity,remoteClose,closed=false;
  const server=createServer(store,{identity:()=>identity,remoteManager:()=>manager,onStopBegin:()=>{remoteClose=manager.close();},onStop:()=>server.close()});
  server.listen(0,'127.0.0.1');await once(server,'listening');const port=server.address().port;identity=makeHostIdentity(token,port,undefined,store.journalId);
  const drained=once(server,'close').then(()=>{closed=true;});
  const pendingSeen=new Promise(resolve=>server.on('request',req=>{if(req.url==='/api/recovery/lookup')resolve();}));
  const pending=http.request({host:'127.0.0.1',port,path:'/api/recovery/lookup',method:'POST',headers:{'content-type':'application/json','content-length':100,'authorization':`Bearer ${token}`}},()=>{});
  pending.on('error',()=>{});pending.write('{');await pendingSeen;
  t.after(async()=>{pending.destroy();await manager.close();if(server.listening)await close(server);store.close();});
  const response=await fetch(`http://127.0.0.1:${port}/api/host/stop`,{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(makeStopProof(token,identity))});
  assert.equal(response.status,200);await response.json();assert.ok(remoteClose);await remoteClose;
  assert.equal(closed,false,'the local slow request is still draining');
  await assert.rejects(pinnedRemoteRequest(scope,{certificate:provider().certificate,method:'GET',path:'/api/remote/identity',allowTestLoopback:true}));
  pending.destroy();await drained;assert.ok(closed);
});
