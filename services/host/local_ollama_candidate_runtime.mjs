// LOCAL WORKBENCH CANDIDATE ONLY. Kept independent from the one-shot QA runtime.
// No default/product or remote route. Ollama's no-cloud log and owned numeric
// loopback listener are observed; OS-level egress and same-UID peer isolation
// are NOT established (Ollama's local API itself is unauthenticated).
// A separate authoritative workbench journal must approve, fence and persist
// every request. The runtime never mints durable approvals or completion records.
import fs from 'node:fs/promises';
import { constants as F } from 'node:fs';
import { spawn, execFile } from 'node:child_process';
import {promisify} from 'node:util';
import { createHash } from 'node:crypto';
import { createServer, createConnection } from 'node:net';
import {strictOwnedQaJSON,ownedQaHeadersOK,ownedQaChatEnvelope,validOwnedQaText} from './local_ollama_owned_qa_protocol.mjs';
import {isLocalModelArtifactRegistry} from './local_model_artifact_registry.mjs';
import {LIGHT_CANDIDATE,REGISTERED_7B_CANDIDATE,matchRegistered7BCandidateProfile,parseMacCandidateMemory,hasRegistered7BMemory,hasRegistered7BDisk,validRegistered7BGGUFHeader} from './local_ollama_candidate_model_policy.mjs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';

const EXE = '/Applications/Ollama.app/Contents/Resources/ollama';
const VERSION = '0.40.26';
const REQUIREMENT = 'anchor apple generic and identifier "ai.ollama.ollama" and certificate leaf[subject.OU] = "3MU9H2V9Y9"';
const verified = new WeakSet();
const resultEvidence = new WeakMap();
const messagesDigest=messages=>createHash('sha256').update(JSON.stringify(messages),'utf8').digest('hex');
const deadlineDelay = (ms, value) => delay(ms,value,{ref:false});
const assert = (condition, label) => { if (!condition) throw Error(label); };

// Pure snapshot and ticket policy; exported for offline tests only. Neither
// creates a runtime brand, owns a daemon, nor confers execution authorization.
export function snapshotCandidateMessages(messages) {
  assert(Array.isArray(messages)&&Object.getPrototypeOf(messages)===Array.prototype&&messages.length>=1&&messages.length<=7&&messages.length%2===1,'candidate message shape');
  assert(Reflect.ownKeys(messages).length===messages.length+1,'candidate array extras or holes');
  const result=[];let bytes=0,units=0;
  for(let i=0;i<messages.length;i++){
    const descriptor=Object.getOwnPropertyDescriptor(messages,String(i));
    assert(descriptor&&Object.hasOwn(descriptor,'value'),'candidate array slot');
    const message=descriptor.value;
    assert(message&&Object.getPrototypeOf(message)===Object.prototype,'candidate message object');
    const own=Object.getOwnPropertyDescriptors(message);
    assert(Reflect.ownKeys(own).length===2&&own.role&&own.content&&Object.hasOwn(own.role,'value')&&Object.hasOwn(own.content,'value'),'candidate fields');
    const role=own.role.value,content=own.content.value;
    assert(role===(i%2===0?'user':'assistant')&&validOwnedQaText(content,2048,512),'candidate role or text');
    bytes+=Buffer.byteLength(content);units+=content.length;
    assert(bytes<=4096&&units<=2048,'candidate context bounds');
    result.push(Object.freeze({role,content}));
  }
  return Object.freeze(result);
}

export function createCandidateTicketGate() {
  let state='idle',issued=0,ticket=null,snapshot=null;
  return Object.freeze({
    prepare(messages){
      assert(state==='idle'&&issued<8,'candidate busy, fenced or exhausted');
      snapshot=snapshotCandidateMessages(messages);
      ticket=Object.freeze({});state='prepared';issued++;
      return ticket;
    },
    consume(supplied){
      assert(state==='prepared'&&ticket===supplied,'candidate ticket unissued or consumed');
      const messages=snapshot;
      ticket=null;snapshot=null;state='running';return messages;
    },
    complete(){assert(state==='running','candidate not running');state='idle';},
    fail(){if(state!=='closed'){state='fenced';ticket=null;snapshot=null;}},
    close(){state='closed';ticket=null;snapshot=null;}
  });
}

export function isLocalOllamaCandidateRuntime(value) {
  return typeof value === 'object' && value !== null && verified.has(value);
}

// Actual candidate receipt is bound to exact runtime and canonical message
// snapshot. This proves in-process origin, NOT durable journal authorization.
export function isLocalOllamaCandidateResult(runtime,result,messages) {
  if(!isLocalOllamaCandidateRuntime(runtime)||!result||typeof result!=='object')return false;
  const evidence=resultEvidence.get(result);
  if(evidence?.runtime!==runtime)return false;
  try{return evidence.inputDigest===messagesDigest(snapshotCandidateMessages(messages));}
  catch{return false;}
}

const readUsage=promisify(execFile);
// Real sampler is hard-coded and never accepts adapter/caller overrides.
// Without reliable resident proof, require the *full* conservative memory
// threshold before every 7B call. Even keep_alive=0 is not proof of unloading;
// later turns can be denied and no interactive throughput is promised.
async function checkRegistered7BMemory(){
  const {stdout,stderr}=await readUsage('/usr/bin/vm_stat',[],{env:{PATH:'/usr/bin:/bin',LANG:'C',LC_ALL:'C'},encoding:'utf8',timeout:2000,maxBuffer:16384});
  assert(!stderr?.trim(),'candidate memory observation unavailable');
  assert(hasRegistered7BMemory(parseMacCandidateMemory(stdout,os.totalmem())),'7B candidate memory insufficient');
}
async function checkRegistered7BDisk(directory,stage){
  const info=await fs.statfs(directory,{bigint:true});
  assert(hasRegistered7BDisk(info.bavail,info.bsize,stage),'7B candidate disk insufficient');
}
const same7BStat=(a,b)=>a.isFile()&&b.isFile()&&!a.isSymbolicLink()&&!b.isSymbolicLink()&&
  a.dev===b.dev&&a.ino===b.ino&&a.uid===b.uid&&a.nlink===b.nlink&&a.size===b.size&&a.mode===b.mode&&
  a.mtimeNs===b.mtimeNs&&a.ctimeNs===b.ctimeNs;
async function strictRegistered7BFile(file,copy=null){
  // Source is a branded registry's private artifact, not an arbitrary path.
  // Imported blob later comes from our own private runtime. Reject hard
  // links even there rather than silently widening this candidate boundary.
  const before=await fs.lstat(file,{bigint:true}), input=await fs.open(file,F.O_RDONLY|F.O_NOFOLLOW|F.O_NONBLOCK);
  let output;
  try{
    const start=await input.stat({bigint:true}), p=REGISTERED_7B_CANDIDATE;
    assert(same7BStat(before,start)&&start.uid===BigInt(process.getuid())&&start.nlink===1n&&start.size===BigInt(p.weightBytes),'unexpected 7B model identity');
    const header=Buffer.alloc(24), read=await input.read(header,0,header.length,0);
    assert(read.bytesRead===header.length&&validRegistered7BGGUFHeader(header),'invalid 7B GGUF header');
    if(copy)output=await fs.open(copy,'wx',0o400);
    const hash=createHash('sha256');let count=0;
    for await(const chunk of input.createReadStream({autoClose:false,start:0})){
      count+=chunk.length;assert(count<=p.weightBytes,'7B artifact grew');
      hash.update(chunk);
      if(output)for(let offset=0;offset<chunk.length;){
        const n=await output.write(chunk,offset,chunk.length-offset);assert(n.bytesWritten>0,'copy failed');offset+=n.bytesWritten;
      }
    }
    if(output)await output.sync();
    const end=await input.stat({bigint:true}),latest=await fs.lstat(file,{bigint:true});
    assert(same7BStat(start,end)&&same7BStat(end,latest)&&count===p.weightBytes&&hash.digest('hex')===p.weightSha256,'7B artifact digest or identity changed');
  }finally{try{if(output)await output.close();}finally{await input.close();}}
}
async function checkFile(file, copy = null, profile=LIGHT_CANDIDATE) {
  if(profile===REGISTERED_7B_CANDIDATE)return strictRegistered7BFile(file,copy);
  assert(profile===LIGHT_CANDIDATE,'unsupported candidate pin');
  const {weightSha256:SHA,weightBytes:SIZE}=profile;
  const input = await fs.open(file, F.O_RDONLY | F.O_NOFOLLOW);
  let output;
  try {
    const st = await input.stat();
    assert(st.isFile() && st.uid === process.getuid() && st.size === SIZE, 'unexpected model identity');
    if (copy) output = await fs.open(copy, 'wx', 0o400);
    const hash = createHash('sha256');
    let count = 0;
    for await (const chunk of input.createReadStream({autoClose:false})) {
      hash.update(chunk);
      count += chunk.length;
      if (output) {
        let offset = 0;
        while (offset < chunk.length) {
          const result = await output.write(chunk, offset, chunk.length - offset);
          assert(result.bytesWritten > 0, 'copy failed');
          offset += result.bytesWritten;
        }
      }
    }
    if (output) await output.sync();
    assert(count === SIZE && hash.digest('hex') === SHA, 'model digest mismatch');
  } finally {
    if (output) await output.close();
    await input.close();
  }
}

async function allocatePort() {
  const server = createServer();
  try {
    await new Promise((resolve, reject) => { server.once('error',reject); server.listen(0,'127.0.0.1',resolve); });
    const {port} = server.address();
    assert(port !== 11434, 'default daemon port forbidden');
    return port;
  } finally { if (server.listening) await new Promise(resolve => server.close(resolve)); }
}

function ownedChild(command, args, opts) {
  const child = spawn(command,args,opts);
  const done = new Promise(resolve => {
    child.once('error', () => resolve({code:null,signal:null}));
    child.once('close',(code,signal) => resolve({code,signal}));
  });
  return {child,done};
}
async function stopProcess(task) {
  if (!task) return;
  const {child,done}=task;
  // Signal only the exact ChildProcess we started. Never kill by port/name.
  if (child.exitCode === null && child.signalCode === null) child.kill('SIGTERM');
  if (await Promise.race([done.then(()=>true),deadlineDelay(5000,false)])) return;
  if (child.exitCode === null && child.signalCode === null) child.kill('SIGKILL');
  assert(await Promise.race([done.then(()=>true),deadlineDelay(5000,false)]),'owned child shutdown unconfirmed');
}
async function execution(command,args,opts,limitMs) {
  const task=ownedChild(command,args,opts);
  const result=await Promise.race([task.done,deadlineDelay(limitMs,null)]);
  if (!result) { await stopProcess(task); throw Error('child deadline'); }
  assert(result.code===0,'child nonzero exit');
}

function request(port,method,route,payload,limitMs=5000,max=262144,signal) {
  return new Promise((resolve,reject)=>{
    const agent=new http.Agent({keepAlive:false,maxSockets:1,proxyEnv:{}});
    agent.createConnection=()=>createConnection({host:'127.0.0.1',port,family:4});
    let req,res,timer,done=false;
    const finish=(error,result)=>{
      if(done)return;done=true;clearTimeout(timer);
      signal?.removeEventListener('abort',abort);
      res?.destroy();req?.destroy();agent.destroy();
      if(error)reject(error);else resolve(result);
    };
    const abort=()=>finish(Error('QA runtime closed'));
    if(signal?.aborted){abort();return;}
    signal?.addEventListener('abort',abort,{once:true});
    try {
      const body=payload==null?undefined:Buffer.from(JSON.stringify(payload),'utf8');
      req=http.request({host:'127.0.0.1',port,family:4,path:route,method,agent,maxHeaderSize:8192,insecureHTTPParser:false,
        headers:{Host:'127.0.0.1:'+port,Connection:'close',Accept:'application/json',...(body?{'Content-Type':'application/json','Content-Length':body.length}:{})}},r=>{
        res=r;
        if(!ownedQaHeadersOK(r,max)){finish(Error('local API framing'));return;}
        const chunks=[];let count=0;
        r.on('data',b=>{count+=b.length;if(count>max)finish(Error('body bound'));else chunks.push(b);});
        r.once('error',()=>finish(Error('local API transport')));
        r.once('aborted',()=>finish(Error('local API aborted')));
        r.once('close',()=>finish(Error('local API incomplete')));
        r.once('end',()=>{
          try {
            assert(r.complete&&r.rawTrailers.length===0&&(r.headers['content-length']===undefined||Number(r.headers['content-length'])===count),'local API incomplete framing');
            const limits=route==='/api/chat'?{maxNodes:512,maxDepth:8}:undefined;
            finish(null,strictOwnedQaJSON(Buffer.concat(chunks),limits));
          } catch(e){finish(e);}
        });
      });
      req.once('error',()=>finish(Error('local API transport')));
      timer=setTimeout(()=>finish(Error('local API deadline')),limitMs);
      req.end(body);
    } catch(e){finish(e);}
  });
}
const noRemote = value => value && typeof value === 'object' && !('remote_model' in value) && !('remote_host' in value);

export async function openLocalOllamaCandidateRuntime(options={}) {
  assert(options&&Object.getPrototypeOf(options)===Object.prototype&&Reflect.ownKeys(options).length===1&&Object.hasOwn(options,'modelFile')&&Object.hasOwn(Object.getOwnPropertyDescriptor(options,'modelFile'),'value'),'explicit absolute local GGUF required');
  const {modelFile}=options;
  // Preserve the exact existing fixed 0.5B entry. No profile, arbitrary
  // endpoint, fallback choice or renderer-controlled override is accepted.
  return openPinnedLocalOllamaRuntime(modelFile,LIGHT_CANDIDATE);
}

// Separate trusted owner-only manual candidate entry. Deliberately unlinked
// from Workbench host/journal/Dart/product capability. Runtime brand cannot
// by itself confer journal or UI authority; existing 0.5B pins reject this.
// Operator must separately authorize real local test before calling this.
export async function openRegisteredLocalOllama7BCandidateRuntime(options={}){
  const keys=['registry','profileId','descriptorDigest'];
  assert(options&&Object.getPrototypeOf(options)===Object.prototype&&Reflect.ownKeys(options).length===keys.length&&
    keys.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(options,k)??{},'value')),'explicit registered 7B owner candidate required');
  const {registry,profileId,descriptorDigest}=options;
  assert(isLocalModelArtifactRegistry(registry),'explicit registered 7B owner candidate required');
  assert(typeof profileId==='string'&&/^[0-9a-f]{64}$/.exec(profileId)?.[0]===profileId&&
    typeof descriptorDigest==='string'&&/^[0-9a-f]{64}$/.exec(descriptorDigest)?.[0]===descriptorDigest,'invalid 7B prepared profile identity');
  const prepared=await registry.resolvePreparedProfile({profileId,descriptorDigest});
  assert(isLocalModelArtifactRegistry(registry),'registered candidate ownership lost');
  const profile=matchRegistered7BCandidateProfile(prepared.profile,profileId,descriptorDigest);
  return openPinnedLocalOllamaRuntime(prepared.artifactPath,profile);
}

async function openPinnedLocalOllamaRuntime(modelFile,profile){
  assert(process.platform==='darwin' && typeof process.getuid==='function','Mac QA only');
  assert(typeof modelFile==='string' && path.isAbsolute(modelFile),'explicit absolute local GGUF required');
  assert(profile===LIGHT_CANDIDATE||profile===REGISTERED_7B_CANDIDATE,'unsupported candidate pin');
  const {weightSha256:SHA,weightBytes:SIZE,model:MODEL}=profile;
  const is7B=profile===REGISTERED_7B_CANDIDATE;
  // 7B resource gate before directories, copying or starting owned runtime.
  // Existing default 0.5B behavior and selection remain unchanged.
  if(is7B){await checkRegistered7BMemory();await checkRegistered7BDisk(os.tmpdir(),'before_copy');}
  const root=await fs.mkdtemp(path.join(os.tmpdir(),'axis-ollama-workbench-candidate-'));
  await fs.chmod(root,0o700);
  const base=await fs.realpath(root);
  const original=await fs.lstat(base);
  let daemon, importTask, closed=false, ready=false, active=null, verifiedDetail=null, runtime, lifetimeTimer;
  const gate=createCandidateTicketGate();
  const logPath=path.join(base,'server.log');
  const importLog=path.join(base,'import.log');
  const modelCopy=path.join(base,'model.gguf');
  let port,env,cleanupPromise;
  const cancellation=new AbortController();
  const stillOwned=()=> daemon && daemon.child.pid && daemon.child.exitCode===null && daemon.child.signalCode===null;
  async function checkOwned() {
    assert(stillOwned(),'QA daemon exited');
    const holder=await fs.open(path.join(base,'listener.log'),'w',0o600);
    try {
      await execution('/usr/sbin/lsof',['-nP','-a','-p',String(daemon.child.pid),'-iTCP:'+port,'-sTCP:LISTEN','-Fn'],
        {cwd:base,env:{PATH:'/usr/bin:/bin',LANG:'C'},stdio:['ignore',holder.fd,'ignore']},2000);
    } finally { await holder.close(); }
    const listeners=(await fs.readFile(path.join(base,'listener.log'),'utf8')).split('\n').filter(x=>x.startsWith('n'));
    assert(listeners.length===1 && listeners[0]==='n127.0.0.1:'+port,'owned literal listener not proved');
    const st=await fs.stat(logPath);
    assert(st.size<4*1024*1024,'server log limit');
    assert((await fs.readFile(logPath,'utf8')).includes('Ollama cloud disabled: true'),'no-cloud log not observed');
  }
  async function statusRequest(method,route,payload) {
    await checkOwned();
    const result=await request(port,method,route,payload,5000,262144,cancellation.signal);
    await checkOwned();
    return result;
  }
  function cleanup() {
    if(cleanupPromise)return cleanupPromise;
    closed=true;ready=false;if(runtime)verified.delete(runtime);gate.close();clearTimeout(lifetimeTimer);cancellation.abort();
    cleanupPromise=(async()=>{
      await stopProcess(importTask);
      await stopProcess(daemon);
      if(active) await active.catch(()=>{});
      const current=await fs.lstat(base);
      assert(!current.isSymbolicLink() && current.dev===original.dev && current.ino===original.ino,'private cleanup identity changed');
      await fs.rm(base,{recursive:true,force:false});
    })();
    return cleanupPromise;
  }
  try {
    for (const folder of ['home','models','tmp']) await fs.mkdir(path.join(base,folder),{mode:0o700});
    await checkFile(modelFile,modelCopy,profile);
    if(is7B)await checkRegistered7BMemory();
    assert(await fs.realpath(EXE)===EXE,'unexpected Ollama executable path');
    await execution('/usr/bin/codesign',['--verify','--strict','-R='+REQUIREMENT,EXE],{
      cwd:base,env:{PATH:'/usr/bin:/bin',LANG:'C'},stdio:'ignore'},10000);
    port=await allocatePort();
    env={HOME:path.join(base,'home'),TMPDIR:path.join(base,'tmp'),PATH:'/usr/bin:/bin',LANG:'C',
      OLLAMA_MODELS:path.join(base,'models'),OLLAMA_HOST:'127.0.0.1:'+port,OLLAMA_NO_CLOUD:'1',
      OLLAMA_KEEP_ALIVE:'0',OLLAMA_MAX_LOADED_MODELS:'1',OLLAMA_NUM_PARALLEL:'1',OLLAMA_CONTEXT_LENGTH:'1024'};
    const modelfile=path.join(base,'Modelfile');
    await fs.writeFile(modelfile,'FROM '+modelCopy+'\nPARAMETER num_ctx 1024\nPARAMETER num_predict 128\n',{mode:0o600,flag:'wx'});
    const log=await fs.open(logPath,'wx',0o600);
    try { daemon=ownedChild(EXE,['serve'],{cwd:base,env,stdio:['ignore',log.fd,log.fd]}); }
    finally { await log.close(); }
    const until=Date.now()+18000;
    while (true) {
      assert(stillOwned(),'owned daemon startup failed');
      try { await checkOwned(); break; } catch(e) { if(Date.now()>=until) throw e; await delay(250); }
    }
    assert((await statusRequest('GET','/api/version')).version===VERSION,'unexpected Ollama version');
    const before=await statusRequest('GET','/api/tags');
    assert(Array.isArray(before.models)&&before.models.length===0,'isolated catalog not empty');
    if(is7B){await checkRegistered7BMemory();await checkRegistered7BDisk(base,'before_import');}
    const imp=await fs.open(importLog,'wx',0o600);
    try {
      importTask=ownedChild(EXE,['create',MODEL,'-f',modelfile],{cwd:base,env,stdio:['ignore',imp.fd,imp.fd]});
      const result=await Promise.race([importTask.done,deadlineDelay(100000,null)]);
      assert(result?.code===0,'local import failed or deadline');
    } finally { await imp.close(); }
    const tags=await statusRequest('GET','/api/tags');
    assert(Array.isArray(tags.models)&&tags.models.length===1&&tags.models[0].name===MODEL&&
      tags.models[0].details?.format==='gguf'&&noRemote(tags.models[0]),'imported catalog identity');
    const detail=await statusRequest('POST','/api/show',{model:MODEL});
    assert(noRemote(detail)&&detail.details?.format==='gguf'&&Array.isArray(detail.capabilities)&&detail.capabilities.includes('completion')&&
      !detail.capabilities.includes('thinking')&&(!is7B||(detail.details.family==='qwen2'&&detail.details.quantization_level==='Q4_K_M')),'unapproved model capability');
    const blob=path.join(base,'models','blobs','sha256-'+SHA);
    assert(await fs.realpath(blob)===blob,'unexpected imported blob path');
    await checkFile(blob,null,profile);
    assert(typeof detail.modelfile==='string'&&detail.modelfile.length<32768&&detail.modelfile.split('\n').some(x=>x.trim()==='FROM '+blob),'show FROM does not bind pinned blob');
    verifiedDetail=Object.freeze({mode:'local-workbench-candidate',version:VERSION,model:MODEL,weightSha256:SHA,
      weightBytes:SIZE,localOnlyFlagObserved:true,ownedLoopbackObserved:true,importedBlobVerified:true,
      osEgressIsolationVerified:false,productionAllowed:false,localPeerIsolationVerified:false,maxTurns:8,maxMessages:7,maxContextUnits:2048,maxContextBytes:4096,
      ...(is7B?{candidateProfile:'registered-7b',qualityNotTested:true,resourceSafety:'full-weight-per-dispatch'}:{})});
    ready=true;
    runtime=Object.freeze({
      inspect:()=>{assert(ready&&!closed,'runtime not ready');return verifiedDetail;},
      // prepare snapshots exact user/assistant messages without arbitrary fields,
      // issues a single private ticket, and cannot confer production authority.
      prepare(messages) {
        assert(ready&&!closed,'candidate unavailable');
        return gate.prepare(messages);
      },
      async runOnce(ticket) {
        assert(ready&&!closed,'candidate unavailable');
        const messages=gate.consume(ticket);
        // Ticket burned before first external effect; no automatic retries.
        active=(async()=>{
          try {
            // Local process ownership and current model identity are checked
            // again, rather than trusting the initial catalogue indefinitely.
            await checkOwned();
            const currentTags=await statusRequest('GET','/api/tags');
            assert(Array.isArray(currentTags.models)&&currentTags.models.length===1&&currentTags.models[0].name===MODEL&&
              currentTags.models[0].details?.format==='gguf'&&noRemote(currentTags.models[0]),'candidate catalog changed');
            const currentDetail=await statusRequest('POST','/api/show',{model:MODEL});
            assert(noRemote(currentDetail)&&currentDetail.details?.format==='gguf'&&Array.isArray(currentDetail.capabilities)&&currentDetail.capabilities.includes('completion')&&
              !currentDetail.capabilities.includes('thinking')&&(!is7B||(currentDetail.details.family==='qwen2'&&currentDetail.details.quantization_level==='Q4_K_M'))&&typeof currentDetail.modelfile==='string'&&currentDetail.modelfile.length<32768&&
              currentDetail.modelfile.split('\n').some(x=>x.trim()==='FROM '+blob),'candidate model changed');
            assert(await fs.realpath(blob)===blob,'candidate blob path changed');await checkFile(blob,null,profile);
            await checkOwned();
            if(is7B){await checkRegistered7BMemory();await checkOwned();}
            const response=await request(port,'POST','/api/chat',{model:MODEL,messages,stream:false,think:false,keep_alive:0,
              options:{num_ctx:1024,num_predict:128}},120000,16384,cancellation.signal);
            const completion=ownedQaChatEnvelope(response,MODEL);
            await checkOwned();
            assert(!closed,'candidate runtime closed');
            gate.complete();
            resultEvidence.set(completion,Object.freeze({runtime,inputDigest:messagesDigest(messages)}));
            return completion;
          } catch(e) {
            // Unknown outcome invalidates this process's capability; never
            // reissue a ticket or continue with potentially ambiguous state.
            gate.fail();
            if(runtime)verified.delete(runtime);
            ready=false;
            throw e;
          }
        })();
        return active;
      },
      close:cleanup
    });
    // Hard lifetime begun after verified import; not an unattended service.
    lifetimeTimer=setTimeout(()=>{void cleanup().catch(()=>{});},15*60*1000);
    lifetimeTimer.unref();
    verified.add(runtime);
    return runtime;
  } catch(e) {
    await cleanup();
    throw e;
  }
}
