// Actual managed host control + OS-exclusive lock + migration backups +
// private pinned HTTPS. All paths/keys are generated in disposable roots.
import test from 'node:test';
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {mkdtempSync,chmodSync,readFileSync,readdirSync,rmSync,statSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {DatabaseSync} from 'node:sqlite';
import {generateKeyPairSync,randomBytes,sign,randomUUID,createHash} from 'node:crypto';
import {start,startRemoteCredentialRenewalFixture,createServer} from '../services/host/server.mjs';
import {makeRemoteControlProof} from '../services/host/remote_control.mjs';
import {acquireRuntimeLock,challenge,verifyJournalProof} from '../services/host/lifecycle.mjs';
import {enrollmentTranscript,installationFingerprint,renewalStartTranscript,renewalFinishTranscript} from '../services/host/remote_device_identity_contract.mjs';
import {pinnedRemoteRequest} from '../services/host/remote_transport.mjs';

function keys(){
  const {privateKey,publicKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),jwk=publicKey.export({format:'jwk'});
  const pub=Buffer.concat([Buffer.from([4]),Buffer.from(jwk.x,'base64url'),Buffer.from(jwk.y,'base64url')]).toString('base64url');
  return {pub,fingerprint:installationFingerprint(pub),proof:t=>sign('sha256',t,{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url')};
}
async function hostFixture(t,{ordinary=false}={}){
  let at=Date.now();
  const root=ordinary?mkdtempSync(join(tmpdir(),'axis-remote-renewal-default-')):null;
  const host=ordinary?start({runtimeDir:root,port:0,enableEnrollmentV2:true,enableRenewalFixture:true,localModelInventoryAdmin:null}):
    startRemoteCredentialRenewalFixture({fixtureOnly:true,clock:()=>at});
  const dir=root??host.root;
  t.after(async()=>{
    if(host.server.listening){const done=once(host.server,'axis-closed');host.server.close();await done;}
    rmSync(dir,{recursive:true,force:true});
  });
  await once(host.server,'axis-ready');
  const port=host.server.address().port,admin=readFileSync(join(dir,'admin-token'),'utf8').trim(),
    base='http://127.0.0.1:'+port,nonce=challenge();
  const identity=await(await fetch(base+'/api/host/identity?challenge='+nonce)).json();
  assert.equal(verifyJournalProof(admin,port,nonce,identity),true);
  const proof=(action,params={})=>makeRemoteControlProof(admin,identity,action,params);
  async function send(action,data,{path=action,bearer=admin,journal=identity.journalId}={}){
    const response=await fetch(base+'/api/host/remote/'+path,{method:'POST',headers:{'content-type':'application/json',
      authorization:'Bearer '+bearer,'x-axis-journal-id':journal},body:JSON.stringify(data)});
    return {status:response.status,body:await response.json()};
  }
  return {host,dir,admin,identity,proof,send,call:(action,params={})=>send(action,proof(action,params)),
    health:async()=>await(await fetch(base+'/api/health')).json(),advance:n=>at+=n,get at(){return at;}};
}
test('actual managed disposable renewal host: explicit proof gates, current lock, two backup boundaries and full pinned HTTPS renewal',async t=>{
  const f=await hostFixture(t);
  assert.equal(statSync(f.dir).mode&0o777,0o700);
  assert.throws(()=>acquireRuntimeLock(f.dir),e=>e.code==='RUNTIME_IN_USE');
  assert.ok((await f.health()).capabilities.includes('remote-credential-renewal-fixture-v1'));
  const db=f.host.store.db;
  assert.equal(db.prepare('PRAGMA user_version').get().user_version,2);
  assert.equal(readdirSync(f.dir).some(n=>n==='remote-tls-v1'),false);
  assert.equal((await f.call('prepare-renewal-v1',{confirm:true})).status,409);
  const p=f.proof('prepare-v2',{confirm:true,pairingVersion:2});
  assert.equal((await f.send('prepare-v2',p,{journal:'e'.repeat(64)})).status,403);
  assert.equal((await f.send('prepare-v2',p)).status,200);
  assert.equal((await f.send('prepare-v2',p)).status,403);
  assert.equal(db.prepare('PRAGMA user_version').get().user_version,3);
  const prepare=f.proof('prepare-renewal-v1',{confirm:true});
  assert.equal((await f.send('prepare-renewal-v1',prepare)).status,200);
  assert.equal((await f.send('prepare-renewal-v1',prepare)).status,403);
  assert.equal(db.prepare('PRAGMA user_version').get().user_version,10);
  for(const [prefix,version] of [['axis.pre-enrollment-v2-',2],['axis.pre-renewal-v1-',3]]){
    const names=readdirSync(f.dir).filter(n=>n.startsWith(prefix));assert.equal(names.length,1);
    const file=join(f.dir,names[0]);assert.equal(statSync(file).mode&0o777,0o600);
    const backup=new DatabaseSync(file,{readOnly:true});
    try{
      assert.equal(backup.prepare('PRAGMA user_version').get().user_version,version);
      assert.equal(backup.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get().value,f.identity.journalId);
      assert.equal(backup.prepare("SELECT name FROM sqlite_schema WHERE name='axis_remote_renewal_grants_v1'").get(),undefined);
    }finally{backup.close();}
  }
  assert.equal(readdirSync(f.dir).some(n=>n==='remote-tls-v1'),false);
  const interfaces=await f.call('interfaces');
  assert.equal(interfaces.status,200);assert.equal(interfaces.body.interfaces.length,1);
  const choice=interfaces.body.interfaces[0];assert.equal(choice.address,'127.0.0.1');
  assert.throws(()=>f.proof('start-renewal-v1',{interfaceName:choice.interfaceName,address:'192.168.1.5',port:8888,confirm:true}));
  // Generic v1/v2 start denied even though the fixture enabled V2 proof.
  assert.equal((await f.call('start',{interfaceName:choice.interfaceName,address:'192.168.1.5',port:8888,confirm:true,pairingVersion:2})).status,409);
  const active=await f.call('start-renewal-v1',{...choice,port:0,confirm:true});assert.equal(active.status,200);
  assert.equal(active.body.status.renewalFixture,true);
  const scope=active.body.status.scope,certificate=readFileSync(join(f.dir,'remote-tls-v1','certificate.pem'));
  const remote=(method,path,opts={})=>pinnedRemoteRequest(scope,{method,path,certificate,allowTestLoopback:true,pairingVersion:2,renewalEnabled:true,historyEnabled:true,...opts});
  assert.ok((await remote('GET','/api/health')).body.capabilities.includes('credential-renewal-v1'));
  const invite=await f.call('invite',{confirm:true,pairingVersion:2,mode:'enroll',target:null});assert.equal(invite.status,200);
  const phone=keys(),invitation=invite.body.invitation,name='disposable iPhone';
  const pair={invitation,name,publicKey:phone.pub,signature:phone.proof(enrollmentTranscript(invitation,phone.pub,name))};
  const first=await remote('POST','/api/remote/pair-v2',{body:pair});assert.equal(first.status,201);
  const actor=first.body.device.id,params={actor,keyFingerprint:phone.fingerprint,scope};
  const session=db.prepare('SELECT session_id FROM workspace_sessions LIMIT 1').get().session_id,
    requestId=randomUUID(),body='managed renewal continuity',receipt={requestId,body};
  assert.equal((await remote('POST','/api/sessions/'+session+'/messages',{token:first.body.token,body:receipt})).status,201);
  assert.equal((await f.call('grant-status-renewal-v1',params)).body.grant.state,'not_granted');
  const grantParams={...params,confirm:true,expiresAt:f.at+90*86_400_000};
  const gp=f.proof('grant-renewal-v1',grantParams);
  assert.equal((await f.send('grant-renewal-v1',{...gp,params:{...grantParams,expiresAt:grantParams.expiresAt-1}})).status,403);
  assert.equal((await f.send('grant-renewal-v1',gp,{bearer:first.body.token})).status,403);
  assert.equal((await f.call('grant-renewal-v1',{...grantParams,scope:{...scope,tlsFingerprint:'e'.repeat(64)}})).status,409);
  assert.equal((await f.send('grant-renewal-v1',gp)).status,200);
  assert.equal((await f.send('grant-renewal-v1',gp)).status,403);
  assert.deepEqual((await f.call('grant-status-renewal-v1',params)).body.grant,{v:1,actor,state:'active',grantEpoch:1,expiresAt:grantParams.expiresAt});
  assert.equal((await remote('POST','/api/remote/renewal/challenge-v1',{body:{}})).status,401);
  f.advance(86_400_001);
  const start={v:1,actor,keyFingerprint:phone.fingerprint,...scope,clientNonce:randomBytes(32).toString('base64url'),clientExpiresAt:f.at+60_000};
  const begin=await remote('POST','/api/remote/renewal/challenge-v1',{body:{...start,signature:phone.proof(renewalStartTranscript(start))}});assert.equal(begin.status,200);
  const finish={...begin.body,signature:phone.proof(renewalFinishTranscript(begin.body))};
  const renewed=await remote('POST','/api/remote/renewal/complete-v1',{body:finish});assert.equal(renewed.status,201);
  assert.equal(renewed.body.device.id,actor);assert.equal(renewed.body.generation,2);
  const valid=await remote('GET','/api/remote/credential-v1',{token:renewed.body.token});assert.equal(valid.body.generation,2);
  assert.equal((await remote('GET','/api/remote/credential-v1',{token:first.body.token})).status,401);
  const lookup={type:'workspace',kind:'message',target:session,requestId,digest:createHash('sha256').update(JSON.stringify(body)).digest('hex')};
  assert.equal((await remote('POST','/api/recovery/lookup',{token:renewed.body.token,body:lookup})).body.state,'committed');
  assert.equal((await f.call('devices-v2',{pairingVersion:2})).body.devices.length,1);
  const dp={...params,confirm:true,grantEpoch:1};
  assert.equal((await f.call('disable-renewal-v1',{...dp,grantEpoch:2})).status,401);
  assert.equal((await f.call('disable-renewal-v1',dp)).status,200);
  assert.equal((await f.call('grant-status-renewal-v1',params)).body.grant.state,'disabled');
  assert.equal((await remote('GET','/api/remote/credential-v1',{token:renewed.body.token})).status,200);
  assert.equal((await f.call('stop',{confirm:true})).body.status.state,'closed');
  assert.equal((await f.call('grant-status-renewal-v1',params)).status,409);
  const closed=once(f.host.server,'axis-closed');f.host.server.close();await closed;
  const next=acquireRuntimeLock(f.dir);next.release();
});
test('ordinary managed host cannot admit renewal paths even with caller-supplied flag and valid local HMAC',async t=>{
  assert.throws(()=>startRemoteCredentialRenewalFixture({fixtureOnly:true,runtimeDir:'/never/open'}),e=>e.code==='REMOTE_RENEWAL_FIXTURE_DENIED');
  assert.throws(()=>createServer(null,{enableEnrollmentV2:true,remoteManager:()=>null,remoteRenewalAdmission:{marker:true,current:()=>true}}),e=>e.code==='REMOTE_RENEWAL_FIXTURE_DENIED');
  const f=await hostFixture(t,{ordinary:true});
  assert.equal((await f.health()).capabilities.includes('remote-credential-renewal-fixture-v1'),false);
  assert.equal((await f.call('prepare-v2',{confirm:true,pairingVersion:2})).status,200);
  const p=f.proof('prepare-renewal-v1',{confirm:true});
  assert.equal((await f.send('prepare-renewal-v1',p)).status,403);
  assert.equal((await f.send('prepare-renewal-v1',p,{path:'%70repare-renewal-v1'})).status,403);
  assert.equal(f.host.store.db.prepare('PRAGMA user_version').get().user_version,3);
  assert.equal(readdirSync(f.dir).some(n=>n.startsWith('axis.pre-renewal-v1-')||n==='remote-tls-v1'),false);
});

test('managed fixture denies local proof and invalidates HTTPS if exact private DB path evidence changes',async t=>{
  const f=await hostFixture(t);
  assert.equal((await f.call('prepare-v2',{confirm:true,pairingVersion:2})).status,200);
  assert.equal((await f.call('prepare-renewal-v1',{confirm:true})).status,200);
  const choice=(await f.call('interfaces')).body.interfaces[0];
  const active=await f.call('start-renewal-v1',{...choice,port:0,confirm:true});
  assert.equal(active.status,200);
  const scope=active.body.status.scope,certificate=readFileSync(join(f.dir,'remote-tls-v1','certificate.pem'));
  const path=join(f.dir,'axis.sqlite');
  try{
    chmodSync(path,0o644); // self-created disposable fixture, not user DB
    assert.equal((await f.health()).capabilities.includes('remote-credential-renewal-fixture-v1'),false);
    assert.equal((await f.call('status')).status,403);
    const result=await pinnedRemoteRequest(scope,{certificate,method:'GET',path:'/api/health',allowTestLoopback:true,pairingVersion:2,renewalEnabled:true})
      .then(r=>r.status,()=>null);
    // The manager cancels active TLS sockets immediately. A 503 response or
    // closed socket is a valid fail-closed result, never a 200 capability.
    assert.ok(result===503||result===null);
  }finally{chmodSync(path,0o600);}
  const status=await f.call('status');
  assert.ok(['closed','stopping'].includes(status.body.status.state));
});
