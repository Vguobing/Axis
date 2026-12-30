// Runs only from scripts/native-remote-installation-proof-test.sh. The Swift
// executable uses a synthetic in-memory store; all fixture keys and invites
// here are ephemeral/public test material, never a user's device or account.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createECDH, createPrivateKey, createPublicKey, createHash, sign, verify } from 'node:crypto';
import { createSyntheticEnrollmentRegistry, enrollmentTranscript, installationFingerprint } from '../services/host/remote_device_identity_contract.mjs';

const probe=process.env.AXIS_INSTALLATION_PROBE;
assert.ok(probe,'Run via synthetic native installation proof test script');
const now=1_800_000_000_000;
const scope=Object.freeze({endpoint:'https://192.168.4.7:8789',tlsFingerprint:'a'.repeat(64),runtimeId:'b'.repeat(64),journalId:'c'.repeat(64)});
const name='iPhone 15 Pro Max · 星轨';
const goldenInvite={v:2,...scope,mode:'enroll',target:null,code:'A'.repeat(43),expiresAt:now+300_000};
const digest=bytes=>createHash('sha256').update(bytes).digest('hex');

function call(mode,input,{error=null}={}) {
  const r=spawnSync(probe,[mode],{input:JSON.stringify(input),encoding:'utf8',timeout:10000,maxBuffer:65536});
  assert.ifError(r.error);
  if(error!==null){assert.equal(r.status,2);assert.equal(r.stderr,error);assert.equal(r.stdout,'');return;}
  assert.equal(r.status,0,r.stderr);assert.equal(r.stderr,'');return JSON.parse(r.stdout);
}
function keyFromPoint(point) {
  const b=Buffer.from(point,'base64url');
  assert.equal(b.length,65);assert.equal(b[0],4);assert.equal(b.toString('base64url'),point);
  return {kty:'EC',crv:'P-256',x:b.subarray(1,33).toString('base64url'),y:b.subarray(33).toString('base64url')};
}
function goldenKey() {
  // Scalar 1 is a deliberately public fixture; NEVER use this private key
  // for a real installation. It establishes byte-for-byte golden equality.
  const priv=Buffer.concat([Buffer.alloc(31),Buffer.from([1])]);
  const ecdh=createECDH('prime256v1');ecdh.setPrivateKey(priv);
  const publicKey=ecdh.getPublicKey().toString('base64url');
  const privateKey=createPrivateKey({key:{...keyFromPoint(publicKey),d:priv.toString('base64url')},format:'jwk'});
  return {privateKey,publicKey};
}
function signFixture(invitation,name=label,{privateKey,publicKey}=goldenKey()) {
  const signature=sign('sha256',enrollmentTranscript(invitation,publicKey,name),{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url');
  return {invitation,publicKey,signature,name,now};
}
const label=name;
test('Node golden transcript and IEEE-P1363 proof verify against actual Swift CryptoKit',()=>{
  const request=signFixture(goldenInvite);
  const expectedPoint='BGsX0fLhLEJH-Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT-NC4v4af5uO5-tKfA-eFivOM1drMV7Oy7ZAaDe_UfU';
  const expectedTranscript='5664bd3a7d4fab847a213ade264ce0fa64e187abc48f6efd093cd091515d1124';
  const expectedFingerprint='698bea63dc44a344663ff1429aea10842df27b6b991ef25866b2c6c02cdcc5be';
  assert.equal(request.publicKey,expectedPoint);
  assert.equal(digest(enrollmentTranscript(goldenInvite,expectedPoint,name)),expectedTranscript);
  assert.equal(installationFingerprint(expectedPoint),expectedFingerprint);
  assert.deepEqual(call('verify',request),{transcriptSHA256:expectedTranscript,fingerprint:expectedFingerprint});
});

test('Swift-generated P-256 proof validates in Node and consumes exact host-issued enrollment invitation',t=>{
  const registry=createSyntheticEnrollmentRegistry({...scope,clock:()=>now});t.after(()=>registry.close());
  const invitation=registry.issue(scope);
  const proof=call('prove',{invitation,name,now});
  assert.deepEqual(Object.keys(proof).sort(),['invitation','name','publicKey','signature']);
  assert.deepEqual(proof.invitation,invitation);assert.equal(proof.name,name);
  const key=createPublicKey({key:keyFromPoint(proof.publicKey),format:'jwk'});
  const signature=Buffer.from(proof.signature,'base64url');
  assert.equal(signature.length,64);assert.equal(signature.toString('base64url'),proof.signature);
  assert.equal(verify('sha256',enrollmentTranscript(invitation,proof.publicKey,name),{key,dsaEncoding:'ieee-p1363'},signature),true);
  const accepted=registry.consume(proof,scope);
  assert.equal(accepted.device.name,name); assert.equal(accepted.credentialIssuedAt,now);
  assert.equal(registry.authenticate(accepted.token,scope).id,accepted.device.id);
  assert.equal(registry.devices().length,1);
  assert.throws(()=>registry.consume(proof,scope),/invitation_denied/);
});

test('Swift rejects wrong scope, target, operation, Unicode spelling, key, and expiry even for valid Node signature',()=>{
  const request=signFixture(goldenInvite,'e\u0301');
  call('verify',request);
  for(const altered of [
    {...request,name:'é'},
    {...request,invitation:{...goldenInvite,endpoint:'https://192.168.4.7:8790'}},
    {...request,invitation:{...goldenInvite,tlsFingerprint:'d'.repeat(64)}},
    {...request,invitation:{...goldenInvite,journalId:'e'.repeat(64)}},
    {...request,invitation:{...goldenInvite,mode:'rotate',target:'remote-01234567-89ab-4cde-8fab-0123456789ab'}},
    {...request,invitation:{...goldenInvite,expiresAt:goldenInvite.expiresAt-1}},
    {...request,signature:request.signature+'='},
  ])call('verify',altered,{error:'invalidProof'});
  call('verify',{...request,publicKey:Buffer.alloc(65,4).toString('base64url')},{error:'invalidKey'});
  call('verify',{...request,now:goldenInvite.expiresAt},{error:'expired'});
  const rotate={...goldenInvite,mode:'rotate',target:'remote-01234567-89ab-4cde-8fab-0123456789ab'};
  call('verify',signFixture(rotate));
  const bind={...rotate,mode:'bind-legacy'};call('verify',signFixture(bind));
  // Fixture storage is empty in this fresh CLI. A rotate cannot create a
  // replacement key, even with a valid invite and confirmed user intent.
  call('prove',{invitation:rotate,name,now},{error:'creationDenied'});
});
