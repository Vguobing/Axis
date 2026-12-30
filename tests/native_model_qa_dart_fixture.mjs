// Explicit disposable Node host fixture for Dart client cross-language
// native QA tests. Builds signed synthetic stub only; never launches it.
import {once} from 'node:events';
import {createInterface} from 'node:readline';
import {mkdtempSync,readFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomBytes,createHash} from 'node:crypto';
import {start} from '../services/host/server.mjs';
import {createDisposableNativeModelQAController} from '../services/host/native_model_qa_controller_fixture.mjs';
import {signedFixture} from './native_model_signed_stub_fixture.mjs';
const cleanup=[],id=()=>randomBytes(32).toString('hex'),enabled=process.argv[2]==='enabled';
const root=mkdtempSync(join(tmpdir(),'axis-native-qa-http-fixture-'));
cleanup.push(()=>rmSync(root,{recursive:true,force:true}));
const installation=enabled?signedFixture({after:fn=>cleanup.push(fn)}):null;
let permit=null;
const controller=enabled?createDisposableNativeModelQAController({fixtureOnly:true,installation,runtimeDir:root,approved:b=>permit===JSON.stringify(b)}):null;
const host=start({runtimeDir:root,port:0,nativeModelController:controller});await once(host.server,'axis-ready');
const token=readFileSync(join(root,'admin-token'),'utf8').trim(),port=host.server.address().port;
const base='http://127.0.0.1:'+port;
const identity=await(await fetch(base+'/api/host/identity?challenge='+id())).json();
const actor=host.store.auth(token),projectId=host.store.workbench.createProject(actor,{requestId:id(),name:'Synthetic Dart native QA'}).projectId;
const sessionId=host.store.workbench.createSession(actor,projectId,{requestId:id(),title:'Synthetic Dart native QA session'}).sessionId;
const p={actorId:'host-admin',projectId,sessionId,requestId:id(),approvalId:id(),manifestDigest:installation?.manifestDigest??id()};
permit=JSON.stringify({journalId:identity.journalId,runtimeId:identity.runtimeId,instanceId:identity.instanceId,
  actorId:p.actorId,projectId,sessionId,requestId:p.requestId,approvalId:p.approvalId,engineId:'llama-cpp-local',
  modelId:'qwen2.5-coder:0.5b-instruct-q4_k_m',modelDigest:'1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32',
  modelBytes:491400064,inputDigest:createHash('sha256').update('Return only the integer: 17 + 25 = ?').digest('hex'),manifestDigest:p.manifestDigest});
// Only ephemeral test token. Dart captures this line; never use real runtime.
console.log('DART_NATIVE_QA_FIXTURE '+JSON.stringify({base,token,p}));
let closing=false;const rl=createInterface({input:process.stdin});
async function close(){if(closing)return;closing=true;rl.close();const done=once(host.server,'axis-closed');host.server.close();await done;for(const fn of cleanup.reverse())await fn();process.stdin.destroy();process.exitCode=0;}
rl.on('line',line=>{if(line==='stop')void close();});
rl.on('close',()=>void close());process.once('SIGTERM',()=>void close());
