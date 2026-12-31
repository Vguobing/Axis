// Explicit trusted-local QA only. Not wired into product or production adapter.
// This is not a security sandbox: Ollama's no-cloud configuration is observed,
// while OS-level egress isolation is NOT established.
import fs from 'node:fs/promises';
import { constants as F } from 'node:fs';
import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { createServer, createConnection } from 'node:net';
import {strictOwnedQaJSON,ownedQaHeadersOK,ownedQaChatEnvelope,validOwnedQaText} from './local_ollama_owned_qa_protocol.mjs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';

const EXE = '/Applications/Ollama.app/Contents/Resources/ollama';
const VERSION = '0.40.26';
const SHA = '1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32';
const SIZE = 491400064;
const MODEL = 'axis-qa-qwen:0.5b';
const REQUIREMENT = 'anchor apple generic and identifier "ai.ollama.ollama" and certificate leaf[subject.OU] = "3MU9H2V9Y9"';
const verified = new WeakSet();
const deadlineDelay = (ms, value) => delay(ms,value,{ref:false});
const assert = (condition, label) => { if (!condition) throw Error(label); };

export function isOwnedLocalQaRuntime(value) {
  return typeof value === 'object' && value !== null && verified.has(value);
}

async function checkFile(file, copy = null) {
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

export async function openOwnedLocalQaRuntime(options={}) {
  assert(options&&Object.getPrototypeOf(options)===Object.prototype&&Reflect.ownKeys(options).length===1&&Object.hasOwn(options,'modelFile')&&Object.hasOwn(Object.getOwnPropertyDescriptor(options,'modelFile'),'value'),'explicit absolute local GGUF required');
  const {modelFile}=options;
  assert(process.platform==='darwin' && typeof process.getuid==='function','Mac QA only');
  assert(typeof modelFile==='string' && path.isAbsolute(modelFile),'explicit absolute local GGUF required');
  const root=await fs.mkdtemp(path.join(os.tmpdir(),'axis-owned-ollama-qa-'));
  await fs.chmod(root,0o700);
  const base=await fs.realpath(root);
  const original=await fs.lstat(base);
  let daemon, importTask, closed=false, ready=false, spent=false, active=null, verifiedDetail=null, runtime;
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
    closed=true;ready=false;if(runtime)verified.delete(runtime);cancellation.abort();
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
    await checkFile(modelFile,modelCopy);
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
      !detail.capabilities.includes('thinking'),'unapproved model capability');
    const blob=path.join(base,'models','blobs','sha256-'+SHA);
    assert(await fs.realpath(blob)===blob,'unexpected imported blob path');
    await checkFile(blob);
    assert(typeof detail.modelfile==='string'&&detail.modelfile.length<32768&&detail.modelfile.split('\n').some(x=>x.trim()==='FROM '+blob),'show FROM does not bind pinned blob');
    verifiedDetail=Object.freeze({mode:'trusted-local-qa-preview',version:VERSION,model:MODEL,weightSha256:SHA,
      weightBytes:SIZE,localOnlyFlagObserved:true,ownedLoopbackObserved:true,importedBlobVerified:true,
      osEgressIsolationVerified:false,productionAllowed:false});
    ready=true;
    const tickets=new WeakMap();
    let issued=false;
    runtime=Object.freeze({
      inspect:()=>{assert(ready&&!closed,'runtime not ready');return verifiedDetail;},
      // Operator creates a single exact prompt capability; only live in-process ticket accepted.
      // A caller cannot fabricate a completion/approval receipt. Durable intent/recovery is
      // deliberately left to an independently authorized future QA journal adapter.
      prepare(prompt) {
        assert(ready&&!closed&&!spent&&!issued,'QA capability unavailable');
        assert(validOwnedQaText(prompt,512,512)&&prompt.trim()===prompt&&!/[\u0000-\u001f\u007f]/u.test(prompt),'short nonprivate QA prompt required');
        const ticket=Object.freeze({});
        tickets.set(ticket,prompt);issued=true;return ticket;
      },
      async runOnce(ticket) {
        assert(ready&&!closed&&!spent&&tickets.has(ticket),'unissued or already used QA ticket');
        const prompt=tickets.get(ticket);
        tickets.delete(ticket);spent=true;
        active=(async()=>{
          await checkOwned();
          const response=await request(port,'POST','/api/chat',{model:MODEL,messages:[{role:'user',content:prompt}],stream:false,think:false,keep_alive:0,
            options:{num_ctx:1024,num_predict:128}},120000,16384,cancellation.signal);
          const completion=ownedQaChatEnvelope(response,MODEL);
          await checkOwned();
          assert(!closed,'QA runtime closed');
          return completion;
        })();
        return active;
      },
      close:cleanup
    });
    verified.add(runtime);
    return runtime;
  } catch(e) {
    await cleanup();
    throw e;
  }
}
