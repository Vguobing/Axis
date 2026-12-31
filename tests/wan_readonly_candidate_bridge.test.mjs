import test from 'node:test';
import assert from 'node:assert/strict';
import https from 'node:https';
import tls from 'node:tls';
import {generateKeyPairSync,randomBytes,sign} from 'node:crypto';
import {mkdtempSync,chmodSync,readFileSync,rmSync} from 'node:fs';
import {execFileSync} from 'node:child_process';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {createWANOnePortIngress} from '../services/relay/wan_one_port_ingress.mjs';
import {createWANOutboundService} from '../services/host/wan_outbound_service.mjs';
import {createWANReadonlyCandidateBridge} from '../services/host/wan_readonly_candidate_bridge.mjs';
import {pin} from '../services/relay/wan_outer_protocol.mjs';
import {wanDeviceTranscript} from '../services/relay/wan_scope_contract.mjs';
const id=()=>randomBytes(32).toString('hex');
function cert(host){
  const d=mkdtempSync(join(tmpdir(),'axis-wan-ro-cert-'));chmodSync(d,0o700);
  const key=join(d,'key.pem'),certificate=join(d,'leaf.pem');
  try{
    execFileSync('openssl',['req','-x509','-newkey','ec','-pkeyopt','ec_paramgen_curve:P-256','-sha256','-nodes','-days','1','-subj','/CN=Axis synthetic','-addext','basicConstraints=critical,CA:FALSE','-addext','keyUsage=critical,digitalSignature','-addext','extendedKeyUsage=serverAuth','-addext','subjectAltName=DNS:'+host,'-keyout',key,'-out',certificate],{stdio:'ignore',timeout:5000});
    return {key:readFileSync(key,'utf8'),certificate:readFileSync(certificate,'utf8')};
  }finally{rmSync(d,{recursive:true,force:true});}
}
const proofKey=()=>generateKeyPairSync('ec',{namedCurve:'prime256v1'});
function pubWire(k){const j=k.export({format:'jwk'});return Buffer.concat([Buffer.from([4]),Buffer.from(j.x,'base64url'),Buffer.from(j.y,'base64url')]).toString('base64url');}
test('default-off, no externally supplied store or user DB',async()=>{
  await assert.rejects(createWANReadonlyCandidateBridge(),/wan_readonly_denied/);
  await assert.rejects(createWANReadonlyCandidateBridge({fixtureOnly:true,profile:'production',store:{}}),/wan_readonly_denied/);
});
test('actual temporary TLS via one-port relay: P256, path/session, nonce, revocation and no retry',{timeout:14000},async t=>{
  const routeId=randomBytes(16).toString('hex'),routeDomain='route.example',controlHost='control.example',host=routeId+'.'+routeDomain;
  const outer=cert(controlHost),inner=cert(host),device=proofKey(),other=proofKey();
  const policy={routeDomain,controlHost,outerTlsFingerprint:pin(outer.certificate)},registration={routeId,registrationId:id(),secret:id()};
  const bridge=await createWANReadonlyCandidateBridge({fixtureOnly:true,profile:'fixture-loopback-v3-readonly',policy,routeId,...inner,installationPublicKey:pubWire(device.publicKey)});
  t.after(()=>bridge.close());
  const relay=createWANOnePortIngress({fixtureOnly:true,profile:'fixture-loopback-v1',policy,...outer,registrations:[registration]});t.after(()=>relay.close());
  const ports=await relay.start();
  const out=createWANOutboundService({fixtureOnly:true,profile:'fixture-loopback-v1',relay:ports,policy,outerCertificate:outer.certificate,registration,ownedBridge:bridge.server});
  t.after(()=>out.close());await out.start();
  const header={'host':host+':443','x-axis-wan-actor':bridge.actorId,'x-axis-wan-installation':bridge.installationFingerprint,'x-axis-wan-journal':bridge.scope.journalId,'x-axis-wan-runtime':bridge.scope.runtimeId};
  const state='/api/state?sessionId='+bridge.sessionId,history='/api/sessions/'+bridge.sessionId+'/history?beforeSeq=100&limit=20';
  const challenge='/api/wan-v3/challenge?sessionId='+bridge.sessionId+'&kind=';
  function api(path,headers={},method='GET'){
    return new Promise((resolve,reject)=>{
      const req=https.request({hostname:'127.0.0.1',port:ports.ingressPort,servername:host,method,path,headers:{...header,...headers},agent:false,
        ca:inner.certificate,allowPartialTrustChain:true,rejectUnauthorized:true,checkServerIdentity:(_name,c)=>tls.checkServerIdentity(host,c)||(pin(c.raw)!==bridge.scope.innerTlsFingerprint?Error('pin'):undefined)},
      res=>{const parts=[];res.on('data',b=>parts.push(b));res.on('error',reject);res.on('end',()=>{try{resolve({status:res.statusCode,body:JSON.parse(Buffer.concat(parts))});}catch(e){reject(e);}});});
      req.setTimeout(2000,()=>req.destroy(Error('deadline')));req.on('error',reject);req.end();
    });
  }
  const auth=(c,key=device.privateKey)=>({'x-axis-wan-nonce':c.nonce,'x-axis-wan-signature':sign('sha256',wanDeviceTranscript(bridge.scope,policy,c,{now:Date.now()}),{key,dsaEncoding:'ieee-p1363'}).toString('base64url')});
  const ch=await api(challenge+'state');assert.equal(ch.status,200);assert.equal(ch.body.authority,'synthetic_wan_readonly_candidate');
  const c=ch.body.challenge,proof=auth(c);
  assert.deepEqual((await api(challenge+'state')).body.challenge,c,'pending challenge reused');
  assert.equal((await api(history,proof)).status,403,'different path cannot consume nonce');
  assert.equal((await api(state,auth(c,other.privateKey))).status,403,'wrong private key');
  assert.equal((await api(state,{...proof,'authorization':'Bearer old'})).status,403);
  assert.equal((await api(state,{...proof,'x-axis-wan-journal':id()})).status,403);
  assert.equal((await api(state,{...proof,'x-axis-wan-actor':[bridge.actorId,bridge.actorId]})).status,403);
  assert.equal((await api(state,{...proof,host:'wrong.example:443'})).status,403);
  assert.equal((await api(state.replace('sessionId=', 'session%49d='),proof)).status,403);
  assert.equal((await api(state+'&extra=1',proof)).status,403);
  assert.equal((await api(state,proof,'POST')).status,403);
  const s=await api(state,proof);assert.equal(s.status,200);assert.equal(s.body.sessionId,bridge.sessionId);assert.equal(s.body.journalId,bridge.scope.journalId);assert.equal(s.body.data.workbench.mode,'synthetic-test');assert.deepEqual(s.body.data.workbench.messages.map(m=>m.body),['synthetic WAN read-only question','synthetic WAN read-only answer']);
  assert.equal((await api(state,proof)).status,403,'valid signature is single-use');
  const hc=(await api(challenge+'history&beforeSeq=100&limit=20')).body.challenge;
  const hs=await api(history,auth(hc));assert.equal(hs.status,200);assert.equal(hs.body.journalId,bridge.scope.journalId);assert.deepEqual(hs.body.data.messages,s.body.data.workbench.messages,'same authoritative synthetic journal');
  assert.equal((await api('/api/sessions/other/history?beforeSeq=100&limit=20',auth(hc))).status,403);
  assert.equal((await api(challenge+'history&limit=20&beforeSeq=100')).status,403);
  assert.equal(bridge.status().reads,2);
  assert.equal((await api(challenge+'state',{'x-axis-wan-actor':'remote-foreign'})).status,403);
  const expired=auth((await api(challenge+'state')).body.challenge);
  await new Promise(r=>setTimeout(r,2100));
  assert.equal((await api(state,expired)).status,403,'expired proof');
  const rproof=auth((await api(challenge+'state')).body.challenge);
  bridge.revoke();assert.equal((await api(state,rproof)).status,403);assert.equal((await api(challenge+'state')).status,403);
  assert.equal(bridge.status().reads,2);
  await out.close();await assert.rejects(api(state,rproof));assert.equal(bridge.status().reads,2);
  assert.equal(relay.status().markerSeen,false);
});
