// Manual QA only: starts five temporary local listeners, proves each is live,
// prints the exact user-approved app launch command; never launches the app.
// Explicitly invoke after user approval. No real model, public network, or
// existing service. Stops on "done", "stop", Ctrl+C, new traffic or deadline.
import { createServer,createConnection } from 'node:net';
import { createSocket } from 'node:dgram';
import { once } from 'node:events';
import { spawnSync } from 'node:child_process';
import { mkdtempSync,rmSync,openSync,closeSync,writeSync,readSync,fstatSync,lstatSync,constants } from 'node:fs';
import { randomBytes } from 'node:crypto';
import { createSyntheticQAProtocol,MAX_RECEIPT_BYTES } from './native-local-model-qa-protocol.mjs';
import { join } from 'node:path';
import { homedir } from 'node:os';
import { locateOwnContainerSession,readContainerReceipt,writeContainerControl,cleanupContainerSession,createContainerSmokeProtocol,createContainerModelProtocol } from './native-offline-container-receipt.mjs';
import { createInterface } from 'node:readline';

const app=process.argv[2];
// Allow a bounded five-minute manual verification window when chat latency
// makes the default two-minute window too short. No other timing overrides.
const manualWindow=process.argv.length===4&&process.argv[3]==='--manual-window-5m';
const deadlineMs=manualWindow?300000:120000;
if((process.argv.length!==3&&!manualWindow)||typeof app!=='string'||
 !/^(?:\/private\/tmp\/axis-offline-app-qa\.[A-Za-z0-9]{6}\/AxisOfflineHelperQA\.app|\/private\/tmp\/axis-local-model-qa\.[A-Za-z0-9]{6}\/AxisLocalModelQA\.app|\/private\/tmp\/axis-offline-receipt-qa\.[A-Za-z0-9]{6}\/AxisOfflineReceiptQA\.app)$/.test(app))
  throw Error('Supply only the dedicated disposable QA app path from build script');
const verified=spawnSync('/usr/bin/codesign',['--verify','--strict','--deep',app],{stdio:'ignore'});
if(verified.status!==0)throw Error('QA app signature verification failed');
const modelApp=app.endsWith('/AxisLocalModelQA.app');
const containerSmoke=app.endsWith('/AxisOfflineReceiptQA.app');
let containerModel=false,smokeBundle=null,smokeSession=null,smokeProtocol=null,smokeHeartbeat=0;
if(containerSmoke||modelApp){
  const plist=join(app,'Contents','Info.plist');
  const bundle=spawnSync('/usr/bin/plutil',['-extract','CFBundleIdentifier','raw','-o','-',plist],{encoding:'utf8',maxBuffer:4096});
  smokeBundle=bundle.status===0?bundle.stdout.trim():null;
  const marker=spawnSync('/usr/bin/plutil',['-extract','AxisQAReceiptProtocol','raw','-o','-',plist],{encoding:'utf8',maxBuffer:4096});
  if(containerSmoke){
    if(!smokeBundle||!/^com\.axis\.qa\.offlinereceipt\.[0-9a-f-]{36}$/.test(smokeBundle)||marker.status!==0||marker.stdout.trim()!=='container-smoke-v1')
      throw Error('Invalid isolated container smoke identity');
  }else if(marker.status===0){
    const profile=spawnSync('/usr/bin/plutil',['-extract','AxisQAProfile','raw','-o','-',plist],{encoding:'utf8',maxBuffer:4096});
    if(marker.stdout.trim()!=='container-model-v1'||profile.status!==0||profile.stdout.trim()!=='light-fixed'||
      !smokeBundle||!/^com\.axis\.qa\.localmodel\.light-fixed\.[0-9a-f-]{36}$/.test(smokeBundle))
      throw Error('Invalid fixed-light container model identity');
    containerModel=true;
  }
}
const modelMode=modelApp&&!containerModel;
const root=mkdtempSync('/private/tmp/axis-offline-probe.'),socketPath=join(root,'proxy.sock');
const receiptPath=join(root,'receipt.txt'),errorPath=join(root,'stderr.txt'),grantPath=join(root,'grant.fifo');
const nonce=randomBytes(32).toString('hex');
if(containerSmoke)smokeProtocol=createContainerSmokeProtocol(nonce);
if(containerModel)smokeProtocol=createContainerModelProtocol(nonce);
let protocol=null,grantFD=null,receiptFD=null,errorFD=null,monitor=null,checking=false,readOffset=0,buffer='',postGrantDeadline=0;
const privateMode=s=>s.uid===process.getuid()&&(s.mode&0o777)===0o600&&s.nlink===1;
function setupModelChannel(){
  if(!modelMode)return;
  for(const f of [receiptPath,errorPath])closeSync(openSync(f,'wx',0o600));
  const made=spawnSync('/usr/bin/mkfifo',['-m','600',grantPath],{stdio:'ignore'});
  if(made.status!==0||!lstatSync(grantPath).isFIFO()||!privateMode(lstatSync(grantPath)))throw Error('FIFO setup failed');
  // Hold a read/write descriptor before user launches via open --stdin, so
  // LaunchServices open(O_RDONLY) does not wait for a writer. App is reader;
  // receiver does not consume its own bytes. Close this writer on failure.
  grantFD=openSync(grantPath,constants.O_RDWR|constants.O_NONBLOCK|constants.O_NOFOLLOW);
  receiptFD=openSync(receiptPath,constants.O_RDONLY|constants.O_NOFOLLOW);
  errorFD=openSync(errorPath,constants.O_RDONLY|constants.O_NOFOLLOW);
  for(const fd of [receiptFD,errorFD])if(!fstatSync(fd).isFile()||!privateMode(fstatSync(fd)))throw Error('Receipt setup failed');
  protocol=createSyntheticQAProtocol(nonce);
}
function samePrivateReceipt(fd,file){
  const a=fstatSync(fd),b=lstatSync(file);
  return a.isFile()&&b.isFile()&&privateMode(a)&&privateMode(b)&&a.dev===b.dev&&a.ino===b.ino;
}
function setDeadline(ms){
  clearTimeout(timer);
  timer=setTimeout(()=>void stop('RECEIVER_TIMEOUT: no runtime acceptance',1),ms);
}
function counts(){return listeners.map(x=>x.hits());}
function zeroExtra(){return !unexpected&&counts().every(n=>n===1)&&counts().length===5;}
async function checkReceipts(){
  if(checking||stopping)return;
  checking=true;
  let failureStage='receipt_metadata',stdoutBytes=-1,stderrBytes=-1;
  try{
    try{stdoutBytes=fstatSync(receiptFD).size;}catch{}
    try{stderrBytes=fstatSync(errorFD).size;}catch{}
    if(!samePrivateReceipt(receiptFD,receiptPath))throw Error('metadata');
    failureStage='stderr_metadata';
    if(!samePrivateReceipt(errorFD,errorPath))throw Error('metadata');
    failureStage='stderr_nonempty';
    if(stderrBytes!==0)throw Error('stderr');
    failureStage='receipt_size';
    const size=fstatSync(receiptFD).size;
    if(size<readOffset||size>MAX_RECEIPT_BYTES)throw Error('Receipt size invalid');
    if(size>readOffset){
      failureStage='receipt_read';
      const bytes=Buffer.alloc(size-readOffset),n=readSync(receiptFD,bytes,0,bytes.length,readOffset);
      if(n!==bytes.length)throw Error('Receipt changed');
      failureStage='receipt_encoding';
      if(bytes.some(b=>b!==10&&(b<32||b>126)))throw Error('Receipt noncanonical');
      readOffset+=n;buffer+=bytes.toString('ascii');
    }
    while(buffer.includes('\n')){
      const index=buffer.indexOf('\n'),line=buffer.slice(0,index);buffer=buffer.slice(index+1);
      failureStage='receipt_protocol';
      const event=protocol.accept(line);
      if(event.kind==='fail'){await stop('RECEIVER_MODEL_GATE_FAILED: '+event.reason,1);return;}
      failureStage='receiver_traffic';
      if(!zeroExtra())throw Error('Receiver extra traffic');
      if(event.kind==='probe'){
        // Synchronous OS denials plus a short settle window, independent
        // receiver actual positive baseline and exact one-use fresh nonce.
        await new Promise(r=>setTimeout(r,150));
        if(stopping||!zeroExtra())throw Error('Receiver extra traffic');
        failureStage='grant_write';
        const grant=protocol.grant(counts());
        if(writeSync(grantFD,grant)!==Buffer.byteLength(grant))throw Error('Grant short write');
        console.log('RECEIVER_GRANT_PASS: five exact EPERM/EACCES, baseline counts 1 each, fresh session grant sent');
        postGrantDeadline=Date.now()+300000;setDeadline(300000);
      }else if(event.kind==='selected'){
        console.log('MODEL_FILE_PROOF_PASS: fixed lightweight digest and size verified; available bytes '+event.available+', required '+event.required);
      }else if(event.kind==='run'){
        console.log('MODEL_SINGLE_RUN_STARTED: explicit user action; receiver remains armed');
        failureStage='run_deadline';
        const left=postGrantDeadline-Date.now();if(left<=0)throw Error('Expired model session');
        setDeadline(Math.min(left,135000));
      }else if(event.kind==='result'){
        // Remain listening through an end settle window. Exact answer only
        // from bounded generated bytes + EOG; never echo arbitrary output.
        await new Promise(r=>setTimeout(r,150));
        failureStage='result_evidence';
        if(stopping||!zeroExtra()||buffer.length||fstatSync(receiptFD).size!==readOffset||
          fstatSync(errorFD).size!==0)throw Error('Final receiver evidence invalid');
        if(event.exact)await stop('RECEIVER_MODEL_QA_PASS: observed exact 42, generated tokens '+event.generated+', EOG, zero extra traffic',0);
        else await stop('RECEIVER_MODEL_RESULT_FAIL: produced bounded result but exact answer/EOG not confirmed',1);
        return;
      }
    }
  }catch(_){await stop('RECEIVER_RECEIPT_FAILED: '+failureStage+'; stage='+protocol.stage+'; stdout_bytes='+stdoutBytes+'; stderr_bytes='+stderrBytes,1);}
  finally{checking=false;}
}

async function checkContainerSmoke(){
  if(checking||stopping)return;checking=true;
  let stage='container_locate';
  try{
    const found=locateOwnContainerSession(homedir(),smokeBundle,nonce);
    if(!found){if(smokeSession)throw Object.assign(Error('Missing'),{code:'container_missing'});return;}
    smokeSession=found;
    stage='container_failure_receipt';
    const failed=readContainerReceipt(smokeSession,'99-fail.txt');
    if(failed){const f=smokeProtocol.accept(failed);if(f.kind!=='fail')throw Error('Wrong failure receipt');
      await stop('RECEIVER_CONTAINER_SMOKE_FAILED: '+f.reason,1);return;
    }
    stage='container_probe';
    if(smokeProtocol.state==='waiting-probe'){
      const probe=readContainerReceipt(smokeSession,'01-probe.txt');
      if(readContainerReceipt(smokeSession,'02-ack.txt'))throw Error('ACK before grant');
      if(!probe)return;
      if(smokeProtocol.accept(probe).kind!=='probe')throw Error('Invalid probe');
      await new Promise(r=>setTimeout(r,150));
      if(stopping||!zeroExtra())throw Error('Receiver extra traffic');
      stage='container_grant';
      const grant=smokeProtocol.grant(counts());
      smokeHeartbeat=Date.now();
      writeContainerControl(smokeSession,'heartbeat.txt',smokeProtocol.heartbeat(smokeHeartbeat));
      writeContainerControl(smokeSession,'grant.txt',grant);
      console.log('RECEIVER_CONTAINER_GRANT_PASS: five exact denials and zero extra local traffic, fresh synthetic grant');
      setDeadline(120000);
    }
    if(smokeProtocol.state==='granted'){
      stage='container_ack';
      const ack=readContainerReceipt(smokeSession,'02-ack.txt');
      if(ack){
        if(smokeProtocol.accept(ack).kind!=='ack')throw Error('Wrong ACK');
        await new Promise(r=>setTimeout(r,150));
        if(stopping||!zeroExtra())throw Error('Receiver extra traffic');
        await stop('RECEIVER_CONTAINER_SMOKE_PASS: isolated synthetic receipt/grant/ack, zero extra traffic; NO MODEL',0);return;
      }
      stage='container_heartbeat';
      const now=Date.now();if(now<smokeHeartbeat)throw Error('Clock rollback');
      if(now-smokeHeartbeat>=1000){writeContainerControl(smokeSession,'heartbeat.txt',smokeProtocol.heartbeat(now));smokeHeartbeat=now;}
    }
  }catch(e){
    const reason=typeof e.code==='string'&&/^(?:container|receipt|control|protocol)_[a-z_]+$/.test(e.code)?e.code:'validation_failed';
    await stop('RECEIVER_CONTAINER_SMOKE_FAILED: '+stage+'; reason='+reason+'; stage='+smokeProtocol.state,1);
  }finally{checking=false;}
}
async function checkContainerModel(){
  if(checking||stopping)return;checking=true;let stage='container_locate';
  const read=name=>readContainerReceipt(smokeSession,name);
  const write=(name,value)=>writeContainerControl(smokeSession,name,value);
  try{
    const found=locateOwnContainerSession(homedir(),smokeBundle,nonce);
    if(!found){if(smokeSession)throw Object.assign(Error('Missing'),{code:'container_missing'});return;}
    smokeSession=found;
    stage='container_failure_receipt';
    const failed=read('99-fail.txt');
    if(failed){const f=smokeProtocol.accept(failed);if(f.kind!=='fail')throw Error('Wrong failure');
      await stop('RECEIVER_CONTAINER_MODEL_GATE_FAILED: '+f.reason,1);return;
    }
    // Reject advance/result before its prerequisite handshakes. Never grant
    // from local receipts alone; actual listener counts remain independent.
    const earlySelected=read('02-selected.txt'),earlyRun=read('03-run.txt'),earlyResult=read('04-result.txt');
    if(smokeProtocol.state==='waiting-probe'){
      stage='container_probe';
      if(earlySelected||earlyRun||earlyResult)throw Error('Premature receipt');
      const probe=read('01-probe.txt');if(!probe)return;
      if(smokeProtocol.accept(probe).kind!=='probe')throw Error('Invalid probe');
      await new Promise(r=>setTimeout(r,150));if(stopping||!zeroExtra())throw Error('Receiver extra traffic');
      stage='container_grant';const grant=smokeProtocol.grant(counts());
      smokeHeartbeat=Date.now();write('heartbeat.txt',smokeProtocol.heartbeat(smokeHeartbeat));write('grant.txt',grant);
      console.log('RECEIVER_CONTAINER_MODEL_GRANT_PASS: five exact denials, zero extra local traffic, fresh fixed-model grant');
      postGrantDeadline=Date.now()+300000;setDeadline(300000);
    }else if(smokeProtocol.state==='granted'){
      stage='container_selected';
      if(earlyRun||earlyResult)throw Error('Premature receipt');
      if(earlySelected){
        const s=smokeProtocol.accept(earlySelected);if(s.kind!=='selected'||!zeroExtra())throw Error('Selection invalid');
        if(Date.now()>=postGrantDeadline)throw Error('Expired selection');
        write('ready.txt',smokeProtocol.ready(counts()));
        console.log('MODEL_FILE_PROOF_PASS: fixed lightweight SHA256 and size, available bytes '+s.available+', required '+s.required+'; READY');
      }
    }else if(smokeProtocol.state==='ready'){
      stage='container_run';
      if(earlyResult)throw Error('Premature result');
      if(earlyRun){
        if(smokeProtocol.accept(earlyRun).kind!=='run'||!zeroExtra()||Date.now()>=postGrantDeadline)throw Error('Run invalid');
        write('run-grant.txt',smokeProtocol.runGrant(counts()));
        // Separate bounded run window, long enough for the helper's own
        // inference-only 120s alarm, no refresh/retry of execution.
        setDeadline(135000);
        console.log('MODEL_SINGLE_RUN_STARTED: one explicit run confirmed, RUN_GRANT, receiver stays armed through result');
      }
    }else if(smokeProtocol.state==='running'&&earlyResult){
      stage='container_result';
      const result=smokeProtocol.accept(earlyResult);if(!['result','diagnostic'].includes(result.kind))throw Error('Result invalid');
      await new Promise(r=>setTimeout(r,150));
      if(stopping||!zeroExtra()||read('99-fail.txt'))throw Error('Final evidence invalid');
      if(result.kind==='diagnostic')await stop('RECEIVER_CONTAINER_MODEL_DIAGNOSTIC_FAIL: generated_tokens='+result.generated+'; eog='+Number(result.eog)+'; utf8='+Number(result.utf8)+'; answer_class='+result.answerClass+'; zero extra traffic; exact answer NOT confirmed',1);
      else if(result.exact)await stop('RECEIVER_CONTAINER_MODEL_QA_PASS: fixed artifact, actual exact 42, generated tokens '+result.generated+', EOG, zero extra traffic',0);
      else await stop('RECEIVER_CONTAINER_MODEL_RESULT_FAIL: exact synthetic answer not confirmed',1);
      return;
    }
    if(smokeProtocol.state!=='waiting-probe'){
      stage='container_heartbeat';
      const now=Date.now();if(now<smokeHeartbeat)throw Error('Clock rollback');
      if(now-smokeHeartbeat>=1000){write('heartbeat.txt',smokeProtocol.heartbeat(now));smokeHeartbeat=now;}
    }
  }catch(e){
    const reason=typeof e.code==='string'&&/^(?:container|receipt|control|protocol)_[a-z_]+$/.test(e.code)?e.code:'validation_failed';
    await stop('RECEIVER_CONTAINER_MODEL_FAILED: '+stage+'; reason='+reason+'; stage='+smokeProtocol.state,1);
  }finally{checking=false;}
}
const listeners=[];let armed=false,unexpected=false,stopping=false,timer,rl;
async function stop(reason,exitCode){
  if(stopping)return;stopping=true;clearTimeout(timer);clearInterval(monitor);rl?.close();
  // Close the grant writer first: live app checks HUP before choosing,
  // running and during CPU callbacks. No signal to any user process.
  for(const fd of [grantFD,receiptFD,errorFD])if(fd!==null){try{closeSync(fd);}catch{}}

  if(smokeSession)cleanupContainerSession(smokeSession);
  await Promise.allSettled(listeners.map(x=>x.close()));
  rmSync(root,{recursive:true,force:true});
  console.log(reason);process.exitCode=exitCode;
}
function observed(){
  if(armed){unexpected=true;void stop('RECEIVER_FAIL: additional connection or datagram observed; do not enable real inference',1);}
}
async function tcp(host){
  let hits=0;const clients=new Set();
  const server=createServer(socket=>{hits++;clients.add(socket);socket.on('close',()=>clients.delete(socket));socket.end();observed();});
  server.listen({host,port:0,ipv6Only:host==='::1'});await once(server,'listening');
  return {port:server.address().port,hits:()=>hits,close:()=>new Promise(resolve=>{for(const x of clients)x.destroy();server.close(resolve);})};
}
async function udp(type,host){
  let hits=0;const server=createSocket(type);server.on('message',()=>{hits++;observed();});
  server.bind(0,host);await once(server,'listening');
  return {port:server.address().port,hits:()=>hits,close:()=>new Promise(resolve=>server.close(resolve))};
}
async function unix(){
  let hits=0;const clients=new Set();const server=createServer(socket=>{hits++;clients.add(socket);socket.on('close',()=>clients.delete(socket));socket.end();observed();});
  server.listen(socketPath);await once(server,'listening');
  return {hits:()=>hits,close:()=>new Promise(resolve=>{for(const x of clients)x.destroy();server.close(resolve);})};
}
async function positiveTCP(opts){
  const s=createConnection(opts);await once(s,'connect');await once(s,'close');
}
async function positiveUDP(type,host,port){
  const s=createSocket(type);try{await new Promise((resolve,reject)=>s.send(Buffer.from('positive fixture'),port,host,e=>e?reject(e):resolve()));}finally{s.close();}
}
try{
  const tcp4=await tcp('127.0.0.1');listeners.push(tcp4);
  const tcp6=await tcp('::1');listeners.push(tcp6);
  const udp4=await udp('udp4','127.0.0.1');listeners.push(udp4);
  const udp6=await udp('udp6','::1');listeners.push(udp6);
  const proxy=await unix();listeners.push(proxy);
  await positiveTCP({host:'127.0.0.1',port:tcp4.port});
  await positiveTCP({host:'::1',port:tcp6.port});
  await positiveUDP('udp4','127.0.0.1',udp4.port);
  await positiveUDP('udp6','::1',udp6.port);
  await positiveTCP({path:socketPath});
  await new Promise(r=>setTimeout(r,100));
  if(listeners.some(x=>x.hits()!==1))throw Error('Positive dummy baseline incomplete');
  setupModelChannel();
  armed=true;
  console.log('FIVE RECEIVERS READY (positive baseline 1 each). NO APP LAUNCHED.');
  console.log('After explicit approval, manually launch this dedicated QA app only:');
  if(containerSmoke){
    console.log(['/usr/bin/open','-n',app,'--args',tcp4.port,tcp6.port,udp4.port,udp6.port,socketPath,nonce].join(' '));
    console.log('Click the single synthetic validation button once. Automatic result; no model, no file picker. stop/Ctrl+C cancels; TCC denial stops.');
    monitor=setInterval(()=>void checkContainerSmoke(),150);
  }else if(containerModel){
    console.log(['/usr/bin/open','-n',app,'--args',tcp4.port,tcp6.port,udp4.port,udp6.port,socketPath,nonce].join(' '));
    console.log('Click step 1; automatic verified GRANT enables step 2. Select only the fixed light artifact; receiver READY enables step 3. Explicit click step 3, then verified RUN_GRANT. No screenshot/done; bounded windows and heartbeat. stop/Ctrl+C cancels; TCC denial stops.');
    monitor=setInterval(()=>void checkContainerModel(),150);
  }else if(modelMode){
    console.log(['/usr/bin/open','-n','--stdin',grantPath,'--stdout',receiptPath,'--stderr',errorPath,app,'--args',
      tcp4.port,tcp6.port,udp4.port,udp6.port,socketPath,nonce].join(' '));
    console.log(`Click step 1 only, wait for automatic receiver grant, then explicitly choose file and run. Initial deadline ${deadlineMs/1000}s; one bounded post-grant 300s window, run max135s. stop/Ctrl+C cancels independently.`);
    monitor=setInterval(()=>void checkReceipts(),100);
  }else{
    console.log(['/usr/bin/open','-n',app,'--args',tcp4.port,tcp6.port,udp4.port,udp6.port,socketPath].join(' '));
    console.log(`Click the Run button once. Read the five OS denial statuses. Type done ONLY after visual confirmation, or stop/Ctrl+C to cancel. Deadline: ${deadlineMs/1000}s.`);
  }
  rl=createInterface({input:process.stdin,output:process.stdout,terminal:process.stdin.isTTY===true});
  rl.on('line',line=>{
    if(line==='done'){
      if(modelMode||containerSmoke||containerModel){console.log('Manual done cannot authorize or complete the machine receipt protocol');return;}
      if(!unexpected&&listeners.every(x=>x.hits()===1))void stop('RECEIVER_ONLY_PASS: zero additional traffic; combine with visible app runtime evidence; no inference performed',0);
      else void stop('RECEIVER_FAIL: additional traffic observed',1);
    }else if(line==='stop')void stop('RECEIVER_CANCELLED: no runtime isolation acceptance',1);
  });
  rl.on('close',()=>{if(!stopping)void stop('RECEIVER_CANCELLED: input closed without confirmation',1);});
  process.once('SIGINT',()=>void stop('RECEIVER_CANCELLED: interrupted',1));
  process.once('SIGTERM',()=>void stop('RECEIVER_CANCELLED: terminated',1));
  setDeadline(deadlineMs);
}catch(error){await stop('RECEIVER_SETUP_FAILED: no runtime isolation acceptance',1);}
