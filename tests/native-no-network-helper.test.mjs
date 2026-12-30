// The script compiles/signs a unique disposable probe and invokes this file.
// Do not run an existing binary or fallback to unsigned test processes.
import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer,createConnection } from 'node:net';
import { createSocket } from 'node:dgram';
import { once } from 'node:events';
import { spawn } from 'node:child_process';
import { openSync,closeSync,writeFileSync,readFileSync,readdirSync } from 'node:fs';
import { join } from 'node:path';

const root=process.env.AXIS_OFFLINE_PROBE_ROOT;
const mode=process.env.AXIS_OFFLINE_PROBE_MODE;


async function tcp(host){
  let hits=0;const sockets=new Set();
  const server=createServer(socket=>{hits++;sockets.add(socket);socket.once('close',()=>sockets.delete(socket));socket.end();});
  server.listen({host,port:0,ipv6Only:host==='::1'});await once(server,'listening');
  return {port:server.address().port,hits:()=>hits,close:()=>new Promise(resolve=>{for(const s of sockets)s.destroy();server.close(resolve);})};
}
async function unix(path){
  let hits=0;const server=createServer(socket=>{hits++;socket.end();});
  server.listen(path);await once(server,'listening');
  return {hits:()=>hits,close:()=>new Promise(resolve=>server.close(resolve))};
}
async function udp(type,host){
  let hits=0;const server=createSocket(type);server.on('message',()=>hits++);
  server.bind(0,host);await once(server,'listening');
  return {port:server.address().port,hits:()=>hits,close:()=>new Promise(resolve=>server.close(resolve))};
}
async function confirmTcp(options){
  const socket=createConnection(options);await once(socket,'connect');await once(socket,'close');
}
async function confirmUdp(type,host,port){
  const socket=createSocket(type);
  try{await new Promise((resolve,reject)=>socket.send(Buffer.from('fixture baseline'),port,host,e=>e?reject(e):resolve()));}
  finally{socket.close();}
}
function delay(){return new Promise(r=>setTimeout(r,100));}

async function run(args,fd,{input='AXIS_SYNTHETIC_PROMPT_V1\n',fixtureProxy=false}={}){
  // Inherit no credentials, pass-through environment or existing connection.
  // FD3 is the only additional descriptor; immutable synthetic file read-only.
  // Explicit additional sandbox is a different build and launch route.
  // Never call the probe directly if this mode was selected.
  const executable=mode==='additional-seatbelt'?'/usr/bin/sandbox-exec':join(root,'probe');
  const argv=mode==='additional-seatbelt'?['-f',join(root,'probe.sb'),
    '-D','PROBE='+join(root,'probe'),'-D','FIXTURE='+join(root,'synthetic-model.txt'),
    '-D','ROOT='+root,join(root,'probe'),...args]:args;
  const child=spawn(executable,argv,{cwd:root,
    env:{PATH:'/usr/bin:/bin',HOME:root,TMPDIR:root,...(fixtureProxy?{HTTPS_PROXY:'http://127.0.0.1:9'}:{})},
    stdio:['pipe','pipe','pipe',fd]});
  let output='',errors='',limit=false,timedOut=false;
  const append=(stream,key)=>stream.on('data',chunk=>{
    if(chunk.length+(key==='stdout'?output.length:errors.length)>4096){limit=true;child.kill('SIGKILL');return;}
    if(key==='stdout')output+=chunk.toString('utf8');else errors+=chunk.toString('utf8');
  });
  append(child.stdout,'stdout');append(child.stderr,'stderr');
  child.stdin.on('error',()=>{});child.stdin.end(input);
  const deadline=setTimeout(()=>{timedOut=true;child.kill('SIGKILL');},7000);
  try{
    const [code,signal]=await once(child,'close');
    return {code,signal,output,errors,limit,timedOut};
  }finally{clearTimeout(deadline);}
}

test('explicit isolated native probe denies actual local TCP/UDP IPv4/IPv6 and Unix proxy while accepting only synthetic read-only input',{timeout:20000,skip:!root?'Explicit signed sandbox gate: run scripts/native-no-network-helper-test.sh':false},async t=>{
  assert.match(root,/^\/private\/tmp\/axis-offline-probe\.[A-Za-z0-9]{6}$/);
  assert.ok(['app-sandbox','additional-seatbelt'].includes(mode));
  if(mode==='app-sandbox')assert.deepEqual(JSON.parse(readFileSync(join(root,'effective.json'),'utf8')),{'com.apple.security.app-sandbox':true});
  const path=join(root,'proxy.sock'),listeners=[];
  t.after(()=>Promise.all(listeners.map(x=>x.close())));
  // Positive baseline proves these are live controlled test receivers, not
  // merely closed ports or absent listeners yielding ECONNREFUSED.
  const tcp4=await tcp('127.0.0.1');listeners.push(tcp4);
  const tcp6=await tcp('::1');listeners.push(tcp6);
  const udp4=await udp('udp4','127.0.0.1');listeners.push(udp4);
  const udp6=await udp('udp6','::1');listeners.push(udp6);
  const proxy=await unix(path);listeners.push(proxy);
  await confirmTcp({host:'127.0.0.1',port:tcp4.port});
  await confirmTcp({host:'::1',port:tcp6.port});
  await confirmUdp('udp4','127.0.0.1',udp4.port);
  await confirmUdp('udp6','::1',udp6.port);
  await confirmTcp({path});
  await delay();
  assert.deepEqual(listeners.map(x=>x.hits()),[1,1,1,1,1]);
  const model=join(root,'synthetic-model.txt'),original='AXIS_SYNTHETIC_MODEL_V1\n';
  writeFileSync(model,original,{mode:0o400,flag:'wx'});
  writeFileSync(join(root,'denied-sentinel.txt'),'AXIS_DENIAL_SENTINEL',{mode:0o400,flag:'wx'});
  const args=[tcp4.port,tcp6.port,udp4.port,udp6.port,path].map(String);
  async function fixture(options){
    const fd=openSync(model,'r');
    try{return await run(args,fd,options);}finally{closeSync(fd);}
  }
  const result=await fixture();
  await delay();
  // Any allowed socket, failed signing/launch, or ineffective sandbox is a
  // hard failure. Never convert an ordinary failed connect into proof.
  assert.deepEqual(listeners.map(x=>x.hits()),[1,1,1,1,1],
    'One of the controlled network/IPC receivers got unsolicited probe data');
  assert.deepEqual(result,{code:0,signal:null,output:mode==='additional-seatbelt'?'AXIS_ADDITIONAL_SEATBELT_PROBE_PASS\n':'AXIS_NO_NETWORK_HELPER_PROBE_PASS\n',errors:'AXIS_SANDBOX_PROBE_ENTERED\n',limit:false,timedOut:false});
  for(const options of [{input:'AXIS_SYNTHETIC_PROMPT_V1\nx'},{input:''},{fixtureProxy:true}]){
    const denied=await fixture(options);assert.equal(denied.code,1);assert.equal(denied.output,'');
    assert.match(denied.errors,/^AXIS_SANDBOX_PROBE_ENTERED\nAXIS_SANDBOX_PROBE_DENIED:(stdin_bytes|proxy_environment)\n$/);
  }
  await delay();
  assert.deepEqual(listeners.map(x=>x.hits()),[1,1,1,1,1]);
  assert.equal(readFileSync(model,'utf8'),original);
  assert.ok(readdirSync(root).includes('synthetic-model.txt'));
});
