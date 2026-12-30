import test from 'node:test';
import assert from 'node:assert/strict';
import {generateKeyPairSync,randomBytes,sign,createHmac} from 'node:crypto';
import {mkdtempSync,rmSync,openSync,closeSync,fsyncSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {once} from 'node:events';
import {AxisStore} from '../services/host/store.mjs';
import {createServer} from '../services/host/server.mjs';
import {makeHostIdentity} from '../services/host/lifecycle.mjs';
import {makeRemoteControlProof} from '../services/host/remote_control.mjs';
import {readRemoteDeviceAuthorizationsV2} from '../services/host/remote_device_list_v2.mjs';
import {migrateRemoteDeviceIdentityV2,createDurableRemoteDeviceIdentityRegistry} from '../services/host/remote_device_identity_registry.mjs';
import {enrollmentTranscript} from '../services/host/remote_device_identity_contract.mjs';

const EPOCH=1800000000000,TTL=86400000,params={pairingVersion:2},name='iPhone 15 Pro Max';
function fixture(t){
  const dir=mkdtempSync(join(tmpdir(),'axis-v2-device-list-')),admin=randomBytes(32).toString('base64url'),path=join(dir,'fixture.sqlite');
  let now=EPOCH,store=new AxisStore(path,admin,{clock:()=>now}),registry;
  const scope=()=>Object.freeze({endpoint:'https://127.0.0.1:8044',tlsFingerprint:'d'.repeat(64),runtimeId:store.runtimeId,journalId:store.journalId});
  const prepare=()=>{
    migrateRemoteDeviceIdentityV2(store,{backupBeforeMigration(s){
      const file=join(dir,'backup.sqlite');closeSync(openSync(file,'wx',0o600));s.db.prepare('VACUUM INTO ?').run(file);
      const fd=openSync(file,'r+');try{fsyncSync(fd);}finally{closeSync(fd);}return true;
    }});
    registry=createDurableRemoteDeviceIdentityRegistry(store,{allowTestLoopback:true});
  };
  t.after(()=>{registry?.close();store.close();rmSync(dir,{recursive:true,force:true});});
  return {admin,get store(){return store;},get registry(){return registry;},scope,prepare,advance(n){now+=n;},clock:()=>now,
    reopen(){registry?.close();store.close();store=new AxisStore(path,admin,{clock:()=>now});registry=createDurableRemoteDeviceIdentityRegistry(store,{allowTestLoopback:true});}};
}
function phone(){
  const {privateKey,publicKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),jwk=publicKey.export({format:'jwk'});
  const pub=Buffer.concat([Buffer.from([4]),Buffer.from(jwk.x,'base64url'),Buffer.from(jwk.y,'base64url')]).toString('base64url');
  return {pub,request(invitation){return {invitation,publicKey:pub,name,signature:sign('sha256',enrollmentTranscript(invitation,pub,name),{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url')};}};
}
function enroll(f,p,options={mode:'enroll',target:null},legacyBearer=null){
  return f.registry.consume(p.request(f.registry.issue(f.admin,f.scope(),options)),f.scope(),{legacyBearer});
}
const expectedKeys=['id','name','role','enrollmentVersion','createdAt','credentialIssuedAt','expiresAt','revokedAt','authorizationState'];
const unavailable=e=>e?.code==='remote_device_list_unavailable';

test('prepared V2 read model preserves legacy and same-name devices, distinct issuance, expiry and revoke across reopen without writes',t=>{
  const f=fixture(t),legacy=f.store.issueRemoteDevice(name,f.scope()),legacy2=f.store.issueRemoteDevice(name,f.scope());
  // Generic local-only pairing must never show in the remote registry list.
  const ordinary=f.store.pair({code:f.store.pairCode(f.store.auth(f.admin)).code,name});
  assert.throws(()=>readRemoteDeviceAuthorizationsV2(f.store,f.admin),unavailable);
  assert.equal(f.store.db.prepare('PRAGMA user_version').get().user_version,2);
  f.prepare();assert.equal(f.store.db.prepare('PRAGMA user_version').get().user_version,3);
  assert.throws(()=>readRemoteDeviceAuthorizationsV2(f.store,ordinary.token),e=>e.status===403);
  f.advance(10);const a=phone(),b=phone(),first=enroll(f,a),second=enroll(f,b);
  f.advance(10);const bound=enroll(f,phone(),{mode:'bind-legacy',target:legacy2.device.id},legacy2.token);
  f.advance(TTL);const renewed=enroll(f,a,{mode:'rotate',target:first.device.id});
  f.store.revoke(f.store.auth(f.admin),second.device.id);
  f.reopen();
  const before=f.store.db.prepare('SELECT count(*) AS n FROM events').get().n;
  const total=f.store.db.prepare('SELECT count(*) AS n FROM devices').get().n;
  const reply=readRemoteDeviceAuthorizationsV2(f.store,f.admin);
  assert.equal(reply.pairingVersion,2);assert.equal(reply.observedAt,f.clock());assert.equal(reply.runtimeId,f.store.runtimeId);assert.equal(reply.journalId,f.store.journalId);
  assert.equal(reply.devices.length,4);assert.equal(new Set(reply.devices.map(x=>x.id)).size,4);
  assert.ok(reply.devices.every(x=>x.name===name&&x.role==='approver'&&Object.keys(x).join(',')===expectedKeys.join(',')));
  assert.ok(!reply.devices.some(x=>x.id===ordinary.device.id));
  const byId=Object.fromEntries(reply.devices.map(x=>[x.id,x]));
  assert.deepEqual(byId[legacy.device.id],{...legacy.device,enrollmentVersion:1,credentialIssuedAt:legacy.device.createdAt,authorizationState:'expired'});
  assert.equal(byId[bound.device.id].createdAt,legacy2.device.createdAt);
  assert.equal(byId[bound.device.id].credentialIssuedAt,bound.credentialIssuedAt);
  assert.equal(byId[bound.device.id].authorizationState,'expired'); // exactly at expiry
  assert.equal(byId[renewed.device.id].createdAt,first.device.createdAt);
  assert.equal(byId[renewed.device.id].credentialIssuedAt,renewed.credentialIssuedAt);
  assert.equal(byId[renewed.device.id].expiresAt-renewed.credentialIssuedAt,TTL);
  assert.equal(byId[renewed.device.id].authorizationState,'active');
  assert.equal(byId[second.device.id].authorizationState,'revoked');
  for(const secret of [f.admin,legacy.token,legacy2.token,first.token,second.token,renewed.token,bound.token,a.pub,b.pub])
    assert.ok(!JSON.stringify(reply).includes(secret));
  assert.equal(f.store.db.prepare('SELECT count(*) AS n FROM events').get().n,before);
  assert.equal(f.store.db.prepare('SELECT count(*) AS n FROM devices').get().n,total);
  assert.throws(()=>readRemoteDeviceAuthorizationsV2(f.store,ordinary.token),e=>e.status===401);
  assert.throws(()=>readRemoteDeviceAuthorizationsV2(f.store,renewed.token),e=>e.status===401);
  const old=f.store.devices(f.store.auth(f.admin));assert.equal(old.length,5);
  assert.ok(old.every(x=>Object.keys(x).sort().join(',')==='createdAt,expiresAt,id,name,revokedAt,role'));
});
test('missing preparation and corrupt list state are denied with fixed redacted failure',t=>{
  const f=fixture(t),v1=f.store.issueRemoteDevice(name,f.scope());
  f.prepare();
  f.advance(10);
  assert.equal(readRemoteDeviceAuthorizationsV2(f.store,f.admin).devices.length,1);
  f.store.db.prepare('UPDATE devices SET expires_at=? WHERE id=?').run(EPOCH+1,v1.device.id);
  assert.throws(()=>readRemoteDeviceAuthorizationsV2(f.store,f.admin),unavailable);
  f.store.db.prepare('UPDATE devices SET expires_at=? WHERE id=?').run(EPOCH+TTL,v1.device.id);
  f.advance(-11);
  assert.throws(()=>readRemoteDeviceAuthorizationsV2(f.store,f.admin),unavailable);
  f.advance(11);
  f.store.db.prepare("DELETE FROM axis_metadata WHERE key='remote_device_identity_v2_schema'").run();
  assert.throws(()=>readRemoteDeviceAuthorizationsV2(f.store,f.admin),unavailable);
});
async function listen(t,f,{enabled}){
  let identity,calls=0;
  const server=createServer(f.store,{identity:()=>identity,remoteManager:()=>{calls++;throw Error('list must not start listener')},enableEnrollmentV2:enabled,remoteClock:f.clock});
  server.listen(0,'127.0.0.1');await once(server,'listening');
  const port=server.address().port,base='http://127.0.0.1:'+port;
  identity=makeHostIdentity(f.admin,port,undefined,f.store.journalId);
  t.after(()=>new Promise((resolve,reject)=>server.close(e=>e?reject(e):resolve())));
  const proof=()=>makeRemoteControlProof(f.admin,identity,'devices-v2',params,{now:f.clock()});
  async function send(data,{path='devices-v2',bearer=f.admin,journal=identity.journalId}={}){
    const r=await fetch(base+'/api/host/remote/'+path,{method:'POST',headers:{authorization:'Bearer '+bearer,'x-axis-journal-id':journal,'content-type':'application/json'},body:JSON.stringify(data)});
    return {status:r.status,body:await r.json()};
  }
  return {proof,send,calls:()=>calls,health:async()=>await(await fetch(base+'/api/health')).json(),v1:async()=>await(await fetch(base+'/api/devices',{headers:{authorization:'Bearer '+f.admin}})).json()};
}
test('exact optional host route: capability, HMAC, nonce, admin and journal gates; V1 default and list unchanged',async t=>{
  const f=fixture(t),v1=f.store.issueRemoteDevice(name,f.scope());
  const disabled=await listen(t,f,{enabled:false});
  assert.ok(!(await disabled.health()).capabilities.includes('remote-device-list-v2'));
  assert.equal((await disabled.send(disabled.proof())).status,403);
  assert.equal(f.store.db.prepare('PRAGMA user_version').get().user_version,2);
  const enabled=await listen(t,f,{enabled:true});
  assert.ok((await enabled.health()).capabilities.includes('remote-device-list-v2'));
  const missing=await enabled.send(enabled.proof());
  assert.equal(missing.status,409);assert.equal(missing.body.error,'remote_device_list_unavailable');
  assert.equal(f.store.db.prepare('PRAGMA user_version').get().user_version,2);
  f.prepare();const p=enabled.proof();
  const expected=createHmac('sha256',f.admin).update(JSON.stringify(['axis/host-remote-control/v1',p.runtimeId,p.instanceId,p.port,p.journalId,p.nonce,p.issuedAt,'devices-v2',[2]])).digest('hex');
  assert.equal(p.proof,expected);
  for(const bad of [
    {...p,params:{}},{...p,params:{pairingVersion:1}},{...p,params:{pairingVersion:2,confirm:true}},
    {...p,action:'status'},{...p,proof:'a'.repeat(64)}
  ]) assert.equal((await enabled.send(bad)).status,403);
  assert.equal((await enabled.send(p,{path:'devices-v2?extra=1'})).status,403);
  assert.equal((await enabled.send(p,{journal:'a'.repeat(64)})).status,403);
  assert.equal((await enabled.send(p,{bearer:v1.token})).status,403);
  const response=await enabled.send(p);
  assert.equal(response.status,200);assert.equal(response.body.devices.length,1);
  assert.equal((await enabled.send(p)).status,403);
  assert.equal(enabled.calls(),0);assert.equal(disabled.calls(),0);
  assert.deepEqual(await enabled.v1(),{devices:[v1.device]});
  assert.equal((await disabled.send(disabled.proof())).status,403);
});
