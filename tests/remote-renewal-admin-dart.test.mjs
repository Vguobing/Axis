import test from 'node:test';
import assert from 'node:assert/strict';
import {once} from 'node:events';
import {spawn} from 'node:child_process';
import {readFileSync,writeFileSync,rmSync} from 'node:fs';
import {join,resolve} from 'node:path';
import {generateKeyPairSync,sign} from 'node:crypto';
import {startRemoteCredentialRenewalFixture} from '../services/host/server.mjs';
import {enrollmentTranscript} from '../services/host/remote_device_identity_contract.mjs';
import {pinnedRemoteRequest} from '../services/host/remote_transport.mjs';

test('Dart actual admin path: isolated prepare/start/invite and exact device grant/read/disable/stop',{timeout:60000,skip:process.platform!=='darwin'?'macOS loopback fixture':false},async t=>{
  const host=startRemoteCredentialRenewalFixture({fixtureOnly:true});
  t.after(async()=>{if(host.server.listening){const done=once(host.server,'axis-closed');host.server.close();await done;}rmSync(host.root,{recursive:true,force:true});});
  await once(host.server,'axis-ready');
  const endpoint='http://127.0.0.1:'+host.server.address().port,token=join(host.root,'admin-token');
  // Keep protocol fixture artifacts outside the managed runtime: it admits only
  // known runtime files, and the output is a synthetic one-time invitation.
  const {mkdtempSync}=await import('node:fs');const {tmpdir}=await import('node:os');
  const temp=mkdtempSync(join(tmpdir(),'axis-dart-renewal-qa-'));t.after(()=>rmSync(temp,{recursive:true,force:true}));
  const inviteFile=join(temp,'invite');writeFileSync(inviteFile,'',{mode:0o600});
  async function dart(stage){
    const child=spawn(process.env.DART_BIN||'dart',[resolve('apps/axis_client/test_support/remote_renewal_admin_smoke.dart'),token,endpoint,stage,inviteFile],{stdio:['ignore','pipe','pipe']});let out='',err='';child.stdout.on('data',d=>out+=d);child.stderr.on('data',d=>err+=d);
    const timer=setTimeout(()=>child.kill('SIGKILL'),20000);try{const [code]=await once(child,'close');assert.equal(code,0,'Dart fixture failed: '+err.split('\n').filter(x=>x.startsWith('Unhandled exception:')||x.startsWith('remote_')||x.startsWith('Bad state')||x.startsWith('#')||x.includes('Error:')).join('\n'));assert.match(out,/PASS/);}finally{clearTimeout(timer);}
  }
  await dart('prepare');
  const invitation=JSON.parse(readFileSync(inviteFile,'utf8'));
  const scope=Object.freeze(Object.fromEntries(['endpoint','tlsFingerprint','runtimeId','journalId'].map(k=>[k,invitation[k]])));
  const certificate=readFileSync(join(host.root,'remote-tls-v1','certificate.pem'));
  const kp=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),jwk=kp.publicKey.export({format:'jwk'}),publicKey=Buffer.concat([Buffer.from([4]),Buffer.from(jwk.x,'base64url'),Buffer.from(jwk.y,'base64url')]).toString('base64url');
  const name='Synthetic device',signature=sign('sha256',enrollmentTranscript(invitation,publicKey,name),{key:kp.privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url');
  const reply=await pinnedRemoteRequest(scope,{method:'POST',path:'/api/remote/pair-v2',certificate,allowTestLoopback:true,pairingVersion:2,renewalEnabled:true,historyEnabled:true,body:{invitation,name,publicKey,signature}});assert.equal(reply.status,201);
  await dart('grant');
  assert.equal(host.store.db.prepare('SELECT count(*) AS n FROM devices').get().n,1);
  const events=host.store.db.prepare("SELECT kind FROM events WHERE kind IN ('device_renewal_granted','device_renewal_disabled') ORDER BY rowid").all();assert.deepEqual(events.map(e=>e.kind),['device_renewal_granted','device_renewal_disabled']);
});
