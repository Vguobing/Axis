// Manual actual local-only service lifecycle QA, zero inference.
// Only an existing owner-created candidate registry, never production account/db.
import assert from 'node:assert/strict';
import http from 'node:http';
import {randomBytes} from 'node:crypto';
import {verifyJournalProof} from '../services/host/lifecycle.mjs';
import {reopenLocalModelArtifactRegistry} from '../services/host/local_model_artifact_registry.mjs';
import {createLocalRegisteredModelSupervisor} from '../services/host/local_registered_model_supervisor.mjs';
const [flag,registryPath,registryId,...extra]=process.argv.slice(2);
assert(flag==='--actual-registered-only'&&registryPath&&/^[a-f0-9]{64}$/.test(registryId??'')&&!extra.length);
let registry,supervisor;
const id=()=>randomBytes(24).toString('hex');
async function get(c,route,auth=true){
  const url=new URL(c.origin);assert.equal(url.hostname,'127.0.0.1');
  const agent=new http.Agent({keepAlive:false,maxSockets:1,proxyEnv:{}});
  try{return await new Promise((resolve,reject)=>{
    const req=http.request({host:'127.0.0.1',port:url.port,path:route,method:'GET',agent,headers:{Host:url.host,Connection:'close',...(auth?{Authorization:'Bearer '+c.token,'X-Axis-Journal-Id':c.journalId}:{})}},res=>{
      let n=0;const chunks=[];res.on('data',b=>{n+=b.length;if(n>1024*1024)req.destroy(Error('response bound'));else chunks.push(b);});
      res.on('error',reject);res.on('end',()=>{try{assert(res.complete);assert.equal(res.statusCode,200);resolve(JSON.parse(Buffer.concat(chunks).toString('utf8')));}catch(e){reject(e);}});
    });req.once('error',reject);req.setTimeout(10000,()=>req.destroy(Error('request timeout')));req.end();
  });}finally{agent.destroy();}
}
async function verifiedZero(c){
  const nonce=randomBytes(32).toString('hex'),p=await get(c,'/api/host/identity?challenge='+nonce,false);
  assert(verifyJournalProof(c.token,Number(new URL(c.origin).port),nonce,p));assert.equal(p.journalId,c.journalId);assert.equal(p.instanceId,c.instanceId);
  const s=await get(c,'/api/state');assert.equal(s.workbench.modelCalls,0);assert.equal(s.workbench.messages.length,0);
}
try{
  registry=await reopenLocalModelArtifactRegistry({registryPath,registryId});
  const rows=await registry.list();assert.equal(rows.length,1);
  const [{profileId,descriptorDigest,descriptor}]=rows;
  assert.equal(descriptor.artifact.weightSha256,'1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32');
  const scope={profileId,descriptorDigest};
  supervisor=createLocalRegisteredModelSupervisor({registry,...scope});
  assert.equal(supervisor.status().state,'configured');assert.equal(supervisor.status().canConnect,false);
  const firstId=id(),first=await supervisor.start({intentId:firstId});assert.equal(first.outcome,'confirmed');
  assert.equal(supervisor.status().state,'ready');const a=supervisor.connection(scope);
  await verifiedZero(a);
  assert.deepEqual(await supervisor.start({intentId:firstId}),first);
  console.log('ACTUAL_OWNED_SERVICE_START_PASS ready=true duplicate_same_receipt=true model_calls=0');
  const stopId=id(),stop=await supervisor.stop({intentId:stopId});assert.equal(stop.outcome,'confirmed');
  assert.deepEqual(await supervisor.stop({intentId:stopId}),stop);
  assert.equal(supervisor.status().state,'stopped');assert.throws(()=>supervisor.connection(scope));
  console.log('ACTUAL_IDLE_STOP_PASS duplicate_same_receipt=true connection_removed=true');
  const restart=await supervisor.start({intentId:id()});assert.equal(restart.outcome,'confirmed');
  const b=supervisor.connection(scope);assert.equal(b.journalId,a.journalId);assert.equal(b.sessionId,a.sessionId);assert.equal(b.token,a.token);assert.notEqual(b.instanceId,a.instanceId);
  await verifiedZero(b);
  const done=await supervisor.close();assert.equal(done.outcome,'confirmed');
  console.log('ACTUAL_OWNED_SERVICE_RESTART_PASS same_profile_identity=true new_instance=true model_calls=0');
}catch(e){console.error('REGISTERED_SUPERVISOR_QA_FAILED_NO_RETRY',e?.name??'Error');process.exitCode=1;}
finally{if(supervisor)await supervisor.close();if(registry)await registry.close();}
