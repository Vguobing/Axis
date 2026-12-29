import { mkdtempSync,rmSync,cpSync,readFileSync,writeFileSync,mkdirSync,existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join,dirname,resolve,basename } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { spawn } from 'node:child_process';
import assert from 'node:assert/strict';
import { AxisStore } from '../services/host/store.mjs';
import { createServer } from '../services/host/server.mjs';
const root=resolve(dirname(fileURLToPath(import.meta.url)),'..'),device=process.env.AXIS_SIMULATOR_ID;
if(!device)throw Error('Set AXIS_SIMULATOR_ID to an available booted iPhone simulator UUID');
const dir=mkdtempSync(join(tmpdir(),'axis-workbench-qa-')),app=join(dir,'axis_client');
const skip=new Set(['build','.dart_tool','.git','Pods','ephemeral','.idea','.DS_Store','.flutter-plugins','.flutter-plugins-dependencies','Generated.xcconfig','flutter_export_environment.sh','xcuserdata']);
const token=randomBytes(32).toString('base64url'),store=new AxisStore(join(dir,'test.sqlite'),token),server=createServer(store),admin=store.auth(token);
const sid=store.snapshot(admin).workbench.selectedSessionId;
const flutter=process.env.FLUTTER_BIN||'flutter';
const env={...process.env,CI:'true',FLUTTER_SUPPRESS_ANALYTICS:'true'};
const teardownFailures=[];
const visualDir=process.env.AXIS_QA_VISUAL_DIR ? resolve(process.env.AXIS_QA_VISUAL_DIR) : null;
if(visualDir)mkdirSync(visualDir,{recursive:true});
async function run(cmd,args,{phaseName=null}={}){
  const child=spawn(cmd,args,{cwd:app,env,stdio:['ignore','pipe','pipe']});
  let transcript='';
  let outLine='',errLine='';
  const sink=(chunk,stderr)=>{
    let line=(stderr?errLine:outLine)+chunk.toString();
    const segments=line.split('\n'); line=segments.pop();
    for(const segment of segments){
      transcript+=segment+'\n';
      if(!segment.includes('QA_RENDER_CAPTURE_DATA:'))(stderr?process.stderr:process.stdout).write(segment+'\n');
    }
    if(stderr)errLine=line;else outLine=line;
  };
  child.stdout.on('data',chunk=>sink(chunk,false));
  child.stderr.on('data',chunk=>sink(chunk,true));
  const [code]=await once(child,'close');
  for(const [line,stderr] of [[outLine,false],[errLine,true]]){
    transcript+=line+'\n';
    if(line&&!line.includes('QA_RENDER_CAPTURE_DATA:'))(stderr?process.stderr:process.stdout).write(line+'\n');
  }
  if(code===0)return transcript;
  // The UI asserts before cleanup. Native AX may attach late and cause the Flutter
  // framework handle-count check to fail independently. Never report that run green:
  // continue other device phases ONLY to collect actual business/UI + DB evidence;
  // retain teardown failure and return nonzero at the end for reproducible QA.
  if(phaseName&&transcript.includes('QA_VISIBLE_ASSERTIONS_PASS: '+phaseName)
       &&(transcript.includes('A SemanticsHandle was active at the end of the test.')||transcript.includes('did not complete [E]'))
       &&!transcript.includes('RenderFlex overflowed')&&!transcript.includes('TestFailure was thrown')
       &&!transcript.includes('Expected native UI state not reached')){
    teardownFailures.push(phaseName);
    console.log('QA_POST_ASSERTION_TEARDOWN_FAIL: '+phaseName+'; UI assertions reached before the teardown failure; proceeding to independent host check (not a green test).');
    return transcript;
  }
  throw Error(cmd+' exit '+code);
}
async function phase(name,deviceId,credential){
  const transcript=await run(flutter,['--no-version-check','test','integration_test/workbench_native_test.dart','-d',deviceId,'--no-pub','--reporter','expanded',
    '--dart-define=AXIS_TEST_URL=http://127.0.0.1:'+server.address().port,
    '--dart-define=AXIS_TEST_PHASE='+name,'--dart-define=AXIS_TEST_CREDENTIAL='+credential,...(visualDir?['--dart-define=AXIS_QA_SCREENSHOT_DIR='+visualDir]:[])],{phaseName:name});
  if(visualDir){
    const expected=name==='mac'?['mac-workbench','mac-resized','mac-focus','mac-settings']:name==='ios'?['ios-chat','ios-approval']:[];
    for(const capture of expected){
      const file='axis-qa-'+capture+'.png';
      let bytes;
      if(name==='ios'){
        const chunks=new Map();let count=null;
        for(const line of transcript.split(/\r?\n/)){
          const prefix='QA_RENDER_CAPTURE_DATA: '+capture+'|';
          if(!line.includes(prefix))continue;
          const [index,total,data]=line.split(prefix).at(-1).trim().split('|');
          const i=Number(index),n=Number(total);
          if(!Number.isInteger(i)||!Number.isInteger(n)||n<1||n>8000||i<0||i>=n||data.length>1536||!/^[A-Za-z0-9+/=]+$/.test(data))throw Error('Invalid QA screenshot chunk');
          if(count!==null&&count!==n)throw Error('Conflicting screenshot chunk count');
          count=n;chunks.set(i,data);
        }
        if(count===null||chunks.size!==count)throw Error('Incomplete native QA rendered screenshot: '+capture);
        bytes=Buffer.from(Array.from({length:count},(_,i)=>chunks.get(i)).join(''),'base64');
      }else{
        const marker=transcript.split(/\r?\n/).find(line=>line.includes('QA_RENDER_CAPTURE_PATH: '+capture+'|'));
        if(!marker)throw Error('Missing native QA rendered screenshot: '+capture);
        const source=marker.split('QA_RENDER_CAPTURE_PATH: '+capture+'|').at(-1).trim();
        if(basename(source)!==file || !source.startsWith('/') || !existsSync(source))throw Error('Invalid QA capture location');
        bytes=readFileSync(source);
      }
      if(!bytes.subarray(0,8).equals(Buffer.from([137,80,78,71,13,10,26,10])))throw Error('Invalid capture PNG');
      writeFileSync(join(visualDir,file),bytes);
      console.log('QA_RENDER_CAPTURE_EXPORTED: '+capture);
    }
  }
}
const state=()=>store.snapshot(admin,sid).workbench;
try{
  // Build a disposable QA copy with distinct bundle IDs. Do not replace the user's running M1 app.
  cpSync(join(root,'apps/axis_client'),app,{recursive:true,filter:p=>!skip.has(basename(p))});
  const mac=join(app,'macos/Runner/Configs/AppInfo.xcconfig');
  writeFileSync(mac,readFileSync(mac,'utf8').replace(/^PRODUCT_NAME\s*=.*$/m,'PRODUCT_NAME = Axis Workbench QA').replace(/^PRODUCT_BUNDLE_IDENTIFIER\s*=.*$/m,'PRODUCT_BUNDLE_IDENTIFIER = com.axis.local.workbenchQA'));
  const ios=join(app,'ios/Runner.xcodeproj/project.pbxproj');
  writeFileSync(ios,readFileSync(ios,'utf8').replaceAll('com.axis.local.axisClient','com.axis.local.workbenchQA'));
  await run(flutter,['--no-version-check','pub','get','--offline']);
  server.listen(0,'127.0.0.1');await once(server,'listening');
  await phase('mac','macos',token);
  let w=state();assert.ok(w.messages.some(m=>m.body==='Mac 同步验证消息'));assert.equal(w.actions.filter(a=>a.status==='pending').length,1);
  console.log('QA Mac client persisted message and pending approval: PASS');
  const {code}=store.pairCode(admin);
  await phase('ios',device,code);
  w=state();assert.ok(w.messages.some(m=>m.body==='iPhone 模拟器同步验证消息'));assert.equal(w.actions.length,1);assert.equal(w.actions[0].status,'succeeded');assert.equal(w.actions[0].effectCount,1);
  console.log('QA iPhone simulator saw Mac message, sent message and approved same action: PASS');
  await phase('mac_verify','macos',token);
  w=state();assert.equal(w.actions[0].effectCount,1);assert.equal(w.modelCalls,0);
  console.log('QA Mac re-open sees iPhone message and same approval count: PASS, modelCalls=0');
  if(teardownFailures.length){
    console.error('BUSINESS_FLOW_PASS / TEST_TEARDOWN_FAIL: '+teardownFailures.join(', '));
    process.exitCode=2;
  }else console.log('ALL_NATIVE_DEVICE_PHASES_PASS');
}catch(error){
  // This store contains only synthetic data. On failure distinguish whether
  // a requested write reached the authoritative test host from a view problem.
  const w=state();
  console.error('QA_HOST_ON_FAILURE '+JSON.stringify({
    macMessage:w.messages.some(m=>m.body==='Mac 同步验证消息'),
    phoneMessage:w.messages.some(m=>m.body==='iPhone 模拟器同步验证消息'),
    actionCount:w.actions.length, effectCounts:w.actions.map(a=>a.effectCount)
  }));
  throw error;
}finally{
  if(server.listening)await new Promise(resolve=>server.close(resolve));
  store.close();rmSync(dir,{recursive:true,force:true});
}
