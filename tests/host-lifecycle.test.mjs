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
import { ensure,status,stop } from '../services/host/host-manager.mjs';
import { challenge,verifyHostProof,makeStopProof } from '../services/host/lifecycle.mjs';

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
