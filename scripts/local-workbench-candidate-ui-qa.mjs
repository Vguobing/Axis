// Authorized manual QA only. The candidate runs a separately verified private
// LSUIElement test application, never Axis.app. No account, real user journal,
// cloud fallback, or existing daemon. Token is ephemeral and never printed.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import {createHash} from 'node:crypto';
import {spawn,execFileSync} from 'node:child_process';
import {setTimeout as delay} from 'node:timers/promises';
import {openLocalWorkbenchCandidateHost} from '../services/host/local_workbench_candidate_host.mjs';
const [flag,modelFile,app,inputBundle,executableSha,...extra]=process.argv.slice(2);
assert(flag==='--actual-local-only'&&modelFile&&app&&inputBundle&&/^[a-f0-9]{64}$/.test(executableSha??'')&&extra.length===0,'explicit actual local QA scope required');
assert(/^org\.axis\.(synthetictest|privateqa)\.[a-zA-Z0-9.-]+$/.test(inputBundle),'private test bundle required');
const resolved=fs.realpathSync(app),temp=fs.realpathSync(os.tmpdir()),temp2=fs.realpathSync('/tmp');
assert(resolved.endsWith('.app')&&(resolved.startsWith(temp+path.sep)||resolved.startsWith(temp2+path.sep))&&path.basename(resolved)!=='Axis.app','only owned temporary bundle');
const info=path.join(resolved,'Contents','Info.plist'),plist=key=>execFileSync('/usr/libexec/PlistBuddy',['-c','Print :'+key,info],{encoding:'utf8'}).trim();
assert.equal(plist('CFBundleIdentifier'),inputBundle);assert.equal(plist('LSUIElement'),'true');
const exeName=plist('CFBundleExecutable');assert(/^[a-zA-Z0-9_-]+$/.test(exeName));
const exe=path.join(resolved,'Contents','MacOS',exeName);
assert.equal(fs.realpathSync(exe),exe);assert.equal(createHash('sha256').update(fs.readFileSync(exe)).digest('hex'),executableSha);
execFileSync('/usr/bin/codesign',['--verify','--deep','--strict',resolved],{stdio:'ignore'});
const entitlements=execFileSync('/usr/bin/codesign',['-d','--entitlements',':-',resolved],{stdio:['ignore','pipe','ignore']});
const parsed=JSON.parse(execFileSync('/usr/bin/plutil',['-convert','json','-o','-','--','-'],{input:entitlements,encoding:'utf8'}));
assert.deepEqual(parsed,{'com.apple.security.app-sandbox':true,'com.apple.security.network.client':true},'only app sandbox and client entitlement');
const qa=fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(),'axis-workbench-real-ui-qa-')));fs.chmodSync(qa,0o700);
const log=path.join(qa,'native.log');
let host,child,terminal;
const sleep=ms=>delay(ms,undefined,{ref:false});
try{
  host=await openLocalWorkbenchCandidateHost({modelFile});
  const initial=host.snapshotForQa().workbench;
  assert.equal(initial.localCandidate.state,'ready');assert.equal(initial.messages.length,0);
  console.log('CANDIDATE_REAL_UI_READY');
  const fd=fs.openSync(log,'wx',0o600);
  try{
    child=spawn(exe,[],{cwd:qa,env:{PATH:'/usr/bin:/bin',LANG:'en_US.UTF-8',HOME:os.homedir(),TMPDIR:qa,
      AXIS_WORKBENCH_CANDIDATE_ORIGIN:host.origin,AXIS_WORKBENCH_CANDIDATE_TOKEN:host.token,AXIS_WORKBENCH_CANDIDATE_JOURNAL_ID:host.journalId},stdio:['ignore',fd,fd]});
    terminal=new Promise(resolve=>{child.once('error',()=>resolve({code:null,signal:null}));child.once('close',(code,signal)=>resolve({code,signal}));});
  }finally{fs.closeSync(fd);}
  let result=await Promise.race([terminal,sleep(210000).then(()=>null)]);
  if(!result){child.kill('SIGTERM');result=await Promise.race([terminal,sleep(3000).then(()=>null)]);if(!result){child.kill('SIGKILL');await terminal;}}
  console.log('NATIVE_UI_EXIT',JSON.stringify(result));
  // Only bounded QA phase logs; no raw env/auth or native diagnostics in chat.
  const evidence=fs.readFileSync(log,'utf8').split('\n').filter(s=>s.startsWith('REAL_CANDIDATE_UI ')).slice(-48);
  for(const line of evidence)console.log(line);
  let before=host.snapshotForQa();
  if(before.workbench.localCandidate.state==='pending'){
    const end=Date.now()+125000;while(Date.now()<end&&before.workbench.localCandidate.state==='pending'){await sleep(1000);before=host.snapshotForQa();}
  }
  if(before.workbench.localCandidate.state!=='pending'){
    const after=await host.reopenForQa();
    const same=JSON.stringify(before.workbench.messages)===JSON.stringify(after.workbench.messages)&&JSON.stringify(before.workbench.localCandidate.provenance)===JSON.stringify(after.workbench.localCandidate.provenance);
    const w=after.workbench;
    console.log('JOURNAL_AUDIT',JSON.stringify({persisted:same,state:w.localCandidate.state,modelCalls:w.modelCalls,
      users:w.messages.filter(m=>m.role==='user').length,assistants:w.messages.filter(m=>m.role==='assistant').length,
      dispatches:after.events.filter(e=>e.kind==='candidate_dispatch_committed').length,completions:after.events.filter(e=>e.kind==='candidate_local_reply_completed').length,
      outputTokens:w.localCandidate.provenance.map(p=>p.generatedTokens),sources:w.localCandidate.provenance.map(p=>p.source)}));
    if(!same||w.modelCalls!==2||result?.code!==0)process.exitCode=2;
  }else{console.log('JOURNAL_AUDIT pending; no resubmit');process.exitCode=2;}
  console.log('QA_LOG_RETAINED',log);
}catch(e){console.error('CANDIDATE_REAL_UI_QA_FAILED_NO_RETRY',e?.name??'Error');process.exitCode=2;}
finally{if(child&&child.exitCode===null&&child.signalCode===null){child.kill('SIGTERM');await terminal;}if(host){await host.close();console.log('OWNED_CANDIDATE_CLOSED');}}
