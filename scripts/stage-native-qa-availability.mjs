// Availability-only, isolated signed Runner staging. Runs only when explicitly
// invoked from the reviewed commit archive by the bootstrap. No app opening,
// native picker, actual model, normal host helper, or production runtime.
import {mkdtempSync,chmodSync,lstatSync,realpathSync,readFileSync,writeFileSync,rmSync,existsSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,dirname,resolve,basename} from 'node:path';
import {fileURLToPath} from 'node:url';
import {spawn,spawnSync} from 'node:child_process';
import {once} from 'node:events';
import {createInterface} from 'node:readline';
import http from 'node:http';
import {createHash,randomBytes} from 'node:crypto';
import {start} from '../services/host/server.mjs';
import {createDisposableNativeModelQAController} from '../services/host/native_model_qa_controller_fixture.mjs';
import {makeNativeModelQAProof} from '../services/host/native_model_qa_admin.mjs';
import {verifyJournalProof} from '../services/host/lifecycle.mjs';
import {signedFixture} from '../tests/native_model_signed_stub_fixture.mjs';
import {createNativeModelLaunchManifest} from '../services/host/native_model_launch_manifest.mjs';
const source=resolve(dirname(fileURLToPath(import.meta.url)),'..');
const sha=b=>createHash('sha256').update(b).digest('hex'),id=()=>randomBytes(32).toString('hex');
const exactCommit=s=>typeof s==='string'&&/^[a-f0-9]{40}$/.test(s)&&s.length===40;
const deny=code=>{throw Error(code);};
const hex=x=>typeof x==='string'&&x.length===64&&/^[0-9a-f]{64}$/.test(x);
const uuid=x=>typeof x==='string'&&x.length===36&&/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(x);
export function ownDirectory(path,prefix){
  const s=lstatSync(path);
  if(realpathSync.native(path)!==path||!s.isDirectory()||s.isSymbolicLink()||s.uid!==process.getuid()||(s.mode&0o777)!==0o700||
    dirname(path)!=='/private/tmp'||!basename(path).startsWith(prefix)||basename(path).slice(prefix.length).length!==6||! /^[A-Za-z0-9]{6}$/.test(basename(path).slice(prefix.length)))deny('unsafe_owned_root');
  return Object.freeze({path,dev:s.dev,ino:s.ino});
}
function stillOwned(r){
  try{const s=lstatSync(r.path);return realpathSync.native(r.path)===r.path&&s.isDirectory()&&!s.isSymbolicLink()&&s.uid===process.getuid()&&(s.mode&0o777)===0o700&&s.dev===r.dev&&s.ino===r.ino;}catch{return false;}
}
export function removeOwned(r){if(!stillOwned(r))return false;rmSync(r.path,{recursive:true,force:false});return true;}
export function availabilityProfile({installation,identity,port,runtime,scope}){
  const checkedRoot=ownDirectory(runtime.path,'axis-native-qa-http-fixture-');
  if(checkedRoot.dev!==runtime.dev||checkedRoot.ino!==runtime.ino)deny('profile_root_identity');
  createNativeModelLaunchManifest(installation); // verifies exact fixed metadata/digest; caller verifies signed bytes.
  if(!scope||Object.keys(scope).sort().join(',')!==['journalId','runtimeId','instanceId','actorId','projectId','sessionId','requestId','approvalId','engineId','modelId','modelDigest','modelBytes','inputDigest','manifestDigest'].sort().join(',')||
    !['journalId','runtimeId','instanceId','requestId','approvalId','manifestDigest'].every(k=>hex(scope[k]))||!uuid(scope.projectId)||!uuid(scope.sessionId)||
    scope.engineId!=='llama-cpp-local'||scope.modelId!=='qwen2.5-coder:0.5b-instruct-q4_k_m'||scope.modelDigest!=='1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32'||scope.modelBytes!==491400064||scope.inputDigest!==sha(Buffer.from('Return only the integer: 17 + 25 = ?'))||
    runtime.path!==realpathSync.native(runtime.path)||!stillOwned(runtime)||scope.runtimeId!==identity.runtimeId||scope.instanceId!==identity.instanceId||
    scope.journalId!==identity.journalId||scope.manifestDigest!==installation.manifestDigest||scope.actorId!=='host-admin'||identity.port!==port||!Number.isSafeInteger(port)||port<1024||port>65535)deny('profile_scope');
  // Deliberately no token, no arbitrary endpoint/prompt/path argument.
  return {CFBundleIdentifier:'com.axis.local.nativeModelQAClient',CFBundleName:'Axis Availability QA',
    CFBundleDisplayName:'Axis Availability QA',AxisNativeModelQATestEnabled:true,AxisNativeModelQATestMode:'availability-only',
    AxisNativeModelQATestManifest:{root:installation.root,bundleId:installation.bundleId,manifestDigest:installation.manifestDigest,files:installation.files},
    AxisNativeModelQATestScope:scope,AxisNativeModelQATestPort:port,AxisNativeModelQATestRuntimeRoot:runtime.path};
}
// Direct fixed literal localhost only. Do not use proxy-aware fetch or
// environment PAC; no redirect. Token only in same-process synthetic POST.
function fixtureHTTP(port,path,body=null,token=null,journal=null){
  return new Promise((resolve,reject)=>{
    if(!Number.isSafeInteger(port)||port<1024||port>65535||
       !( /^\/api\/host\/identity\?challenge=[0-9a-f]{64}$/.test(path)||/^\/api\/host\/native-model-qa\/(status|prepare|start|ticket|cancel)$/.test(path)))return reject(Error('fixture_route'));
    const payload=body===null?null:Buffer.from(JSON.stringify(body),'utf8');
    if(payload&&(!token||!hex(journal)||payload.length>4096))return reject(Error('fixture_payload'));
    const req=http.request({host:'127.0.0.1',port,path,method:payload?'POST':'GET',agent:false,
      headers:payload?{'authorization':'Bearer '+token,'x-axis-journal-id':journal,'content-type':'application/json','content-length':payload.length,'connection':'close'}:{connection:'close'}},res=>{
      let size=0;const chunks=[];
      if(res.statusCode!==200){res.destroy();reject(Error('fixture_route_refused'));return;}
      res.on('data',part=>{size+=part.length;if(size>8192){res.destroy();reject(Error('fixture_response_bound'));return;}chunks.push(part);});
      res.on('error',reject);
      res.on('end',()=>{try{resolve(JSON.parse(Buffer.concat(chunks).toString('utf8')));}catch{reject(Error('fixture_response'));}});
    });
    req.setTimeout(10000,()=>req.destroy(Error('fixture_timeout')));req.on('error',reject);req.end(payload??undefined);
  });
}
const entitlements={'com.apple.security.app-sandbox':true,'com.apple.security.files.user-selected.read-only':true,'com.apple.security.network.client':true};
const exactEnt=e=>e&&Object.keys(e).length===3&&Object.keys(entitlements).every(k=>e[k]===true);
function command(exe,args,{cwd=source,timeout=15000,input}={}){
  const r=spawnSync(exe,args,{cwd,encoding:'utf8',timeout,maxBuffer:65536,input,stdio:['pipe','pipe','pipe']});
  if(r.status!==0||r.error||r.signal)deny('staged_command_failed');
  return r.stdout;
}
// Bootstrap uses BSD mktemp's literal dot prefix and passes its exact inode.
// Only a verified root can be cleaned up; a substituted or foreign path is kept.
export function stagePreflight(sourcePath,commit,bootstrapIdentity,argumentCount=4,tempPath=tmpdir()){
  const stagePath=dirname(sourcePath);
  const stage=ownDirectory(stagePath,'axis-native-client-qa-stage.');
  if(typeof bootstrapIdentity!=='string'||bootstrapIdentity!==`${stage.dev}:${stage.ino}`)deny('unsafe_bootstrap_identity');
  try{
    if(argumentCount!==4||!exactCommit(commit)||tempPath!=='/private/tmp')deny('bad_invocation');
    const marker=lstatSync(join(stagePath,'.stage-commit'));
    if(!marker.isFile()||marker.isSymbolicLink()||marker.uid!==process.getuid()||(marker.mode&0o777)!==0o600||marker.nlink!==1||marker.size!==41||
      realpathSync.native(sourcePath)!==sourcePath||basename(sourcePath)!=='source'||readFileSync(join(stagePath,'.stage-commit'),'utf8')!==commit+'\n')deny('unreviewed_archive');
    const sourceStat=lstatSync(sourcePath);
    if(!sourceStat.isDirectory()||sourceStat.isSymbolicLink()||sourceStat.uid!==process.getuid()||(sourceStat.mode&0o777)!==0o700)deny('unsafe_archive');
    return {stage,sourceStat};
  }catch(error){
    // No process, app, or host can have been started at this point.
    try{if(!removeOwned(stage))console.error('Owned preflight cleanup uncertain; preserved');}catch{console.error('Owned preflight cleanup uncertain; preserved');}
    throw error;
  }
}
async function main(){
  const commit=process.argv[2],stagePath=dirname(source),owned=[];
  const {stage,sourceStat}=stagePreflight(source,commit,process.argv[3],process.argv.length);
  let host=null,hostDone=null,built=false,stopping=false,buildChild=null,buildDone=null,buildUncertain=false;
  let deadline,timer,rl;
  function sourceCurrent(){
    try{const s=lstatSync(source);return stillOwned(stage)&&realpathSync.native(source)===source&&s.isDirectory()&&!s.isSymbolicLink()&&s.dev===sourceStat.dev&&s.ino===sourceStat.ino;}catch{return false;}
  }
  async function cleanup(){
    if(stopping)return;stopping=true;clearTimeout(timer);rl?.close();
    if(buildChild){buildUncertain=true;try{buildChild.kill('SIGTERM');await Promise.race([buildDone,new Promise(r=>setTimeout(r,5000))]);}catch{}}
    let drained=true;
    if(host){try{host.server.close();await Promise.race([hostDone,new Promise((_,j)=>setTimeout(()=>j(Error()),5000))]);}catch{drained=false;}}
    process.stdin.destroy();
    // Never remove runtime/artifacts while owner shutdown or child build
    // is uncertain. No process enumeration, app quit, or global cleanup.
    if(drained&&!buildUncertain){
      for(const r of owned.reverse())try{if(!removeOwned(r))console.error('Owned fixture cleanup uncertain; preserved');}catch{console.error('Owned fixture cleanup uncertain; preserved');}
      if(built&&sourceCurrent()){
        // Keep signed staged candidate, never delete an app that may have
        // been manually inspected/opened after explicit user approval.
        rmSync(source,{recursive:true,force:false});
        writeFileSync(join(stagePath,'EXPIRED.txt'),'Temporary host closed. This signed QA artifact cannot authorize a new runtime.\n',{mode:0o600});
      }else if(!built&&sourceCurrent())removeOwned(stage);
    }else console.error('Cleanup uncertain; private artifacts preserved; no other process touched.');
  }
  async function build(exe,args,cwd){
    if(stopping||Date.now()>=deadline)deny('stage_deadline');
    buildChild=spawn(exe,args,{cwd,env:{...process.env,CI:'true',FLUTTER_SUPPRESS_ANALYTICS:'true'},stdio:['ignore','ignore','ignore']});
    const child=buildChild;
    buildDone=new Promise(r=>{child.once('error',()=>r(false));child.once('close',code=>r(code===0));});
    const ok=await buildDone;buildChild=null;buildDone=null;
    if(!ok||stopping)deny('offline_build_failed');
  }
  process.once('SIGINT',()=>void cleanup());process.once('SIGTERM',()=>void cleanup());
  try{
    deadline=Date.now()+10*60*1000;timer=setTimeout(()=>void cleanup(),10*60*1000);
    // Exact local cached SDK/artifacts; no download/upgrade or pub network.
    const flutter='/opt/homebrew/share/flutter/bin/flutter',sdk='/opt/homebrew/share/flutter/bin/cache/artifacts/engine/darwin-x64-release';
    if(realpathSync.native('/opt/homebrew/bin/flutter')!==realpathSync.native(flutter)||!existsSync(join(sdk,'FlutterMacOS.xcframework'))||!existsSync(join(sdk,'gen_snapshot_arm64')))deny('offline_release_sdk_unavailable');
    const client=join(source,'apps/axis_client'),lock=join(client,'pubspec.lock'),lockHash=sha(readFileSync(lock));
    await build(flutter,['--no-version-check','pub','get','--offline'],client);
    if(sha(readFileSync(lock))!==lockHash)deny('dependency_lock_changed');
    // Dedicated alternate entrypoint. No normal AxisApp or auto-host.
    await build(flutter,['--no-version-check','build','macos','--release','--no-pub','--target','lib/native_qa_availability_harness.dart'],client);
    const generated=join(client,'build/macos/Build/Products/Release/Axis.app');
    if(!existsSync(generated)||!sourceCurrent()||stopping)deny('staged_build_missing');
    const app=join(stagePath,'AxisAvailabilityQA.app');
    command('/usr/bin/ditto',[generated,app]);
    if(existsSync(join(app,'Contents/Helpers/AxisHost.app')))deny('unexpected_host_helper');
    const plist=join(app,'Contents/Info.plist');
    // Build a signed INERT stub only, not the actual model helper.
    const installation=signedFixture({after(){}},{onRoot:path=>owned.push(ownDirectory(path,'axis-local-model-qa.'))});
    createNativeModelLaunchManifest(installation).verify();
    const runtime=ownDirectory(mkdtempSync('/private/tmp/axis-native-qa-http-fixture-'),'axis-native-qa-http-fixture-');owned.push(runtime);
    const approvals=new Set();
    const controller=createDisposableNativeModelQAController({fixtureOnly:true,installation,runtimeDir:runtime.path,approved:b=>approvals.has(JSON.stringify(b))});
    host=start({runtimeDir:runtime.path,port:0,nativeModelController:controller,localModelInventoryAdmin:null});
    hostDone=new Promise(r=>host.server.once('axis-closed',r));await once(host.server,'axis-ready');
    if(stopping)deny('stage_cancelled');
    host.server.on('error',()=>void cleanup());
    const port=host.server.address().port;
    // Synthetic token never logged, embedded, passed to child argv or Dart.
    const token=readFileSync(join(runtime.path,'admin-token'),'utf8').trim(),challenge=id();
    const identity=await fixtureHTTP(port,'/api/host/identity?challenge='+challenge);
    if(!verifyJournalProof(token,port,challenge,identity))deny('fixture_identity');
    const actor=host.store.auth(token),projectId=host.store.workbench.createProject(actor,{requestId:id(),name:'Availability-only QA fixture'}).projectId;
    const sessionId=host.store.workbench.createSession(actor,projectId,{requestId:id(),title:'Availability-only synthetic session'}).sessionId;
    function scope(){return {journalId:identity.journalId,runtimeId:identity.runtimeId,instanceId:identity.instanceId,actorId:'host-admin',projectId,sessionId,requestId:id(),approvalId:id(),
      engineId:'llama-cpp-local',modelId:'qwen2.5-coder:0.5b-instruct-q4_k_m',modelDigest:'1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32',
      modelBytes:491400064,inputDigest:sha(Buffer.from('Return only the integer: 17 + 25 = ?')),manifestDigest:installation.manifestDigest};}
    const primary=scope(),smoke=scope();approvals.add(JSON.stringify(smoke));
    async function action(s,name){
      if(stopping||Date.now()>=deadline||!sourceCurrent())deny('stage_cancelled');
      const params=Object.fromEntries(['actorId','projectId','sessionId','requestId','approvalId','manifestDigest'].map(k=>[k,s[k]]));if(name!=='status')params.confirm=true;
      const proof=makeNativeModelQAProof(token,identity,name,params);
      return await fixtureHTTP(port,'/api/host/native-model-qa/'+name,proof,token,identity.journalId);
    }
    if((await action(smoke,'prepare')).receipt.technical!=='prepared'||(await action(smoke,'start')).receipt.technical!=='dispatch_committed')deny('fixture_claim');
    const ticket=await action(smoke,'ticket'),guard=join(stagePath,'pure-ticket-abi');
    command('/usr/bin/clang',[join(source,'tests/native-model-ticket-abi-test.c'),'-framework','CoreFoundation','-framework','Security','-o',guard]);
    if(ticket.ticket?.args?.length!==6)deny('fixture_ticket');command(guard,ticket.ticket.args);
    if((await action(smoke,'cancel')).receipt.technical!=='unknown'||(await action(primary,'status')).receipt.technical!=='not_recorded')deny('fixture_unknown');
    if(stopping||Date.now()>=deadline||!sourceCurrent())deny('stage_cancelled');
    approvals.clear(); // NEVER approve the availability-only primary for dispatch.
    const profile=availabilityProfile({installation,identity,port,runtime,scope:primary});
    // Edit only generated staged plist; never modify production Info.plist.
    const profilePath=join(stagePath,'profile.json');writeFileSync(profilePath,JSON.stringify(profile),{mode:0o600});
    command('/usr/bin/python3',['-c','import plistlib,json,sys; p=sys.argv[1]; d=plistlib.load(open(p,"rb")); d.update(json.load(open(sys.argv[2]))); plistlib.dump(d,open(p,"wb"))',plist,profilePath]);
    const ent=join(stagePath,'qa-entitlements.json'),entPlist=join(stagePath,'qa-entitlements.plist');
    writeFileSync(ent,JSON.stringify(entitlements),{mode:0o600});command('/usr/bin/plutil',['-convert','xml1','-o',entPlist,ent]);
    const prior=JSON.parse(command('/usr/bin/plutil',['-convert','json','-o','-','-'],{input:command('/usr/bin/codesign',['-d','--entitlements',':-',app])}));
    if(!Object.keys(entitlements).every(k=>prior[k]===true))deny('qa_entitlements_not_subset');
    command('/usr/bin/codesign',['--force','--sign','-','--identifier','com.axis.local.nativeModelQAClient','--entitlements',entPlist,app]);
    command('/usr/bin/codesign',['--verify','--deep','--strict',app]);
    const actual=command('/usr/bin/codesign',['-d','--entitlements',':-',app]);
    const actualJson=command('/usr/bin/plutil',['-convert','json','-o','-','-'],{input:actual});
    if(!exactEnt(JSON.parse(actualJson)))deny('qa_entitlements_mismatch');
    if(stopping||Date.now()>=deadline||!sourceCurrent())deny('stage_cancelled');
    built=true;clearTimeout(timer);deadline=Date.now()+5*60*1000;
    timer=setTimeout(()=>void cleanup(),5*60*1000);
    writeFileSync(join(stagePath,'STAGED.txt'),['Reviewed commit: '+commit,'Availability-only; no model/host launch from client.','Expires: '+new Date(deadline).toISOString(),'App: '+app,'Synthetic token FILE ONLY: '+join(runtime.path,'admin-token'),'Fixture smoke claim cancelled unknown; primary not recorded.'].join('\n')+'\n',{mode:0o600});
    console.log('STAGED_ONLY; no app opened, no picker, no model. App: '+app);
    console.log('Dedicated synthetic token file (not value): '+join(runtime.path,'admin-token'));
    console.log('Temporary host expires '+new Date(deadline).toISOString()+'. Enter stop or Ctrl-C to close. No automatic launch.');
    rl=createInterface({input:process.stdin});rl.on('line',line=>{if(line==='stop')void cleanup();});rl.on('close',()=>void cleanup());
  }catch(e){console.error('Availability-only staging refused or incomplete: '+(e?.message==='offline_build_failed'?'offline build failed':'verification failed'));await cleanup();process.exitCode=1;}
}
if(process.argv[1]&&resolve(process.argv[1])===fileURLToPath(import.meta.url)){
  try{await main();}catch{console.error('Availability-only staging refused before build/host: preflight verification failed');process.exitCode=1;}
}
