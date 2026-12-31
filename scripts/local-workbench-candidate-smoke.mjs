// Explicit manually-authorized local candidate QA. Never part of verify.sh.
// Only fresh owned runtime/journal. Two harmless distinct logical turns; no
// automatic retries and no production DB/account, model download, or cloud.
import assert from 'node:assert/strict';
import http from 'node:http';
import {createHash,randomBytes} from 'node:crypto';
import {setTimeout as delay} from 'node:timers/promises';
import {verifyJournalProof} from '../services/host/lifecycle.mjs';
import {openLocalWorkbenchCandidateHost} from '../services/host/local_workbench_candidate_host.mjs';
const [flag,modelFile,...extra]=process.argv.slice(2);
if(flag!=='--actual-local-only'||!modelFile||extra.length)throw Error('explicit actual local-only candidate QA and approved model file required');
const hash=s=>createHash('sha256').update(s,'utf8').digest('hex'), id=()=>randomBytes(24).toString('hex');
let host,phase='preflight';
async function call(method,route,data=null,auth=true){
  const endpoint=new URL(host.origin);assert.equal(endpoint.hostname,'127.0.0.1');
  const encoded=data===null?null:Buffer.from(JSON.stringify(data));
  const agent=new http.Agent({keepAlive:false,maxSockets:1,proxyEnv:{}});
  try {return await new Promise((resolve,reject)=>{
    const req=http.request({host:'127.0.0.1',port:Number(endpoint.port),path:route,method,agent,
      headers:{Host:endpoint.host,Connection:'close',...(auth?{Authorization:'Bearer '+host.token,'X-Axis-Journal-Id':host.journalId}:{}),
        ...(encoded?{'Content-Type':'application/json; charset=utf-8','Content-Length':encoded.length}:{})}},res=>{
      const chunks=[];let n=0;res.on('data',b=>{n+=b.length;if(n>1024*1024)req.destroy(Error('response bound'));else chunks.push(b);});
      res.on('error',reject);res.on('end',()=>{try{assert(res.complete);resolve({status:res.statusCode,body:JSON.parse(Buffer.concat(chunks).toString('utf8'))});}catch(e){reject(e);}});
    });req.once('error',reject);req.setTimeout(10000,()=>req.destroy(Error('request timeout')));req.end(encoded??undefined);
  });}finally{agent.destroy();}
}
async function state(){
  const r=await call('GET','/api/state?sessionId='+host.sessionId);
  assert.equal(r.status,200);return r.body;
}
async function one(question,turn){
  const requestId=id(),digest=hash(JSON.stringify(question)),path='/api/sessions/'+host.sessionId+'/messages';
  const request={body:question,requestId};
  const accepted=await call('POST',path,request);
  assert.equal(accepted.status,202);assert.equal(accepted.body.state,'pending');assert.equal(accepted.body.requestId,requestId);
  console.log('TURN_'+turn+'_DISPATCH_ACCEPTED');
  const deadline=Date.now()+150000;
  let receipt;
  while(Date.now()<deadline){
    await delay(1000);
    const r=await call('POST','/api/recovery/lookup',{type:'workspace',kind:'message',target:host.sessionId,requestId,digest});
    receipt=r.body;
    if(receipt.state==='committed')break;
    assert.equal(receipt.state,'pending','terminal outcome unconfirmed; stop, no retry');
  }
  assert.equal(receipt?.state,'committed','deadline; no retry');
  const s=await state(), w=s.workbench, m=w.messages;
  assert.equal(w.mode,'real-local-candidate');assert.equal(w.modelCalls,turn);
  assert.equal(m.length,turn*2);assert.equal(m.at(-2).role,'user');assert.equal(m.at(-2).body,question);
  assert.equal(m.at(-1).role,'assistant');assert.equal(m.at(-1).id,receipt.result.replyId);
  const p=w.localCandidate.provenance.at(-1);
  assert.equal(p.source,'local_ollama');assert.equal(p.requestId,requestId);assert.equal(p.messageId,m.at(-1).id);assert.equal(p.outputDigest,hash(m.at(-1).body));
  // Settled receipt is known before testing duplicate semantics; no re-send on
  // a lost/unknown request. Fail atomically if the server doesn't return it.
  const replay=await call('POST',path,request);
  assert.equal(replay.status,200);assert.equal(replay.body.state,'committed');assert.equal(replay.body.result.replyId,receipt.result.replyId);
  const check=await state();assert.equal(check.workbench.modelCalls,turn);assert.equal(check.workbench.messages.length,turn*2);
  console.log(JSON.stringify({turn,answer:m.at(-1).body,generatedTokens:p.generatedTokens,doneReason:p.doneReason,duplicateReceiptSame:true}));
}
try{
  host=await openLocalWorkbenchCandidateHost({modelFile});
  const h=await call('GET','/api/health',null,false);assert.equal(h.status,200);assert.equal(h.body.mode,'local-workbench-candidate');
  assert(h.body.capabilities.includes('local-workbench-candidate-v1'));
  const nonce=randomBytes(32).toString('hex'),proof=await call('GET','/api/host/identity?challenge='+nonce,null,false);
  assert.equal(proof.status,200);assert(verifyJournalProof(host.token,Number(new URL(host.origin).port),nonce,proof.body));
  assert.equal(proof.body.journalId,host.journalId);
  const denied=await call('GET','/api/state',null,false);assert.equal(denied.status,403);
  const initial=await state();assert.equal(initial.workbench.localCandidate.state,'ready');assert.equal(initial.workbench.messages.length,0);
  console.log('OWNED_CANDIDATE_READY');
  phase='turn1';await one('请记住代号蓝星，回复收到。',1);
  phase='turn2';await one('刚才约定的代号是什么？',2);
  phase='reopen';const before=await state(),after=await host.reopenForQa();
  // SQLite row objects have null prototypes, while HTTP JSON rows are plain.
  assert.deepEqual(JSON.parse(JSON.stringify(after.workbench.messages)),before.workbench.messages);
  assert.deepEqual(JSON.parse(JSON.stringify(after.workbench.localCandidate.provenance)),before.workbench.localCandidate.provenance);
  assert.equal(after.workbench.modelCalls,2);
  phase='http_history';const history=await call('GET','/api/sessions/'+host.sessionId+'/history?beforeSeq='+Number.MAX_SAFE_INTEGER+'&limit=4');
  assert.equal(history.status,200);assert.deepEqual(history.body.messages,before.workbench.messages);
  console.log('CANDIDATE_TWO_TURN_DURABLE_HTTP_PASS');
}catch(e){console.error('CANDIDATE_QA_FAILED_NO_RETRY',phase,e?.name??'Error');process.exitCode=1;}
finally{if(host){await host.close();console.log('OWNED_CANDIDATE_CLOSED');}}
