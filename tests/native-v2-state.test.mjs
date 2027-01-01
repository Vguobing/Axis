import test,{before,after} from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync,spawn} from 'node:child_process';
import {mkdtempSync,readFileSync,writeFileSync,rmSync,openSync,closeSync,fsyncSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {once} from 'node:events';
import net from 'node:net';
import {randomBytes,randomUUID,generateKeyPairSync,sign} from 'node:crypto';
import {AxisStore} from '../services/host/store.mjs';
import {migrateRemoteDeviceIdentityV2,migrateRemoteCredentialRenewalFixture} from '../services/host/remote_device_identity_registry.mjs';
import {createRemoteStoreBridgeV2} from '../services/host/remote_store_bridge_v2.mjs';
import {createRemoteStoreBridge} from '../services/host/remote_store_bridge.mjs';
import {certificateFingerprint,closeRemoteTransport,pinnedRemoteRequest} from '../services/host/remote_transport.mjs';
import {enrollmentTranscript} from '../services/host/remote_device_identity_contract.mjs';

let build,probe;
before(()=>{if(process.platform!=='darwin')return;build=mkdtempSync(join(tmpdir(),'axis-v2-read-build-'));probe=join(build,'probe');
  execFileSync('swiftc',['-parse-as-library','-module-cache-path',join(build,'cache'),...['AxisPinnedRemoteTransport.swift','AxisRemoteInstallationProof.swift','AxisNativeEnrollmentTransport.swift','AxisSecureInstallationKeyStorage.swift','AxisRemoteCredentialsV2.swift','AxisRemoteCredentialRenewal.swift','AxisNativeVerifiedActorState.swift'].map(x=>resolve('apps/axis_client/ios/Runner',x)),resolve('tests/native-v2-state-probe.swift'),'-o',probe],{stdio:'inherit'});});
after(()=>{if(build)rmSync(build,{recursive:true,force:true});});
const gate={timeout:40000,skip:process.platform==='darwin'?false:'Requires Apple TLS runtime'};
async function fixture(t,version=2,renewal=false){
  const dir=mkdtempSync(join(tmpdir(),'axis-v2-read-disposable-')),keyPath=join(dir,'key.pem'),certificatePath=join(dir,'crt.pem');
  const admin=randomBytes(32).toString('base64url');let bridge,store;
  t.after(async()=>{if(bridge){bridge.closeEnrollment();await closeRemoteTransport(bridge.server);}if(store)store.close();rmSync(dir,{recursive:true,force:true});});
  execFileSync('openssl',['req','-x509','-newkey','rsa:2048','-sha256','-nodes','-days','1','-subj','/CN=Axis isolated read fixture','-addext','subjectAltName=IP:127.0.0.1','-addext','extendedKeyUsage=serverAuth','-addext','basicConstraints=critical,CA:FALSE','-keyout',keyPath,'-out',certificatePath],{stdio:'ignore'});
  const key=readFileSync(keyPath),certificate=readFileSync(certificatePath),at=Date.now();
  store=new AxisStore(join(dir,'disposable.sqlite'),admin,{clock:()=>at,allowRemoteCredentialRenewalFixture:renewal});
  const reserve=net.createServer();reserve.listen(0,'127.0.0.1');await once(reserve,'listening');const port=reserve.address().port;await new Promise(r=>reserve.close(r));
  const scope=Object.freeze({endpoint:'https://127.0.0.1:'+port,tlsFingerprint:certificateFingerprint(certificate),runtimeId:store.runtimeId,journalId:store.journalId});
  const legacy=store.issueRemoteDevice('Synthetic old',scope);
  if(version===2)migrateRemoteDeviceIdentityV2(store,{backupBeforeMigration(s){const path=join(dir,'backup.sqlite');closeSync(openSync(path,'wx',0o600));s.db.prepare('VACUUM INTO ?').run(path);const fd=openSync(path,'r+');try{fsyncSync(fd);}finally{closeSync(fd);}return true;}});
  if(renewal)migrateRemoteCredentialRenewalFixture(store,{backupBeforeMigration(s){const path=join(dir,'renewal-backup.sqlite');closeSync(openSync(path,'wx',0o600));s.db.prepare('VACUUM INTO ?').run(path);const fd=openSync(path,'r+');try{fsyncSync(fd);}finally{closeSync(fd);}return true;}});
  bridge=(version===2?createRemoteStoreBridgeV2:createRemoteStoreBridge)({store,key,certificate,getScope:()=>scope,allowTestLoopback:true,...(renewal?{enableRenewalFixture:true}:{})});
  const observed=[];bridge.server.on('request',req=>observed.push({path:req.url,method:req.method,auth:req.headers.authorization!==undefined,journal:req.headers['x-axis-journal-id']}));
  bridge.server.listen(port,'127.0.0.1');await once(bridge.server,'listening');
  const a=store.auth(admin),p=store.workbench.createProject(a,{requestId:randomUUID(),name:'Synthetic project'});
  const sessionId=store.workbench.createSession(a,p.projectId,{requestId:randomUUID(),title:'Synthetic Cyrillic 中文 😀'}).sessionId;
  const unicode='本地合成消息 · slash / backslash \\ newline\n emoji 😀 separators \u2028\u2029 end';
  store.workbench.send(a,sessionId,{requestId:randomUUID(),body:unicode});
  const enroll=async()=>{
    const {privateKey,publicKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),jwk=publicKey.export({format:'jwk'});
    const pub=Buffer.concat([Buffer.from([4]),Buffer.from(jwk.x,'base64url'),Buffer.from(jwk.y,'base64url')]).toString('base64url');
    const invitation=bridge.issueInvitation(admin),name='Synthetic phone 😀';
    const signature=sign('sha256',enrollmentTranscript(invitation,pub,name),{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url');
    const result=await pinnedRemoteRequest(scope,{certificate,method:'POST',path:'/api/remote/pair-v2',body:{invitation,publicKey:pub,signature,name},allowTestLoopback:true,historyEnabled:true,pairingVersion:2});
    assert.equal(result.status,201);return result.body;
  };
  return {dir,store,bridge,admin,at,scope,sessionId,unicode,observed,enroll,legacy};
}
async function run(f,mode,credential,override=f.scope){
  f.observed.length=0;
  const input=join(f.dir,randomUUID()+'.json'),prefix=input.slice(0,-5);
  writeFileSync(input,JSON.stringify({mode,scope:override,sessionId:f.sessionId,actorId:credential.device.id,token:credential.token,name:credential.device.name,createdAt:credential.device.createdAt,credentialIssuedAt:credential.credentialIssuedAt,expiresAt:credential.device.expiresAt}),{mode:0o600});
  const child=spawn(probe,[input],{stdio:['ignore','pipe','pipe']});let out='',err='';
  child.stdout.on('data',x=>out+=x);child.stderr.on('data',x=>err+=x);
  const timer=setTimeout(()=>child.kill('SIGKILL'),20000);
  try{
    const [code]=await once(child,'close');assert.equal(code,0,err.match(/FAIL v2 state fixture at [a-z ]+/)?.[0]??'Swift state probe failed');
    assert.match(out,/PASS v2 state fixture/);
    if(mode==='workbench')return JSON.parse(readFileSync(prefix+'.history','utf8'));
    if(mode==='success'){
      const state=readFileSync(prefix+'.state','utf8'),health=readFileSync(prefix+'.health','utf8'),identity=readFileSync(prefix+'.identity','utf8');
      return {state,health,identity};
    }
  }finally{clearTimeout(timer);for(const path of [input,prefix+'.state',prefix+'.health',prefix+'.identity',prefix+'.history'])rmSync(path,{force:true});}
}
function expected(f,includeSensitive){
  return [
    {path:'/api/health',method:'GET',auth:false,journal:undefined},
    {path:'/api/remote/identity',method:'GET',auth:false,journal:undefined},
    ...(includeSensitive?[{path:'/api/state?sessionId='+f.sessionId,method:'GET',auth:true,journal:f.scope.journalId}]:[]),
  ];
}
test('actual Swift opt-in v2 pinned GET reads exact Node journal, grammar denies all other routes',gate,async t=>{
  const f=await fixture(t),first=await f.enroll(),read=await run(f,'success',first);
  assert.deepEqual(f.observed,expected(f,true));
  const body=JSON.parse(read.state);
  assert.equal(read.state,JSON.stringify(body));assert.equal(body.device.id,first.device.id);
  assert.equal(body.workbench.selectedSessionId,f.sessionId);
  assert.ok(body.workbench.messages.some(m=>m.body===f.unicode));
  assert.ok(!read.state.includes(first.token));
  assert.deepEqual(body,JSON.parse(JSON.stringify(f.store.snapshot(f.store.auth(first.token,{remoteScope:f.scope}),f.sessionId))));
  // Optional focused cross-language conformance check against the exact bytes
  // returned over Swift TLS. No real credentials are used by the Dart replay.
  if(process.env.AXIS_VERIFY_DART_V2_STATE==='1'){
    const replay=join(f.dir,'state-replay.json');
    writeFileSync(replay,JSON.stringify(read),{mode:0o600});
    const result=await new Promise((resolve,reject)=>{
      const child=spawn('flutter',['--no-version-check','test','--no-pub','--dart-define=AXIS_STATE_REPLAY='+replay,'test/remote_v2_state_replay_test.dart','--reporter','expanded'],{cwd:'apps/axis_client',stdio:['ignore','pipe','pipe']});
      let out='';child.stdout.on('data',x=>out+=x);child.stderr.on('data',()=>{});
      const timer=setTimeout(()=>child.kill('SIGKILL'),30000);
      child.on('error',reject);child.on('close',code=>{clearTimeout(timer);resolve({code,out});});
    });
    assert.equal(result.code,0,'Dart replay failed');assert.match(result.out,/All tests passed/);
  }
});
test('actual v2 read refuses wrong pin, wrong journal and revoked or unbound legacy bearer',gate,async t=>{
  const f=await fixture(t),first=await f.enroll();
  await run(f,'wrong-pin',first,{...f.scope,tlsFingerprint:'f'.repeat(64)});assert.deepEqual(f.observed,[]);
  await run(f,'wrong-journal',first,{...f.scope,journalId:'f'.repeat(64)});assert.deepEqual(f.observed,expected(f,false));
  const old=f.legacy;
  await run(f,'legacy',old);assert.deepEqual(f.observed,expected(f,true));
  f.store.revoke(f.store.auth(f.admin),first.device.id);
  await run(f,'revoked',first);assert.deepEqual(f.observed,expected(f,true));
});
test('actual v1 host v2 read preflight does not send secret or downgrade',gate,async t=>{
  const f=await fixture(t,1),old=f.legacy;
  await run(f,'v1',old);assert.deepEqual(f.observed,[expected(f,false)[0]]);
});

test('actual native verifier creates fresh actor evidence from v2 journal and refuses revoked bearer',gate,async t=>{
  const f=await fixture(t),first=await f.enroll();
  await run(f,'evidence',first);
  assert.deepEqual(f.observed,[...expected(f,true),...expected(f,false)]);
  f.store.revoke(f.store.auth(f.admin),first.device.id);
  await run(f,'evidence-revoked',first);
  assert.deepEqual(f.observed,expected(f,true));
});

test('actual Swift workbench lane pinned credential status and exact history with no mutation',gate,async t=>{
  const f=await fixture(t,2,true),first=await f.enroll(),history=await run(f,'workbench',first);
  const snapshot=f.store.snapshot(f.store.auth(first.token,{remoteScope:f.scope}),f.sessionId);
  const before=snapshot.workbench.messages.at(-1).seq;
  const query='/api/sessions/'+f.sessionId+'/history?beforeSeq='+before+'&limit=1';
  const auth=path=>({path,method:'GET',auth:true,journal:f.scope.journalId});
  assert.deepEqual(f.observed,[...expected(f,false),auth('/api/remote/credential-v1'),auth('/api/state?sessionId='+f.sessionId),auth(query)]);
  assert.deepEqual(history,JSON.parse(JSON.stringify(f.store.workbench.history(f.sessionId,before,1))));
  assert.ok(!JSON.stringify(history).includes(first.token));
});
