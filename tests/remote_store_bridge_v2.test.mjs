import test from 'node:test';
import assert from 'node:assert/strict';
import https from 'node:https';
import tls from 'node:tls';
import {execFileSync} from 'node:child_process';
import {mkdtempSync,readFileSync,rmSync,openSync,closeSync,fsyncSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {once} from 'node:events';
import {createHash,generateKeyPairSync,randomBytes,randomUUID,sign} from 'node:crypto';
import {AxisStore} from '../services/host/store.mjs';
import {migrateRemoteDeviceIdentityV2,migrateRemoteCredentialRenewalFixture} from '../services/host/remote_device_identity_registry.mjs';
import {enrollmentTranscript,installationFingerprint,renewalStartTranscript,renewalFinishTranscript} from '../services/host/remote_device_identity_contract.mjs';
import {createRemoteStoreBridgeV2} from '../services/host/remote_store_bridge_v2.mjs';
import {createRemoteStoreBridge} from '../services/host/remote_store_bridge.mjs';
import {certificateFingerprint,closeRemoteTransport,createRemoteTransport,pinnedRemoteRequest,remoteRoute} from '../services/host/remote_transport.mjs';

const pairPath='/api/remote/pair-v2',bindPath='/api/remote/bind-legacy-v2',legacyPath='/api/remote/pair',label='iPhone 15 Pro Max';
const digest=value=>createHash('sha256').update(JSON.stringify(value),'utf8').digest('hex');
function phone(){
  const {privateKey,publicKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),jwk=publicKey.export({format:'jwk'});
  const pub=Buffer.concat([Buffer.from([4]),Buffer.from(jwk.x,'base64url'),Buffer.from(jwk.y,'base64url')]).toString('base64url');
  return {pub,renewStart(fields){return {...fields,signature:sign('sha256',renewalStartTranscript(fields),{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url')};},renewFinish(fields){return {...fields,signature:sign('sha256',renewalFinishTranscript(fields),{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url')};},request(invitation,name=label){
    return {invitation,name,publicKey:pub,signature:sign('sha256',enrollmentTranscript(invitation,pub,name),{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url')};
  }};
}
async function fixture(t,{version=2,migrate=true,legacyCount=0,renewal=false,credentialOnly=false}={}){
  const dir=mkdtempSync(join(tmpdir(),'axis-v2-https-disposable-')),path=join(dir,'dispose.sqlite'),admin=randomBytes(32).toString('base64url');
  const keyPath=join(dir,'key.pem'),certPath=join(dir,'cert.pem');
  execFileSync('openssl',['req','-x509','-newkey','rsa:2048','-sha256','-nodes','-days','1','-subj','/CN=Axis isolated v2 test','-addext','subjectAltName=IP:127.0.0.1','-keyout',keyPath,'-out',certPath],{stdio:'ignore'});
  const key=readFileSync(keyPath),certificate=readFileSync(certPath);
  let at=1_800_000_000_000,scope,store,bridge;
  async function start(port=0,mode=version){
    store=new AxisStore(path,admin,{clock:()=>at,allowRemoteCredentialRenewalFixture:renewal});
    const backupBeforeMigration=s=>{
      const backup=join(dir,'backup-'+randomUUID()+'.sqlite');closeSync(openSync(backup,'wx',0o600));
      s.db.prepare('VACUUM INTO ?').run(backup);const fd=openSync(backup,'r+');try{fsyncSync(fd);}finally{closeSync(fd);}return true;
    };
    if(mode===2&&migrate)migrateRemoteDeviceIdentityV2(store,{backupBeforeMigration});
    if(mode===2&&renewal)migrateRemoteCredentialRenewalFixture(store,{backupBeforeMigration});
    scope=null;
    bridge=(mode===2?createRemoteStoreBridgeV2:createRemoteStoreBridge)({store,key,certificate,getScope:()=>scope,allowTestLoopback:true,...(renewal&&mode===2?{enableRenewalFixture:true}:{}),...(credentialOnly ? {credentialOnlyFixture:true} : {})});
    bridge.server.listen(port,'127.0.0.1');await once(bridge.server,'listening');
    scope=Object.freeze({endpoint:'https://127.0.0.1:'+bridge.server.address().port,tlsFingerprint:certificateFingerprint(certificate),
      runtimeId:store.runtimeId,journalId:store.journalId});
  }
  async function stop(){
    if(bridge){bridge.closeEnrollment();await closeRemoteTransport(bridge.server);bridge=null;}
    if(store){store.close();store=null;}
  }
  t.after(async()=>{await stop();rmSync(dir,{recursive:true,force:true});});
  const legacy=[];
  if(legacyCount){
    await start(0,1);
    for(let i=0;i<legacyCount;i++)legacy.push(store.issueRemoteDevice(label,scope));
    const port=Number(new URL(scope.endpoint).port);await stop();await start(port);
  }else await start();
  function remote(method,path,options={},override=scope){
    return pinnedRemoteRequest(override,{certificate,method,path,allowTestLoopback:true,historyEnabled:!credentialOnly,pairingVersion:version,renewalEnabled:renewal,credentialOnly,...options});
  }
  // Test-only raw path client: still validates pinned TLS and never sends
  // bytes before secureConnect; bypasses just the client route grammar in
  // order to prove the server denies forbidden versions, routes and headers.
  function raw(method,path,{token,journal=scope.journalId,body,rawBody,extra={}}={}){
    const url=new URL(scope.endpoint),payload=rawBody??(body===undefined?undefined:JSON.stringify(body));
    const expected=scope.tlsFingerprint;
    return new Promise((resolve,reject)=>{
      const req=https.request({hostname:url.hostname,port:Number(url.port),path,method,ca:certificate,agent:false,
        checkServerIdentity:(_host,cert)=>{
          const error=tls.checkServerIdentity(url.hostname,cert);
          const pin=cert.raw&&createHash('sha256').update(cert.raw).digest('hex');
          return error??(pin===expected?undefined:Error('pin denied'));
        },
        headers:{
          ...(token===undefined?{}:{authorization:'Bearer '+token}),
          ...(journal===null?{}:{'x-axis-journal-id':journal}),
          ...(payload===undefined?{}:{'content-type':'application/json','content-length':Buffer.byteLength(payload)}),
          ...extra,
        }},res=>{
        const chunks=[];res.on('data',c=>chunks.push(c));res.on('error',reject);res.on('end',()=>{
          try{resolve({status:res.statusCode,headers:res.headers,body:JSON.parse(Buffer.concat(chunks).toString('utf8'))});}catch(e){reject(e);}
        });
      });
      req.setTimeout(5000,()=>req.destroy(Error('fixture timeout')));req.on('error',reject);
      req.once('socket',socket=>socket.once('secureConnect',()=>{
        const actual=socket.getPeerCertificate().raw;
        if(!socket.authorized||!actual||createHash('sha256').update(actual).digest('hex')!==expected)req.destroy(Error('pin denied'));
        else req.end(payload);
      }));
    });
  }
  const issue=(options,bearer=admin)=>bridge.issueInvitation(bearer,options);
  return {admin,remote,raw,issue,legacy,path,get clock(){return at;},get store(){return store;},get scope(){return scope;},get bridge(){return bridge;},
    advance:delta=>at+=delta,changeScope:value=>{scope=value;},
    restart:async()=>{const port=Number(new URL(scope.endpoint).port);await stop();await start(port);}};
}
const count=f=>f.store.db.prepare('SELECT COUNT(*) AS n FROM devices').get().n;
async function enroll(f,p,name=label){
  const result=await f.remote('POST',pairPath,{body:p.request(f.issue(),name)});
  assert.equal(result.status,201);return result.body;
}

test('strict protocol lanes and v2 capability; v1 and unknown route/version cannot enroll on v2-only listener',async t=>{
  const f=await fixture(t),health=(await f.remote('GET','/api/health')).body;
  assert.deepEqual(health,{ok:true,transport:'synthetic-remote-tls-v2',capabilities:['history-v1','enrollment-v2']});
  assert.deepEqual((await f.remote('GET','/api/remote/identity')).body,{runtimeId:f.scope.runtimeId,journalId:f.scope.journalId,tlsFingerprint:f.scope.tlsFingerprint});
  assert.equal(remoteRoute('POST',pairPath),null);
  assert.equal(remoteRoute('POST',bindPath),null);
  assert.equal(remoteRoute('POST',legacyPath,{pairingVersion:2}),null);
  assert.equal(remoteRoute('POST',pairPath,{pairingVersion:2}),'pair');
  assert.equal(remoteRoute('POST',bindPath,{pairingVersion:2}),'pair-legacy');
  assert.equal(remoteRoute('GET','/api/health',{pairingVersion:3}),null);
  assert.throws(()=>createRemoteTransport({pairingVersion:3}),/Invalid remote enrollment protocol/);
  assert.throws(()=>createRemoteTransport({pairingVersion:2}),/Invalid remote enrollment protocol/);
  const p=phone(),invite=f.issue(),request=p.request(invite);
  for(const path of [legacyPath,pairPath+'/',pairPath+'?x=1','/api/remote/pair-v3','/api/remote/pair%2Dv2']){
    const denied=await f.raw('POST',path,{body:request});
    assert.equal(denied.status,403);assert.equal(denied.body.error,'route_denied');
  }
  assert.equal((await f.raw('POST',pairPath,{body:request,journal:null})).status,409);
  assert.equal((await f.raw('POST',pairPath,{body:{...request,invitation:{...invite,v:3}}})).status,400);
  assert.equal(count(f),0);
  const accepted=await f.remote('POST',pairPath,{body:request});
  assert.equal(accepted.status,201);assert.equal(count(f),1);
});

test('actual HTTPS v2 enroll, receipt continuity through same-actor rotation and restart, no duplicate/old bearer',async t=>{
  const f=await fixture(t),p=phone(),first=await enroll(f,p);
  const session=f.store.db.prepare('SELECT session_id FROM workspace_sessions LIMIT 1').get().session_id;
  const path='/api/sessions/'+session+'/messages',body={requestId:randomUUID(),body:'synthetic mobile message'};
  const sent=await f.remote('POST',path,{token:first.token,body});assert.equal(sent.status,201);
  const lookup={type:'workspace',kind:'message',target:session,requestId:body.requestId,digest:digest(body.body)};
  assert.equal((await f.remote('POST','/api/recovery/lookup',{token:first.token,body:lookup})).body.state,'committed');
  const duplicate=await f.remote('POST',pairPath,{body:p.request(f.issue(),'renamed phone')});
  assert.equal(duplicate.status,409);assert.equal(duplicate.body.error,'identity_exists');assert.equal(count(f),1);
  const other=await enroll(f,phone());assert.notEqual(other.device.id,first.device.id);assert.equal(count(f),2);
  const rogue=await f.remote('POST',pairPath,{body:phone().request(f.issue({mode:'rotate',target:first.device.id}))});
  assert.equal(rogue.status,403);assert.equal(rogue.body.error,'target_denied');
  f.advance(86_400_001);
  const rotated=await f.remote('POST',pairPath,{body:p.request(f.issue({mode:'rotate',target:first.device.id}))});
  assert.equal(rotated.status,201);
  const next=rotated.body;
  assert.equal(next.device.id,first.device.id);assert.equal(next.device.createdAt,first.device.createdAt);
  assert.equal(next.device.expiresAt-next.credentialIssuedAt,86_400_000);
  assert.notEqual(next.token,first.token);assert.equal(count(f),2);
  assert.equal((await f.remote('GET','/api/state',{token:first.token})).status,401);
  const state=await f.remote('GET','/api/state',{token:next.token});assert.equal(state.status,200);assert.equal(state.body.device.id,first.device.id);
  const serialized=JSON.stringify(state.body);
  for(const secret of [first.token,next.token,p.pub,installationFingerprint(p.pub)])assert.ok(!serialized.includes(secret));
  const unconsumed=f.issue({mode:'rotate',target:first.device.id});
  await f.restart();
  assert.equal((await f.remote('POST',pairPath,{body:p.request(unconsumed)})).status,401);
  assert.equal((await f.remote('GET','/api/state',{token:next.token})).status,200);
  assert.deepEqual((await f.remote('POST','/api/recovery/lookup',{token:next.token,body:lookup})).body,{state:'committed',result:{...sent.body,replayed:true}});
  const replay=await f.remote('POST',path,{token:next.token,body});assert.equal(replay.body.replayed,true);
});

test('legacy bearer only reaches explicit exact-target bind route; never ordinary API or generic new pair',async t=>{
  const f=await fixture(t,{legacyCount:2}),p=phone();
  const [old,wrong]=f.legacy;
  assert.equal((await f.remote('GET','/api/state',{token:old.token})).status,401);
  const session=f.store.db.prepare('SELECT session_id FROM workspace_sessions LIMIT 1').get().session_id;
  const msg={requestId:randomUUID(),body:'legacy recorded request'},sent=f.store.workbench.send(f.store.auth(old.token,{remoteScope:f.scope}),session,msg);
  assert.throws(()=>f.issue({mode:'bind-legacy',target:old.device.id},old.token),e=>e.status===401||e.status===403);
  const i=f.issue({mode:'bind-legacy',target:old.device.id}),request=p.request(i);
  assert.equal((await f.raw('POST',pairPath,{body:request,token:old.token})).status,403);
  assert.equal((await f.remote('POST',pairPath,{body:request})).status,400);
  assert.equal((await f.raw('POST',bindPath,{body:request})).status,401);
  assert.equal((await f.raw('POST',bindPath,{body:request,token:f.admin})).status,401);
  assert.equal((await f.remote('POST',bindPath,{body:request,token:wrong.token})).status,401);
  assert.equal((await f.raw('POST',bindPath,{body:request,token:old.token,journal:'f'.repeat(64)})).status,409);
  assert.equal(count(f),2);
  const result=await f.remote('POST',bindPath,{body:request,token:old.token});
  assert.equal(result.status,201);assert.equal(result.body.device.id,old.device.id);assert.equal(count(f),2);
  assert.equal((await f.remote('GET','/api/state',{token:old.token})).status,401);
  assert.equal((await f.remote('GET','/api/state',{token:wrong.token})).status,401);
  assert.equal(f.store.auth(wrong.token,{remoteScope:f.scope}).id,wrong.device.id); // unbound history untouched
  const lookup={type:'workspace',kind:'message',target:session,requestId:msg.requestId,digest:digest(msg.body)};
  assert.deepEqual((await f.remote('POST','/api/recovery/lookup',{token:result.body.token,body:lookup})).body,
    {state:'committed',result:{...sent,replayed:true}});
});

test('pinned TLS, signature, scope, expiry and canonical JSON failures deny before creating rows; scope object replacement permanently closes lane',async t=>{
  const f=await fixture(t),p=phone(),invite=f.issue(),request=p.request(invite);
  await assert.rejects(f.remote('POST',pairPath,{body:request},Object.freeze({...f.scope,tlsFingerprint:'f'.repeat(64)})),/pin mismatch|TLS not verified/);
  assert.equal((await f.remote('POST',pairPath,{body:{...request,name:'tampered'}})).status,400);
  const otherScope=p.request({...invite,journalId:'e'.repeat(64)});
  assert.equal((await f.remote('POST',pairPath,{body:otherScope})).status,401);
  const json=JSON.stringify(request),duplicate=json.slice(0,-1)+',"name":"other"}';
  assert.equal((await f.raw('POST',pairPath,{rawBody:duplicate})).body.error,'bad_json');
  f.advance(300_000);
  assert.equal((await f.remote('POST',pairPath,{body:request})).status,401);
  assert.equal(count(f),0);
  const newInvite=f.issue();
  const original=f.scope;
  f.changeScope(Object.freeze({...original}));
  assert.equal((await f.remote('POST',pairPath,{body:p.request(newInvite)})).status,503);
  f.changeScope(original);
  assert.equal((await f.remote('GET','/api/health')).status,503);
  assert.equal(count(f),0);
});

test('unexpected DB failure returns redacted unknown, consumes invitation, transaction rolls back; explicit retry with new QR works',async t=>{
  const f=await fixture(t),p=phone();
  f.store.db.exec("CREATE TRIGGER fail_event BEFORE INSERT ON events WHEN NEW.detail='v2' BEGIN SELECT RAISE(ABORT,'synthetic secret-like failure'); END;");
  const request=p.request(f.issue()),failed=await f.remote('POST',pairPath,{body:request});
  assert.equal(failed.status,500);assert.equal(failed.body.error,'internal');
  assert.ok(!JSON.stringify(failed.body).includes('synthetic secret-like failure'));
  assert.equal(count(f),0);
  assert.equal((await f.remote('POST',pairPath,{body:request})).status,401);
  f.store.db.exec('DROP TRIGGER fail_event');
  await enroll(f,p);assert.equal(count(f),1);
});

test('default real v1 listener advertises no v2 and denies v2 routes; legacy enrollment still succeeds unchanged',async t=>{
  const f=await fixture(t,{version:1}),health=(await f.remote('GET','/api/health')).body;
  assert.deepEqual(health,{ok:true,transport:'synthetic-remote-tls-v1',capabilities:['history-v1']});
  const invite=f.bridge.issueInvitation(f.admin);
  for(const path of [pairPath,bindPath]){
    assert.equal((await f.raw('POST',path,{body:{invitation:invite,name:label},token:f.admin})).status,403);
  }
  const result=await f.remote('POST',legacyPath,{body:{invitation:invite,name:label}});
  assert.equal(result.status,201);assert.equal(count(f),1);
});

test('v2 generic and authenticated legacy enrollment share one bounded admission bucket; public GET remains separately bounded',async t=>{
  const f=await fixture(t),request=phone().request(f.issue());
  for(let i=0;i<8;i++){
    const denied=await f.raw('POST',i%2===0?pairPath:bindPath,{body:{}});
    assert.equal(denied.status,i%2===0?400:401);
  }
  const limited=await f.remote('POST',pairPath,{body:request});
  assert.equal(limited.status,429);assert.equal(limited.body.error,'rate_limited');
  const health=await f.remote('GET','/api/health');assert.equal(health.status,200);
  assert.equal(count(f),0);
});

const startPath='/api/remote/renewal/challenge-v1',finishPath='/api/remote/renewal/complete-v1',statusPath='/api/remote/credential-v1';
const freshStart=(f,p,actor)=>p.renewStart({v:1,actor,keyFingerprint:installationFingerprint(p.pub),...f.scope,
  clientNonce:randomBytes(32).toString('base64url'),clientExpiresAt:f.clock+60_000});
const grantFor=(f,p,actor)=>f.bridge.grantRenewal(f.admin,{actor,keyFingerprint:installationFingerprint(p.pub),expiresAt:f.clock+90*86_400_000});

test('opt-in actual TLS renewal after 24h restores same actor and existing receipt; no expired-bearer replay',async t=>{
  const f=await fixture(t,{renewal:true}),p=phone(),first=await enroll(f,p);
  const actor=first.device.id,session=f.store.db.prepare('SELECT session_id FROM workspace_sessions LIMIT 1').get().session_id;
  const requestId=randomUUID(),body='renewal retains old receipts';
  const receipt=f.store.workbench.send(f.store.auth(first.token,{remoteScope:f.scope}),session,{requestId,body});
  const lookup={kind:'message',target:session,requestId,digest:digest(body)};
  assert.equal(receipt.replayed,false);
  assert.deepEqual((await f.remote('GET','/api/health')).body.capabilities,['history-v1','enrollment-v2','credential-renewal-v1']);
  assert.throws(()=>new AxisStore(f.path,f.admin),/Unsupported database version/);
  assert.throws(()=>f.bridge.grantRenewal(first.token,{actor,keyFingerprint:installationFingerprint(p.pub),expiresAt:f.clock+1000}));
  assert.equal((await f.remote('POST',startPath,{body:freshStart(f,p,actor)})).status,401);
  assert.equal(grantFor(f,p,actor).grantEpoch,1);
  f.advance(86_400_001);
  assert.equal((await f.remote('GET',statusPath,{token:first.token})).status,401);
  const start=freshStart(f,p,actor);
  const challenge=await f.remote('POST',startPath,{body:start});
  assert.equal(challenge.status,200);assert.equal(challenge.body.currentGeneration,1);
  assert.equal((await f.remote('POST',startPath,{body:start})).status,401);
  const request=p.renewFinish(challenge.body),renewed=await f.remote('POST',finishPath,{body:request});
  assert.equal(renewed.status,201);assert.equal(renewed.body.generation,2);
  assert.deepEqual(renewed.body.device,{...first.device,expiresAt:f.clock+86_400_000});
  assert.equal(count(f),1);
  assert.equal((await f.remote('GET',statusPath,{token:first.token})).status,401);
  assert.deepEqual((await f.remote('GET',statusPath,{token:renewed.body.token})).body,{v:1,actor,credentialIssuedAt:f.clock,expiresAt:f.clock+86_400_000,generation:2});
  assert.equal(f.store.workbench.recovery(f.store.auth(renewed.body.token,{remoteScope:f.scope}),lookup).state,'committed');
  assert.equal((await f.remote('POST',finishPath,{body:request})).status,401);
  await f.restart();
  assert.equal((await f.remote('GET',statusPath,{token:renewed.body.token})).body.generation,2);
  assert.equal((await f.remote('POST',finishPath,{body:request})).status,401);
});


test('fresh credential-only V2 HTTPS journal renews the same actor across expiry/reopen without exposing business routes',async t=>{
  const f=await fixture(t,{renewal:true,credentialOnly:true});
  const p=phone();
  const health=await f.remote('GET','/api/health');
  assert.deepEqual(health.body.capabilities,['enrollment-v2','credential-renewal-v1','credential-only-v1']);
  assert.deepEqual((await f.remote('GET','/api/remote/identity')).body,
    {runtimeId:f.scope.runtimeId,journalId:f.scope.journalId,tlsFingerprint:f.scope.tlsFingerprint});
  const before=f.store.db.prepare('SELECT count(*) AS n FROM workspace_messages').get().n;
  const first=await enroll(f,p),actor=first.device.id;
  assert.throws(()=>f.issue({mode:'bind-legacy',target:actor}),e=>e.status===403&&e.code==='route_denied');
  const session=f.store.db.prepare('SELECT session_id FROM workspace_sessions LIMIT 1').get().session_id;
  const routes=[
    ['GET','/api/state'],['GET','/api/state?sessionId='+session],
    ['GET','/api/sessions/'+session+'/history?beforeSeq=10&limit=5'],
    ['POST','/api/sessions/'+session+'/messages'],
    ['POST','/api/actions/fabricated/decisions'],['POST','/api/recovery/lookup'],
    ['POST',bindPath],['POST',legacyPath],
  ];
  for(const [method,path] of routes){
    const response=await f.raw(method,path,{token:first.token,...(method==='POST'?{body:{requestId:randomUUID(),body:'synthetic denied'}}:{})});
    assert.deepEqual([response.status,response.body.error],[403,'route_denied'],path);
  }
  await assert.rejects(f.remote('GET','/api/state',{token:first.token}),/Remote request rejected/);
  assert.equal(grantFor(f,p,actor).grantEpoch,1);
  f.advance(86_400_001);
  const scope=f.scope;
  await f.restart();
  assert.deepEqual(f.scope,scope);
  assert.equal((await f.remote('GET',statusPath,{token:first.token})).status,401);
  const challenge=await f.remote('POST',startPath,{body:freshStart(f,p,actor)});
  assert.equal(challenge.status,200);
  assert.equal(challenge.body.currentGeneration,1);
  const finish=p.renewFinish(challenge.body);
  const renewed=await f.remote('POST',finishPath,{body:finish});
  assert.equal(renewed.status,201);
  assert.deepEqual(renewed.body.device,{...first.device,expiresAt:f.clock+86_400_000});
  assert.equal(renewed.body.generation,2);
  assert.equal(count(f),1);
  await f.restart();
  assert.throws(()=>createRemoteStoreBridgeV2({store:f.store,enableRenewalFixture:true,allowTestLoopback:true}),/credential_only_fixture_required/);
  assert.equal((await f.remote('GET',statusPath,{token:first.token})).status,401);
  assert.deepEqual((await f.remote('GET',statusPath,{token:renewed.body.token})).body,
    {v:1,actor,credentialIssuedAt:f.clock,expiresAt:f.clock+86_400_000,generation:2});
  assert.equal((await f.remote('POST',finishPath,{body:finish})).status,401);
  assert.equal((await f.raw('GET','/api/state',{token:renewed.body.token})).status,403);
  assert.equal(f.store.db.prepare('SELECT count(*) AS n FROM workspace_messages').get().n,before);
  f.store.revoke({role:'admin',id:'host-admin'},actor);
  assert.equal((await f.remote('GET',statusPath,{token:renewed.body.token})).status,401);
  assert.equal((await f.remote('POST',startPath,{body:freshStart(f,p,actor)})).status,401);
});

test('credential-only profile refuses converting an existing fixture and denies altered marker without reopening',async t=>{
  const ordinary=await fixture(t,{renewal:true}),p=phone();
  await enroll(ordinary,p);
  assert.throws(()=>createRemoteStoreBridgeV2({store:ordinary.store,enableRenewalFixture:true,allowTestLoopback:true,
    credentialOnlyFixture:true}),/credential_only_fixture_not_fresh/);
  assert.equal(ordinary.store.db.prepare("SELECT value FROM axis_metadata WHERE key='remote_credential_only_fixture_v1'").get(),undefined);
  assert.ok((await ordinary.remote('GET','/api/health')).body.capabilities.includes('history-v1'));
  const f=await fixture(t,{renewal:true,credentialOnly:true});
  f.store.db.prepare("UPDATE axis_metadata SET value=? WHERE key='remote_credential_only_fixture_v1'").run('invalid');
  assert.equal((await f.remote('GET','/api/health')).status,503);
  f.store.db.prepare("UPDATE axis_metadata SET value=? WHERE key='remote_credential_only_fixture_v1'").run(f.scope.journalId);
  assert.equal((await f.remote('GET','/api/health')).status,503);
  f.store.db.prepare("DELETE FROM axis_metadata WHERE key='remote_credential_only_fixture_v1'").run();
  for(const credentialOnlyFixture of [false,true])
    assert.throws(()=>createRemoteStoreBridgeV2({store:f.store,enableRenewalFixture:true,allowTestLoopback:true,credentialOnlyFixture}),/credential_only_fixture_required/);
  f.store.db.prepare("INSERT INTO axis_metadata(key,value) VALUES('remote_credential_only_fixture_v1',?)").run(f.scope.journalId);
  f.store.db.exec('DROP TABLE axis_remote_credential_only_fixture_v1');
  for(const credentialOnlyFixture of [false,true])
    assert.throws(()=>createRemoteStoreBridgeV2({store:f.store,enableRenewalFixture:true,allowTestLoopback:true,credentialOnlyFixture}),/credential_only_fixture_required/);
});

test('credential-only route profile refuses broad capability combinations before binding',()=>{
  const options={pairingVersion:2,renewalEnabled:true,credentialOnly:true};
  for(const path of ['/api/state','/api/sessions/x/history?beforeSeq=5&limit=1'])
    assert.equal(remoteRoute('GET',path,options),null);
  for(const path of [bindPath,legacyPath,'/api/sessions/x/messages','/api/actions/x/decisions','/api/recovery/lookup'])
    assert.equal(remoteRoute('POST',path,options),null);
  assert.equal(remoteRoute('GET','/api/health',{...options,historyEnabled:true}),null);
  assert.equal(remoteRoute('GET','/api/health',{...options,renewalEnabled:false}),null);
  assert.equal(remoteRoute('POST',pairPath,options),'pair');
  assert.equal(remoteRoute('GET',statusPath,options),'credential-status');
  assert.throws(()=>createRemoteTransport({...options,allowTestLoopback:true,historyEnabled:true}),/Invalid remote credential-only protocol/);
  assert.throws(()=>createRemoteTransport({...options,allowTestLoopback:true,onApproverRequest:()=>{}}),/Invalid remote credential-only protocol/);
  assert.throws(()=>createRemoteTransport({...options,allowTestLoopback:true,onLegacyBindRequest:()=>{}}),/Invalid remote credential-only protocol/);
});

test('renewal burn survives rotation failure; same-generation token retained; fresh action recovers and disabled grant cannot rotate',async t=>{
  const f=await fixture(t,{renewal:true}),p=phone(),first=await enroll(f,p),actor=first.device.id,g=grantFor(f,p,actor);
  const challenge=await f.remote('POST',startPath,{body:freshStart(f,p,actor)});
  const finish=p.renewFinish(challenge.body);
  f.store.db.exec("CREATE TRIGGER stop_renewal_event BEFORE INSERT ON events WHEN NEW.kind='device_credential_rotated' AND NEW.detail='renewal_v1' BEGIN SELECT RAISE(ABORT,'fixture failure'); END");
  assert.equal((await f.remote('POST',finishPath,{body:finish})).status,500);
  assert.equal((await f.remote('GET',statusPath,{token:first.token})).body.generation,1);
  f.store.db.exec('DROP TRIGGER stop_renewal_event');
  assert.equal((await f.remote('POST',finishPath,{body:finish})).status,401);
  const next=await f.remote('POST',startPath,{body:freshStart(f,p,actor)});
  assert.equal(next.status,200);
  const success=await f.remote('POST',finishPath,{body:p.renewFinish(next.body)});
  assert.equal(success.status,201);assert.equal(success.body.generation,2);
  const disabled=f.bridge.disableRenewal(f.admin,{actor,keyFingerprint:installationFingerprint(p.pub),grantEpoch:g.grantEpoch});
  assert.equal(disabled.disabled,true);
  assert.equal((await f.remote('GET',statusPath,{token:success.body.token})).status,200);
  assert.equal((await f.remote('POST',startPath,{body:freshStart(f,p,actor)})).status,401);
});

test('renewal scope, signature, journal, stale listener, and actor revocation fail closed',async t=>{
  const f=await fixture(t,{renewal:true}),p=phone(),first=await enroll(f,p),actor=first.device.id;
  grantFor(f,p,actor);
  const good=freshStart(f,p,actor);
  assert.equal((await f.raw('POST',startPath,{body:good,token:first.token})).status,403);
  assert.equal((await f.raw('POST',startPath,{body:good,journal:null})).status,409);
  assert.equal((await f.remote('POST',startPath,{body:{...good,endpoint:'https://127.0.0.1:7777'}})).status,401);
  const wrong=phone();
  const {signature,...fields}=good;
  assert.equal((await f.remote('POST',startPath,{body:wrong.renewStart(fields)})).status,401);
  const challenge=await f.remote('POST',startPath,{body:good});assert.equal(challenge.status,200);
  await f.restart();
  assert.equal((await f.remote('POST',finishPath,{body:p.renewFinish(challenge.body)})).status,401);
  f.advance(60_001);
  const next=await f.remote('POST',startPath,{body:freshStart(f,p,actor)});assert.equal(next.status,200);
  f.store.revoke({role:'admin',id:'host-admin'},actor);
  assert.equal((await f.remote('POST',finishPath,{body:p.renewFinish(next.body)})).status,401);
  assert.equal((await f.remote('GET',statusPath,{token:first.token})).status,401);
  assert.equal(count(f),1);
});

test('renewal observed expiry fences wall rollback and altered schema; default lane never advertises renewal',async t=>{
  const plain=await fixture(t);
  assert.equal((await plain.raw('POST',startPath,{body:{}})).status,403);
  assert.equal((await plain.remote('GET','/api/health')).body.capabilities.includes('credential-renewal-v1'),false);
  const f=await fixture(t,{renewal:true}),p=phone(),first=await enroll(f,p),actor=first.device.id;
  f.bridge.grantRenewal(f.admin,{actor,keyFingerprint:installationFingerprint(p.pub),expiresAt:f.clock+1000});
  f.advance(1001);
  assert.equal((await f.remote('POST',startPath,{body:freshStart(f,p,actor)})).status,401);
  f.advance(-1001);
  assert.throws(()=>f.store.auth(first.token,{remoteScope:f.scope}),/Remote authorization unavailable/);
  assert.equal((await f.remote('POST',startPath,{body:freshStart(f,p,actor)})).status,503);
  f.store.db.exec('DROP TABLE axis_remote_renewal_challenges_v1');
  assert.equal((await f.remote('GET','/api/health')).status,503);
});

test('renewal v1 fixed cross-language transcript golden vectors, independent of live secrets',()=>{
  const base={v:1,actor:'remote-12345678-1234-4234-9234-123456789abc',keyFingerprint:'a'.repeat(64),
    endpoint:'https://127.0.0.1:8044',tlsFingerprint:'b'.repeat(64),runtimeId:'c'.repeat(64),journalId:'d'.repeat(64),
    clientNonce:Buffer.alloc(32,1).toString('base64url')};
  const start={...base,clientExpiresAt:1800000060000};
  const finish={...base,hostNonce:Buffer.alloc(32,2).toString('base64url'),grantEpoch:3,currentGeneration:7,
    listenerEpoch:Buffer.alloc(32,4).toString('base64url'),expiresAt:1800000050000};
  assert.equal(createHash('sha256').update(renewalStartTranscript(start)).digest('hex'),'9ae7bafde5b53db5277742523562ae460aa380abe3e06c8c68459a8267515865');
  assert.equal(createHash('sha256').update(renewalFinishTranscript(finish)).digest('hex'),'f13511bbec93c65fbdf812dc7ee8e762f089e33d38636e459eff3e0939fdf403');
  assert.throws(()=>renewalStartTranscript({...start,legacyBearer:'never'}));
  assert.throws(()=>renewalFinishTranscript({...finish,currentGeneration:0}));
});

test('standalone expired bearer observation persists across reopen and rejects rollback',async t=>{
  const f=await fixture(t,{renewal:true}),p=phone(),first=await enroll(f,p);
  f.advance(86_400_001);
  assert.throws(()=>f.store.auth(first.token,{remoteScope:f.scope}),/Device expired/);
  f.advance(-86_400_001);
  await f.restart();
  assert.throws(()=>f.store.auth(first.token,{remoteScope:f.scope}),/Remote authorization unavailable/);
  assert.equal((await f.remote('GET',statusPath,{token:first.token})).status,503);
});

test('parallel independent signed starts admit one challenge; unknown receipt recovered only by fresh proof',async t=>{
  const f=await fixture(t,{renewal:true}),p=phone(),first=await enroll(f,p),actor=first.device.id;
  grantFor(f,p,actor);
  const starts=await Promise.all([f.remote('POST',startPath,{body:freshStart(f,p,actor)}),
    f.remote('POST',startPath,{body:freshStart(f,p,actor)})]);
  assert.deepEqual(starts.map(x=>x.status).sort(),[200,401]);
  const finish=p.renewFinish(starts.find(x=>x.status===200).body);
  // Deliberately discard the successful response/token (simulated client
  // receipt loss, not claimed as a network-level fault injection).
  assert.equal((await f.remote('POST',finishPath,{body:finish})).status,201);
  assert.equal((await f.remote('POST',finishPath,{body:finish})).status,401);
  assert.equal((await f.remote('GET',statusPath,{token:first.token})).status,401);
  const fresh=await f.remote('POST',startPath,{body:freshStart(f,p,actor)});
  assert.equal(fresh.status,200);assert.equal(fresh.body.currentGeneration,2);
  const recovered=await f.remote('POST',finishPath,{body:p.renewFinish(fresh.body)});
  assert.equal(recovered.status,201);assert.equal(recovered.body.generation,3);
  assert.equal(recovered.body.device.id,actor);
  assert.equal(recovered.body.device.createdAt,first.device.createdAt);
  assert.equal(count(f),1);
  assert.equal((await f.remote('GET',statusPath,{token:recovered.body.token})).body.generation,3);
});
