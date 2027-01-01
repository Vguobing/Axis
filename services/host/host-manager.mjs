// Local supervisor. A response is not ownership: require a proof bound to this
// runtime's existing private key and the current listener instance. Never send
// the actual token, search for PIDs, stop other processes, or auto retry writes.
import fs from 'node:fs';
import path from 'node:path';
import net from 'node:net';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { setTimeout as sleep } from 'node:timers/promises';
import { privateDirectory,privateFile,challenge,verifyHostProof,verifyJournalProof,makeStopProof,acquireRuntimeLock,isCurrentRuntimeLock,runtimeIdentity } from './lifecycle.mjs';

const ROOT=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'../..');
const serverFile=fileURLToPath(new URL('./server.mjs',import.meta.url));
const err=(code,message)=>Object.assign(new Error(message),{code});
// Only this live supervisor's actual ChildProcess objects are evidence.
// No PID discovery, log file, port status, or cross-CLI reconstruction can
// create an owned record. The ordinary detached launcher remains compatible.
const ownedChildren=new Map();
const ownedKey=(runtimeDir,port)=>path.resolve(runtimeDir)+'\0'+String(port);
const hex=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.exec(v)?.[0]===v;
function trackOwnedChild(child,requestedInstance,port){
  const record={child,requestedInstance,port,ready:null,terminal:null,invalid:false,exit:null,closed:null};
  child.on('message',message=>{
    const keys=['kind','phase','instanceId','runtimeId','journalId','port'];
    if(!message||typeof message!=='object'||Object.keys(message).length!==keys.length||!keys.every(k=>Object.hasOwn(message,k))||
      message.kind!=='axis-managed-host-lifecycle-v1'||message.instanceId!==requestedInstance||message.port!==port||
      !hex(message.runtimeId)||!hex(message.journalId)||!['ready','closed','close_unconfirmed'].includes(message.phase)){
      record.invalid=true;return;
    }
    const value=Object.freeze({instanceId:message.instanceId,runtimeId:message.runtimeId,journalId:message.journalId,port:message.port,phase:message.phase});
    if(message.phase==='ready'){
      if(record.ready||record.terminal)record.invalid=true;else record.ready=value;
    }else{
      if(!record.ready||record.terminal||!sameIdentity(record.ready,value))record.invalid=true;else record.terminal=value;
    }
  });
  child.once('exit',(code,signal)=>{record.exit={code,signal};});
  child.once('close',(code,signal)=>{record.closed={code,signal};});
  child.once('error',()=>{record.invalid=true;});
  return record;
}
function sameIdentity(a,b){return !!a&&!!b&&['instanceId','runtimeId','journalId','port'].every(k=>a[k]===b[k]);}
function cleanOwnedExit(record,identity){
  return !!record&&!record.invalid&&sameIdentity(record.ready,identity)&&sameIdentity(record.terminal,identity)&&record.terminal.phase==='closed'&&
    record.exit?.code===0&&record.exit.signal===null&&record.closed?.code===0&&record.closed.signal===null;
}
const monotonic=()=>performance.now();
const maintenanceDenied=reason=>Object.freeze({state:'maintenance_unconfirmed',reason,maintenanceAllowed:false,migrationAllowed:false});
function stoppedState(port,record=null,identity=null){
  const confirmed=cleanOwnedExit(record,identity);
  return {state:'stopped',port,exitConfirmed:confirmed,cleanCloseConfirmed:confirmed,maintenanceAllowed:false};
}
function lockWitness(runtimeDir){
  const dir=privateDirectory(runtimeDir,{create:false}),file=path.join(dir,'.host-lock.sqlite');
  const tokenPath=path.join(dir,'admin-token');privateFile(file);privateFile(tokenPath);
  const root=fs.lstatSync(dir,{bigint:true}),lock=fs.lstatSync(file,{bigint:true}),token=fs.lstatSync(tokenPath,{bigint:true});
  if(!root.isDirectory()||!lock.isFile()||!token.isFile()||lock.nlink!==1n||token.nlink!==1n||root.dev!==lock.dev||root.dev!==token.dev||
    (process.getuid&&(root.uid!==BigInt(process.getuid())||lock.uid!==BigInt(process.getuid())||token.uid!==BigInt(process.getuid())))||
    (process.platform!=='win32'&&((root.mode&0o777n)!==0o700n||(lock.mode&0o777n)!==0o600n||(token.mode&0o777n)!==0o600n)))
      throw err('UNSAFE_RUNTIME','Runtime lock witness unavailable');
  return Object.freeze({dir,rootDev:root.dev,rootIno:root.ino,lockDev:lock.dev,lockIno:lock.ino,tokenDev:token.dev,tokenIno:token.ino});
}
function sameLockWitness(a,b){return !!a&&!!b&&['dir','rootDev','rootIno','lockDev','lockIno','tokenDev','tokenIno'].every(k=>a[k]===b[k]);}
function validatePort(port){
  if(!Number.isSafeInteger(port)||port<1024||port>65535)throw err('INVALID_PORT','Invalid loopback port');
}
function localToken(runtimeDir){
  const dir=privateDirectory(runtimeDir,{create:false});
  const tokenPath=path.join(dir,'admin-token');
  privateFile(tokenPath);
  const fd=fs.openSync(tokenPath,fs.constants.O_RDONLY|(fs.constants.O_NOFOLLOW||0));
  try{
    const stat=fs.fstatSync(fd);
    if(!stat.isFile()||stat.size>128||stat.nlink!==1||(process.platform!=='win32'&&(stat.mode&0o077)!==0)||(process.getuid&&stat.uid!==process.getuid()))
      throw err('UNSAFE_RUNTIME','Invalid local admin token file');
    const raw=fs.readFileSync(fd,'utf8').trim();
    if(!/^[A-Za-z0-9_-]{43}$/.test(raw))throw err('INVALID_RUNTIME_TOKEN','Invalid local credential');
    return raw;
  }finally{fs.closeSync(fd);}
}
export async function portState(port){
  validatePort(port);
  return await new Promise(resolve=>{
    const socket=net.createConnection({host:'127.0.0.1',port});
    let done=false;
    function finish(value){if(done)return;done=true;socket.destroy();resolve(value);}
    socket.setTimeout(700,()=>finish('unknown'));
    socket.once('connect',()=>finish('occupied'));
    socket.once('error',e=>finish(e.code==='ECONNREFUSED'?'free':'unknown'));
  });
}
async function requestJSON(port,url,options={}){
  const res=await fetch('http://127.0.0.1:'+port+url,{
    ...options,redirect:'error',signal:AbortSignal.timeout(1200)
  });
  if(!res.ok)throw err('UNVERIFIED_RESPONSE','Host did not verify');
  // Bound the response to prevent a local unknown service from supplying
  // oversized bodies. No browser or external URL is ever contacted.
  const chunks=[];let size=0;
  for await(const chunk of res.body){
    size+=chunk.byteLength;
    if(size>8192)throw err('UNVERIFIED_RESPONSE','Host identity response too large');
    chunks.push(Buffer.from(chunk));
  }
  return JSON.parse(Buffer.concat(chunks).toString('utf8'));
}
async function verify({runtimeDir,port}){
  const token=localToken(runtimeDir);
  const nonce=challenge();
  const answer=await requestJSON(port,'/api/host/identity?challenge='+nonce);
  if(!verifyHostProof(token,port,nonce,answer))throw err('UNKNOWN_HOST','Host identity mismatch');
  // Preserve supervision of installed legacy hosts. If either new proof
  // field is present, it must be complete and authenticate this exact journal.
  const journalClaimed=Object.hasOwn(answer,'journalId')||Object.hasOwn(answer,'journalProof');
  if(journalClaimed&&!verifyJournalProof(token,port,nonce,answer))throw err('UNKNOWN_HOST','Host journal identity mismatch');
  return {token,identity:{runtimeId:answer.runtimeId,instanceId:answer.instanceId,port,...(journalClaimed?{journalId:answer.journalId}:{})}};
}
function publicState(identity,extra={}){return {state:'ready',port:identity.port,instanceId:identity.instanceId,...(identity.journalId?{journalId:identity.journalId}:{}),...extra};}
export async function status({runtimeDir,port=8788}){
  const p=await portState(port);
  if(p==='free')return {state:'stopped',port};
  if(p==='unknown')return {state:'unknown_listener',port};
  try{return publicState((await verify({runtimeDir,port})).identity);}
  catch{return {state:'unknown_listener',port};}
}
export async function ensure({runtimeDir,port=8788,timeoutMs=6000}){
  const before=await status({runtimeDir,port});
  if(before.state==='ready')return {...before,started:false};
  if(before.state!=='stopped')return before; // No takeover, no runtime write.
  const requestedInstance=challenge();
  const child=spawn(process.execPath,[serverFile,'--port',String(port),'--runtime',path.resolve(runtimeDir),'--instance-id',requestedInstance],{
    detached:true,stdio:['ignore','ignore','ignore','ipc'],windowsHide:true
  });
  const owned=trackOwnedChild(child,requestedInstance,port),key=ownedKey(runtimeDir,port);
  let spawnFailed=false;
  child.once('error',()=>{spawnFailed=true;});
  child.unref();child.channel?.unref();
  function ready(current){
    const started=current.instanceId===requestedInstance;
    if(started)ownedChildren.set(key,owned);
    return {...current,started};
  }
  const deadline=Date.now()+timeoutMs;
  while(Date.now()<deadline){
    const current=await status({runtimeDir,port});
    if(current.state==='ready')return ready(current);
    if(spawnFailed||child.exitCode!==null||child.signalCode!==null)break;
    await sleep(100);
  }
  // A concurrent ensure may have won the port and runtime lock. Reverify,
  // but never claim an unrelated listener or restart automatically.
  const after=await status({runtimeDir,port});
  if(after.state==='ready')return ready(after);
  return {state:after.state==='unknown_listener'?'unknown_listener':
    (spawnFailed||child.exitCode!==null||child.signalCode!==null?'start_failed':'start_unknown'),port};
}
async function requestVerifiedStop(verified,port){
  const signed=makeStopProof(verified.token,verified.identity);
  try{
    const reply=await requestJSON(port,'/api/host/stop',{
      method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(signed)
    });
    return reply.accepted===true&&reply.instanceId===verified.identity.instanceId;
  }catch{return false;}
}
export async function stop({runtimeDir,port=8788,instanceId,timeoutMs=6000}){
  // Ordinary UX compatibility: 'stopped' still means the port is no longer
  // serving this host. It is NOT process termination or maintenance proof.
  const before=await portState(port);
  if(before==='free')return stoppedState(port);
  let verified;
  try{verified=await verify({runtimeDir,port});}catch{return {state:'unknown_listener',port};}
  if(instanceId&&verified.identity.instanceId!==instanceId)return {state:'instance_changed',port};
  if(!await requestVerifiedStop(verified,port))return {state:'stop_unknown',port};
  const record=ownedChildren.get(ownedKey(runtimeDir,port)),deadline=monotonic()+timeoutMs;
  while(monotonic()<deadline){
    const current=await status({runtimeDir,port});
    if(current.state==='stopped')return stoppedState(port,record,verified.identity);
    if(current.state==='ready'&&current.instanceId!==verified.identity.instanceId)
      return {state:'instance_changed',port};
    await sleep(100);
  }
  return {state:'stop_unknown',port};
}

// Internal source evidence only, not a migration or listener authority.
// Requires the *same live supervisor* that spawned the actual child. The
// resulting OS lock is retained in this process until explicit release.
export async function stopOwnedForMaintenanceEvidence({runtimeDir,port=8788,instanceId,timeoutMs=6000}){
  let lock=null;
  try{
    validatePort(port);
    if(!hex(instanceId)||!Number.isSafeInteger(timeoutMs)||timeoutMs<1||timeoutMs>30000)return maintenanceDenied('invalid_request');
    const key=ownedKey(runtimeDir,port),record=ownedChildren.get(key),deadline=monotonic()+timeoutMs;
    if(!record||record.requestedInstance!==instanceId||record.exit||record.invalid)return maintenanceDenied('owned_instance_unavailable');
    let verified=await verify({runtimeDir,port});
    if(verified.identity.instanceId!==instanceId||!hex(verified.identity.journalId))return maintenanceDenied('instance_unconfirmed');
    const witness=lockWitness(runtimeDir);
    while(!record.ready&&!record.invalid&&!record.exit&&monotonic()<deadline)await sleep(10);
    if(record.invalid||record.exit||!sameIdentity(record.ready,verified.identity)||monotonic()>=deadline)
      return maintenanceDenied('owned_receipt_unavailable');
    // Fresh HMAC proof, then one exact stop. No resend or PID signal.
    const current=await verify({runtimeDir,port});
    if(!sameIdentity(current.identity,verified.identity)||current.token!==verified.token||monotonic()>=deadline||
      !sameLockWitness(witness,lockWitness(runtimeDir)))return maintenanceDenied('instance_unconfirmed');
    verified=current;
    if(!await requestVerifiedStop(verified,port))return maintenanceDenied('stop_unconfirmed');
    while(!record.closed&&!record.invalid&&monotonic()<deadline)await sleep(20);
    if(!cleanOwnedExit(record,verified.identity))return maintenanceDenied('close_or_exit_unconfirmed');
    if(monotonic()>=deadline||await portState(port)!=='free'||!sameLockWitness(witness,lockWitness(runtimeDir)))
      return maintenanceDenied('runtime_unconfirmed');
    try{lock=acquireRuntimeLock(witness.dir,{existingOnly:true});}catch{return maintenanceDenied('runtime_lock_unavailable');}
    const checkCurrent=()=>{try{
      return lock!==null&&isCurrentRuntimeLock(lock,witness.dir)&&sameLockWitness(witness,lockWitness(runtimeDir))&&
        runtimeIdentity(localToken(runtimeDir))===verified.identity.runtimeId;
    }catch{return false;}};
    if(!checkCurrent()||monotonic()>=deadline||await portState(port)!=='free'||!checkCurrent()){
      lock.release();lock=null;return maintenanceDenied('runtime_unconfirmed');
    }
    ownedChildren.delete(key);
    // Keep the real lock until released, not a probe-then-release proof.
    // No arbitrary product/open flag or raw DB/credential escapes this lease.
    return Object.freeze({state:'owned_exit_verified',instanceId:verified.identity.instanceId,runtimeId:verified.identity.runtimeId,
      journalId:verified.identity.journalId,port,exitConfirmed:true,cleanCloseConfirmed:true,maintenanceAllowed:false,migrationAllowed:false,
      get lockHeld(){return checkCurrent();},
      release(){if(lock){const held=lock;lock=null;held.release();}}
    });
  }catch{
    if(lock){try{lock.release();}catch{}lock=null;}
    return maintenanceDenied('runtime_unconfirmed');
  }
}

if(process.argv[1]&&path.resolve(process.argv[1])===fileURLToPath(import.meta.url)){
  // This developer CLI is also called by the narrowly scoped Mac launcher.
  // Only allow three fixed operations; no shell, PID, remote host or commands.
  const [action,...args]=process.argv.slice(2);
  const get=(flag,def)=>{const i=args.indexOf(flag);return i<0?def:args[i+1];};
  const opts={runtimeDir:path.resolve(get('--runtime',path.join(ROOT,'.axis-runtime'))),
    port:Number(get('--port','8788')),instanceId:get('--instance',undefined)};
  try{
    validatePort(opts.port);
    if(!['ensure','status','stop'].includes(action))throw err('BAD_ACTION','Use ensure, status or stop');
    const result=await ({ensure,status,stop})[action](opts);
    console.log(JSON.stringify(result));
    if(!['ready','stopped'].includes(result.state))process.exitCode=1;
  }catch(e){console.log(JSON.stringify({state:'error',code:e?.code??'UNKNOWN'}));process.exitCode=1;}
}
