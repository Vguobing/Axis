import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { once } from 'node:events';
import { spawn } from 'node:child_process';
import { createServer as tcpServer } from 'node:net';
import http from 'node:http';
import { start } from '../services/host/server.mjs';
import { AxisStore } from '../services/host/store.mjs';
import { ensure,status,stop,stopOwnedForMaintenanceEvidence } from '../services/host/host-manager.mjs';
import { challenge,verifyHostProof,makeStopProof,acquireRuntimeLock } from '../services/host/lifecycle.mjs';

async function freePort(){
  const s=tcpServer();s.listen(0,'127.0.0.1');await once(s,'listening');
  const port=s.address().port;await new Promise(resolve=>s.close(resolve));return port;
}
function temp(t){
  const dir=fs.mkdtempSync(join(tmpdir(),'axis-lifecycle-test-'));
  t.after(()=>fs.rmSync(dir,{recursive:true,force:true}));return dir;
}
async function close(s){if(s.listening)await new Promise(resolve=>s.close(resolve));}
async function probe(port,nonce){return await(await fetch('http://127.0.0.1:'+port+'/api/host/identity?challenge='+nonce)).json();}
async function postStop(port,body){return await fetch('http://127.0.0.1:'+port+'/api/host/stop',{method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(body)});}
const serverFile=new URL('../services/host/server.mjs',import.meta.url).pathname;

test('same runtime on different ports is rejected, lock releases after normal stop',async t=>{
  const dir=temp(t),first=start({runtimeDir:dir,port:0}); await once(first.server,'axis-ready');
  t.after(()=>close(first.server));
  const token=fs.readFileSync(join(dir,'admin-token'),'utf8');
  const second=start({runtimeDir:dir,port:0});
  const [e]=await once(second.server,'error');assert.equal(e.code,'RUNTIME_IN_USE');assert.equal(second.store,null);
  await close(second.server);
  assert.equal(fs.readFileSync(join(dir,'admin-token'),'utf8'),token);
  const currentPort=first.server.address().port;
  assert.equal((await(await fetch('http://127.0.0.1:'+currentPort+'/api/health')).json()).ok,true);
  await close(first.server);
  const third=start({runtimeDir:dir,port:0});await once(third.server,'axis-ready');t.after(()=>close(third.server));
  assert.ok(third.store);assert.equal(fs.readFileSync(join(dir,'admin-token'),'utf8'),token);
});

test('cross-process same runtime locks out a second host; SIGKILL unlocks without stale PID cleanup',async t=>{
  const dir=temp(t),port=await freePort(),otherPort=await freePort();
  const child=spawn(process.execPath,[serverFile,'--runtime',dir,'--port',String(port)],{stdio:['ignore','pipe','pipe']});
  t.after(()=>{if(child.exitCode===null&&child.signalCode===null)child.kill('SIGKILL');});
  await new Promise((resolve,reject)=>{
    let text=''; child.stdout.on('data',chunk=>{text+=chunk;if(text.includes('Axis local demo host:'))resolve();});
    child.once('error',reject);child.once('exit',()=>reject(Error('Host exited before ready')));
  });
  const initial=await status({runtimeDir:dir,port});assert.equal(initial.state,'ready');
  const other=spawn(process.execPath,[serverFile,'--runtime',dir,'--port',String(otherPort)],{stdio:['ignore','ignore','pipe']});
  let stderr='';other.stderr.on('data',b=>stderr+=b);const [code]=await once(other,'close');assert.notEqual(code,0);assert.match(stderr,/RUNTIME_IN_USE/);
  child.kill('SIGKILL');await once(child,'close');
  assert.equal((await status({runtimeDir:dir,port})).state,'stopped');
  const next=await ensure({runtimeDir:dir,port:otherPort});assert.equal(next.state,'ready');assert.notEqual(next.instanceId,initial.instanceId);
  t.after(()=>stop({runtimeDir:dir,port:otherPort}));
  assert.equal((await stop({runtimeDir:dir,port:otherPort,instanceId:next.instanceId})).state,'stopped');
});

test('unknown listener spoofing public health is not trusted, started, or stopped',async t=>{
  const parent=temp(t),dir=join(parent,'must-not-create');let bearerSeen=false,stopSeen=false;
  const blocker=http.createServer((req,res)=>{
    if(req.headers.authorization)bearerSeen=true;if(req.url?.includes('/stop'))stopSeen=true;
    res.writeHead(200,{'content-type':'application/json'});res.end(JSON.stringify({ok:true,protocol:1,mode:'local-demo-marker',capabilities:['workbench-v1','host-proof-v1']}));
  });
  blocker.listen(0,'127.0.0.1');await once(blocker,'listening');t.after(()=>close(blocker));
  const port=blocker.address().port;
  assert.equal((await ensure({runtimeDir:dir,port})).state,'unknown_listener');
  assert.equal((await stop({runtimeDir:dir,port})).state,'unknown_listener');
  assert.equal(fs.existsSync(dir),false);assert.equal(bearerSeen,false);assert.equal(stopSeen,false);assert.equal(blocker.listening,true);
});

test('manager starts once, reuses verified host, rejects wrong/stale instance stop, explicit stop works',async t=>{
  const parent=temp(t),dir=join(parent,'runtime'),port=await freePort();
  const opts={runtimeDir:dir,port};t.after(()=>stop(opts));
  const a=await ensure(opts);assert.equal(a.state,'ready');assert.equal(a.started,true);
  const b=await ensure(opts);assert.equal(b.state,'ready');assert.equal(b.started,false);assert.equal(b.instanceId,a.instanceId);
  assert.equal((await stop({...opts,instanceId:challenge()})).state,'instance_changed');
  assert.equal((await status(opts)).state,'ready');
  const token=fs.readFileSync(join(dir,'admin-token'),'utf8').trim(),nonce=challenge(),proof=await probe(port,nonce);
  assert.equal(verifyHostProof(token,port,nonce,proof),true);
  assert.equal(verifyHostProof(token,port,challenge(),proof),false);
  const signed=makeStopProof(token,proof);
  assert.equal((await postStop(port,{...signed,proof:'0'.repeat(64)})).status,403);
  assert.equal((await status(opts)).state,'ready');
  assert.equal((await stop({...opts,instanceId:a.instanceId})).state,'stopped');
  const c=await ensure(opts);assert.equal(c.state,'ready');assert.notEqual(c.instanceId,a.instanceId);
  assert.equal((await postStop(port,signed)).status,403);
  assert.equal((await stop({...opts,instanceId:c.instanceId})).state,'stopped');
});

test('unsafe runtime file symlink and directory symlink are rejected before token or data writes',async t=>{
  const dir=temp(t),outside=join(dir,'outside'),runtime=join(dir,'runtime'),alias=join(dir,'alias');
  fs.writeFileSync(outside,'do-not-touch',{mode:0o600});fs.mkdirSync(runtime,{mode:0o700});
  fs.symlinkSync(outside,join(runtime,'axis.sqlite'));
  fs.symlinkSync(runtime,alias);
  const bad=start({runtimeDir:runtime,port:0});
  const [e]=await once(bad.server,'error');assert.equal(e.code,'UNSAFE_RUNTIME');assert.equal(bad.store,null);
  assert.equal(fs.existsSync(join(runtime,'admin-token')),false);
  const linked=start({runtimeDir:alias,port:0});
  const [e2]=await once(linked.server,'error');assert.equal(e2.code,'UNSAFE_RUNTIME');
  assert.equal(fs.readFileSync(outside,'utf8'),'do-not-touch');
});

test('runtime proof cannot be mimicked by fake service even when private runtime exists',async t=>{
  const dir=temp(t),port=await freePort();
  const a=await ensure({runtimeDir:dir,port});assert.equal(a.state,'ready');
  assert.equal((await stop({runtimeDir:dir,port})).state,'stopped');
  const fake=http.createServer((req,res)=>{
    assert.equal(req.headers.authorization,undefined);
    const nonce=new URL(req.url,'http://127.0.0.1').searchParams.get('challenge');
    res.writeHead(200,{'content-type':'application/json'});
    res.end(JSON.stringify({runtimeId:'0'.repeat(64),instanceId:a.instanceId,port,nonce,proof:'a'.repeat(64)}));
  });
  fake.listen(port,'127.0.0.1');await once(fake,'listening');t.after(()=>close(fake));
  assert.equal((await ensure({runtimeDir:dir,port})).state,'unknown_listener');
  assert.equal((await stop({runtimeDir:dir,port})).state,'unknown_listener');
  assert.equal(fake.listening,true);
});

const failureWorker=new URL('./managed_host_close_failure_worker.mjs',import.meta.url).pathname;
const managerFile=new URL('../services/host/host-manager.mjs',import.meta.url).pathname;
async function runChild(file,args){
  const p=spawn(process.execPath,[file,...args],{stdio:['ignore','pipe','pipe']});let out='';
  p.stdout.on('data',d=>out+=d);p.stderr.resume();
  const timer=setTimeout(()=>p.kill('SIGKILL'),10000);
  try{const [code]=await once(p,'close');return {code,out:out.trim()};}finally{clearTimeout(timer);}
}
async function lockProbe(root){return (await runChild(failureWorker,['lock-probe',root])).out;}
function nextMessage(child){
  return new Promise((resolve,reject)=>{
    const timer=setTimeout(()=>{cleanup();reject(Error('isolated worker message timeout'));},8000);
    const data=message=>{cleanup();resolve(message);},ended=()=>{cleanup();reject(Error('isolated worker exited early'));};
    const cleanup=()=>{clearTimeout(timer);child.off('message',data);child.off('exit',ended);};
    child.once('message',data);child.once('exit',ended);
  });
}
test('owned child clean-close IPC plus actual exit and retained same runtime SQLite lock are required for maintenance evidence',async t=>{
  const root=temp(t),port=await freePort(),opts={runtimeDir:root,port};
  const ready=await ensure(opts);assert.equal(ready.state,'ready');assert.equal(ready.started,true);
  t.after(async()=>{await stop(opts);});
  const wrong=await stopOwnedForMaintenanceEvidence({...opts,instanceId:challenge()});
  assert.equal(wrong.state,'maintenance_unconfirmed');assert.equal((await status(opts)).state,'ready');
  const lease=await stopOwnedForMaintenanceEvidence({...opts,instanceId:ready.instanceId});
  assert.equal(lease.state,'owned_exit_verified');assert.equal(lease.exitConfirmed,true);assert.equal(lease.cleanCloseConfirmed,true);
  assert.equal(lease.maintenanceAllowed,false);assert.equal(lease.migrationAllowed,false);assert.equal(lease.journalId,ready.journalId);
  try{
    assert.equal(lease.lockHeld,true);assert.equal((await status(opts)).state,'stopped');
    assert.equal(await lockProbe(root),'busy');
    const again=await stopOwnedForMaintenanceEvidence({...opts,instanceId:ready.instanceId});
    assert.equal(again.state,'maintenance_unconfirmed');
  }finally{lease.release();}
  assert.equal(lease.lockHeld,false);assert.equal(await lockProbe(root),'acquired');
});
test('cross-CLI detached host and port-free are never actual owned exit or maintenance proof',async t=>{
  const root=temp(t),port=await freePort(),opts={runtimeDir:root,port};
  t.after(async()=>{await stop(opts);});
  const result=await runChild(managerFile,['ensure','--runtime',root,'--port',String(port)]);
  assert.equal(result.code,0);const ready=JSON.parse(result.out);assert.equal(ready.state,'ready');
  const denied=await stopOwnedForMaintenanceEvidence({...opts,instanceId:ready.instanceId});
  assert.equal(denied.state,'maintenance_unconfirmed');assert.equal((await status(opts)).state,'ready');
  const stopped=await stop({...opts,instanceId:ready.instanceId});
  assert.equal(stopped.state,'stopped');assert.equal(stopped.exitConfirmed,false);assert.equal(stopped.cleanCloseConfirmed,false);
  assert.equal(stopped.maintenanceAllowed,false);
  const free=await stopOwnedForMaintenanceEvidence({...opts,instanceId:ready.instanceId});
  assert.equal(free.state,'maintenance_unconfirmed');
  // Only a test-owned runtime; wait for the separate normal host to finish
  // releasing its lock rather than deleting the directory as soon as port frees.
  const deadline=Date.now()+3000;for(;;){if(await lockProbe(root)==='acquired')break;
    if(Date.now()>deadline)throw Error('isolated ordinary host did not release lock');await new Promise(r=>setTimeout(r,40));}
});
for(const mode of ['controller','controller-async','controller-unknown','sqlite'])test('unconfirmed '+mode+' close retains the actual lock while the old process is alive',async t=>{
  const root=temp(t),port=await freePort(),opts={runtimeDir:root,port};
  const worker=spawn(process.execPath,[failureWorker,mode,root,String(port)],{stdio:['ignore','ignore','pipe','ipc']});worker.stderr.resume();
  let stopped=false;
  try{
    const ready=await nextMessage(worker);assert.equal(ready.kind,'ready');
    const failure=nextMessage(worker);
    const result=await stop({...opts,instanceId:ready.instanceId});
    assert.equal(result.state,'stopped');assert.equal(result.exitConfirmed,false);assert.equal(result.maintenanceAllowed,false);
    const event=await failure;assert.equal(event.kind,'unconfirmed');assert.equal(event.instanceId,ready.instanceId);assert.equal(event.dbOpen,true);
    assert.equal(worker.exitCode,null);assert.equal(await lockProbe(root),'busy');
    const denied=await stopOwnedForMaintenanceEvidence({...opts,instanceId:ready.instanceId});
    assert.equal(denied.state,'maintenance_unconfirmed');
    const exited=once(worker,'close');worker.send('terminate-test-worker');const [code]=await exited;stopped=true;
    assert.equal(code,77);assert.equal(await lockProbe(root),'acquired');
  }finally{if(!stopped&&worker.exitCode===null&&worker.signalCode===null){const exited=once(worker,'close');worker.kill('SIGKILL');await exited;}}
});
test('slow ordinary POST and pair body begun before accepted stop cannot mutate after retirement',{timeout:15000},async t=>{
  const root=temp(t),host=start({runtimeDir:root,port:0});await once(host.server,'axis-ready');
  const port=host.server.address().port,token=fs.readFileSync(join(root,'admin-token'),'utf8').trim(),actor=host.store.auth(token);
  const projects=host.store.db.prepare('SELECT count(*) AS n FROM workspace_projects').get().n;
  const devices=host.store.db.prepare('SELECT count(*) AS n FROM devices').get().n;
  const pair=host.store.pairCode(actor),pairCode=pair.code;
  assert.equal(typeof pairCode,'string');
  const gate=[];let seen=0;const heard=new Promise(resolve=>host.server.on('request',req=>{
    if(['/api/projects','/api/pair'].includes(req.url)&&++seen===2)resolve();
  }));
  function slow(path,value){
    const text=JSON.stringify(value),split=Math.floor(text.length/2);
    let req;const result=new Promise(resolve=>{
      req=http.request({hostname:'127.0.0.1',port,path,method:'POST',agent:false,
        headers:{authorization:'Bearer '+token,'content-type':'application/json','content-length':Buffer.byteLength(text)}},
        res=>{res.resume();res.once('end',()=>resolve(res.statusCode));});
      req.once('error',()=>resolve('socket_closed'));req.write(text.slice(0,split));
    });
    gate.push(()=>req.end(text.slice(split)));return result;
  }
  const p=slow('/api/projects',{requestId:'slow-project-request-0001',name:'No late creation'});
  const q=slow('/api/pair',{code:pairCode,name:'No late pairing'});
  const closed=once(host.server,'axis-closed');
  try{
    await heard;
    const nonce=challenge(),proof=await probe(port,nonce);assert.equal(verifyHostProof(token,port,nonce,proof),true);
    const stopResponse=await postStop(port,makeStopProof(token,proof));assert.equal(stopResponse.status,200);
    assert.equal(await lockProbe(root),'busy');
    gate.forEach(f=>f());
    for(const code of await Promise.all([p,q]))assert.ok(code===503||code==='socket_closed');
    await closed;
    assert.equal(host.store.db.isOpen,false);
    const reopened=new AxisStore(join(root,'axis.sqlite'),token);
    try{
      assert.equal(reopened.db.prepare('SELECT count(*) AS n FROM workspace_projects').get().n,projects);
      assert.equal(reopened.db.prepare('SELECT count(*) AS n FROM devices').get().n,devices);
      assert.equal(reopened.db.prepare('SELECT used_at FROM pair_codes').get().used_at,null);
    }finally{reopened.close();}
  }finally{gate.forEach(f=>{try{f();}catch{}});if(host.server.listening)host.server.close();}
});
test('async controller close must settle successfully before managed SQLite close and runtime lock release',async t=>{
  const root=temp(t);let resolve;
  const pending=new Promise(r=>resolve=r);
  const host=start({runtimeDir:root,port:0,localModelInventoryAdmin:{supportsStatus:false,dispatch(){throw Error('unused');},close(){return pending;}}});
  await once(host.server,'axis-ready');
  let confirmed=false;const closed=once(host.server,'axis-closed').then(()=>{confirmed=true;});
  host.server.close();
  try{
    assert.equal(await lockProbe(root),'busy');assert.equal(confirmed,false);assert.equal(host.store.db.isOpen,true);
  }finally{resolve();}
  await closed;assert.equal(host.store.db.isOpen,false);assert.equal(await lockProbe(root),'acquired');
});
