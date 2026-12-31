// Explicit next-stage Workbench candidate; never installed host/start(), never a
// production runtime or remote endpoint. Real entry owns a fresh isolated model
// process and single new candidate journal. No address/policy/credential injection.
import http from 'node:http';
import {timingSafeEqual} from 'node:crypto';
import {makeHostIdentity,challenge} from './lifecycle.mjs';
import {strictOwnedQaJSON,validOwnedQaText} from './local_ollama_owned_qa_protocol.mjs';
import {openLocalOllamaCandidateRuntime,isLocalOllamaCandidateRuntime} from './local_ollama_candidate_runtime.mjs';
import {createWorkbenchLocalCandidateJournal,reopenWorkbenchLocalCandidateJournal} from './workbench_local_candidate_journal.mjs';
import {isLocalModelArtifactRegistry} from './local_model_artifact_registry.mjs';

const modelId='axis-qa-qwen:0.5b';
const modelDigest='1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32';
const mode='local-workbench-candidate';
const fail=(status,code)=>{throw Object.assign(Error(code),{status,code});};
const exact=(obj,keys)=>obj!==null&&typeof obj==='object'&&Object.getPrototypeOf(obj)===Object.prototype&&Object.keys(obj).length===keys.length&&keys.every(k=>Object.hasOwn(obj,k));
const safeId=v=>typeof v==='string'&&/^[a-zA-Z0-9_-]{16,128}$/.exec(v)?.[0]===v;
const safeHex=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.exec(v)?.[0]===v;
const prompt=v=>validOwnedQaText(v,2048,512);
function reply(res,status,value){
  if(res.destroyed||res.writableEnded)return;
  const b=Buffer.from(JSON.stringify(value));
  res.writeHead(status,{'Content-Type':'application/json; charset=utf-8','Content-Length':b.length,'Cache-Control':'no-store','X-Content-Type-Options':'nosniff','Connection':'close'});
  res.end(b);
}
function count(req,key){let n=0;for(let i=0;i<req.rawHeaders.length;i+=2)if(req.rawHeaders[i].toLowerCase()===key)n++;return n;}
async function body(req){
  const type=req.headers['content-type'],length=req.headers['content-length'];
  if(count(req,'content-type')!==1||count(req,'content-length')!==1||count(req,'transfer-encoding')||count(req,'trailer')||
    typeof type!=='string'||!/^application\/json(?:\s*;\s*charset=utf-8)?$/i.test(type)||
    typeof length!=='string'||!/[1-9][0-9]{0,3}/.test(length)||String(Number(length))!==length||Number(length)>4096)fail(400,'invalid_body');
  const chunks=[];let n=0;for await(const chunk of req){n+=chunk.length;if(n>Number(length))fail(400,'invalid_body');chunks.push(chunk);}
  if(n!==Number(length)||!req.complete||req.rawTrailers.length)fail(400,'invalid_body');
  try{return strictOwnedQaJSON(Buffer.concat(chunks),{maxNodes:32,maxDepth:4});}
  catch{fail(400,'invalid_body');}
}
function authenticate(req,j){
  const auth=req.headers.authorization;
  const expected=Buffer.from('Bearer '+j.token);
  const actual=Buffer.from(typeof auth==='string'?auth:'');
  if(count(req,'authorization')!==1||count(req,'x-axis-journal-id')!==1||
     req.headers['x-axis-journal-id']!==j.journalId||actual.length!==expected.length||!timingSafeEqual(actual,expected))
    fail(403,'candidate_authorization');
}
// Match only the exact methods and raw paths. Encoded/slash aliases, remote,
// arbitrary project creation, CLI/tools, model/credentials and demo writes are
// absent. Read-only lookup POST carries a digest, not plaintext.
export function candidateRoute(method,url,sessionId){
  if(typeof url!=='string'||url.length>512||typeof sessionId!=='string'||!/^[a-zA-Z0-9-]{1,128}$/.test(sessionId))return null;
  if(method==='GET'&&url==='/api/health')return {kind:'health'};
  const challengeMatch=/^\/api\/host\/identity\?challenge=([0-9a-f]{64})$/.exec(url);
  if(method==='GET'&&challengeMatch&&challengeMatch[0]===url)return {kind:'proof',nonce:challengeMatch[1]};
  if(method==='GET'&&(url==='/api/state'||url==='/api/state?sessionId='+sessionId))return {kind:'state'};
  if(method==='GET'&&url==='/api/devices')return {kind:'devices'};
  if(method==='POST'&&url==='/api/recovery/lookup')return {kind:'lookup'};
  if(method==='POST'&&url==='/api/sessions/'+sessionId+'/messages')return {kind:'message'};
  const prefix='/api/sessions/'+sessionId+'/history';
  const h=url.startsWith(prefix)?/^\?beforeSeq=([1-9][0-9]{0,15})&limit=([1-9][0-9]?)$/.exec(url.slice(prefix.length)):null;
  if(method==='GET'&&h&&h[0]===url.slice(prefix.length)&&Number.isSafeInteger(Number(h[1]))&&Number(h[2])<=50)return {kind:'history',beforeSeq:Number(h[1]),limit:Number(h[2])};
  return null;
}
function receiptStatus(receipt){
  if(!receipt||!['pending','committed','unknown','not_recorded','conflict'].includes(receipt.state))throw Error('invalid candidate receipt');
  return receipt.state==='pending'?202:200;
}
export async function openLocalWorkbenchCandidateHost(options={}){
  const hasProfile=exact(options,['modelFile','profile']);
  if((!exact(options,['modelFile'])&&!hasProfile)||typeof options.modelFile!=='string'||
    (hasProfile&&(!exact(options.profile,['directory','profileId'])||typeof options.profile.directory!=='string'||!safeHex(options.profile.profileId))))
    throw Error('explicit candidate model file required');
  const runtime=await openLocalOllamaCandidateRuntime({modelFile:options.modelFile});
  let j,server,identity,scope,port,closing=false,closed;
  try{
    if(!isLocalOllamaCandidateRuntime(runtime))throw Error('candidate runtime identity');
    const proof=runtime.inspect();
    if(proof.mode!==mode||proof.model!==modelId||proof.weightSha256!==modelDigest||
      proof.productionAllowed!==false||proof.localOnlyFlagObserved!==true||proof.ownedLoopbackObserved!==true||proof.importedBlobVerified!==true)
      throw Error('candidate runtime proof');
    j=hasProfile?reopenWorkbenchLocalCandidateJournal({runtime,profile:options.profile}):createWorkbenchLocalCandidateJournal({runtime});
    scope=Object.freeze({actorId:'host-admin',projectId:j.projectId,sessionId:j.sessionId,modelId,modelDigest,journalId:j.journalId});
    const handler=async(req,res)=>{
      try{
        if(closing||!identity||req.socket.localAddress!=='127.0.0.1'||req.socket.remoteAddress!=='127.0.0.1'||req.socket.localPort!==port||
          req.headers.host!=='127.0.0.1:'+port||count(req,'host')!==1||
          ['origin','sec-fetch-site','proxy-authorization','expect','upgrade'].some(k=>count(req,k)!==0))fail(403,'candidate_local_only');
        const route=candidateRoute(req.method,req.url,j.sessionId);
        if(!route)fail(404,'candidate_route_unavailable');
        if(req.method==='GET'&&(count(req,'transfer-encoding')||count(req,'trailer')||count(req,'content-length')>1||(count(req,'content-length')===1&&req.headers['content-length']!=='0')))fail(400,'invalid_body');
        if(route.kind==='health')return reply(res,200,{ok:true,protocol:1,mode,host:'127.0.0.1',capabilities:['workbench-v1','host-proof-v1','journal-proof-v1','request-recovery-v1','history-v1','local-workbench-candidate-v1']});
        if(route.kind==='proof')return reply(res,200,identity.proof(route.nonce));
        authenticate(req,j);
        if(route.kind==='state')return reply(res,200,j.snapshot(scope));
        if(route.kind==='devices')return reply(res,200,{devices:[]});
        if(route.kind==='history')return reply(res,200,j.history(scope,{beforeSeq:route.beforeSeq,limit:route.limit}));
        const data=await body(req);
        // Request may have crossed shutdown while body arrived; no dispatch if
        // the authenticated response channel is already known lost.
        if(closing||req.aborted||res.destroyed)fail(503,'candidate_closed');
        authenticate(req,j);
        if(route.kind==='lookup'){
          if(!exact(data,['type','kind','target','requestId','digest'])||data.type!=='workspace'||data.kind!=='message'||data.target!==j.sessionId||!safeId(data.requestId)||!safeHex(data.digest))fail(400,'invalid_lookup');
          const r=j.lookup(scope,{requestId:data.requestId,inputDigest:data.digest});
          return reply(res,receiptStatus(r),r);
        }
        if(!exact(data,['body','requestId'])||!safeId(data.requestId)||!prompt(data.body))fail(400,'invalid_prompt');
        // prepare does not mutate. begin owns durable claim + actual runOnce,
        // synchronously fencing concurrent calls and returning a pending receipt.
        const p=j.prepare(scope,{requestId:data.requestId,body:data.body});
        const r=p.fresh?j.begin(scope,p).receipt:p.receipt;
        return reply(res,receiptStatus(r),r);
      }catch(e){
        const status=Number.isInteger(e?.status)&&[400,403,404,409,503].includes(e.status)?e.status:500;
        // Never serialize arbitrary error details, environment, prompts or token.
        const code=status!==500&&typeof e.code==='string'&&/^[a-z0-9_]{1,64}$/.test(e.code)?e.code:'candidate_state_unconfirmed';
        reply(res,status,{error:code});
      }
    };
    server=http.createServer({requestTimeout:10000,headersTimeout:5000,maxHeaderSize:8192},handler);
    server.on('checkContinue',(_req,res)=>reply(res,403,{error:'candidate_local_only'}));
    server.on('checkExpectation',(_req,res)=>reply(res,403,{error:'candidate_local_only'}));
    await new Promise((resolve,reject)=>{server.once('error',reject);server.listen(0,'127.0.0.1',()=>{port=server.address().port;resolve();});});
    if(port===11434||port===8788)throw Error('candidate port forbidden');
    identity=makeHostIdentity(j.token,port,challenge(),j.journalId);
    return Object.freeze({origin:'http://127.0.0.1:'+port,token:j.token,journalId:j.journalId,instanceId:identity.instanceId,projectId:j.projectId,sessionId:j.sessionId,databasePath:j.databasePath,profile:j.profile,
      snapshotForQa:()=>j.snapshot(scope),
      async reopenForQa(){await j.whenIdle();j.reopen();return j.snapshot(scope);},
      close(){
        if(closed)return closed;closing=true;
        closed=(async()=>{const stopped=new Promise(resolve=>server.close(resolve));try{await j.close();}finally{await runtime.close();await stopped;}})();
        return closed;
      }});
  }catch(e){try{server?.close();await j?.close();}finally{await runtime.close();}throw e;}
}

// Owner-only registered artifact launch. No HTTP endpoint or UI path/key.
// Current actual engine supports only the rigorously tested fixed weight and
// bounds, not arbitrary imported GGUFs. Import is preparation, not permission.
// The underlying runtime independently reopens/rehashes all bytes.
export async function openRegisteredLocalWorkbenchCandidateHost(options={}){
  const hasProfile=exact(options,['registry','profileId','descriptorDigest','profile']);
  if((!hasProfile&&!exact(options,['registry','profileId','descriptorDigest']))||
     !isLocalModelArtifactRegistry(options.registry)||!safeHex(options.profileId)||!safeHex(options.descriptorDigest))
    throw Error('explicit prepared model profile required');
  const prepared=await options.registry.resolvePreparedProfile({profileId:options.profileId,descriptorDigest:options.descriptorDigest});
  const d=prepared.profile.descriptor;
  if(!isLocalModelArtifactRegistry(options.registry)||d.artifact.weightSha256!==modelDigest||d.artifact.sizeBytes!==491400064||
     d.engine.kind!=='ollama-macos-signed'||d.engine.version!=='0.40.26'||d.limits.contextTokens!==1024||
     d.limits.maxOutputTokens!==128||d.limits.requestTimeoutMs!==120000)
    throw Error('prepared model is not the currently verified candidate');
  return openLocalWorkbenchCandidateHost(hasProfile?{modelFile:prepared.artifactPath,profile:options.profile}:{modelFile:prepared.artifactPath});
}
