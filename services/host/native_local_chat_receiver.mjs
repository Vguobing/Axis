// Independent local-chat receiver wire. ONLY the explicitly synthetic fixture
// factory below has a transport/signer today. No native identity/trust root,
// launcher, real journal sink, account, model, network or production route.
import {createHash,generateKeyPairSync,sign,verify,randomBytes} from 'node:crypto';
import {mkdtempSync,chmodSync,lstatSync,realpathSync,mkdirSync,openSync,closeSync,fstatSync,readSync,writeSync,fsyncSync,constants,linkSync,unlinkSync,renameSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {performance} from 'node:perf_hooks';

const SOURCE='synthetic_local_chat_adapter';
export const CHAT_WIRE_PREFIX='AXIS_CONTAINER_LOCAL_CHAT_V1';
export const CHAT_MODEL_SHA256='1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32';
const MODEL_BYTES=491400064, REQUIRED=MODEL_BYTES+3.5*1073741824;
const KEYS=Object.freeze(['journalId','runtimeId','instanceId','actorId','projectId','sessionId','engineId','profile','modelId','modelDigest','modelBytes','manifestDigest','requestId','approvalId','inputDigest']);
const HASH_KEYS=Object.freeze(['journalId','runtimeId','instanceId','manifestDigest','requestId','approvalId','inputDigest']);
const TTL=Object.freeze({GRANT:300000,INPUT:300000,HEARTBEAT:4000,READY:300000,RUN_GRANT:135000});
const CONTROL=Object.freeze({GRANT:'grant.txt',INPUT:'input.txt',HEARTBEAT:'heartbeat.txt',READY:'ready.txt',RUN_GRANT:'run-grant.txt'});
const RECEIPTS=Object.freeze(['01-probe.txt','02-selected.txt','03-run.txt','04-result.txt','99-fail.txt']);
const PHASES=Object.freeze([
  Object.freeze({state:'await_probe',verb:'PROBE',controls:Object.freeze(['HEARTBEAT','GRANT','INPUT']),next:'await_selected'}),
  Object.freeze({state:'await_selected',verb:'SELECTED',controls:Object.freeze(['READY']),next:'await_run'}),
  Object.freeze({state:'await_run',verb:'RUN',controls:Object.freeze(['RUN_GRANT']),next:'await_result'}),
  Object.freeze({state:'await_result',verb:'RESULT',controls:Object.freeze([]),next:'terminal'})
]);
// A pure phase plan is not authorization. Trusted future native caller must
// independently prove peer identity, scope, isolation, owner and lease.
export function localChatReceiverTransition(state,verb){
  const phase=PHASES.find(p=>p.state===state&&p.verb===verb);
  if(!phase)throw Error('local_chat_receiver_rejected');return phase;
}
const MAX_WIRE=18024,MAX_CONTROL=3072;
const FAILS=new Set(['artifact_or_resource','container_identity','environment','local_probe','probe_params','probe_scope','ready_unknown','receipt_write','receiver_or_input','resource_preflight','review_stale','run_budget_or_lease','run_deadline','run_grant_unknown','run_intent_unknown','run_unconfirmed','selection_cancelled_or_stale','selection_metadata','selection_receipt','selection_stale','selection_wrong']);
const hash=x=>createHash('sha256').update(x).digest('hex');
const deny=()=>{throw Error('local_chat_receiver_rejected');};
const hex=(x,n=64)=>typeof x==='string'&&x.length===n&&/^[a-f0-9]+$/.test(x);
const uuid=x=>typeof x==='string'&&x.length===36&&/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(x);
const exact=(v,keys)=>{try{return v&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&Reflect.ownKeys(v).length===keys.length&&keys.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(v,k)??{},'value'));}catch{return false;}};
function validText(s,bytes,units,prompt=false){
  return typeof s==='string'&&s.length>0&&s.length<=units&&Buffer.byteLength(s,'utf8')<=bytes&&Buffer.from(s,'utf8').toString('utf8')===s&&s.trim()!==''&&
    !/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069\ufeff]/.test(s)&&!s.includes('<|')&&!s.includes('|>')&&
    (!prompt||!/[\r\u061c\u200b\u200e\u200f\u2060-\u206f]/.test(s));
}
export function canonicalLocalChatBinding(raw){
  if(!exact(raw,KEYS)||!HASH_KEYS.every(k=>hex(raw[k]))||raw.actorId!=='preview-local-owner'||!uuid(raw.projectId)||!uuid(raw.sessionId)||
    raw.engineId!=='llama-cpp-local'||raw.profile!=='light-fixed-chat-v1'||raw.modelId!=='qwen2.5-coder:0.5b-instruct-q4_k_m'||
    raw.modelDigest!==CHAT_MODEL_SHA256||raw.modelBytes!==MODEL_BYTES)deny();
  // Domain-separated array of [name,value] pairs, fixed order, UTF-8 JSON
  // compact representation. Only exact ASCII scalars/positive fixed integer.
  return JSON.stringify(['axis-local-chat-binding-v1',KEYS.map(k=>[k,raw[k]])]);
}
function checkedScope(binding,nonce){
  const canonical=canonicalLocalChatBinding(binding);
  if(!hex(nonce))deny();
  return Object.freeze({nonce,bindingDigest:hash(canonical),manifestDigest:binding.manifestDigest,inputDigest:binding.inputDigest});
}
const scopeValid=s=>exact(s,['nonce','bindingDigest','manifestDigest','inputDigest'])&&Object.values(s).every(x=>hex(x));
const shared=s=>[s.nonce,s.bindingDigest,s.manifestDigest,CHAT_MODEL_SHA256,s.inputDigest].join(' ');
const ms=x=>Number.isSafeInteger(x)&&x>=1000000000000&&x<=9999999999999;
function numeric(s,min,max){if(typeof s!=='string'||! /^(0|[1-9][0-9]*)$/.test(s))deny();const n=Number(s);if(!Number.isSafeInteger(n)||n<min||n>max||String(n)!==s)deny();return n;}
function split(line,max){
  if(!Buffer.isBuffer(line)||line.length<2||line.length>max||line.at(-1)!==10)deny();
  for(let i=0;i<line.length-1;i++)if(line[i]<32||line[i]>126)deny();
  const parts=line.subarray(0,-1).toString('ascii').split(' ');
  if(parts.some(p=>p===''))deny();return parts;
}
function exactHeader(parts,verb,scope){
  return scopeValid(scope)&&parts[0]===CHAT_WIRE_PREFIX&&parts[1]===verb&&parts.slice(2,7).join(' ')===shared(scope);
}
// Pure signing and verification contract. Only used by the synthetic signer.
// A key is never serialized from the factory; no path, command, model or IPC.
export function signLocalChatControl({verb,scope,issued,expires,prompt,privateKey}){
  if(!Object.hasOwn(TTL,verb)||!scopeValid(scope)||!ms(issued)||!ms(expires)||expires<=issued||expires-issued>TTL[verb]||
    privateKey?.type!=='private'||privateKey.asymmetricKeyType!=='ed25519')deny();
  if(verb==='INPUT'){if(!validText(prompt,1024,512,true)||hash(prompt)!==scope.inputDigest)deny();}
  else if(prompt!==undefined)deny();
  const body=Buffer.from([CHAT_WIRE_PREFIX,verb,shared(scope),issued,expires,...(verb==='INPUT'?[Buffer.from(prompt,'utf8').toString('hex')]:[])].join(' '),'ascii');
  return Buffer.concat([body,Buffer.from(' '+sign(null,body,privateKey).toString('hex')+'\n','ascii')]);
}
export function verifyLocalChatControl(line,{verb,scope,now,publicKey}){
  const parts=split(line,MAX_CONTROL);
  if(!Object.hasOwn(TTL,verb)||!exactHeader(parts,verb,scope)||parts.length!==(verb==='INPUT'?11:10)||!ms(now)||
    publicKey?.type!=='public'||publicKey.asymmetricKeyType!=='ed25519')deny();
  const issued=numeric(parts[7],1000000000000,9999999999999),expires=numeric(parts[8],1000000000000,9999999999999);
  if(issued>now||expires<=now||expires<=issued||expires-issued>TTL[verb]||!hex(parts.at(-1),128))deny();
  // Explicit byte length: trailing space + signature + LF not signed.
  if(!verify(null,line.subarray(0,line.length-130),publicKey,Buffer.from(parts.at(-1),'hex')))deny();
  if(verb==='INPUT'){
    const raw=parts[9];if(raw.length>2048||raw.length%2||!hex(raw,raw.length))deny();
    const bytes=Buffer.from(raw,'hex'),prompt=bytes.toString('utf8');
    if(!Buffer.from(prompt,'utf8').equals(bytes)||!validText(prompt,1024,512,true)||hash(bytes)!==scope.inputDigest)deny();
    return Object.freeze({issued,expires,prompt});
  }
  return Object.freeze({issued,expires});
}
export function parseLocalChatReceipt(line,scope,verb){
  const parts=split(line,MAX_WIRE);
  if(!exactHeader(parts,verb,scope))deny();
  if(verb==='PROBE'){
    if(parts.length!==12||!parts.slice(7).every(x=>x==='EPERM'||x==='EACCES'))deny();
    return Object.freeze({verb,denials:Object.freeze(parts.slice(7))});
  }
  if(verb==='SELECTED'){
    if(parts.length!==10||numeric(parts[7],MODEL_BYTES,MODEL_BYTES)!==MODEL_BYTES||
      numeric(parts[9],REQUIRED,REQUIRED)!==REQUIRED)deny();
    return Object.freeze({verb,available:numeric(parts[8],REQUIRED,Number.MAX_SAFE_INTEGER)});
  }
  if(verb==='RUN'){if(parts.length!==7)deny();return Object.freeze({verb});}
  if(verb==='FAIL'){
    if(parts.length!==8||!FAILS.has(parts[7]))deny();
    return Object.freeze({verb}); // no untrusted reason/body exits the parser
  }
  if(verb!=='RESULT'||parts.length!==13)deny();
  const end=parts[7],generated=numeric(parts[8],1,128),outputBytes=numeric(parts[9],1,8192),outputUtf16=numeric(parts[10],1,2000),outputDigest=parts[11],raw=parts[12];
  if(!(end==='eog'?generated<128:end==='length'&&generated===128)||!hex(outputDigest)||!hex(raw,2*outputBytes))deny();
  const bytes=Buffer.from(raw,'hex'),output=bytes.toString('utf8');
  if(!Buffer.from(output,'utf8').equals(bytes)||!validText(output,8192,2000)||output.length!==outputUtf16||hash(bytes)!==outputDigest)deny();
  return Object.freeze({verb,end,generated,outputBytes,outputUtf16,outputDigest,output});
}
// Real entry point deliberately hard closed. No renderer or injected proof,
// key/path/callback can open this gate. Future signed peer identity + native
// directory FD transport + independent isolation evidence + opaque real
// journal capability all require review as a separate implementation.
export function createNativeLocalChatReceiver(){deny();}

function directoryIdentity(path){
  const s=lstatSync(path,{bigint:true});
  if(realpathSync.native(path)!==path||!s.isDirectory()||s.uid!==BigInt(process.getuid())||(s.mode&0o777n)!==0o700n||s.birthtimeNs<=0n)deny();
  return [s.dev,s.ino,s.birthtimeNs].join(':');
}
function privateFile(s){return s.isFile()&&s.uid===BigInt(process.getuid())&&(s.mode&0o777n)===0o600n&&s.nlink===1n;}
function statId(s){return [s.dev,s.ino,s.size,s.mtimeNs,s.ctimeNs,s.mode,s.uid,s.nlink].join(':');}

// Explicit TEST-ONLY factory. Creates its own canonical private tmp dir,
// accepts no actual App container/paths, keys, system authority or launcher.
// Uses existing synthetic v6 durable ticket only; no real evidence bridge.
export function createSyntheticLocalChatReceiver(options){
  if(!exact(options,['fixtureOnly','journal','owner','binding','clock'])||options.fixtureOnly!==true||
    !exact(options.clock,['wall','mono'])||Object.values(options.clock).some(f=>typeof f!=='function'))deny();
  const {journal,owner,binding:requested,clock}=options;
  if(owner!==journal?.owner||typeof journal.claim!=='function'||typeof journal.recover!=='function'||typeof journal.cancel!=='function')deny();
  canonicalLocalChatBinding(requested); // reject invalid inputs before claim
  const initialWall=clock.wall(),initialMono=clock.mono();
  if(!ms(initialWall)||!Number.isFinite(initialMono)||initialMono<0)deny();
  const ticket=journal.claim(owner,requested).takeTicket();
  const b=ticket.binding,scope=checkedScope(b,ticket.nonce);
  let prompt=ticket.prompt;
  if(canonicalLocalChatBinding(requested)!==canonicalLocalChatBinding(b)||!validText(prompt,1024,512,true)||hash(prompt)!==scope.inputDigest){
    journal.cancel(owner,b);deny();
  }
  let root,rootId,dir,dirId,privateKey,publicKey;
  try{
    root=mkdtempSync(join(realpathSync.native(tmpdir()),'axis-chat-receiver-fixture-'));chmodSync(root,0o700);
    rootId=directoryIdentity(root);dir=join(root,scope.nonce);mkdirSync(dir,{mode:0o700});dirId=directoryIdentity(dir);
    ({privateKey,publicKey}=generateKeyPairSync('ed25519'));
  }catch{
    try{journal.cancel(owner,b);}catch{}
    try{if(root&&rootId&&directoryIdentity(root)===rootId)rmSync(root,{recursive:true,force:true});}catch{}
    deny();
  }
  let state='await_probe',terminal=null,lastWall=initialWall,lastMono=initialMono,wall=lastWall,mono=lastMono;
  let deadline=lastMono+300000,wallDeadline=lastWall+300000,heartbeatExpiry=null,heartbeatMono=null,runExpiry=null,runMono=null,fixtureCounts=null,closed=false;
  const latest=new Map(),seen=new Map();
  const currentDirectory=()=>{if(closed||directoryIdentity(root)!==rootId||directoryIdentity(dir)!==dirId)deny();};
  function read(name,max){
    currentDirectory();
    const path=join(dir,name);
    let fd;
    try{fd=openSync(path,constants.O_RDONLY|constants.O_NOFOLLOW|constants.O_NONBLOCK);}catch(e){if(e.code==='ENOENT')return null;throw e;}
    try{
      const before=fstatSync(fd,{bigint:true});
      if(!privateFile(before)||before.size<2n||before.size>BigInt(max)||statId(lstatSync(path,{bigint:true}))!==statId(before))deny();
      const out=Buffer.alloc(Number(before.size));let n=0;while(n<out.length){const k=readSync(fd,out,n,out.length-n,n);if(!k)deny();n+=k;}
      if(readSync(fd,Buffer.alloc(1),0,1,n)!==0||statId(fstatSync(fd,{bigint:true}))!==statId(before)||statId(lstatSync(path,{bigint:true}))!==statId(before))deny();
      currentDirectory();return out;
    }finally{closeSync(fd);}
  }
  // Node lacks Darwin fd-relative rename EXCL. Only for this private fixture,
  // publish complete staged bytes via link/no-clobber then unlink staging;
  // heartbeat atomic rename over the exact previous file. Not a security
  // boundary against malicious same-UID process; real IPC transport unresolved.
  function write(name,line,replace=false){
    currentDirectory();const path=join(dir,name),stage=join(dir,'.fixture-'+randomBytes(16).toString('hex'));
    const fd=openSync(stage,constants.O_WRONLY|constants.O_CREAT|constants.O_EXCL|constants.O_NOFOLLOW,0o600);
    try{let done=0;while(done<line.length){const n=writeSync(fd,line,done,line.length-done);if(!n)deny();done+=n;}fsyncSync(fd);}finally{closeSync(fd);}
    try{
      currentDirectory();
      if(replace){const old=read(name,MAX_CONTROL);if(!old||!old.equals(latest.get(name)))deny();renameSync(stage,path);}
      else{linkSync(stage,path);unlinkSync(stage);}
      if(!read(name,MAX_CONTROL)?.equals(line))deny();latest.set(name,line);
    }finally{try{unlinkSync(stage);}catch{}}
  }
  function clockAndJournal(){
    currentDirectory();
    const latestWall=clock.wall(),latestMono=clock.mono();
    if(!ms(latestWall)||!Number.isFinite(latestMono)||latestMono<0||latestWall<lastWall||latestMono<lastMono||
       latestMono>=deadline||latestWall>=wallDeadline||
       (heartbeatExpiry!==null&&(latestWall>=heartbeatExpiry||latestMono>=heartbeatMono))||
       (runExpiry!==null&&(latestWall>=runExpiry||latestMono>=runMono)))deny();
    wall=lastWall=latestWall;mono=lastMono=latestMono;
    const record=journal.recover(owner,b);if(record?.source!==SOURCE||record.technical!=='dispatch_committed')deny();
    if(fixtureCounts&&!fixtureCounts.every(x=>x===1))deny();
    for(const [name,bytes] of latest){if(!read(name,MAX_CONTROL)?.equals(bytes))deny();}
  }
  function emit(verb){
    const expires=wall+TTL[verb],line=signLocalChatControl({verb,scope,issued:wall,expires,prompt:verb==='INPUT'?prompt:undefined,privateKey});
    verifyLocalChatControl(line,{verb,scope,now:wall,publicKey});
    write(CONTROL[verb],line,verb==='HEARTBEAT'&&latest.has(CONTROL[verb]));
    if(verb==='HEARTBEAT'){heartbeatExpiry=expires;heartbeatMono=mono+TTL[verb];}
    if(verb==='RUN_GRANT'){runExpiry=expires;runMono=mono+TTL[verb];deadline=runMono;wallDeadline=runExpiry;}
  }
  function finishUnknown(){
    if(terminal)return terminal;
    state='terminal';prompt=null;privateKey=null;
    try{const r=journal.cancel(owner,b);terminal=Object.freeze({source:SOURCE,technical:r.technical==='not_dispatched'?'not_dispatched':'unknown',receiptConfirmed:r.technical==='unknown'&&!!r.publication});}
    catch{terminal=Object.freeze({source:SOURCE,technical:'unknown',receiptConfirmed:false});}
    return terminal;
  }
  function poll(){
    if(terminal)return terminal;
    try{
      clockAndJournal();
      const snapshots=RECEIPTS.map(n=>read(n,MAX_WIRE));
      if(snapshots[4]){parseLocalChatReceipt(snapshots[4],scope,'FAIL');return finishUnknown();}
      const index=PHASES.findIndex(p=>p.state===state);
      if(index<0)deny();
      for(let i=0;i<4;i++){
        if(i<index){if(!snapshots[i]?.equals(seen.get(i)))deny();}
        else if(i>index&&snapshots[i])deny();
      }
      if(!snapshots[index])return Object.freeze({source:SOURCE,state});
      const receipt=parseLocalChatReceipt(snapshots[index],scope,PHASES[index].verb);
      const transition=localChatReceiverTransition(state,receipt.verb);
      if(index===0){
        // This is an explicit fixture transcript, not actual independent
        // listener evidence or helper attestation. Production is hard closed.
        if(!fixtureCounts||!fixtureCounts.every(x=>x===1))deny();
              }
      if(index<3){
        for(const verb of transition.controls)emit(verb);
        if(index===0)prompt=null;
        state=transition.next;
      }else{
        // Recheck live scope, lease and previously published signed controls
        // at commit boundary; only synthetic v6 opaque settlement accepts body.
        clockAndJournal();
        for(let i=0;i<4;i++)if(!read(RECEIPTS[i],MAX_WIRE)?.equals(snapshots[i]))deny();
        if(read(RECEIPTS[4],MAX_WIRE))deny();
        clockAndJournal();
        const {verb,...fields}=receipt;
        const r=ticket.settle({source:SOURCE,binding:b,nonce:scope.nonce,technical:'completed',...fields});
        state='terminal';prompt=null;privateKey=null;
        terminal=Object.freeze(r?.technical==='completed'&&r.publication?{source:SOURCE,technical:'completed',receiptConfirmed:true,outputDigest:r.outputDigest,end:r.end,generated:r.generated}:{source:SOURCE,technical:'unknown',receiptConfirmed:!!r?.publication});
        return terminal;
      }
      seen.set(index,snapshots[index]);return Object.freeze({source:SOURCE,state});
    }catch{return finishUnknown();}
  }
  function pulse(){
    if(terminal)return terminal;
    try{clockAndJournal();if(heartbeatExpiry===null)deny();emit('HEARTBEAT');return Object.freeze({source:SOURCE,state});}catch{return finishUnknown();}
  }
  function recordSyntheticIsolation(counts){
    if(terminal)return terminal;
    if(!Array.isArray(counts)||counts.length!==5||counts.some(n=>n!==1))return finishUnknown();
    fixtureCounts=Object.freeze([...counts]);return Object.freeze({source:SOURCE,state});
  }
  function close(){
    if(closed)return;
    if(!terminal)finishUnknown();privateKey=null;publicKey=null;prompt=null;latest.clear();seen.clear();
    try{currentDirectory();rmSync(root,{recursive:true,force:true});}catch{}closed=true;
  }
  // Only the *public* fixture verification key is exposed. Actual App
  // cannot import this object nor treat private test files as attestation.
  return Object.freeze({source:SOURCE,scope,fixtureDirectory:dir,publicKey:()=>publicKey,poll,pulse,recordSyntheticIsolation,cancel:finishUnknown,close});
}
export const localChatSyntheticClock=()=>Object.freeze({wall:()=>Date.now(),mono:()=>performance.now()});
