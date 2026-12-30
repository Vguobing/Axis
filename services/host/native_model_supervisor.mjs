// Native QA receiver and launch-ticket supervisor. Explicitly opt-in trusted
// host wiring only; no route, app launcher, process control, model or shell.
// The journal contract is trusted in-process authority (not HTTP input). Its
// synchronous claim must durably commit exact intent before a ticket escapes.
// No production journal implementation is installed here.
import {createServer,createConnection} from 'node:net';
import {createSocket} from 'node:dgram';
import {once} from 'node:events';
import {mkdtempSync,chmodSync,rmdirSync,lstatSync,unlinkSync,realpathSync} from 'node:fs';
import {homedir} from 'node:os';
import {join} from 'node:path';
import {randomBytes,createHash} from 'node:crypto';
import {types} from 'node:util';
import {performance} from 'node:perf_hooks';
import {createNativeModelLaunchManifest} from './native_model_launch_manifest.mjs';
import {createContainerModelProtocol,locateOwnContainerSession,readContainerReceipt,writeContainerControl,cleanupContainerSession} from '../../scripts/native-offline-container-receipt.mjs';
import {MODEL_LIGHT,MODEL_BYTES} from '../../scripts/native-local-model-qa-protocol.mjs';

const hex=x=>typeof x==='string'&&/^[0-9a-f]{64}$/.exec(x)?.[0]===x;
const uuid=x=>typeof x==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.exec(x)?.[0]===x;
const exact=(v,keys)=>v&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&
  Reflect.ownKeys(v).length===keys.length&&keys.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(v,k)??{},'value'));
const deny=code=>{throw Object.assign(Error(code),{code});};
const fixedInput=createHash('sha256').update('Return only the integer: 17 + 25 = ?').digest('hex');
const wait=ms=>new Promise(r=>setTimeout(r,ms));
const id=()=>randomBytes(32).toString('hex');
const unconfirmed=Object.freeze({technical:'unknown',quality:'not_evaluated',receiptConfirmed:false,published:false});
function syncCall(fn,...args){
  try{const r=fn(...args);if(types.isPromise(r)){Promise.prototype.then.call(r,undefined,()=>{});return null;}return r;}catch{return null;}
}
function binding(raw,manifestDigest){
  const ks=['journalId','runtimeId','instanceId','actorId','projectId','sessionId','requestId','approvalId','engineId','modelId','modelDigest','modelBytes','inputDigest','manifestDigest'];
  if(!exact(raw,ks)||!['journalId','runtimeId','instanceId','requestId','approvalId'].every(k=>hex(raw[k]))||
    !((raw.actorId==='host-admin'&&uuid(raw.projectId)&&uuid(raw.sessionId))||[raw.actorId,raw.projectId,raw.sessionId].every(hex))||raw.engineId!=='llama-cpp-local'||
    raw.modelId!=='qwen2.5-coder:0.5b-instruct-q4_k_m'||raw.modelDigest!==MODEL_LIGHT||raw.modelBytes!==MODEL_BYTES||
    raw.inputDigest!==fixedInput||raw.manifestDigest!==manifestDigest)deny('native_scope');
  return Object.freeze(Object.fromEntries(ks.map(k=>[k,raw[k]])));
}
async function tcp(hostOrPath,observed,unix=false){
  let hits=0;const sockets=new Set();
  const server=createServer(s=>{hits++;sockets.add(s);s.on('error',()=>{});s.once('close',()=>sockets.delete(s));s.end();observed();});
  try{
    const ready=once(server,'listening');server.listen(unix?hostOrPath:{host:hostOrPath,port:0,ipv6Only:hostOrPath==='::1'});await ready;
    server.on('error',observed);
    return {port:unix?null:server.address().port,hits:()=>hits,
      close:()=>new Promise(r=>{for(const s of sockets)s.destroy();server.close(()=>r());})};
  }catch(e){try{server.close();}catch{}throw e;}
}
async function udp(type,host,observed){
  const server=createSocket(type);let hits=0;server.on('message',()=>{hits++;observed();});
  try{const ready=once(server,'listening');server.bind(0,host);await ready;server.on('error',observed);
    return {port:server.address().port,hits:()=>hits,close:()=>new Promise(r=>server.close(()=>r()))};
  }catch(e){try{server.close();}catch{}throw e;}
}
async function positiveTCP(opts){
  const s=createConnection(opts);s.setTimeout(1000,()=>s.destroy(Error('positive timeout')));
  try{await once(s,'connect');await once(s,'close');}finally{s.destroy();}
}
async function positiveUDP(type,host,port){
  const s=createSocket(type);try{await new Promise((r,j)=>s.send(Buffer.from('positive fixture'),port,host,e=>e?j(e):r()));}finally{s.close();}
}

export function createNativeModelSupervisor(options={enabled:false}){
  if(exact(options,['enabled'])&&options.enabled===false)return Object.freeze({supported:false,start(){deny('native_disabled');},close(){}});
  // home is deliberately not configurable here: actual helper receipt lives
  // only in its verified dedicated own container; never arbitrary directories.
  if(!exact(options,['enabled','installation','journal'])||options.enabled!==true||
    !exact(options.journal,['authorize','commitClaim','isCurrent','settle','abort'])||
    !Object.values(options.journal).every(f=>typeof f==='function'))deny('native_configuration');
  const manifest=createNativeModelLaunchManifest(options.installation);
  const journal=Object.freeze({...options.journal});let active=null,closed=false,poisoned=false;
  const seen=new Set();
  async function start(context,raw){
    if(closed||poisoned||active)deny('native_unavailable');
    const b=binding(raw,manifest.manifestDigest);
    if(seen.size>=64||seen.has(b.requestId)||syncCall(journal.authorize,context,b)!==true)deny('native_authority');
    // Reserve this attempt immediately; even setup failure is not retried.
    seen.add(b.requestId);
    let resolve;const result=new Promise(r=>{resolve=r;});
    const a={b,context,result,claim:null,root:null,path:null,listeners:[],session:null,
      verified:null,sessionIdentity:null,stopping:false,armed:false,unexpected:false,checking:false,monitor:null,timer:null};
    active=a;
    const counts=()=>a.listeners.map(x=>x.hits());
    const zeroExtra=()=>!a.unexpected&&counts().length===5&&counts().every(n=>n===1);
    const current=()=>!closed&&!a.stopping&&active===a&&a.claim!==null&&syncCall(journal.isCurrent,context,a.claim,b)===true;
    function cleanupRoot(){
      if(!a.root)return;
      try{
        const s=lstatSync(a.root);
        if(realpathSync.native(a.root)!==a.root||!s.isDirectory()||s.uid!==process.getuid()||(s.mode&0o777)!==0o700||s.dev!==a.rootDev||s.ino!==a.rootIno)return;
        try{const socket=lstatSync(a.path);if(socket.isSocket()&&socket.uid===process.getuid())unlinkSync(a.path);}catch{}
        rmdirSync(a.root);
      }catch{}
    }
    function sessionIdentity(path){
      if(!path||realpathSync.native(path)!==path)throw Error('session path');
      const s=lstatSync(path,{bigint:true});
      if(!s.isDirectory()||s.uid!==BigInt(process.getuid())||(s.mode&0o777n)!==0o700n||s.ino<=0n||s.birthtimeNs<=0n)throw Error('session identity');
      return [s.dev,s.ino,s.birthtimeNs].map(String).join(':');
    }
    function sessionCurrent(){
      try{return a.session!==null&&sessionIdentity(a.session)===a.sessionIdentity;}catch{return false;}
    }
    async function finish(reason,terminal=null){
      if(a.stopping)return result;
      a.stopping=true;clearTimeout(a.timer);clearInterval(a.monitor);
      // Durable terminal decision precedes cleanup. Aborting does not attest
      // helper termination, rollback or absence of side effects.
      let receipt=unconfirmed;
      if(a.claim!==null){
        const candidate=terminal?syncCall(journal.settle,context,a.claim,b,terminal):syncCall(journal.abort,context,a.claim,b,reason);
        // Never echo arbitrary callback data. Confirmation means the trusted
        // journal persisted exactly the supplied terminal, not stdout text.
        if(candidate===true)receipt=terminal?Object.freeze({...terminal,receiptConfirmed:true,published:false}):
          Object.freeze({...unconfirmed,receiptConfirmed:true,reason});
        else poisoned=true;
      }
      if(sessionCurrent())cleanupContainerSession(a.session);
      await Promise.allSettled(a.listeners.map(x=>x.close()));cleanupRoot();
      if(active===a)active=null;resolve(receipt);return receipt;
    }
    a.finish=finish;
    function observed(){if(a.armed){a.unexpected=true;void finish('unexpected_local_traffic');}}
    let lastWall=Date.now(),deadlineAt=0,deadlineMono=0;
    function clockCurrent(){
      const now=Date.now();
      if(now<lastWall||now>=deadlineAt||performance.now()>=deadlineMono)return false;
      lastWall=now;return true;
    }
    function deadline(ms){
      const wall=Date.now();if(wall<lastWall||a.stopping)throw Error('clock');
      lastWall=wall;deadlineAt=wall+ms;deadlineMono=performance.now()+ms;
      clearTimeout(a.timer);a.timer=setTimeout(()=>void finish('deadline_unknown'),ms);
    }
    const nonce=id(),protocol=createContainerModelProtocol(nonce);
    let ticketUsed=false;
    let lastHeartbeat=0;
    const read=name=>{
      if(!sessionCurrent())throw Error('session replaced');
      const value=readContainerReceipt(a.session,name);
      if(!sessionCurrent())throw Error('session replaced');
      return value;
    };
    const write=(name,text)=>{
      if(!sessionCurrent()||!clockCurrent()||!current()||!zeroExtra())throw Error('control scope');
      writeContainerControl(a.session,name,text);
      if(!sessionCurrent())throw Error('session replaced');
    };
    async function poll(){
      if(a.checking||a.stopping)return;a.checking=true;
      try{
        if(!current()||!zeroExtra())throw Error('scope');
        if(!clockCurrent()||Date.now()<lastHeartbeat)throw Error('deadline');
        if(!ticketUsed)return;
        const found=locateOwnContainerSession(homedir(),a.verified.bundleId,nonce);
        if(!found){if(a.session)throw Error('session missing');return;}
        if(a.session&&(found!==a.session||!sessionCurrent()))throw Error('session changed');
        if(!a.session){a.session=found;a.sessionIdentity=sessionIdentity(found);}
        if(read('99-fail.txt'))throw Error('helper failure');
        const selected=read('02-selected.txt'),run=read('03-run.txt'),final=read('04-result.txt');
        if(protocol.state==='waiting-probe'){
          if(selected||run||final)throw Error('premature');
          const line=read('01-probe.txt');if(!line)return;
          if(protocol.accept(line).kind!=='probe')throw Error('probe');
          await wait(150);if(!current()||!zeroExtra()||!clockCurrent()||read('01-probe.txt')!==line||read('99-fail.txt')||read('02-selected.txt')||read('03-run.txt')||read('04-result.txt'))throw Error('scope');
          lastHeartbeat=Date.now();const grant=protocol.grant(counts());
          write('heartbeat.txt',protocol.heartbeat(lastHeartbeat));write('grant.txt',grant);
          deadline(300000);
        }else if(protocol.state==='granted'){
          if(run||final)throw Error('premature');
          if(selected){if(protocol.accept(selected).kind!=='selected'||!current()||!zeroExtra())throw Error('selection');write('ready.txt',protocol.ready(counts()));}
        }else if(protocol.state==='ready'){
          if(final)throw Error('premature');
          if(run){
            if(protocol.accept(run).kind!=='run'||!current()||!zeroExtra())throw Error('run');
            // Native helper has not started inference until this grant.
            write('run-grant.txt',protocol.runGrant(counts()));
            deadline(135000);
          }
        }else if(protocol.state==='running'&&final){
          const event=protocol.accept(final);
          if(!['result','diagnostic'].includes(event.kind))throw Error('result');
          await wait(150);
          if(!current()||!zeroExtra()||!clockCurrent()||read('99-fail.txt')||read('04-result.txt')!==final)throw Error('late result');
          if(event.kind==='result'&&(!event.exact||event.generated>=32))throw Error('contradictory result');
          const terminal=Object.freeze({technical:'completed',quality:event.kind==='result'?'pass':'fail',
            generated:event.generated,eog:event.eog,utf8:event.kind==='result'?true:event.utf8,
            answerClass:event.kind==='result'?'exact42':event.answerClass,
            evidence:'native_qa_receiver_observation_unpublished',published:false});
          await finish('terminal',terminal);return;
        }
        if(protocol.state!=='waiting-probe'&&Date.now()-lastHeartbeat>=1000){
          lastHeartbeat=Date.now();write('heartbeat.txt',protocol.heartbeat(lastHeartbeat));
        }
      }catch{await finish('receipt_or_scope_unknown');}
      finally{a.checking=false;}
    }
    try{
      // Bound setup separately from the native launch and run windows.
      deadline(30000);a.verified=manifest.verify();
      if(!clockCurrent()||a.stopping||closed)throw Error('setup deadline');
      a.root=mkdtempSync('/private/tmp/axis-offline-probe.');chmodSync(a.root,0o700);
      const rs=lstatSync(a.root);a.rootDev=rs.dev;a.rootIno=rs.ino;a.path=join(a.root,'proxy.sock');
      const add=async p=>{const x=await p;if(a.stopping){await x.close();cleanupRoot();throw Error('closed');}a.listeners.push(x);return x;};
      const tcp4=await add(tcp('127.0.0.1',observed)),tcp6=await add(tcp('::1',observed));
      const udp4=await add(udp('udp4','127.0.0.1',observed)),udp6=await add(udp('udp6','::1',observed));
      const unix=await add(tcp(a.path,observed,true));
      await positiveTCP({host:'127.0.0.1',port:tcp4.port});await positiveTCP({host:'::1',port:tcp6.port});
      await positiveUDP('udp4','127.0.0.1',udp4.port);await positiveUDP('udp6','::1',udp6.port);await positiveTCP({path:a.path});
      await wait(100);
      if(closed||a.stopping||!clockCurrent()||!zeroExtra()||syncCall(journal.authorize,context,b)!==true)throw Error('baseline');
      a.armed=true;
      // Reverify exact manifest and path identity after asynchronous socket
      // setup. Desktop must independently verify again immediately pre-open.
      if(manifest.verify().identity!==a.verified.identity||!clockCurrent())throw Error('bundle changed');
      const claim=syncCall(journal.commitClaim,context,b,nonce,a.verified.manifestDigest);
      if(!claim||typeof claim!=='object'){poisoned=true;throw Error('claim');}
      a.claim=claim;
      if(!current()||!zeroExtra()||!clockCurrent())throw Error('claim not current');
      deadline(120000);
      const ticket=Object.freeze({bundleId:a.verified.bundleId,manifestDigest:a.verified.manifestDigest,
        // Local UI's trusted fixed path is installed separately; no request
        // can name an executable, prompt, file, command or user project.
        args:Object.freeze([String(tcp4.port),String(tcp6.port),String(udp4.port),String(udp6.port),a.path,nonce]),
        scope:b,expiresAt:deadlineAt});a.monitor=setInterval(()=>void poll(),150);
      // One-shot launch ticket, not proof of launch or dispatch. The native
      // UI must consume it exactly once after explicit human action.
      return Object.freeze({takeTicket(){
        if(ticketUsed||!current()||!clockCurrent())deny('native_ticket_unavailable');
        try{if(manifest.verify().identity!==a.verified.identity||!current()||!clockCurrent()||!zeroExtra())throw Error('manifest');}
        catch{void finish('manifest_changed_or_scope_unknown');deny('native_ticket_unavailable');}
        ticketUsed=true;return ticket;
      },result,cancel(){return finish('cancel_requested');}});
    }catch{
      await finish('setup_or_claim_unknown');cleanupRoot();deny('native_setup_unknown');
    }
  }
  return Object.freeze({supported:true,start,close(){
    closed=true;if(active)return active.finish?.('host_closed');return Promise.resolve();
  }});
}
