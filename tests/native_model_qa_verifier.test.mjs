// Actual disposable managed host + native direct socket HMAC/status proof.
// Synthetic credential is never printed. Signed stub is never launched.
import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,readFileSync,rmSync,realpathSync,renameSync,symlinkSync,unlinkSync,linkSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomBytes,createHash,createHmac} from 'node:crypto';
import {spawn} from 'node:child_process';
import {once} from 'node:events';
import {createServer as tcpServer} from 'node:net';
import {createServer as httpServer} from 'node:http';
import {start} from '../services/host/server.mjs';
import {makeNativeModelQAProof} from '../services/host/native_model_qa_admin.mjs';
import {createDisposableNativeModelQAController} from '../services/host/native_model_qa_controller_fixture.mjs';
import {signedFixture,command} from './native_model_signed_stub_fixture.mjs';
const id=()=>randomBytes(32).toString('hex');
const mac=(key,text)=>createHmac('sha256',key).update(text).digest('hex');
const caps={ok:true,protocol:1,mode:'local-demo-marker',host:'127.0.0.1',capabilities:['host-proof-v1','journal-proof-v1','native-model-qa-v1']};
async function fixture(t){
  const installation=signedFixture(t),root=mkdtempSync(join(tmpdir(),'axis-native-qa-http-fixture-'));
  let permit=null;
  const controller=createDisposableNativeModelQAController({fixtureOnly:true,installation,runtimeDir:root,approved:b=>permit===JSON.stringify(b)});
  const host=start({runtimeDir:root,port:0,nativeModelController:controller});await once(host.server,'axis-ready');
  const done=once(host.server,'axis-closed');
  t.after(async()=>{host.server.close();await done;rmSync(root,{recursive:true,force:true});});
  const token=readFileSync(join(root,'admin-token'),'utf8').trim(),port=host.server.address().port,base='http://127.0.0.1:'+port;
  const identity=await(await fetch(base+'/api/host/identity?challenge='+id())).json();
  const actor=host.store.auth(token),projectId=host.store.workbench.createProject(actor,{requestId:id(),name:'Synthetic native verifier'}).projectId;
  const sessionId=host.store.workbench.createSession(actor,projectId,{requestId:id(),title:'Synthetic verifier session'}).sessionId;
  const p={actorId:'host-admin',projectId,sessionId,requestId:id(),approvalId:id(),manifestDigest:installation.manifestDigest};
  const scope={journalId:identity.journalId,runtimeId:identity.runtimeId,instanceId:identity.instanceId,actorId:p.actorId,projectId,sessionId,requestId:p.requestId,approvalId:p.approvalId,
    engineId:'llama-cpp-local',modelId:'qwen2.5-coder:0.5b-instruct-q4_k_m',modelDigest:'1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32',
    modelBytes:491400064,inputDigest:createHash('sha256').update('Return only the integer: 17 + 25 = ?').digest('hex'),manifestDigest:p.manifestDigest};
  permit=JSON.stringify(scope);
  const binary=join(installation.root,'verifier-unit-test');
  command('/usr/bin/xcrun',['swiftc','-parse-as-library','-warnings-as-errors','-D','AXIS_NATIVE_QA_CHANNEL_TEST',
    'apps/axis_client/macos/Runner/AxisNativeModelQALauncher.swift','apps/axis_client/macos/Runner/AxisNativeModelQAChannel.swift',
    'apps/axis_client/macos/Runner/AxisNativeModelQAVerifier.swift','tests/native-model-qa-verifier-test.swift','-o',binary]);
  async function verify(mode,portOverride=port,scopeOverride=scope){
    const child=spawn(binary,[realpathSync.native(root),mode],{stdio:['pipe','pipe','pipe'],env:{PATH:'/usr/bin:/bin',TMPDIR:tmpdir(),HTTPS_PROXY:'http://127.0.0.1:1',HTTP_PROXY:'http://127.0.0.1:1'}});
    let output='',err='';
    child.stdout.on('data',b=>{if(output.length<1024)output+=b.toString();});
    child.stderr.on('data',b=>{if(err.length<2048)err+=b.toString();});
    child.stdin.end(JSON.stringify({scope:scopeOverride,port:portOverride}));
    const stop=setTimeout(()=>child.kill('SIGKILL'),12000);
    try{const [code,signal]=await once(child,'close');assert.equal(code,0,'native synthetic verifier failed '+mode+': '+String(signal)+' '+err.split('\n')[0]);assert.match(output,/PASS .*NO MODEL\/APP/);}
    finally{clearTimeout(stop);}
  }
  async function action(a){const proof=makeNativeModelQAProof(token,identity,a,{...p,confirm:true});
    const r=await fetch(base+'/api/host/native-model-qa/'+a,{method:'POST',headers:{'authorization':'Bearer '+token,'x-axis-journal-id':identity.journalId,'content-type':'application/json'},body:JSON.stringify(proof)});
    assert.equal(r.status,200);return await r.json();}
  return {scope,token,verify,action,root,port:identity.port};
}
test('native verifier anonymous proof then exact same-connection status against actual disposable managed host, launch only after claim', {skip:process.platform!=='darwin'},async t=>{
  const f=await fixture(t);
  await f.verify('availability');
  await f.action('prepare');await f.action('start');await f.action('ticket');
  await f.verify('launch');
  await f.action('cancel');await f.verify('denied');
});
function response(body,{duplicate=false,location=false,status='200 OK',connection='keep-alive'}={}){
  const data=JSON.stringify(body);return 'HTTP/1.1 '+status+'\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: '+Buffer.byteLength(data)+'\r\n'+(duplicate?'Content-Length: '+Buffer.byteLength(data)+'\r\n':'')+(location?'Location: http://127.0.0.1:1/\r\n':'')+'Connection: '+connection+'\r\n\r\n'+data;
}
test('native verifier rejects duplicate headers, redirect, oversized response, wrong HMAC, closed proof connection, timeout and cancellation; no bearer to unverified fake or reconnection', {skip:process.platform!=='darwin'},async t=>{
  const f=await fixture(t);
  for(const mode of ['duplicate','redirect','oversize','ambiguous-framing','bad-chunk','wrong-proof','stale-proof','closed-proof','dropped-proof','duplicate-proof','timeout','cancel']){
    let requests=0,auth=0,connections=0;const sockets=new Set();
    const listener=tcpServer(s=>{
      connections++;sockets.add(s);s.on('close',()=>sockets.delete(s));s.on('error',()=>{});
      let data='';s.on('data',b=>{
        data+=b.toString();const end=data.indexOf('\r\n\r\n');if(end<0)return;
        const req=data.slice(0,end);data=data.slice(end+4);requests++;if(/\r\nAuthorization:/i.test(req))auth++;
        if(mode==='timeout'||mode==='cancel')return;
        if(requests===1){
          if(mode==='duplicate'){s.end(response(caps,{duplicate:true}));return;}
          if(mode==='redirect'){s.end(response(caps,{location:true,status:'302 Found'}));return;}
          if(mode==='ambiguous-framing'){s.end('HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: 2\r\nTransfer-Encoding: chunked\r\nConnection: keep-alive\r\n\r\n2\r\n{}\r\n0\r\n\r\n');return;}
          if(mode==='bad-chunk'){s.end('HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nTransfer-Encoding: chunked\r\nConnection: keep-alive\r\n\r\n2;extension=x\r\n{}\r\n0\r\n\r\n');return;}
          if(mode==='oversize'){s.end('HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: 9000\r\nConnection: keep-alive\r\n\r\n'+'x'.repeat(9000));return;}
          s.write(response(caps));return;
        }
        if(req.startsWith('POST ')){assert.equal(mode,'dropped-proof');s.destroy();return;}
        const nonce=/challenge=([a-f0-9]{64})/.exec(req)?.[1];assert.ok(nonce);
        const runtime=f.scope.runtimeId,instance=f.scope.instanceId,journal=f.scope.journalId,port=listener.address().port;
        const proof=mode==='wrong-proof'?'0'.repeat(64):mac(f.token,['axis/host-proof/v1',runtime,instance,String(port),nonce].join('\n'));
        const body={runtimeId:runtime,instanceId:instance,port,nonce:mode==='stale-proof'?'0'.repeat(64):nonce,proof,journalId:journal,journalProof:mac(f.token,['axis/journal-proof/v1',runtime,instance,String(port),nonce,journal].join('\n'))};
        if(mode==='duplicate-proof'){
          const duplicate=JSON.stringify(body).replace('"proof":','"proof":"'+proof+'","proof":');
          s.end('HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: '+Buffer.byteLength(duplicate)+'\r\nConnection: keep-alive\r\n\r\n'+duplicate);return;
        }
        s.end(response(body,{connection:mode==='closed-proof'?'close':'keep-alive'}));
      });
    });
    listener.listen(0,'127.0.0.1');await once(listener,'listening');
    try{await f.verify(mode,listener.address().port);assert.ok(requests>=1);assert.equal(connections,1);
      // A peer that gave a valid proof could receive a final write before FIN
      // is observed; it already knows this synthetic credential. Never
      // reconnect; all malformed/unverified peers get zero bearer.
      if(mode==='dropped-proof')assert.ok(auth<=1);else assert.equal(auth,0);}
    finally{for(const s of sockets)s.destroy();await new Promise(r=>listener.close(r));}
  }
});

test('authenticated synthetic peer still cannot return mismatched status scope, terminal/quality metadata or arbitrary extra fields', {skip:process.platform!=='darwin'},async t=>{
  const f=await fixture(t);
  for(const variant of ['scope','quality','extra']){
    let connections=0,receivedStatus=0;
    const server=httpServer(async(req,res)=>{
      const port=server.address().port;
      function reply(body){const text=JSON.stringify(body);res.writeHead(200,{'content-type':'application/json; charset=utf-8','content-length':Buffer.byteLength(text)});res.end(text);}
      if(req.url==='/api/health'){assert.equal(req.headers.authorization,undefined);reply(caps);return;}
      if(req.url.startsWith('/api/host/identity?challenge=')){
        assert.equal(req.headers.authorization,undefined);
        const nonce=req.url.split('=')[1],runtime=f.scope.runtimeId,instance=f.scope.instanceId,journal=f.scope.journalId;
        reply({runtimeId:runtime,instanceId:instance,port,nonce,proof:mac(f.token,['axis/host-proof/v1',runtime,instance,String(port),nonce].join('\n')),journalId:journal,
          journalProof:mac(f.token,['axis/journal-proof/v1',runtime,instance,String(port),nonce,journal].join('\n'))});return;
      }
      assert.equal(req.url,'/api/host/native-model-qa/status');assert.ok(req.headers.authorization==='Bearer '+f.token);
      receivedStatus++;for await(const _ of req){}
      const receipt={source:'disposable_native_qa_controller',technical:'dispatch_committed',quality:'not_evaluated',reason:'claimed',generated:null,eog:null,utf8:null,answerClass:null,published:false};
      if(variant==='quality')receipt.quality='pass';
      const scoped={runtimeId:f.scope.runtimeId,instanceId:f.scope.instanceId,port,journalId:variant==='scope'?id():f.scope.journalId};
      reply({version:1,scope:scoped,receipt,...(variant==='extra'?{extra:'synthetic'}:{})});
    });
    server.on('connection',()=>connections++);server.listen(0,'127.0.0.1');await once(server,'listening');
    try{await f.verify('denied',server.address().port);assert.equal(receivedStatus,1);assert.equal(connections,1);}
    finally{server.closeAllConnections();await new Promise(r=>server.close(r));}
  }
});

test('native fixture token selection rejects symlink and hardlink replacements in owned temporary runtime', {skip:process.platform!=='darwin'},async t=>{
  const f=await fixture(t),file=join(f.root,'admin-token'),original=join(f.root,'fixture-token-original');
  renameSync(file,original);
  try{
    symlinkSync(original,file);await f.verify('token-rejected');unlinkSync(file);
    linkSync(original,file);await f.verify('token-rejected');unlinkSync(file);
  }finally{try{unlinkSync(file);}catch{}renameSync(original,file);}
});
