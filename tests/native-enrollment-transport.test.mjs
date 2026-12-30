import test,{before,after} from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync,spawn} from 'node:child_process';
import {mkdtempSync,readFileSync,writeFileSync,rmSync,openSync,closeSync,fsyncSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {once} from 'node:events';
import {randomBytes,generateKeyPairSync,sign} from 'node:crypto';
import https from 'node:https';
import net from 'node:net';
import {AxisStore} from '../services/host/store.mjs';
import {migrateRemoteDeviceIdentityV2} from '../services/host/remote_device_identity_registry.mjs';
import {createRemoteStoreBridgeV2} from '../services/host/remote_store_bridge_v2.mjs';
import {createRemoteStoreBridge} from '../services/host/remote_store_bridge.mjs';
import {certificateFingerprint,closeRemoteTransport} from '../services/host/remote_transport.mjs';
import {enrollmentTranscript} from '../services/host/remote_device_identity_contract.mjs';

let build,probe;
before(()=>{if(process.platform!=='darwin')return;build=mkdtempSync(join(tmpdir(),'axis-native-enrollment-build-'));probe=join(build,'probe');
  execFileSync('swiftc',['-parse-as-library','-module-cache-path',join(build,'cache'),...['AxisPinnedRemoteTransport.swift','AxisRemoteInstallationProof.swift','AxisNativeEnrollmentTransport.swift'].map(x=>resolve('apps/axis_client/ios/Runner',x)),resolve('tests/native-enrollment-transport-probe.swift'),'-o',probe],{stdio:'inherit'});});
after(()=>{if(build)rmSync(build,{recursive:true,force:true});});
const gate={timeout:40000,skip:process.platform==='darwin'?false:'Requires Apple TLS runtime'};
function cert(t){const dir=mkdtempSync(join(tmpdir(),'axis-native-enroll-tls-'));t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const key=join(dir,'key.pem'),crt=join(dir,'crt.pem');execFileSync('openssl',['req','-x509','-newkey','rsa:2048','-sha256','-nodes','-days','1','-subj','/CN=Axis disposable enrollment fixture','-addext','subjectAltName=IP:127.0.0.1','-addext','extendedKeyUsage=serverAuth','-addext','basicConstraints=critical,CA:FALSE','-keyout',key,'-out',crt],{stdio:'ignore'});
  return {dir,key:readFileSync(key),certificate:readFileSync(crt)};}
async function listen(server){server.listen(0,'127.0.0.1');await once(server,'listening');return 'https://127.0.0.1:'+server.address().port;}
const identity=s=>({runtimeId:s.runtimeId,journalId:s.journalId,tlsFingerprint:s.tlsFingerprint});
const health={ok:true,transport:'synthetic-remote-tls-v2',capabilities:['history-v1','enrollment-v2']};
function json(res,status,body){res.writeHead(status,{'Content-Type':'application/json','Connection':'close'});res.end(JSON.stringify(body));}
function key(){const kp=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),p=kp.privateKey.export({format:'jwk'}),pub=Buffer.concat([Buffer.from([4]),Buffer.from(p.x,'base64url'),Buffer.from(p.y,'base64url')]).toString('base64url');return {fixture:Buffer.from(p.d,'base64url').toString('base64'),proof(i){const name='Synthetic v2 phone';return {invitation:i,publicKey:pub,name,signature:sign('sha256',enrollmentTranscript(i,pub,name),{key:kp.privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url')};}};}
function invitation(scope){return {v:2,...scope,mode:'enroll',target:null,code:randomBytes(32).toString('base64url'),expiresAt:Date.now()+300000};}
async function run(dir,invite,k,outcome='success',legacy){const file=join(dir,'fixture-'+randomBytes(8).toString('hex')+'.json');writeFileSync(file,JSON.stringify({invitation:invite,privateFixture:k.fixture,outcome,legacy}),{mode:0o600});
  const child=spawn(probe,[file],{stdio:['ignore','pipe','pipe']});let out='',err='';child.stdout.on('data',x=>out+=x);child.stderr.on('data',x=>err+=x);
  const timeout=setTimeout(()=>child.kill('SIGKILL'),20000);try{const [code]=await once(child,'close');assert.equal(code,0,err.match(/FAIL native enrollment fixture at [a-z ]+/)?.[0]??'Native fixture failed');assert.match(out,/PASS (native enrollment fixture|preflight denied)/);}finally{clearTimeout(timeout);rmSync(file,{force:true});}}
async function actual(t,version=2,legacyCount=0){const c=cert(t),admin=randomBytes(32).toString('base64url'),store=new AxisStore(join(c.dir,'disposable.sqlite'),admin);
  let scope,bridge;t.after(async()=>{if(bridge){bridge.closeEnrollment();await closeRemoteTransport(bridge.server);}store.close();});
  const reserve=net.createServer();reserve.listen(0,'127.0.0.1');await once(reserve,'listening');const port=reserve.address().port;await new Promise(r=>reserve.close(r));
  scope=Object.freeze({endpoint:'https://127.0.0.1:'+port,tlsFingerprint:certificateFingerprint(c.certificate),runtimeId:store.runtimeId,journalId:store.journalId});
  const legacy=[];for(let i=0;i<legacyCount;i++)legacy.push(store.issueRemoteDevice('Synthetic old phone',scope));
  if(version===2)migrateRemoteDeviceIdentityV2(store,{backupBeforeMigration(s){const path=join(c.dir,'fixture-backup.sqlite');closeSync(openSync(path,'wx',0o600));s.db.prepare('VACUUM INTO ?').run(path);const fd=openSync(path,'r+');try{fsyncSync(fd);}finally{closeSync(fd);}return true;}});
  bridge=(version===2?createRemoteStoreBridgeV2:createRemoteStoreBridge)({store,key:c.key,certificate:c.certificate,getScope:()=>scope,allowTestLoopback:true});
  const requests=[];bridge.server.on('request',req=>requests.push({path:req.url,method:req.method,auth:req.headers.authorization!==undefined,journal:req.headers['x-axis-journal-id']}));
  bridge.server.listen(port,'127.0.0.1');await once(bridge.server,'listening');
  return {scope,store,bridge,admin,c,requests,legacy};}

test('actual Swift pinned TLS v2 enroll/rotate/bind use exact isolated routes and preserve actor principal',gate,async t=>{
  const f=await actual(t,2,1),k=key(),enroll=f.bridge.issueInvitation(f.admin);await run(f.c.dir,enroll,k);
  const first=f.store.devices(f.store.auth(f.admin)).find(x=>x.id!==f.legacy[0].device.id);assert.ok(first.id);
  await run(f.c.dir,f.bridge.issueInvitation(f.admin,{mode:'rotate',target:first.id}),k);
  const after=f.store.devices(f.store.auth(f.admin));assert.equal(after.length,2);assert.equal(after.find(x=>x.id===first.id).createdAt,first.createdAt);
  const old=f.legacy[0],legacy={actor:old.device.id,token:old.token,createdAt:old.device.createdAt,expiresAt:old.device.expiresAt};
  await run(f.c.dir,f.bridge.issueInvitation(f.admin,{mode:'bind-legacy',target:old.device.id}),key(),'success',legacy);
  const all=f.store.devices(f.store.auth(f.admin));assert.equal(all.length,2);assert.equal(all.find(x=>x.id===old.device.id).createdAt,old.device.createdAt);
  const posts=f.requests.filter(x=>x.method==='POST');assert.deepEqual(posts.map(x=>[x.path,x.auth,x.journal]),[['/api/remote/pair-v2',false,f.scope.journalId],['/api/remote/pair-v2',false,f.scope.journalId],['/api/remote/bind-legacy-v2',true,f.scope.journalId]]);
  assert.equal(f.requests.filter(x=>x.method==='GET').length,12);assert.ok(f.requests.filter(x=>x.method==='GET').every(x=>!x.auth&&x.journal===undefined));
});
test('actual v1 host refuses v2 preflight with no secret HTTP or downgrade',gate,async t=>{
  const f=await actual(t,1);await run(f.c.dir,invitation(f.scope),key(),'preflight-denied');assert.deepEqual(f.requests.map(x=>x.path),['/api/health']);assert.equal(f.store.devices(f.store.auth(f.admin)).length,0);
});
async function fake(t,mode){const c=cert(t),requests=[],sockets=new Set();let scope,identityCount=0,posts=0;
  const server=https.createServer({key:c.key,cert:c.certificate},(req,res)=>{
    requests.push({path:req.url,auth:req.headers.authorization!==undefined,journal:req.headers['x-axis-journal-id']});
    if(req.url==='/api/health')return json(res,200,health);
    if(req.url==='/api/remote/identity'){identityCount++;return json(res,200,mode==='scope'&&identityCount===2?{...identity(scope),journalId:'f'.repeat(64)}:identity(scope));}
    const chunks=[];req.on('data',x=>chunks.push(x));req.on('end',()=>{posts++;if(mode==='redirect'){res.writeHead(307,{location:'/api/remote/pair',connection:'close'});res.end();}else req.socket.destroy();});
  });server.on('connection',s=>{sockets.add(s);s.once('close',()=>sockets.delete(s));});t.after(async()=>{for(const socket of sockets)socket.destroy();await new Promise(r=>server.close(r));});
  scope=Object.freeze({endpoint:await listen(server),tlsFingerprint:certificateFingerprint(c.certificate),runtimeId:randomBytes(32).toString('hex'),journalId:randomBytes(32).toString('hex')});
  return {c,scope,requests,get posts(){return posts;}};}

test('actual pinned TLS scope change, wrong pin, redirected or lost pair response never replay or downgrade',gate,async t=>{
  const scope=await fake(t,'scope');await run(scope.c.dir,invitation(scope.scope),key(),'scope-denied');assert.equal(scope.posts,0);assert.equal(scope.requests.length,4);
  const wrong=await fake(t,'lost');await run(wrong.c.dir,invitation({...wrong.scope,tlsFingerprint:'f'.repeat(64)}),key(),'preflight-denied');assert.equal(wrong.requests.length,0);
  for(const mode of ['redirect','lost']){const f=await fake(t,mode);await run(f.c.dir,invitation(f.scope),key(),'unknown');assert.equal(f.posts,1);assert.equal(f.requests.filter(x=>x.path==='/api/remote/pair-v2').length,1);assert.ok(f.requests.every(x=>x.path!=='/api/remote/pair'&&!x.auth));}
});
