// Manual local-only QA; run create then resume in separate Node processes.
// New private profile only; resume is read-only with zero new model calls.
// Not part of automatic verify, not production, no cloud/account/fallback.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import os from 'node:os';
import {createHash,randomBytes} from 'node:crypto';
import {setTimeout as wait} from 'node:timers/promises';
import {verifyJournalProof} from '../services/host/lifecycle.mjs';
import {openLocalWorkbenchCandidateHost} from '../services/host/local_workbench_candidate_host.mjs';
const [mode,modelFile,receiptFile,...extra]=process.argv.slice(2);
assert(['--create-local-only','--resume-local-only'].includes(mode)&&modelFile&&receiptFile&&!extra.length);
const hash=s=>createHash('sha256').update(s,'utf8').digest('hex');
const dir=fs.realpathSync(path.dirname(receiptFile)),name=path.basename(receiptFile),stat=fs.lstatSync(dir);
assert(dir===path.dirname(receiptFile)&&[fs.realpathSync('/tmp'),fs.realpathSync(os.tmpdir())].includes(path.dirname(dir))&&
  /^axis-candidate-resume-qa-[A-Za-z0-9]{6}$/.test(path.basename(dir))&&name==='profile-receipt.json'&&stat.isDirectory()&&stat.uid===process.getuid()&&(stat.mode&0o777)===0o700);
const creating=mode==='--create-local-only';
let previous,host;
if(!creating){
  const st=fs.lstatSync(receiptFile);assert(st.isFile()&&!st.isSymbolicLink()&&st.uid===process.getuid()&&(st.mode&0o777)===0o600&&st.nlink===1&&st.size<4096);
  previous=JSON.parse(fs.readFileSync(receiptFile,'utf8'));
}else assert(!fs.existsSync(receiptFile));
async function call(method,route,data=null,auth=true){
  const end=new URL(host.origin),bytes=data?Buffer.from(JSON.stringify(data)):null;
  assert.equal(end.hostname,'127.0.0.1');
  const agent=new http.Agent({keepAlive:false,maxSockets:1,proxyEnv:{}});
  try{return await new Promise((resolve,reject)=>{
    const req=http.request({host:'127.0.0.1',port:Number(end.port),path:route,method,agent,headers:{Host:end.host,Connection:'close',...(auth?{Authorization:'Bearer '+host.token,'X-Axis-Journal-Id':host.journalId}:{}),...(bytes?{'Content-Type':'application/json','Content-Length':bytes.length}:{})}},res=>{
      const chunks=[];let n=0;res.on('data',b=>{n+=b.length;if(n>1024*1024)req.destroy(Error('response bound'));else chunks.push(b);});
      res.on('error',reject);res.on('end',()=>{try{assert(res.complete);resolve({status:res.statusCode,body:JSON.parse(Buffer.concat(chunks).toString('utf8'))});}catch(e){reject(e);}});
    });req.once('error',reject);req.setTimeout(10000,()=>req.destroy(Error('request timeout')));req.end(bytes??undefined);
  });}finally{agent.destroy();}
}
async function state(){const r=await call('GET','/api/state?sessionId='+host.sessionId);assert.equal(r.status,200);return r.body;}
try{
  host=await openLocalWorkbenchCandidateHost(creating?{modelFile}:{modelFile,profile:previous.profile});
  const nonce=randomBytes(32).toString('hex'),proof=await call('GET','/api/host/identity?challenge='+nonce,null,false);
  assert.equal(proof.status,200);assert(verifyJournalProof(host.token,Number(new URL(host.origin).port),nonce,proof.body));
  assert.equal(proof.body.journalId,host.journalId);
  const start=await state();
  if(creating){
    assert.equal(start.workbench.messages.length,0);
    const body='海水通常是什么颜色？请用一个词回答。',requestId=randomBytes(24).toString('hex'),digest=hash(JSON.stringify(body));
    const accepted=await call('POST','/api/sessions/'+host.sessionId+'/messages',{body,requestId});
    assert.equal(accepted.status,202);assert.equal(accepted.body.state,'pending');console.log('NEW_LOCAL_TURN_ACCEPTED');
    const end=Date.now()+150000;let reply;
    while(Date.now()<end){await wait(1000);reply=(await call('POST','/api/recovery/lookup',{type:'workspace',kind:'message',target:host.sessionId,requestId,digest})).body;if(reply.state==='committed')break;assert.equal(reply.state,'pending');}
    assert.equal(reply?.state,'committed','no retry on unknown');
    const done=await state(),w=done.workbench;
    assert.equal(w.modelCalls,1);assert.equal(w.messages.length,2);assert.equal(w.localCandidate.provenance[0].outputDigest,hash(w.messages[1].body));
    fs.writeFileSync(receiptFile,JSON.stringify({profile:host.profile,journalId:host.journalId,sessionId:host.sessionId,projectId:host.projectId,instanceId:host.instanceId,pid:process.pid,tokenDigest:hash(host.token),messagesDigest:hash(JSON.stringify(w.messages)),provenanceDigest:hash(JSON.stringify(w.localCandidate.provenance)),requestId,digest,replyId:reply.result.replyId}),{flag:'wx',mode:0o600});
    console.log('FIRST_PROCESS_COMPLETED calls=1');
  }else{
    const w=start.workbench;
    assert.notEqual(process.pid,previous.pid);assert.equal(host.journalId,previous.journalId);assert.equal(host.sessionId,previous.sessionId);assert.equal(host.projectId,previous.projectId);
    assert.notEqual(host.instanceId,previous.instanceId);assert.equal(hash(host.token),previous.tokenDigest);
    assert.equal(w.modelCalls,1);assert.equal(w.messages.length,2);
    assert.equal(hash(JSON.stringify(w.messages)),previous.messagesDigest);assert.equal(hash(JSON.stringify(w.localCandidate.provenance)),previous.provenanceDigest);
    const reply=await call('POST','/api/recovery/lookup',{type:'workspace',kind:'message',target:host.sessionId,requestId:previous.requestId,digest:previous.digest});
    assert.equal(reply.body.state,'committed');assert.equal(reply.body.result.replyId,previous.replyId);
    const history=await call('GET','/api/sessions/'+host.sessionId+'/history?beforeSeq='+Number.MAX_SAFE_INTEGER+'&limit=2');
    assert.equal(history.status,200);assert.deepEqual(history.body.messages,w.messages);
    const again=await state();assert.equal(again.workbench.modelCalls,1);
    console.log('ACTUAL_CROSS_PROCESS_READBACK_PASS same_profile_identity=true new_instance=true same_history=true old_receipt=true model_calls_still_1=true');
  }
}catch(e){console.error('RESUME_QA_FAILED_NO_RETRY',e?.name??'Error');process.exitCode=2;}
finally{if(host){await host.close();console.log('OWNED_LOCAL_HOST_CLOSED');}}
