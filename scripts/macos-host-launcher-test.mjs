// Isolated real Mac launcher test: separate bundle identity, random loopback
// port, disposable runtime. Never opens, migrates or stops the user's runtime.
import fs from 'node:fs';
import path from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { execFileSync } from 'node:child_process';
import { createServer } from 'node:net';
import { once } from 'node:events';
import { setTimeout as sleep } from 'node:timers/promises';
import assert from 'node:assert/strict';
import { status,stop } from '../services/host/host-manager.mjs';
const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
const dir=fs.mkdtempSync(path.join(tmpdir(),'axis-host-launcher-qa-'));
const app=path.join(dir,'Axis Lifecycle QA.app'),runtimeDir=path.join(dir,'runtime');
const source=path.join(root,'apps/axis_client/build/macos/Build/Products/Debug/Axis.app');
const bundleId='com.axis.local.hostLifecycleQA';
const socket=createServer();socket.listen(0,'127.0.0.1');await once(socket,'listening');
const port=socket.address().port;await new Promise(resolve=>socket.close(resolve));
const opts={runtimeDir,port};let verifiedInstance=null;
const run=(cmd,args,options={})=>execFileSync(cmd,args,{cwd:root,encoding:'utf8',stdio:['ignore','pipe','pipe'],...options});
const swift=path.join(dir,'qa-app.swift');
fs.writeFileSync(swift,`import AppKit
let id = CommandLine.arguments[1]
let url = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
let op = CommandLine.arguments[3]
let apps = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { $0.bundleURL?.standardizedFileURL == url && !$0.isTerminated }
if op == "quit" { for app in apps { _ = app.terminate() } }
print(apps.count)`);
function count(op='count'){return Number(run('/usr/bin/xcrun',['swift',swift,bundleId,app,op]).trim());}
async function waitFor(fn,what,timeout=10000){
  const deadline=Date.now()+timeout;
  while(Date.now()<deadline){const value=await fn();if(value)return value;await sleep(250);}
  throw Error('Timed out: '+what);
}
async function openApp(){
  try{run('/usr/bin/open',['-g','-a',app]);}catch{console.log('open reported nonzero; requiring actual QA app and host proof');}
  await waitFor(()=>count()>0,'QA GUI running');
  return waitFor(async()=>{const s=await status(opts);return s.state==='ready'?s:null;},'real host proof after GUI launch',16000);
}
try{
  assert.equal(fs.existsSync(source),true,'build Mac debug first');
  run('/usr/bin/ditto',[source,app]);
  run('/usr/libexec/PlistBuddy',['-c','Set :CFBundleIdentifier '+bundleId,path.join(app,'Contents/Info.plist')]);
  run('/usr/libexec/PlistBuddy',['-c','Set :CFBundleName Axis Lifecycle QA',path.join(app,'Contents/Info.plist')]);
  run(path.join(root,'scripts/package-host-helper.sh'),[app,runtimeDir,String(port),'com.axis.local.hostHelperQA']);
  assert.equal((await status(opts)).state,'stopped');assert.equal(fs.existsSync(runtimeDir),false);
  const first=await openApp();verifiedInstance=first.instanceId;
  console.log('Actual sandboxed QA GUI launch started verified local host: PASS');
  count('quit');
  await waitFor(()=>count()===0,'QA GUI closed normally');
  const still=await status(opts);assert.equal(still.state,'ready');assert.equal(still.instanceId,verifiedInstance);
  console.log('Closing QA GUI leaves the exact verified background host running: PASS');
  const second=await openApp();assert.equal(second.instanceId,verifiedInstance);
  console.log('Reopening QA GUI reuses same host instance; no duplicate: PASS');
  count('quit');await waitFor(()=>count()===0,'QA GUI closed');
  const stopped=await stop({...opts,instanceId:verifiedInstance});assert.equal(stopped.state,'stopped');
  console.log('Explicit signed stop shuts down only exact verified QA instance: PASS');
}finally{
  try{count('quit');await waitFor(()=>count()===0,'QA GUI cleanup',5000);}catch{}
  try{const s=await status(opts);if(s.state==='ready')await stop({...opts,instanceId:s.instanceId});}catch{}
  // Cleanup is limited to this test-generated directory.
  fs.rmSync(dir,{recursive:true,force:true});
}
