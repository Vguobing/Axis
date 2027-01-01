// Synthetic v2 enrollment/rotation conformance contract. This is NOT a
// production route or a schema migration. It only creates an in-memory SQLite
// fixture; never accepts a database path, listens, or accesses a device.
// Native iOS must durably create/read back its private P-256 installation key
// before using this protocol. Device/model labels are display metadata only.
import { DatabaseSync } from 'node:sqlite';
import { createHash, createPublicKey, randomBytes, randomUUID, timingSafeEqual, verify } from 'node:crypto';
import { validateRemoteEndpoint } from './remote_pairing.mjs';

const TTL = 300_000, SESSION_TTL = 86_400_000;
const SCOPE = ['endpoint','tlsFingerprint','runtimeId','journalId'];
const INVITE = ['v',...SCOPE,'mode','target','code','expiresAt'];
const ENROLL = ['invitation','publicKey','signature','name'];
const hex = x => typeof x === 'string' && /^[0-9a-f]{64}$/.exec(x)?.[0] === x;
const actorId = x => typeof x === 'string' && /^remote-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.exec(x)?.[0] === x;
const secret = () => randomBytes(32).toString('base64url');
const hash = x => createHash('sha256').update(x).digest('hex');
const eq = (a,b) => hex(a) && hex(b) && timingSafeEqual(Buffer.from(a,'hex'),Buffer.from(b,'hex'));
const safeTime = x => Number.isSafeInteger(x) && x >= 0 && x <= Number.MAX_SAFE_INTEGER - SESSION_TTL;
function fail(code) { throw new Error(code); }
function exact(x,keys) {
  return x !== null && typeof x === 'object' && [Object.prototype,null].includes(Object.getPrototypeOf(x)) &&
    Reflect.ownKeys(x).length === keys.length && keys.every(k => {
      const d=Object.getOwnPropertyDescriptor(x,k);
      return d && Object.hasOwn(d,'value') && d.enumerable;
    });
}
function bytes(value,n) {
  if (typeof value !== 'string' || !/^[A-Za-z0-9_-]+$/.test(value) || value.length !== Math.ceil(n*8/6)) return null;
  const b=Buffer.from(value,'base64url');
  return b.length===n && b.toString('base64url')===value ? b : null;
}
function validName(x) {
  return typeof x==='string' && x.length > 0 && x.length<=64 && x.trim().length>0 &&
    x.isWellFormed() && !/[\u0000-\u001f\u007f]/.test(x);
}
function validScope(x) {
  return validateRemoteEndpoint(x.endpoint,{allowTestLoopback:true})!==null && [x.tlsFingerprint,x.runtimeId,x.journalId].every(hex);
}
function scopeDigest(x) {
  return hash(JSON.stringify(['axis/remote-device-scope/v1',x.runtimeId,x.journalId,x.tlsFingerprint,x.endpoint]));
}
function validMode(mode,target) {
  return mode==='enroll' ? target===null : ['rotate','bind-legacy'].includes(mode) && actorId(target);
}
function keyObject(value) {
  const raw=bytes(value,65);
  if(!raw || raw[0]!==4)fail('invalid_public_key');
  try {
    const key=createPublicKey({format:'jwk',key:{kty:'EC',crv:'P-256',x:raw.subarray(1,33).toString('base64url'),y:raw.subarray(33).toString('base64url')}});
    if(key.asymmetricKeyType!=='ec' || key.asymmetricKeyDetails?.namedCurve!=='prime256v1')fail('invalid_public_key');
    return key;
  } catch { fail('invalid_public_key'); }
}
export function installationFingerprint(publicKey) {
  keyObject(publicKey);
  return hash(bytes(publicKey,65));
}
function validInvite(i) {
  return exact(i,INVITE) && i.v===2 && validScope(i) && validMode(i.mode,i.target) && bytes(i.code,32)!==null && safeTime(i.expiresAt);
}
// Byte-level wire contract: UTF-8 newline-separated fixed fields, no final
// newline. All fields reject newlines/controls; no JSON escaping ambiguity.
// Name is signed verbatim (well-formed Unicode), never an identity key.
export function enrollmentTranscript(invitation,publicKey,name) {
  if(!validInvite(invitation)||!validName(name))fail('invalid_pair');
  keyObject(publicKey);
  return Buffer.from([
    'axis/remote-enrollment-proof/v2',invitation.mode,invitation.target??'-',
    invitation.endpoint,invitation.tlsFingerprint,invitation.runtimeId,invitation.journalId,
    hash(invitation.code),String(invitation.expiresAt),publicKey,name,
  ].join('\n'),'utf8');
}
// Strict renewal v1 transcript shared by the explicit host renewal bridge and
// conformance tests. Signature is intentionally not a transcript field.
const RENEW_BASE=['v','actor','keyFingerprint',...SCOPE,'clientNonce'];
const START=[...RENEW_BASE,'clientExpiresAt'];
const FINISH=[...RENEW_BASE,'hostNonce','grantEpoch','currentGeneration','listenerEpoch','expiresAt'];
const counter=n=>Number.isSafeInteger(n)&&n>=1;
function renewalProofBase(x,keys){
  return exact(x,keys)&&x.v===1&&actorId(x.actor)&&hex(x.keyFingerprint)&&
    validScope(x)&&bytes(x.clientNonce,32)!==null;
}
export function renewalStartTranscript(x){
  if(!renewalProofBase(x,START)||!safeTime(x.clientExpiresAt))fail('invalid_renewal');
  return Buffer.from(['axis/remote-credential-renewal-start/v1',x.actor,x.keyFingerprint,
    x.endpoint,x.tlsFingerprint,x.runtimeId,x.journalId,x.clientNonce,String(x.clientExpiresAt)].join('\n'),'utf8');
}
export function renewalFinishTranscript(x){
  if(!renewalProofBase(x,FINISH)||!bytes(x.hostNonce,32)||!counter(x.grantEpoch)||
    !counter(x.currentGeneration)||!bytes(x.listenerEpoch,32)||!safeTime(x.expiresAt))fail('invalid_renewal');
  return Buffer.from(['axis/remote-credential-renewal-finish/v1',x.actor,x.keyFingerprint,
    x.endpoint,x.tlsFingerprint,x.runtimeId,x.journalId,x.clientNonce,hash(x.hostNonce),
    String(x.grantEpoch),String(x.currentGeneration),x.listenerEpoch,String(x.expiresAt)].join('\n'),'utf8');
}
export function renewalProof(request,phase){
  const keys=phase==='start'?START:phase==='finish'?FINISH:null;
  if(!keys||!exact(request,[...keys,'signature'])||!bytes(request.signature,64))fail('invalid_renewal');
  const fields=Object.fromEntries(keys.map(k=>[k,request[k]]));
  const transcript=phase==='start'?renewalStartTranscript(fields):renewalFinishTranscript(fields);
  return {fields,transcript,signature:bytes(request.signature,64)};
}
export function verifyRenewalProof(proof,publicKey){
  try{return verify('sha256',proof.transcript,{key:keyObject(publicKey),dsaEncoding:'ieee-p1363'},proof.signature);}
  catch{return false;}
}
function proofValid(request) {
  if(!exact(request,ENROLL) || !bytes(request.signature,64))return false;
  try {
    return verify('sha256',enrollmentTranscript(request.invitation,request.publicKey,request.name),
      {key:keyObject(request.publicKey),dsaEncoding:'ieee-p1363'},bytes(request.signature,64));
  } catch { return false; }
}
const publicRow = r => ({id:r.id,name:r.name,role:'approver',createdAt:r.created_at,expiresAt:r.expires_at,revokedAt:r.revoked_at});

// Trusted synthetic administration methods issue/revoke/seedLegacy. A caller
// must not map them directly onto network input: production admin auth,
// invitation/live listener identity, limits, logging, and transaction handling
// remain required. Identity is per-installation *per journal*, never a hardware
// serial. The private key never leaves the native key store.
export function createSyntheticEnrollmentRegistry({runtimeId,journalId,clock=Date.now}={}) {
  if(!hex(runtimeId)||!hex(journalId)||typeof clock!=='function')fail('invalid_registry');
  const db=new DatabaseSync(':memory:');
  db.exec(`PRAGMA foreign_keys=ON;
    CREATE TABLE devices(id TEXT PRIMARY KEY,name TEXT NOT NULL,token_hash TEXT UNIQUE NOT NULL,created_at INTEGER NOT NULL,
      expires_at INTEGER NOT NULL,revoked_at INTEGER,scope_digest TEXT NOT NULL);
    CREATE TABLE install_keys(actor_id TEXT PRIMARY KEY REFERENCES devices(id),fingerprint TEXT UNIQUE NOT NULL,pubkey TEXT UNIQUE NOT NULL);
    CREATE TABLE receipts(request_id TEXT PRIMARY KEY,actor_id TEXT NOT NULL REFERENCES devices(id),digest TEXT NOT NULL);
  `);
  let active=null,last=-1,faulted=false;
  const now=()=>{
    let t;try { t=clock(); } catch { faulted=true; }
    if(faulted||!safeTime(t)||t<last){faulted=true;active=null;fail('clock_unavailable');}
    last=t;return t;
  };
  const scopeOK=s=>exact(s,SCOPE)&&validScope(s)&&s.runtimeId===runtimeId&&s.journalId===journalId;
  const row=id=>db.prepare('SELECT * FROM devices WHERE id=?').get(id);
  const keyFor=id=>db.prepare('SELECT * FROM install_keys WHERE actor_id=?').get(id);
  const fingerprintRow=fingerprint=>db.prepare('SELECT * FROM install_keys WHERE fingerprint=?').get(fingerprint);
  const tx=fn=>{ db.exec('BEGIN IMMEDIATE');try{const r=fn();db.exec('COMMIT');return r;}catch(e){db.exec('ROLLBACK');throw e;} };
  function issue(scope,{mode='enroll',target=null}={}) {
    if(!scopeOK(scope)||!validMode(mode,target))fail('invalid_invitation');
    if(mode!=='enroll'){
      const current=row(target),existing=keyFor(target);
      if(!current||current.revoked_at!==null||(mode==='rotate'?!existing:!!existing))fail('target_denied');
      // Legacy binding requires authenticated old token over its existing
      // scope, not a fresh QR alone. Rotate may consent to new endpoint/pin
      // inside the same journal/runtime after native verification of the QR.
      if(mode==='bind-legacy'&&!eq(current.scope_digest,scopeDigest(scope)))fail('target_denied');
    }
    const expiresAt=now()+TTL,code=secret();
    active=Object.freeze({v:2,...scope,mode,target,codeHash:hash(code),expiresAt});
    return Object.freeze({v:2,...scope,mode,target,code,expiresAt});
  }
  function authenticate(token,scope) {
    if(!scopeOK(scope)||!bytes(token,32))fail('unauthorized');
    const at=now(),r=db.prepare('SELECT * FROM devices WHERE token_hash=?').get(hash(token));
    if(!r||r.revoked_at!==null||r.expires_at<=at||!eq(r.scope_digest,scopeDigest(scope)))fail('unauthorized');
    return publicRow(r);
  }
  function consume(request,actualScope,{legacyBearer=null}={}) {
    if(!scopeOK(actualScope)||!proofValid(request))fail('invalid_pair');
    const i=request.invitation,at=now();
    if(!active||at>=active.expiresAt||i.expiresAt!==active.expiresAt||
      i.mode!==active.mode||i.target!==active.target||!eq(hash(i.code),active.codeHash)||
      SCOPE.some(k=>i[k]!==active[k]||i[k]!==actualScope[k]))fail('invitation_denied');
    // The fresh, signed invitation remains consumed if a DB insert fails or
    // reply is lost. Recovery is another explicit admin-targeted rotation.
    active=null;
    const fingerprint=installationFingerprint(request.publicKey);
    return tx(()=>{
      const existing=fingerprintRow(fingerprint),token=secret(),expiresAt=at+SESSION_TTL;
      let id;
      if(i.mode==='enroll'){
        if(legacyBearer!==null||existing)fail('identity_exists');
        id='remote-'+randomUUID();
        db.prepare('INSERT INTO devices(id,name,token_hash,created_at,expires_at,scope_digest) VALUES(?,?,?,?,?,?)')
          .run(id,request.name,hash(token),at,expiresAt,scopeDigest(actualScope));
        db.prepare('INSERT INTO install_keys VALUES(?,?,?)').run(id,fingerprint,request.publicKey);
      } else {
        id=i.target;
        const target=row(id),bound=keyFor(id);
        if(!target||target.revoked_at!==null)fail('target_denied');
        if(i.mode==='rotate'){
          if(legacyBearer!==null||!bound||existing?.actor_id!==id||bound.pubkey!==request.publicKey)fail('target_denied');
        } else {
          // Never infer existing actor ownership from matching model/name.
          if(bound||existing||!bytes(legacyBearer,32)||
             target.expires_at<=at||!eq(target.token_hash,hash(legacyBearer))||
             !eq(target.scope_digest,scopeDigest(actualScope)))fail('target_denied');
          db.prepare('INSERT INTO install_keys VALUES(?,?,?)').run(id,fingerprint,request.publicKey);
        }
        // Same principal and audit records; only bearer and scope rotate.
        db.prepare('UPDATE devices SET name=?,token_hash=?,expires_at=?,scope_digest=? WHERE id=?')
          .run(request.name,hash(token),expiresAt,scopeDigest(actualScope),id);
      }
      // v2 must distinguish immutable actor creation from authorization
      // issuance. v1 clients require expiresAt-createdAt=24h and cannot parse
      // this v2 response; do not feed them the stable actor creation time.
      return {device:publicRow(row(id)),token,credentialIssuedAt:at};
    });
  }
  function seedLegacy(name,scope) {
    if(!validName(name)||!scopeOK(scope))fail('invalid_legacy');
    const at=now(),id='remote-'+randomUUID(),token=secret();
    db.prepare('INSERT INTO devices(id,name,token_hash,created_at,expires_at,scope_digest) VALUES(?,?,?,?,?,?)')
      .run(id,name,hash(token),at,at+SESSION_TTL,scopeDigest(scope));
    return {device:publicRow(row(id)),token};
  }
  function revoke(id) {
    if(!actorId(id))fail('target_denied');
    const at=now();
    if(!row(id))fail('target_denied');
    db.prepare('UPDATE devices SET revoked_at=coalesce(revoked_at,?) WHERE id=?').run(at,id);
    // Tombstone installation fingerprint retained forever in this fixture.
    // No re-add after revoke, and no automatic recovery requires a new key.
    if(active?.target===id)active=null;
  }
  return Object.freeze({
    issue,consume,authenticate,seedLegacy,revoke,
    devices:()=>db.prepare('SELECT * FROM devices ORDER BY created_at,id').all().map(publicRow),
    recordReceipt(token,scope,requestId,digest){
      const a=authenticate(token,scope);if(typeof requestId!=='string'||!hex(digest))fail('invalid_receipt');
      const r=db.prepare('SELECT * FROM receipts WHERE request_id=?').get(requestId);
      if(r){if(r.actor_id!==a.id||r.digest!==digest)fail('receipt_conflict');return 'replay';}
      db.prepare('INSERT INTO receipts VALUES(?,?,?)').run(requestId,a.id,digest);return 'committed';
    },
    lookupReceipt(token,scope,requestId,digest){
      const a=authenticate(token,scope),r=db.prepare('SELECT * FROM receipts WHERE request_id=? AND actor_id=?').get(requestId,a.id);
      return r?.digest===digest?'committed':'not_recorded';
    },
    close:()=>db.close(),
  });
}
