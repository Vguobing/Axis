import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,writeFileSync,rmSync,openSync,closeSync,fsyncSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {randomBytes,generateKeyPairSync,sign} from 'node:crypto';
import {once} from 'node:events';
import {spawn} from 'node:child_process';
import {AxisStore} from '../services/host/store.mjs';
import {createServer} from '../services/host/server.mjs';
import {makeHostIdentity} from '../services/host/lifecycle.mjs';
import {migrateRemoteDeviceIdentityV2,createDurableRemoteDeviceIdentityRegistry} from '../services/host/remote_device_identity_registry.mjs';
import {enrollmentTranscript} from '../services/host/remote_device_identity_contract.mjs';

function phone(){
  const {privateKey,publicKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),jwk=publicKey.export({format:'jwk'});
  const pub=Buffer.concat([Buffer.from([4]),Buffer.from(jwk.x,'base64url'),Buffer.from(jwk.y,'base64url')]).toString('base64url');
  return invitation=>{
    const name='iPhone 15 Pro Max';
    return {invitation,name,publicKey:pub,signature:sign('sha256',enrollmentTranscript(invitation,pub,name),{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url')};
  };
}
async function listen(store,admin,enabled){
  let identity,calls=0,lists=0;
  const server=createServer(store,{identity:()=>identity,remoteManager:()=>{calls++;throw Error('No listener permitted in this fixture')},enableEnrollmentV2:enabled});
  server.prependListener('request',req=>{if(req.url==='/api/host/remote/devices-v2')lists++;});
  server.listen(0,'127.0.0.1');await once(server,'listening');
  const port=server.address().port;identity=makeHostIdentity(admin,port,undefined,store.journalId);
  return {endpoint:'http://127.0.0.1:'+port,calls:()=>calls,lists:()=>lists,close:()=>new Promise((res,rej)=>server.close(e=>e?rej(e):res()))};
}
test('actual AxisApi Dart V2 device read contract, prepared/disabled/unprepared Node SQLite hosts without mutations',{timeout:30000},async t=>{
  const dir=mkdtempSync(join(tmpdir(),'axis-v2-list-dart-')),admin=randomBytes(32).toString('base64url'),tokenFile=join(dir,'token');
  writeFileSync(tokenFile,admin,{mode:0o600});
  const label='iPhone 15 Pro Max';let at=Date.now()-86400010;
  const store=new AxisStore(join(dir,'ready.sqlite'),admin,{clock:()=>at}),unprepared=new AxisStore(join(dir,'unprepared.sqlite'),admin);
  let registry;const hosts=[];
  t.after(async()=>{await Promise.all(hosts.map(h=>h.close()));registry?.close();store.close();unprepared.close();rmSync(dir,{recursive:true,force:true});});
  const scope=Object.freeze({endpoint:'https://127.0.0.1:8044',tlsFingerprint:'f'.repeat(64),runtimeId:store.runtimeId,journalId:store.journalId});
  store.issueRemoteDevice(label,scope);
  unprepared.issueRemoteDevice(label,Object.freeze({...scope,runtimeId:unprepared.runtimeId,journalId:unprepared.journalId}));
  migrateRemoteDeviceIdentityV2(store,{backupBeforeMigration(s){
    const backup=join(dir,'backup.sqlite');closeSync(openSync(backup,'wx',0o600));s.db.prepare('VACUUM INTO ?').run(backup);
    const fd=openSync(backup,'r+');try{fsyncSync(fd);}finally{closeSync(fd);}return true;
  }});
  registry=createDurableRemoteDeviceIdentityRegistry(store,{allowTestLoopback:true});
  at+=1;const a=phone(),b=phone(),first=registry.consume(a(registry.issue(admin,scope)),scope);
  const second=registry.consume(b(registry.issue(admin,scope)),scope);
  at+=86400010;
  registry.consume(a(registry.issue(admin,scope,{mode:'rotate',target:first.device.id})),scope);
  store.revoke(store.auth(admin),second.device.id);
  for(const [s,enabled] of [[store,true],[store,false],[unprepared,true]])hosts.push(await listen(s,admin,enabled));
  const before=store.db.prepare('SELECT * FROM devices ORDER BY id').all(),events=store.db.prepare('SELECT count(*) AS n FROM events').get().n;
  const unpreparedBefore=unprepared.db.prepare('SELECT * FROM devices ORDER BY id').all();
  const child=spawn(process.env.DART_BIN||'dart',[resolve('apps/axis_client/test_support/remote_device_list_v2_smoke.dart'),tokenFile,...hosts.map(h=>h.endpoint)],{stdio:['ignore','pipe','pipe']});
  let out='',err='';child.stdout.on('data',x=>out+=x);child.stderr.on('data',x=>err+=x);
  const [code]=await once(child,'close');assert.equal(code,0,err);assert.match(out,/PASS \(explicit V2 list/);
  assert.deepEqual(hosts.map(h=>h.lists()),[2,0,1]);
  assert.deepEqual(hosts.map(h=>h.calls()),[0,0,0]);
  assert.deepEqual(store.db.prepare('SELECT * FROM devices ORDER BY id').all(),before);
  assert.equal(store.db.prepare('SELECT count(*) AS n FROM events').get().n,events);
  assert.deepEqual(unprepared.db.prepare('SELECT * FROM devices ORDER BY id').all(),unpreparedBefore);
  assert.equal(unprepared.db.prepare('PRAGMA user_version').get().user_version,2);
  assert.equal(unprepared.db.prepare("SELECT name FROM sqlite_schema WHERE name='axis_remote_device_identity_v2'").get(),undefined);
  console.log(out.trim());
});
