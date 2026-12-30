import test from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync,spawn} from 'node:child_process';
import {mkdtempSync,chmodSync,readFileSync,writeFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {randomBytes} from 'node:crypto';
import {once} from 'node:events';
import http from 'node:http';
import https from 'node:https';
import {createNativePublicationWorkspaceFixture} from '../services/host/native_publication_workspace_fixture.mjs';
import {createNativePublicationTransportFixture} from './native_publication_transport_fixture.mjs';
const pass={technical:'completed',quality:'pass',generated:2,eog:true,utf8:true,answerClass:'exact42',evidence:'native_qa_receiver_observation_unpublished',published:false};
const fail={...pass,quality:'fail',generated:10,answerClass:'contains42'};
function all(f){let cursor=Number.MAX_SAFE_INTEGER,rows=[],eventSequence;
  do{const p=f.history(f.desktop,f.readScope,cursor,50);rows=[...p.messages,...rows];eventSequence=p.eventSequence;cursor=p.nextBeforeSeq;}while(cursor!==null);
  return {expected:rows,eventSequence};}
async function child(exe,args,pattern){const p=spawn(exe,args,{stdio:['ignore','pipe','pipe']});let output='';p.stdout.on('data',x=>{output+=x;if(output.length>2048)p.kill('SIGTERM');});p.stderr.resume();
  const timeout=setTimeout(()=>p.kill('SIGTERM'),30000);try{const [code]=await once(p,'close');assert.equal(code,0,'isolated probe failed');assert.match(output,pattern);}finally{clearTimeout(timeout);}}
function request(origin,path,{token,journal,method='GET',cert,body,headers={}}={}){return new Promise((ok,err)=>{const url=new URL(origin);const data=body===undefined?null:Buffer.from(JSON.stringify(body));const req=(cert?https:http).request({host:'127.0.0.1',port:url.port,path,method,agent:false,...(cert?{ca:cert}:{}),headers:{...(token?{authorization:'Bearer '+token}:{}),...(journal?{'x-axis-journal-id':journal}:{}),...(data?{'content-type':'application/json','content-length':data.length}:{}),...headers}},res=>{res.resume();res.once('end',()=>ok(res.statusCode));});req.setTimeout(5000,()=>req.destroy(Error('fixture timeout')));req.on('error',err);req.end(data??undefined);});}
test('real AxisApi + actual iOS pinned TLS source macOS CLI read identical private synthetic journal across reopen', {timeout:90000,skip:process.platform!=='darwin'?'Apple Security runtime required':false}, async t=>{
  const dir=mkdtempSync(join(tmpdir(),'axis-native-publication-transport-'));chmodSync(dir,0o700);
  const f=createNativePublicationWorkspaceFixture({fixtureOnly:true});let w;
  t.after(async()=>{try{await w?.close();}finally{f.close();rmSync(dir,{recursive:true,force:true});}});
  const keyFile=join(dir,'key'),certFile=join(dir,'cert'),probe=join(dir,'probe');
  execFileSync('openssl',['req','-x509','-newkey','rsa:2048','-sha256','-nodes','-days','1','-subj','/CN=Axis synthetic publication reader','-addext','subjectAltName=IP:127.0.0.1','-addext','basicConstraints=critical,CA:FALSE','-addext','extendedKeyUsage=serverAuth','-keyout',keyFile,'-out',certFile],{stdio:'ignore'});chmodSync(keyFile,0o600);
  execFileSync('swiftc',['-parse-as-library',resolve('apps/axis_client/ios/Runner/AxisPinnedRemoteTransport.swift'),resolve('tests/native-publication-history-probe.swift'),'-o',probe],{stdio:'inherit',timeout:30000});
  const key=readFileSync(keyFile),certificate=readFileSync(certFile);
  w=await createNativePublicationTransportFixture(f,{key,certificate});
  for(let i=0;i<106;i++){const b=f.binding(f.owner);f.decide(f.owner,b,'reject');}
  function complete(receipt){const b=f.binding(f.owner);f.decide(f.owner,b,'approve');return f.claim(f.owner,b).takeTicket().settle(receipt);}
  complete(pass);complete(fail);
  const cfg=()=>({local:w.local,localToken:w.localToken,remoteScope:w.remoteScope,phoneId:w.phoneId,phoneToken:w.phoneToken,wrongToken:randomBytes(32).toString('base64url'),...f.readScope,...all(f)});
  const file=join(dir,'fixture.json');
  async function reads(){writeFileSync(file,JSON.stringify(cfg()),{mode:0o600});
    await child(process.env.DART_BIN||'/opt/homebrew/bin/dart',[resolve('apps/axis_client/test_support/native_publication_history_probe.dart'),file],/PASS actual AxisApi/);
    await child(probe,[file],/PASS actual iOS pinned transport macOS CLI/);}
  const baseline=all(f);await reads();assert.deepEqual(all(f),baseline);
  const pending=f.binding(f.owner);f.decide(f.owner,pending,'approve');const late=f.claim(f.owner,pending).takeTicket();f.reopen(f.owner);assert.throws(()=>late.settle(pass));complete(pass);
  const after=all(f);assert.equal(after.expected.length,baseline.expected.length+2);assert.deepEqual(after.expected.slice(0,baseline.expected.length),baseline.expected);
  await reads();assert.deepEqual(all(f),after);
  const h='/api/sessions/'+f.readScope.sessionId+'/history?beforeSeq=9007199254740991&limit=50';
  for(const [origin,token,cert] of [[w.local,w.localToken,null],[w.remoteScope.endpoint,w.phoneToken,certificate]]){
    const opt={token,cert,journal:f.readScope.journalId};assert.equal(await request(origin,h,opt),200);assert.equal(await request(origin,h,{...opt,token:null}),401);assert.equal(await request(origin,'/api/state?sessionId=foreign-session',opt),404);
    assert.equal(await request(origin,h,{...opt,journal:'0'.repeat(64)}),409);assert.equal(await request(origin,h,{...opt,token:cert?w.localToken:w.phoneToken}),401);
    assert.equal(await request(origin,h,{...opt,headers:{origin:'https://example.invalid'}}),403);
    assert.equal(await request(origin,'/api/sessions/'+f.readScope.sessionId+'/messages',{...opt,method:'POST',body:{body:'synthetic forbidden mutation'}}),403);
  }
  assert.equal(await request(w.remoteScope.endpoint,'/api/remote/pair',{cert:certificate,method:'POST',body:{synthetic:true}}),403);
  assert.deepEqual(all(f),after);await w.close();
  await assert.rejects(request(w.local,h,{token:w.localToken,journal:f.readScope.journalId}));assert.deepEqual(all(f),after);
});
