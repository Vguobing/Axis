import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash, generateKeyPairSync, sign } from 'node:crypto';
import { createSyntheticEnrollmentRegistry, enrollmentTranscript, installationFingerprint } from '../services/host/remote_device_identity_contract.mjs';

const scope = Object.freeze({endpoint:'https://127.0.0.1:8044',tlsFingerprint:'a'.repeat(64),runtimeId:'b'.repeat(64),journalId:'c'.repeat(64)});
const laterScope=Object.freeze({...scope,endpoint:'https://127.0.0.1:8045',tlsFingerprint:'d'.repeat(64)});
const label='iPhone 15 Pro Max';
function phone() {
  const {privateKey,publicKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'});
  const jwk=publicKey.export({format:'jwk'});
  const pub=Buffer.concat([Buffer.from([4]),Buffer.from(jwk.x,'base64url'),Buffer.from(jwk.y,'base64url')]).toString('base64url');
  return {pub,request(invitation,name=label){
    const signature=sign('sha256',enrollmentTranscript(invitation,pub,name),{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url');
    return {invitation,publicKey:pub,signature,name};
  }};
}
function fixture(t) {
  let at=1_800_000_000_000;
  const reg=createSyntheticEnrollmentRegistry({...scope,clock:()=>at});
  t.after(()=>reg.close());
  return {reg,advance:n=>at+=n};
}
const enrollment=(registry,p,actual=scope,name=label)=>registry.consume(p.request(registry.issue(actual),name),actual);
const receiptDigest=createHash('sha256').update('synthetic request').digest('hex');

test('same installation rejected on generic re-enrollment; identical model labels on different keys remain distinct',t=>{
  const {reg}=fixture(t),a=phone(),b=phone();
  assert.notEqual(installationFingerprint(a.pub),installationFingerprint(b.pub));
  const first=enrollment(reg,a),another=enrollment(reg,b);
  assert.notEqual(first.device.id,another.device.id);
  assert.equal(first.device.name,another.device.name);
  assert.throws(()=>enrollment(reg,a,scope,'Same installation, renamed'),/identity_exists/);
  assert.equal(reg.devices().length,2);
  assert.equal(reg.authenticate(first.token,scope).id,first.device.id);
  for(const row of reg.devices()){
    assert.deepEqual(Object.keys(row),['id','name','role','createdAt','expiresAt','revokedAt']);
    assert.equal(row.role,'approver');
  }
});

test('proof signs exact scope, operation, target, invitation, key and Unicode display metadata',t=>{
  const {reg}=fixture(t),a=phone(),b=phone(),i=reg.issue(scope);
  const request=a.request(i,'iPhone 15 Pro Max · 星轨');
  for(const changed of [
    {...request,name:'other name'},
    {...request,publicKey:b.pub},
    {...request,invitation:{...i,endpoint:'https://127.0.0.1:8045'}},
    {...request,invitation:{...i,mode:'rotate',target:'remote-00000000-0000-4000-8000-000000000000'}},
    {...request,invitation:{...i,expiresAt:i.expiresAt+1}},
    {...request,invitation:{...i,code:'A'.repeat(43)}},
    {...request,signature:request.signature+'='},
    {...request,power:'admin'},
  ])assert.throws(()=>reg.consume(changed,scope),/invalid_pair/);
  const accepted=reg.consume(request,scope);assert.equal(accepted.device.name,request.name);
  assert.throws(()=>reg.consume(request,scope),/invitation_denied/);
  assert.equal(reg.devices().length,1);
  assert.throws(()=>installationFingerprint(Buffer.alloc(65,4).toString('base64url')),/invalid_public_key/);
});

test('explicit rotation after expiry or lost receipt preserves actor and receipt continuity, revokes old bearer',t=>{
  const {reg,advance}=fixture(t),a=phone();
  const before=enrollment(reg,a);
  assert.equal(reg.recordReceipt(before.token,scope,'original',receiptDigest),'committed');
  advance(86_400_001);
  assert.throws(()=>reg.authenticate(before.token,scope),/unauthorized/);
  assert.throws(()=>enrollment(reg,a),/identity_exists/);
  const invite=reg.issue(scope,{mode:'rotate',target:before.device.id}),req=a.request(invite,'iPhone 15 Pro Max');
  const after=reg.consume(req,scope);
  assert.equal(after.device.id,before.device.id);assert.notEqual(after.token,before.token);
  assert.equal(after.device.createdAt,before.device.createdAt);
  assert.equal(after.credentialIssuedAt,before.credentialIssuedAt+86_400_001);
  assert.equal(after.device.expiresAt-after.credentialIssuedAt,86_400_000);
  assert.throws(()=>reg.consume(req,scope),/invitation_denied/);
  assert.throws(()=>reg.authenticate(before.token,scope),/unauthorized/);
  assert.equal(reg.lookupReceipt(after.token,scope,'original',receiptDigest),'committed');
  assert.equal(reg.recordReceipt(after.token,scope,'original',receiptDigest),'replay');
  // Assume the reply containing after.token is lost. A new generic pairing
  // cannot create a second actor; fresh explicit recovery can rotate again.
  assert.throws(()=>enrollment(reg,a),/identity_exists/);
  const recovered=reg.consume(a.request(reg.issue(scope,{mode:'rotate',target:before.device.id})),scope);
  assert.equal(recovered.device.id,before.device.id);
  assert.throws(()=>reg.authenticate(after.token,scope),/unauthorized/);
  assert.equal(reg.lookupReceipt(recovered.token,scope,'original',receiptDigest),'committed');
  assert.equal(reg.devices().length,1);
});

test('only stored key can rotate a selected actor; tombstone cannot be restored or enrolled under same key',t=>{
  const {reg}=fixture(t),a=phone(),b=phone(),first=enrollment(reg,a),other=enrollment(reg,b);
  const i=reg.issue(scope,{mode:'rotate',target:first.device.id});
  assert.throws(()=>reg.consume(b.request(i),scope),/target_denied/);
  assert.equal(reg.authenticate(first.token,scope).id,first.device.id);
  assert.equal(reg.authenticate(other.token,scope).id,other.device.id);
  const pending=reg.issue(scope,{mode:'rotate',target:first.device.id});
  reg.revoke(first.device.id);
  assert.throws(()=>reg.consume(a.request(pending),scope),/invitation_denied/);
  assert.throws(()=>reg.issue(scope,{mode:'rotate',target:first.device.id}),/target_denied/);
  assert.throws(()=>enrollment(reg,a),/identity_exists/);
  assert.throws(()=>reg.authenticate(first.token,scope),/unauthorized/);
  assert.equal(reg.devices().length,2);
  assert.notEqual(reg.devices().find(r=>r.id===first.device.id).revokedAt,null);
});

test('same-journal endpoint/pin change needs explicit rotate + possession; prior scope and token denied',t=>{
  const {reg}=fixture(t),a=phone(),r=enrollment(reg,a);
  assert.equal(reg.recordReceipt(r.token,scope,'original',receiptDigest),'committed');
  assert.throws(()=>reg.authenticate(r.token,laterScope),/unauthorized/);
  assert.throws(()=>reg.issue({...laterScope,journalId:'e'.repeat(64)},{mode:'rotate',target:r.device.id}),/invalid_invitation/);
  const invite=reg.issue(laterScope,{mode:'rotate',target:r.device.id});
  assert.throws(()=>reg.consume(a.request(invite),scope),/invitation_denied/);
  const after=reg.consume(a.request(invite),laterScope);
  assert.equal(after.device.id,r.device.id);
  assert.throws(()=>reg.authenticate(after.token,scope),/unauthorized/);
  assert.throws(()=>reg.authenticate(r.token,laterScope),/unauthorized/);
  assert.equal(reg.lookupReceipt(after.token,laterScope,'original',receiptDigest),'committed');
  // Existing client outbox binds endpoint+pin+runtime+journal+actor; do not
  // infer a cross-scope migration from server receipt continuity.
  assert.notDeepEqual({...scope,actorId:r.device.id},{...laterScope,actorId:after.device.id});
});

test('legacy rows cannot be deduplicated by name; bind one exact live bearer + key + admin target in place',t=>{
  const {reg}=fixture(t),a=phone();
  const legacy1=reg.seedLegacy(label,scope),legacy2=reg.seedLegacy(label,scope),legacy3=reg.seedLegacy(label,scope);
  assert.equal(reg.recordReceipt(legacy1.token,scope,'old-request',receiptDigest),'committed');
  assert.throws(()=>reg.issue(laterScope,{mode:'bind-legacy',target:legacy1.device.id}),/target_denied/);
  const wrong=reg.issue(scope,{mode:'bind-legacy',target:legacy1.device.id});
  assert.throws(()=>reg.consume(a.request(wrong),scope,{legacyBearer:legacy2.token}),/target_denied/);
  const missing=reg.issue(scope,{mode:'bind-legacy',target:legacy1.device.id});
  assert.throws(()=>reg.consume(a.request(missing),scope),/target_denied/);
  const invite=reg.issue(scope,{mode:'bind-legacy',target:legacy1.device.id});
  const bound=reg.consume(a.request(invite),scope,{legacyBearer:legacy1.token});
  assert.equal(bound.device.id,legacy1.device.id);
  assert.equal(reg.devices().length,3);
  assert.equal(reg.lookupReceipt(bound.token,scope,'old-request',receiptDigest),'committed');
  assert.throws(()=>reg.authenticate(legacy1.token,scope),/unauthorized/);
  assert.equal(reg.authenticate(legacy2.token,scope).id,legacy2.device.id);
  assert.equal(reg.authenticate(legacy3.token,scope).id,legacy3.device.id);
  const targetAnother=reg.issue(scope,{mode:'bind-legacy',target:legacy2.device.id});
  assert.throws(()=>reg.consume(a.request(targetAnother),scope,{legacyBearer:legacy2.token}),/target_denied/);
  assert.throws(()=>enrollment(reg,a),/identity_exists/);
});

test('expired invitation or backwards clock fail closed, no duplicate side effects',t=>{
  const {reg,advance}=fixture(t),a=phone();
  const expired=reg.issue(scope);advance(300_000);
  assert.throws(()=>reg.consume(a.request(expired),scope),/invitation_denied/);
  const prior=reg.issue(scope),next=reg.issue(scope);
  assert.throws(()=>reg.consume(a.request(prior),scope),/invitation_denied/);
  advance(-1);assert.throws(()=>reg.consume(a.request(next),scope),/clock_unavailable/);
  advance(10);assert.throws(()=>reg.issue(scope),/clock_unavailable/);
  assert.equal(reg.devices().length,0);
});
