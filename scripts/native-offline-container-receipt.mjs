// Synthetic own-QA-container receipt path and strictly bounded I/O, no user
// files outside the verified exact nonce directory. No general access,
// same-user tamper resistance claim, or TCC bypass.
import { lstatSync,realpathSync,openSync,fstatSync,readSync,writeSync,fsyncSync,closeSync,renameSync,unlinkSync,rmdirSync,constants } from 'node:fs';
import {join,isAbsolute} from 'node:path';
import {randomBytes} from 'node:crypto';
import {createSyntheticQAProtocol,MODEL_LIGHT} from './native-local-model-qa-protocol.mjs';
const uid=()=>process.getuid();
const nonceOK=n=>typeof n==='string'&&/^[0-9a-f]{64}$/.test(n);
const bundleOK=b=>typeof b==='string'&&/^com\.axis\.qa\.(?:offlinereceipt|localmodel\.light-fixed)\.[0-9a-f-]{36}$/.test(b);
const failure=code=>{throw Object.assign(Error('Container receipt rejected'),{code});};
function mapError(e){
  if(e?.code==='EACCES'||e?.code==='EPERM')failure('container_access_denied');
  if(e?.code==='ENOENT')return null;
  failure('container_io');
}
export function locateOwnContainerSession(home,bundle,nonce){
  if(typeof home!=='string'||!isAbsolute(home)||!bundleOK(bundle)||!nonceOK(nonce))failure('container_scope');
  let path=home;
  for(const [segment,privateMode] of [['Library',false],['Containers',false],[bundle,false],['Data',false],['axis-qa-receipts-v1',true],[nonce,true]]){
    path=join(path,segment);let info;
    try{info=lstatSync(path);}catch(e){return mapError(e);}
    if(!info.isDirectory()||info.isSymbolicLink()||info.uid!==uid()||(info.mode&0o022)||
      (privateMode&&(info.mode&0o777)!==0o700))failure('container_metadata');
  }
  try{if(realpathSync.native(path)!==path)failure('container_alias');}catch(e){if(e.code==='container_alias')throw e;return mapError(e);}
  return path;
}
const privateFile=s=>s.isFile()&&!s.isSymbolicLink()&&s.uid===uid()&&(s.mode&0o777)===0o600&&s.nlink===1;
const files=new Set(['01-probe.txt','02-ack.txt','02-selected.txt','03-run.txt','04-result.txt','99-fail.txt','grant.txt','heartbeat.txt','ready.txt','run-grant.txt']);
const safeLeaf=n=>{if(!files.has(n))failure('receipt_name');};
function validateSession(session){
  try{
    const info=lstatSync(session);
    if(!info.isDirectory()||info.isSymbolicLink()||info.uid!==uid()||(info.mode&0o777)!==0o700||
       realpathSync.native(session)!==session)failure('container_metadata');
  }catch(e){if(e.code==='container_metadata')throw e;mapError(e);failure('container_missing');}
}
export function readContainerReceipt(session,name){
  safeLeaf(name);validateSession(session);
  let fd;
  try{
    const file=join(session,name);
    const info=lstatSync(file);if(!privateFile(info))failure('receipt_metadata');
    fd=openSync(file,constants.O_RDONLY|constants.O_NOFOLLOW|constants.O_NONBLOCK);
    const before=fstatSync(fd);if(!privateFile(before)||before.dev!==info.dev||before.ino!==info.ino||before.size<1||before.size>2048)failure('receipt_metadata');
    const bytes=Buffer.alloc(before.size);if(readSync(fd,bytes,0,bytes.length,0)!==bytes.length)failure('receipt_short_read');
    const after=fstatSync(fd);if(!privateFile(after)||after.size!==before.size||after.ino!==before.ino||after.dev!==before.dev||
      after.mtimeMs!==before.mtimeMs||after.ctimeMs!==before.ctimeMs)failure('receipt_changed');
    if(bytes.some(b=>b!==10&&(b<32||b>126))||bytes.at(-1)!==10||bytes.filter(b=>b===10).length!==1)failure('receipt_encoding');
    return bytes.toString('ascii').slice(0,-1);
  }catch(e){if(e.code?.startsWith('receipt_'))throw e;return mapError(e);}
  finally{if(fd!==undefined)closeSync(fd);}
}
export function writeContainerControl(session,name,text){
  if(!['grant.txt','heartbeat.txt','ready.txt','run-grant.txt'].includes(name)||typeof text!=='string'||text.length<1||text.length>256||!/^[ -~]+\n$/.test(text))failure('control_invalid');
  validateSession(session);
  const file=join(session,name),stage=join(session,'.control-'+randomBytes(8).toString('hex'));let fd;
  try{
    try{const current=lstatSync(file);if(name!=='heartbeat.txt'||!privateFile(current))failure('control_exists');}catch(e){if(e.code!=='ENOENT')throw e;}
    fd=openSync(stage,constants.O_CREAT|constants.O_EXCL|constants.O_WRONLY|constants.O_NOFOLLOW,0o600);
    const b=Buffer.from(text,'ascii');if(writeSync(fd,b)!==b.length)failure('control_short_write');
    fsyncSync(fd);const info=fstatSync(fd);if(!privateFile(info)||info.size!==b.length)failure('control_metadata');
    closeSync(fd);fd=undefined;renameSync(stage,file);
  }catch(e){if(e.code?.startsWith('control_'))throw e;mapError(e);failure('control_io');}
  finally{if(fd!==undefined)closeSync(fd);try{unlinkSync(stage);}catch{}}
}
export function cleanupContainerSession(session){
  // Delete only the known QA-created synthetic files if still private, then
  // rmdir only an empty session. Never recursively remove a sandbox container.
  try{validateSession(session);}catch{return;}
  for(const name of files){const file=join(session,name);try{if(privateFile(lstatSync(file)))unlinkSync(file);}catch{}}
  try{rmdirSync(session);}catch{}
}
export function createContainerSmokeProtocol(nonce){
  if(!nonceOK(nonce))failure('protocol_nonce');let state='waiting-probe';
  return Object.freeze({
    accept(line){
      if(typeof line!=='string'||line.length>2048||!/^AXIS_CONTAINER_QA1 [ -~]+$/.test(line))failure('protocol_format');
      const [prefix,kind,n,...values]=line.split(' ');
      if(prefix!=='AXIS_CONTAINER_QA1'||n!==nonce)failure('protocol_scope');
      if(kind==='FAIL'&&values.length===1&&/^[a-z_]{1,64}$/.test(values[0])){state='failed';return {kind:'fail',reason:values[0]};}
      if(kind==='PROBE'&&state==='waiting-probe'&&values.length===5&&values.every(v=>v==='EPERM'||v==='EACCES')){state='probe';return {kind:'probe'};}
      if(kind==='ACK'&&state==='granted'&&values.length===0){state='complete';return {kind:'ack'};}
      failure('protocol_stage');
    },
    grant(counts){if(state!=='probe'||!Array.isArray(counts)||counts.length!==5||!counts.every(x=>x===1))failure('protocol_grant');state='granted';return 'AXIS_CONTAINER_QA1 GRANT '+nonce+'\n';},
    heartbeat(now){if(state!=='granted'||!Number.isSafeInteger(now)||String(now).length!==13)failure('protocol_heartbeat');return 'AXIS_CONTAINER_QA1 HEARTBEAT '+nonce+' '+now+'\n';},
    get state(){return state;}
  });
}

// Model-specific ordered protocol, distinct from synthetic-smoke acceptance.
// Underlying strict receipt grammar is shared; two additional one-time
// acknowledgements prevent running before independent selection/run evidence.
export function createContainerModelProtocol(nonce,digest=MODEL_LIGHT){
  if(!nonceOK(nonce)||digest!==MODEL_LIGHT)failure('protocol_scope');
  const core=createSyntheticQAProtocol(nonce,digest);
  let state='waiting-probe';
  function checkCounts(counts){if(!Array.isArray(counts)||counts.length!==5||!counts.every(x=>x===1))failure('protocol_grant');}
  function control(name){return 'AXIS_CONTAINER_MODEL_QA1 '+name+' '+nonce+' '+digest+'\n';}
  function accept(line){
    if(typeof line!=='string'||!line.startsWith('AXIS_CONTAINER_MODEL_QA1 '))failure('protocol_format');
    const kind=line.split(' ')[1];
    if(kind==='DIAGNOSTIC'){
      // Only a terminal post-RUN_GRANT diagnostic; strict bounded enums,
      // no arbitrary strings, no contradictory success-shaped metadata.
      if(state!=='running'||core.stage!=='running')failure('protocol_stage');
      const parts=line.split(' ');
      const [prefix,_,n,h,t,e,u,c]=parts;
      if(parts.length!==8||prefix!=='AXIS_CONTAINER_MODEL_QA1'||n!==nonce||h!==digest||
        !/^(?:[1-9]|[12][0-9]|3[0-2])$/.test(t)||!['0','1'].includes(e)||!['0','1'].includes(u)||
        !['exact42','other_integer','contains42','other','empty','invalid_utf8'].includes(c)||
        (e==='0'&&t!=='32')||(e==='1'&&t==='32')||((u==='0')!==(c==='invalid_utf8'))||
        (c==='exact42'&&e==='1'))failure('protocol_diagnostic');
      state='failed';
      return {kind:'diagnostic',generated:Number(t),eog:e==='1',utf8:u==='1',answerClass:c};
    }
    if(kind==='FAIL'&&!['complete','failed'].includes(state)){const result=core.accept(line.replace('AXIS_CONTAINER_MODEL_QA1','AXIS_QA1'));state='failed';return result;}
    if((kind==='PROBE'&&state!=='waiting-probe')||(kind==='SELECTED'&&state!=='granted')||
       (kind==='RUN'&&state!=='ready')||(kind==='RESULT'&&state!=='running')||
       !['PROBE','SELECTED','RUN','RESULT'].includes(kind))failure('protocol_stage');
    // This container variant returns only the validated canonical public
    // synthetic answer, no arbitrary generated text or encoded user content.
    if(kind==='RESULT'&&!/ 1 3432$/.test(line))failure('protocol_output');
    const event=core.accept(line.replace('AXIS_CONTAINER_MODEL_QA1','AXIS_QA1'));
    state=event.kind==='probe'?'probe':event.kind==='selected'?'selection-seen':event.kind==='run'?'run-seen':event.exact?'complete':'failed';
    return event;
  }
  return Object.freeze({
    accept,
    grant(counts){if(state!=='probe')failure('protocol_stage');core.grant(counts);state='granted';return control('GRANT');},
    ready(counts){if(state!=='selection-seen')failure('protocol_stage');checkCounts(counts);state='ready';return control('READY');},
    runGrant(counts){if(state!=='run-seen')failure('protocol_stage');checkCounts(counts);state='running';return control('RUN_GRANT');},
    heartbeat(now){if(!['granted','selection-seen','ready','run-seen','running'].includes(state)||!Number.isSafeInteger(now)||String(now).length!==13)failure('protocol_heartbeat');return 'AXIS_CONTAINER_MODEL_QA1 HEARTBEAT '+nonce+' '+digest+' '+now+'\n';},
    get state(){return state;}
  });
}
