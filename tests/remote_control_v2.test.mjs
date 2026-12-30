// All stores, backups, certificates and listeners in these tests are
// disposable loopback fixtures. No normal runtime, interface or user device.
import test from 'node:test';
import assert from 'node:assert/strict';
import {createHmac,generateKeyPairSync,randomBytes,randomUUID,sign} from 'node:crypto';
import {mkdtempSync,rmSync,readFileSync,readdirSync,existsSync,statSync,copyFileSync,closeSync,openSync,fsyncSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {once} from 'node:events';
import {DatabaseSync} from 'node:sqlite';
import {AxisStore} from '../services/host/store.mjs';
import {createServer,start} from '../services/host/server.mjs';
import {makeHostIdentity,challenge,verifyJournalProof} from '../services/host/lifecycle.mjs';
import {makeRemoteControlProof} from '../services/host/remote_control.mjs';
import {createRemoteListenerManager} from '../services/host/remote_listener.mjs';
import {loadOrCreateRemoteCertificate} from '../services/host/remote_certificate.mjs';
import {pinnedRemoteRequest} from '../services/host/remote_transport.mjs';
import {enrollmentTranscript} from '../services/host/remote_device_identity_contract.mjs';

const TABLE='axis_remote_device_identity_v2',MARKER='remote_device_identity_v2_schema',prepare={confirm:true,pairingVersion:2};
const proofBinding={interfaceName:'fake-en0',address:'192.168.22.44',port:8799,confirm:true};
const loopbackBinding={interfaceName:'lo-test',address:'127.0.0.1',port:0};
const syntheticInterfaces=()=>({'lo-test':[{address:'127.0.0.1',family:'IPv4',internal:true,netmask:'255.0.0.0',cidr:'127.0.0.1/8'}]});
const exactTarget='remote-01234567-89ab-4cde-8fab-0123456789ab',otherTarget='remote-01234567-89ab-4cde-8fab-0123456789ac';
const fault=code=>e=>e?.code===code;
const token=()=>randomBytes(32).toString('base64url');
const close=server=>new Promise((resolve,reject)=>server.close(e=>e?reject(e):resolve()));
function disposable(t){
  const dir=mkdtempSync(join(tmpdir(),'axis-v2-control-only-'));t.after(()=>rmSync(dir,{recursive:true,force:true}));return dir;
}
function marker(db){return db.prepare('SELECT value FROM axis_metadata WHERE key=?').get(MARKER)?.value;}
function hasTable(db){return !!db.prepare('SELECT name FROM sqlite_schema WHERE name=?').get(TABLE);}
function phone(){
  const {privateKey,publicKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),jwk=publicKey.export({format:'jwk'});
  const pub=Buffer.concat([Buffer.from([4]),Buffer.from(jwk.x,'base64url'),Buffer.from(jwk.y,'base64url')]).toString('base64url');
  return invitation=>{
    const name='iPhone 15 Pro Max';
    return {invitation,name,publicKey:pub,signature:sign('sha256',enrollmentTranscript(invitation,pub,name),
      {key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url')};
  };
}
async function send(port,admin,identity,action,data,{bearer=admin,journal=identity.journalId,path=action}={}){
  const response=await fetch(`http://127.0.0.1:${port}/api/host/remote/${path}`,{method:'POST',
    headers:{'content-type':'application/json',authorization:'Bearer '+bearer,'x-axis-journal-id':journal},
    body:JSON.stringify(data)});
  return {status:response.status,body:await response.json()};
}
async function localServer(t,store,admin,manager,{enabled=false,clock=Date.now}={}){
  let identity,providerCalls=0;
  const server=createServer(store,{identity:()=>identity,remoteManager:()=>{providerCalls++;return manager;},remoteClock:clock,enableEnrollmentV2:enabled});
  server.listen(0,'127.0.0.1');await once(server,'listening');const port=server.address().port;
  identity=makeHostIdentity(admin,port,undefined,store.journalId);
  t.after(()=>close(server));
  const proof=(action,params={},options={})=>makeRemoteControlProof(admin,identity,action,params,{now:clock(),...options});
  return {identity,proof,send:(action,data,opts)=>send(port,admin,identity,action,data,opts),
    health:async()=>await(await fetch(`http://127.0.0.1:${port}/api/health`)).json(),calls:()=>providerCalls};
}

test('new version/mode/target/prepare are exact HMAC-bound opt-in operations; existing v1 shapes and replay gate remain',async t=>{
  const dir=disposable(t),admin=token(),store=new AxisStore(join(dir,'fixture.sqlite'),admin);t.after(()=>store.close());
  const calls=[];
  const manager={
    prepareEnrollmentV2(a){assert.equal(a,admin);calls.push(['prepare']);return {prepared:true,pairingVersion:2};},
    start(a,binding){assert.equal(a,admin);calls.push(['start',binding]);return {state:'active'};},
    issueInvitation(a,options){assert.equal(a,admin);calls.push(['invite',options]);return {synthetic:true};},
  };
  const f=await localServer(t,store,admin,manager,{enabled:true}),health=await f.health();
  assert.ok(health.capabilities.includes('remote-control-v1'));
  assert.ok(health.capabilities.includes('remote-control-v2'));
  const p=f.proof('prepare-v2',prepare);
  const expected=createHmac('sha256',admin).update(JSON.stringify(['axis/host-remote-control/v1',p.runtimeId,p.instanceId,p.port,p.journalId,p.nonce,p.issuedAt,p.action,[true,2]])).digest('hex');
  assert.equal(p.proof,expected);
  const startProof=f.proof('start',{...proofBinding,pairingVersion:2});
  const invite=f.proof('invite',{...prepare,mode:'rotate',target:exactTarget});
  for(const [action,bad] of [
    ['prepare-v2',{...p,params:{confirm:false,pairingVersion:2}}],
    ['prepare-v2',{...p,params:{confirm:true,pairingVersion:1}}],
    ['prepare-v2',{...p,params:{confirm:true,pairingVersion:2,extra:true}}],
    ['prepare-v2',{...p,issuedAt:p.issuedAt-1}],
    ['start',{...startProof,params:proofBinding}],
    ['start',{...startProof,params:{...proofBinding,pairingVersion:3}}],
    ['start',{...startProof,action:'prepare-v2'}],
    ['invite',{...invite,params:{...prepare,mode:'bind-legacy',target:exactTarget}}],
    ['invite',{...invite,params:{...prepare,mode:'rotate',target:otherTarget}}],
    ['invite',{...invite,params:{...prepare,mode:'enroll',target:null}}],
    ['invite',{...invite,params:{confirm:true}}],
    ['invite',{...invite,params:{...prepare,mode:'rotate',target:null}}],
  ])assert.equal((await f.send(action,bad)).status,403);
  assert.equal((await f.send('prepare-v2',p,{journal:'f'.repeat(64)})).status,403);
  assert.equal((await f.send('prepare-v2',p,{bearer:token()})).status,403);
  assert.equal(f.calls(),0);
  const prepared=await f.send('prepare-v2',p);assert.deepEqual(prepared,{status:200,body:{preparation:{prepared:true,pairingVersion:2}}});
  assert.equal((await f.send('prepare-v2',p)).status,403);
  assert.equal((await f.send('start',startProof)).status,200);
  assert.deepEqual(calls.at(-1),['start',{interfaceName:proofBinding.interfaceName,address:proofBinding.address,port:proofBinding.port,pairingVersion:2}]);
  assert.equal((await f.send('invite',invite)).status,200);
  assert.deepEqual(calls.at(-1),['invite',{pairingVersion:2,mode:'rotate',target:exactTarget}]);
  assert.equal((await f.send('start',f.proof('start',proofBinding))).status,200);
  assert.deepEqual(calls.at(-1),['start',{interfaceName:proofBinding.interfaceName,address:proofBinding.address,port:proofBinding.port}]);
  assert.equal((await f.send('invite',f.proof('invite',{confirm:true}))).status,200);
  assert.deepEqual(calls.at(-1),['invite',undefined]);
  for(const params of [{...prepare,mode:'unknown',target:null},{...prepare,mode:'enroll',target:otherTarget},{...prepare,mode:'rotate',target:'iPhone 15 Pro Max'},{...prepare,mode:'bind-legacy',target:'host-admin'}])
    assert.throws(()=>f.proof('invite',params));
  assert.equal(hasTable(store.db),false);
});

async function temporaryHost(t,dir,{enabled=false}={}){
  const host=start({runtimeDir:dir,port:0,enableEnrollmentV2:enabled});
  await once(host.server,'axis-ready');
  async function stop(){
    if(host.server.listening){const done=once(host.server,'axis-closed');host.server.close();await done;}
  }
  t.after(stop);
  const port=host.server.address().port,admin=readFileSync(join(dir,'admin-token'),'utf8').trim(),nonce=challenge();
  const identity=await(await fetch(`http://127.0.0.1:${port}/api/host/identity?challenge=${nonce}`)).json();
  assert.ok(verifyJournalProof(admin,port,nonce,identity));
  return {host,port,admin,identity,stop,health:async()=>await(await fetch(`http://127.0.0.1:${port}/api/health`)).json(),
    proof:(action,params={})=>makeRemoteControlProof(admin,identity,action,params),
    send:(action,data,opts)=>send(port,admin,identity,action,data,opts)};
}

test('real default host remains v1-only: health/status/valid v2 proofs never create TLS material, identity schema or migration backup',async t=>{
  const dir=disposable(t),f=await temporaryHost(t,dir);
  assert.equal((await f.health()).capabilities.includes('remote-control-v2'),false);
  assert.deepEqual((await f.send('status',f.proof('status'))).body.status,{state:'closed',reason:'not_started'});
  for(const [action,params] of [['prepare-v2',prepare],['start',{...proofBinding,pairingVersion:2}],['invite',{...prepare,mode:'enroll',target:null}]])
    assert.equal((await f.send(action,f.proof(action,params))).status,403);
  assert.equal(hasTable(f.host.store.db),false);assert.equal(marker(f.host.store.db),undefined);
  assert.equal(readdirSync(dir).some(x=>x.startsWith('axis.pre-enrollment-v2-')),false);
  assert.equal(existsSync(join(dir,'remote-tls-v1')),false);
});

test('real opt-in disposable runtime: authenticated preparation makes a private consistent pre-DDL backup and not a listener; replay denied',async t=>{
  const dir=disposable(t),f=await temporaryHost(t,dir,{enabled:true});
  assert.ok((await f.health()).capabilities.includes('remote-control-v2'));
  const scope=Object.freeze({endpoint:'https://127.0.0.1:8044',tlsFingerprint:'a'.repeat(64),
    runtimeId:f.host.store.runtimeId,journalId:f.host.store.journalId});
  const legacy=f.host.store.issueRemoteDevice('legacy phone',scope),journal=f.host.store.journalId;
  assert.equal(hasTable(f.host.store.db),false);
  const p=f.proof('prepare-v2',prepare);
  const prepared=await f.send('prepare-v2',p);
  assert.deepEqual(prepared,{status:200,body:{preparation:{prepared:true,pairingVersion:2}}});
  assert.ok(!JSON.stringify(prepared).includes(f.admin));
  assert.equal((await f.send('prepare-v2',p)).status,403);
  assert.equal(marker(f.host.store.db),'1');assert.equal(hasTable(f.host.store.db),true);
  assert.equal(f.host.store.db.prepare('PRAGMA user_version').get().user_version,3);
  assert.equal(f.host.store.auth(legacy.token,{remoteScope:scope}).id,legacy.device.id);
  assert.equal(f.host.store.journalId,journal);
  assert.deepEqual((await f.send('status',f.proof('status'))).body.status,{state:'closed',reason:'not_started'});
  assert.equal(existsSync(join(dir,'remote-tls-v1')),false);
  const names=readdirSync(dir).filter(x=>x.startsWith('axis.pre-enrollment-v2-'));
  assert.equal(names.length,1);const backupPath=join(dir,names[0]);
  if(process.platform!=='win32')assert.equal(statSync(backupPath).mode&0o777,0o600);
  const backup=new DatabaseSync(backupPath,{readOnly:true});
  assert.equal(hasTable(backup),false);assert.equal(marker(backup),undefined);
  assert.equal(backup.prepare('PRAGMA user_version').get().user_version,2);
  assert.equal(backup.prepare('SELECT id FROM devices').get().id,legacy.device.id);
  assert.equal(backup.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get().value,journal);
  backup.close();
  const repeated=await f.send('prepare-v2',f.proof('prepare-v2',prepare));assert.equal(repeated.status,200);
  assert.equal(readdirSync(dir).filter(x=>x.startsWith('axis.pre-enrollment-v2-')).length,1);
  await f.stop();
  const reopenedDefault=await temporaryHost(t,dir);
  assert.equal(marker(reopenedDefault.host.store.db),'1');
  assert.equal((await reopenedDefault.health()).capabilities.includes('remote-control-v2'),false);
  const disabled=await reopenedDefault.send('prepare-v2',reopenedDefault.proof('prepare-v2',prepare));
  assert.equal(disabled.status,403);
  // Exercise version-policy rejection with only a loopback fixture, never a
  // real private network address on the restarted production host process.
  const afterRestartManager=createRemoteListenerManager({store:reopenedDefault.host.store,allowTestLoopback:true,
    networkInterfaces:syntheticInterfaces,certificateProvider:()=>{throw Error('provider must not be reached');}});
  assert.throws(()=>afterRestartManager.start(reopenedDefault.admin,loopbackBinding),fault('remote_protocol_mismatch'));
  await afterRestartManager.close();await reopenedDefault.stop();
  assert.equal(readdirSync(dir).filter(x=>x.startsWith('axis.pre-enrollment-v2-')).length,1);
  // A controlled restore is a separate, explicit operation only against a
  // disposable COPY of that backup. Never remove policy marker on a migrated
  // journal. This proves a pre-migration backup can still run V1 in isolation.
  const restored=join(dir,'controlled-restored-copy.sqlite');copyFileSync(backupPath,restored);
  const restoredStore=new AxisStore(restored,f.admin);
  const restoredManager=createRemoteListenerManager({store:restoredStore,allowTestLoopback:true,networkInterfaces:syntheticInterfaces,
    certificateProvider:()=>loadOrCreateRemoteCertificate({runtime:dir,host:'127.0.0.1',allowTestLoopback:true})});
  try{
    assert.equal(marker(restoredStore.db),undefined);assert.equal(restoredStore.journalId,journal);
    assert.equal(restoredStore.auth(legacy.token,{remoteScope:scope}).id,legacy.device.id);
    const active=await restoredManager.start(f.admin,loopbackBinding);assert.equal(active.state,'active');assert.equal(active.pairingVersion,undefined);
  }finally{await restoredManager.close();restoredStore.close();}
});

function managerFixture(t){
  const dir=disposable(t),admin=token(),store=new AxisStore(join(dir,'fixture.sqlite'),admin);
  t.after(()=>store.close());
  let backups=0,providerCalls=0,failBackup=false;
  const provider=()=>{providerCalls++;return loadOrCreateRemoteCertificate({runtime:dir,host:'127.0.0.1',allowTestLoopback:true});};
  const backup=actual=>{
    if(failBackup)return false;
    const p=join(dir,'pre-v2-'+randomUUID()+'.sqlite');closeSync(openSync(p,'wx',0o600));
    actual.db.prepare('VACUUM INTO ?').run(p);const fd=openSync(p,'r+');try{fsyncSync(fd);}finally{closeSync(fd);}backups++;return true;
  };
  function manager(enabled=true){const value=createRemoteListenerManager({store,certificateProvider:provider,networkInterfaces:syntheticInterfaces,
    allowTestLoopback:true,enableEnrollmentV2:enabled,...(enabled?{backupBeforeV2Migration:backup}:{})});return value;}
  return {dir,admin,store,manager,provider,counts:()=>({backups,providerCalls}),failBackup:value=>{failBackup=value;}};
}

test('preparation only when closed and backup success; transient DDL failure rolls back schema marker and preserves ordinary v1',async t=>{
  const f=managerFixture(t),m=f.manager();t.after(()=>m.close());
  assert.throws(()=>m.start(f.admin,{...loopbackBinding,pairingVersion:2}),fault('remote_v2_not_prepared'));
  assert.deepEqual(f.counts(),{backups:0,providerCalls:0});
  f.failBackup(true);assert.throws(()=>m.prepareEnrollmentV2(f.admin),/migration_backup_required/);
  assert.equal(hasTable(f.store.db),false);assert.equal(marker(f.store.db),undefined);
  f.failBackup(false);
  f.store.db.exec("CREATE TRIGGER fail_marker BEFORE INSERT ON axis_metadata WHEN NEW.key='remote_device_identity_v2_schema' BEGIN SELECT RAISE(ABORT,'synthetic DDL boundary failure'); END;");
  assert.throws(()=>m.prepareEnrollmentV2(f.admin),/synthetic DDL boundary failure/);
  assert.equal(hasTable(f.store.db),false);assert.equal(marker(f.store.db),undefined);
  f.store.db.exec('DROP TRIGGER fail_marker;');
  const active=await m.start(f.admin,loopbackBinding);assert.equal(active.pairingVersion,undefined);
  assert.throws(()=>m.prepareEnrollmentV2(f.admin),fault('remote_listener_busy'));
  assert.equal(marker(f.store.db),undefined);
  assert.throws(()=>m.issueInvitation(f.admin,{pairingVersion:2,mode:'enroll',target:null}),fault('remote_protocol_mismatch'));
  await m.stop(f.admin);
  assert.deepEqual(m.prepareEnrollmentV2(f.admin),{prepared:true,pairingVersion:2});
  assert.equal(marker(f.store.db),'1');
  assert.throws(()=>m.start(f.admin,loopbackBinding),fault('remote_protocol_mismatch'));
  assert.equal((await m.status(f.admin)).state,'closed');
});

test('real managed loopback v2 listener requires explicit mode and rejects v1 downgrade across stop/reopen including default-disabled manager',async t=>{
  const f=managerFixture(t);let m=f.manager();t.after(()=>m.close());
  const local=await localServer(t,f.store,f.admin,m,{enabled:true});
  assert.equal((await local.send('prepare-v2',local.proof('prepare-v2',prepare))).status,200);
  // Real HMAC start deliberately rejects loopback (production private
  // address requirement). Bind only through isolated manager fixture.
  const active=await m.start(f.admin,{...loopbackBinding,pairingVersion:2});
  assert.equal(active.pairingVersion,2);
  assert.deepEqual(Object.keys(active.scope).sort(),['endpoint','journalId','runtimeId','tlsFingerprint']);
  assert.equal((await local.send('status',local.proof('status'))).body.status.pairingVersion,2);
  assert.equal((await local.send('invite',local.proof('invite',{confirm:true}))).status,409);
  const proof=local.proof('invite',{...prepare,mode:'enroll',target:null});
  const issued=await local.send('invite',proof);assert.equal(issued.status,200);
  assert.equal(issued.body.invitation.v,2);assert.equal(issued.body.invitation.target,null);
  assert.equal((await local.send('invite',proof)).status,403);
  const p=phone(),scope=active.scope,cert=f.provider().certificate;
  const paired=await pinnedRemoteRequest(scope,{certificate:cert,method:'POST',path:'/api/remote/pair-v2',body:p(issued.body.invitation),pairingVersion:2,allowTestLoopback:true});
  assert.equal(paired.status,201);assert.equal(f.store.devices({role:'admin'}).length,1);
  const rotate=await local.send('invite',local.proof('invite',{...prepare,mode:'rotate',target:paired.body.device.id}));
  assert.equal(rotate.status,200);assert.equal(rotate.body.invitation.target,paired.body.device.id);
  assert.equal((await local.send('prepare-v2',local.proof('prepare-v2',prepare))).status,409);
  assert.throws(()=>m.start(f.admin,loopbackBinding),fault('remote_protocol_mismatch'));
  await m.stop(f.admin);
  assert.throws(()=>m.start(f.admin,loopbackBinding),fault('remote_protocol_mismatch'));
  await m.close();
  const disabled=f.manager(false);
  try{assert.throws(()=>disabled.start(f.admin,loopbackBinding),fault('remote_protocol_mismatch'));
    assert.throws(()=>disabled.start(f.admin,{...loopbackBinding,pairingVersion:2}),fault('remote_protocol_denied'));
    assert.throws(()=>disabled.prepareEnrollmentV2(f.admin),fault('remote_protocol_denied'));
  }finally{await disabled.close();}
  m=f.manager();
  assert.throws(()=>m.start(f.admin,loopbackBinding),fault('remote_protocol_mismatch'));
  assert.throws(()=>m.start(f.admin,{...loopbackBinding,pairingVersion:2}),fault('remote_v2_not_prepared'));
  assert.deepEqual(m.prepareEnrollmentV2(f.admin),{prepared:true,pairingVersion:2});
  assert.equal(f.counts().backups,1);
  const reopened=await m.start(f.admin,{...loopbackBinding,port:active.port,pairingVersion:2});
  const stale=await pinnedRemoteRequest(reopened.scope,{certificate:cert,method:'POST',path:'/api/remote/pair-v2',body:p(rotate.body.invitation),pairingVersion:2,allowTestLoopback:true});
  assert.equal(stale.status,401);
  const newInvite=m.issueInvitation(f.admin,{pairingVersion:2,mode:'rotate',target:paired.body.device.id});
  const renewed=await pinnedRemoteRequest(reopened.scope,{certificate:cert,method:'POST',path:'/api/remote/pair-v2',body:p(newInvite),pairingVersion:2,allowTestLoopback:true});
  assert.equal(renewed.status,201);assert.equal(renewed.body.device.id,paired.body.device.id);
  assert.equal(f.store.devices({role:'admin'}).length,1);
  assert.throws(()=>f.store.auth(paired.body.token,{remoteScope:scope}),e=>e.status===401);
});


test('failed authenticated preparation consumes its proof and rolls migration transaction back; only fresh explicit proof can later prepare',async t=>{
  const dir=disposable(t),f=await temporaryHost(t,dir,{enabled:true});
  f.host.store.db.exec("CREATE TRIGGER fail_marker BEFORE INSERT ON axis_metadata WHEN NEW.key='remote_device_identity_v2_schema' BEGIN SELECT RAISE(ABORT,'synthetic internal detail'); END;");
  const request=f.proof('prepare-v2',prepare);
  const failed=await f.send('prepare-v2',request);
  assert.equal(failed.status,500);assert.equal(failed.body.error,'internal');
  assert.ok(!JSON.stringify(failed.body).includes('synthetic internal detail'));
  assert.equal(hasTable(f.host.store.db),false);assert.equal(marker(f.host.store.db),undefined);
  assert.equal(readdirSync(dir).filter(x=>x.startsWith('axis.pre-enrollment-v2-')).length,1);
  f.host.store.db.exec('DROP TRIGGER fail_marker;');
  assert.equal((await f.send('prepare-v2',request)).status,403);
  assert.equal(hasTable(f.host.store.db),false);assert.equal(marker(f.host.store.db),undefined);
  const prepared=await f.send('prepare-v2',f.proof('prepare-v2',prepare));
  assert.equal(prepared.status,200);assert.equal(marker(f.host.store.db),'1');
  assert.equal(readdirSync(dir).filter(x=>x.startsWith('axis.pre-enrollment-v2-')).length,2);
  assert.equal(existsSync(join(dir,'remote-tls-v1')),false);
});
