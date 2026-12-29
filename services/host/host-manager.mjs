// Local supervisor. A response is not ownership: require a proof bound to this
// runtime's existing private key and the current listener instance. Never send
// the actual token, search for PIDs, stop other processes, or auto retry writes.
import fs from 'node:fs';
import path from 'node:path';
import net from 'node:net';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { setTimeout as sleep } from 'node:timers/promises';
import { privateDirectory,privateFile,challenge,verifyHostProof,verifyJournalProof,makeStopProof } from './lifecycle.mjs';

const ROOT=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'../..');
const serverFile=fileURLToPath(new URL('./server.mjs',import.meta.url));
const err=(code,message)=>Object.assign(new Error(message),{code});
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
    detached:true,stdio:'ignore',windowsHide:true
  });
  let spawnFailed=false;
  child.once('error',()=>{spawnFailed=true;});
  child.unref();
  const deadline=Date.now()+timeoutMs;
  while(Date.now()<deadline){
    const current=await status({runtimeDir,port});
    if(current.state==='ready')return {...current,started:current.instanceId===requestedInstance};
    if(spawnFailed||child.exitCode!==null||child.signalCode!==null)break;
    await sleep(100);
  }
  // A concurrent ensure may have won the port and runtime lock. Reverify,
  // but never claim an unrelated listener or restart automatically.
  const after=await status({runtimeDir,port});
  if(after.state==='ready')return {...after,started:false};
  return {state:after.state==='unknown_listener'?'unknown_listener':
    (spawnFailed||child.exitCode!==null||child.signalCode!==null?'start_failed':'start_unknown'),port};
}
export async function stop({runtimeDir,port=8788,instanceId,timeoutMs=6000}){
  // No process signals: even a reused PID is irrelevant.
  const before=await portState(port);
  if(before==='free')return {state:'stopped',port};
  let verified;
  try{verified=await verify({runtimeDir,port});}catch{return {state:'unknown_listener',port};}
  if(instanceId&&verified.identity.instanceId!==instanceId)return {state:'instance_changed',port};
  const signed=makeStopProof(verified.token,verified.identity);
  try{
    const reply=await requestJSON(port,'/api/host/stop',{
      method:'POST',headers:{'content-type':'application/json'},body:JSON.stringify(signed)
    });
    if(reply.accepted!==true||reply.instanceId!==verified.identity.instanceId)return {state:'stop_unknown',port};
  }catch{return {state:'stop_unknown',port};}
  const deadline=Date.now()+timeoutMs;
  while(Date.now()<deadline){
    const current=await status({runtimeDir,port});
    if(current.state==='stopped')return current;
    if(current.state==='ready'&&current.instanceId!==verified.identity.instanceId)
      return {state:'instance_changed',port};
    await sleep(100);
  }
  return {state:'stop_unknown',port};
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
