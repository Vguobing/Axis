// Manual QA only: starts five temporary local listeners, proves each is live,
// prints the exact user-approved app launch command; never launches the app.
// Explicitly invoke after user approval. No real model, public network, or
// existing service. Stops on "done", "stop", Ctrl+C, new traffic or deadline.
import { createServer,createConnection } from 'node:net';
import { createSocket } from 'node:dgram';
import { once } from 'node:events';
import { spawnSync } from 'node:child_process';
import { mkdtempSync,rmSync } from 'node:fs';
import { join } from 'node:path';
import { createInterface } from 'node:readline';

const app=process.argv[2];
if(process.argv.length!==3||typeof app!=='string'||
 !/^(?:\/private\/tmp\/axis-offline-app-qa\.[A-Za-z0-9]{6}\/AxisOfflineHelperQA\.app|\/private\/tmp\/axis-local-model-qa\.[A-Za-z0-9]{6}\/AxisLocalModelQA\.app)$/.test(app))
  throw Error('Supply only the dedicated disposable QA app path from build script');
const verified=spawnSync('/usr/bin/codesign',['--verify','--strict','--deep',app],{stdio:'ignore'});
if(verified.status!==0)throw Error('QA app signature verification failed');
const root=mkdtempSync('/private/tmp/axis-offline-probe.'),socketPath=join(root,'proxy.sock');
const listeners=[];let armed=false,unexpected=false,stopping=false,timer,rl;
async function stop(reason,exitCode){
  if(stopping)return;stopping=true;clearTimeout(timer);rl?.close();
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
  armed=true;
  console.log('FIVE RECEIVERS READY (positive baseline 1 each). NO APP LAUNCHED.');
  console.log('After explicit approval, manually launch this dedicated QA app only:');
  console.log(['/usr/bin/open','-n',app,'--args',tcp4.port,tcp6.port,udp4.port,udp6.port,socketPath].join(' '));
  console.log('Click the Run button once. Read the five OS denial statuses. Type done ONLY after visual confirmation, or stop/Ctrl+C to cancel. Deadline: 120s.');
  rl=createInterface({input:process.stdin,output:process.stdout,terminal:process.stdin.isTTY===true});
  rl.on('line',line=>{
    if(line==='done'){
      if(!unexpected&&listeners.every(x=>x.hits()===1))void stop('RECEIVER_ONLY_PASS: zero additional traffic; combine with visible app runtime evidence; no inference performed',0);
      else void stop('RECEIVER_FAIL: additional traffic observed',1);
    }else if(line==='stop')void stop('RECEIVER_CANCELLED: no runtime isolation acceptance',1);
  });
  rl.on('close',()=>{if(!stopping)void stop('RECEIVER_CANCELLED: input closed without confirmation',1);});
  process.once('SIGINT',()=>void stop('RECEIVER_CANCELLED: interrupted',1));
  process.once('SIGTERM',()=>void stop('RECEIVER_CANCELLED: terminated',1));
  timer=setTimeout(()=>void stop('RECEIVER_TIMEOUT: no runtime isolation acceptance',1),120000);
}catch(error){await stop('RECEIVER_SETUP_FAILED: no runtime isolation acceptance',1);}
