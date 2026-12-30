// V2 identity registry boundary; explicit host opt-in only.
// Accepts an existing trusted AxisStore only, never opens paths/listeners.
// Callers must hold the real single-host lock, take a consistent private
// backup before first migration, and supply authoritative frozen TLS scope.
// Existing v1 devices/auth and journal tables remain unchanged.
import { DatabaseSync } from 'node:sqlite';
import { createHash, createPublicKey, randomBytes, randomUUID, timingSafeEqual, verify } from 'node:crypto';
import { validateRemoteEndpoint } from './remote_pairing.mjs';
import { installationFingerprint, enrollmentTranscript } from './remote_device_identity_contract.mjs';

const TABLE='axis_remote_device_identity_v2', MARKER='remote_device_identity_v2_schema';
const CREATE=`CREATE TABLE axis_remote_device_identity_v2(
  actor_id TEXT PRIMARY KEY NOT NULL REFERENCES devices(id) ON DELETE RESTRICT,
  fingerprint TEXT UNIQUE NOT NULL CHECK(length(fingerprint)=64 AND fingerprint NOT GLOB '*[^0-9a-f]*'),
  public_key TEXT UNIQUE NOT NULL CHECK(length(public_key)=87),
  credential_issued_at INTEGER NOT NULL CHECK(credential_issued_at>=0),
  generation INTEGER NOT NULL CHECK(generation>=1 AND generation<=9007199254740991)
) STRICT`;
const TTL=300_000, CREDENTIAL_TTL=86_400_000;
const SCOPE=['endpoint','tlsFingerprint','runtimeId','journalId'], ENROLL=['invitation','publicKey','signature','name'];
const hash=value=>createHash('sha256').update(value).digest('hex');
const hex=value=>typeof value==='string'&&/^[0-9a-f]{64}$/.exec(value)?.[0]===value;
const actorId=value=>typeof value==='string'&&/^remote-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.exec(value)?.[0]===value;
const safeTime=value=>Number.isSafeInteger(value)&&value>=0&&value<=Number.MAX_SAFE_INTEGER-CREDENTIAL_TTL;
const equal=(a,b)=>hex(a)&&hex(b)&&timingSafeEqual(Buffer.from(a,'hex'),Buffer.from(b,'hex'));
const secret=()=>randomBytes(32).toString('base64url');
function fail(code){throw Error(code);}
function exact(value,keys){
  return value!==null&&typeof value==='object'&&[Object.prototype,null].includes(Object.getPrototypeOf(value))&&
    Reflect.ownKeys(value).length===keys.length&&keys.every(k=>{
      const d=Object.getOwnPropertyDescriptor(value,k);return d&&Object.hasOwn(d,'value')&&d.enumerable;
    });
}
function bytes(value,length){
  if(typeof value!=='string'||!/^[A-Za-z0-9_-]+$/.test(value)||value.length!==Math.ceil(length*8/6))return null;
  const decoded=Buffer.from(value,'base64url');return decoded.length===length&&decoded.toString('base64url')===value?decoded:null;
}
function modeOK(mode,target){return mode==='enroll'?target===null:['rotate','bind-legacy'].includes(mode)&&actorId(target);}
function digest(scope){return hash(JSON.stringify(['axis/remote-device-scope/v1',scope.runtimeId,scope.journalId,scope.tlsFingerprint,scope.endpoint]));}
function prove(request){
  if(!exact(request,ENROLL)||!bytes(request.signature,64))fail('invalid_pair');
  try {
    // Canonical domain transcript and point validation come from the
    // independent wire contract. Verify against the exact same P-256 point.
    const transcript=enrollmentTranscript(request.invitation,request.publicKey,request.name);
    const fingerprint=installationFingerprint(request.publicKey),raw=bytes(request.publicKey,65);
    const key=createPublicKey({format:'jwk',key:{kty:'EC',crv:'P-256',x:raw.subarray(1,33).toString('base64url'),y:raw.subarray(33).toString('base64url')}});
    if(!verify('sha256',transcript,{key,dsaEncoding:'ieee-p1363'},bytes(request.signature,64)))fail('invalid_pair');
    return fingerprint;
  }catch{fail('invalid_pair');}
}
const rowOut=r=>({id:r.id,name:r.name,role:r.role,createdAt:r.created_at,expiresAt:r.expires_at,revokedAt:r.revoked_at});
function assertStore(store){
  if(!(store?.db instanceof DatabaseSync)||!hex(store.runtimeId)||!hex(store.journalId)||typeof store.clock!=='function'||
     typeof store.transaction!=='function'||typeof store.auth!=='function'||typeof store.admin!=='function')fail('invalid_store');
  const {db}=store;
  if(![2,3].includes(db.prepare('PRAGMA user_version').get().user_version)||db.prepare('PRAGMA foreign_keys').get().foreign_keys!==1||
    db.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get()?.value!==store.journalId||
    db.prepare('PRAGMA table_info(devices)').all().map(c=>c.name).join(',')!=='id,name,role,token_hash,created_at,expires_at,revoked_at')
    fail('invalid_store_schema');
}
function schemaRow(db){return db.prepare('SELECT type,sql FROM sqlite_schema WHERE name=?').get(TABLE);}
function markerRow(db){return db.prepare('SELECT value FROM axis_metadata WHERE key=?').get(MARKER);}
// The additive tables alone are not a safe downgrade boundary: old host
// binaries accept user_version=2 and do not know the V2-only listener policy.
// Set version 3 atomically with the exact schema and marker. A supported
// version and all durable evidence must agree; never silently repair partial
// or pre-release identity state. For old v0/v1/v2 stores without metadata,
// the ordinary journal migration can still proceed.
export function assertRemoteIdentitySchemaVersion(db){
  const version=db.prepare('PRAGMA user_version').get().user_version;
  const definition=schemaRow(db);
  const metadata=db.prepare("SELECT type FROM sqlite_schema WHERE name='axis_metadata'").get();
  const marker=metadata?.type==='table'?markerRow(db):undefined;
  if(version===3){
    if(definition?.type!=='table'||definition.sql!==CREATE||marker?.value!=='1')fail('invalid_identity_schema');
    return;
  }
  if(![0,1,2].includes(version)||definition||marker)fail('invalid_identity_schema');
}
function migrationNeeded(db){
  assertRemoteIdentitySchemaVersion(db);
  return db.prepare('PRAGMA user_version').get().user_version===2;
}
function verifySchemaAndRows(store){
  const {db}=store;
  if(migrationNeeded(db))fail('invalid_identity_schema');
  // Defensive startup check. Never repair/rebind an inconsistent row based on
  // names or labels, and never recreate a lost journal identity.
  for(const r of db.prepare(`SELECT i.*,d.id,d.role,d.created_at,d.expires_at,d.revoked_at,m.value AS scope_digest
    FROM ${TABLE} i LEFT JOIN devices d ON d.id=i.actor_id
    LEFT JOIN axis_metadata m ON m.key='remote_scope:'||i.actor_id`).iterate()){
    let fingerprint;try{fingerprint=installationFingerprint(r.public_key);}catch{fail('invalid_identity_row');}
    if(!actorId(r.id)||r.id!==r.actor_id||r.role!=='approver'||!equal(r.fingerprint,fingerprint)||
       !safeTime(r.created_at)||!safeTime(r.credential_issued_at)||r.credential_issued_at<r.created_at||
       r.expires_at!==r.credential_issued_at+CREDENTIAL_TTL||!Number.isSafeInteger(r.generation)||r.generation<1||
       !hex(r.scope_digest))fail('invalid_identity_row');
  }
}
// Backup callback MUST synchronously finish a consistent private backup and
// return true. Registry cannot certify backup durability or host ownership;
// production integration must wire this under the existing runtime lock.
// Existing malformed schema or a lost table/marker fails closed, not
// rebuilt. user_version=3 is the deliberate old-binary downgrade barrier;
// the private pre-migration backup remains at version 2.
// IMPORTANT: Old v1 enrollment still inserts unrelated actor IDs, with no
// installation key. Production must choose and advertise explicit v1 support
// or denial and prevent v2 clients from falling back to generic v1 enrollment.
// Until routes/native clients are integrated this cannot deduplicate v1 rows.
export function migrateRemoteDeviceIdentityV2(store,{backupBeforeMigration}={}){
  assertStore(store);
  if(migrationNeeded(store.db)){
    if(typeof backupBeforeMigration!=='function'||backupBeforeMigration(store)!==true)fail('migration_backup_required');
  }
  return store.transaction(()=>{
    if(migrationNeeded(store.db)){
      store.db.exec(CREATE);
      store.db.prepare('INSERT INTO axis_metadata(key,value) VALUES(?,?)').run(MARKER,'1');
      store.db.exec('PRAGMA user_version=3');
    }
    verifySchemaAndRows(store);
  });
}

export function createDurableRemoteDeviceIdentityRegistry(store,{allowTestLoopback=false}={}){
  assertStore(store);verifySchemaAndRows(store);
  const {db}=store;
  const row=id=>db.prepare('SELECT * FROM devices WHERE id=?').get(id);
  const identity=id=>db.prepare(`SELECT * FROM ${TABLE} WHERE actor_id=?`).get(id);
  const byFingerprint=fp=>db.prepare(`SELECT * FROM ${TABLE} WHERE fingerprint=?`).get(fp);
  const storedScope=id=>db.prepare('SELECT value FROM axis_metadata WHERE key=?').get('remote_scope:'+id)?.value;
  const putScope=(id,scope)=>db.prepare('INSERT INTO axis_metadata(key,value) VALUES(?,?)').run('remote_scope:'+id,digest(scope));
  const changeScope=(id,scope)=>{
    if(db.prepare('UPDATE axis_metadata SET value=? WHERE key=?').run(digest(scope),'remote_scope:'+id).changes!==1)fail('scope_denied');
  };
  const scopeOK=s=>exact(s,SCOPE)&&Object.isFrozen(s)&&s.runtimeId===store.runtimeId&&s.journalId===store.journalId&&
    hex(s.tlsFingerprint)&&validateRemoteEndpoint(s.endpoint,{allowTestLoopback:allowTestLoopback===true})!==null;
  let active=null,closed=false,last=-1,faulted=false;
  function now(){
    let at;try{at=store.clock();}catch{faulted=true;}
    const persisted=db.prepare(`SELECT coalesce(max(credential_issued_at),0) AS latest FROM ${TABLE}`).get().latest;
    if(faulted||!safeTime(at)||at<last||at<persisted){faulted=true;active=null;fail('clock_unavailable');}
    last=at;return at;
  }
  function trustedAdmin(bearer){const a=store.auth(bearer);store.admin(a);return a;}
  function issue(bearer,scope,{mode='enroll',target=null}={}){
    trustedAdmin(bearer);
    if(closed||!scopeOK(scope)||!modeOK(mode,target))fail('invalid_invitation');
    let generation=null;
    if(mode!=='enroll'){
      const d=row(target),bound=identity(target);
      if(!d||!actorId(d.id)||d.revoked_at!==null||(mode==='rotate'?!bound:!!bound))fail('target_denied');
      if(!hex(storedScope(target)))fail('scope_denied');
      if(mode==='bind-legacy'&&!equal(storedScope(target),digest(scope)))fail('scope_denied');
      generation=bound?.generation??null;
    }
    const expiresAt=now()+TTL,code=secret();
    // A generation is private trusted invitation metadata, not a user claim.
    // Competing stale rotations cannot both change the same generation.
    active=Object.freeze({v:2,...scope,mode,target,codeHash:hash(code),expiresAt,generation});
    return Object.freeze({v:2,...scope,mode,target,code,expiresAt});
  }
  function consume(request,scope,{legacyBearer=null}={}){
    if(closed||!scopeOK(scope))fail('scope_denied');
    const fingerprint=prove(request),i=request.invitation;
    const issued=active;
    if(!issued||i.expiresAt!==issued.expiresAt||i.mode!==issued.mode||i.target!==issued.target||
      !equal(hash(i.code),issued.codeHash)||SCOPE.some(k=>i[k]!==issued[k]||i[k]!==scope[k]))fail('invitation_denied');
    // Consume before DB transaction. Any failed/lost result requires an
    // explicit fresh admin invitation, never automatic replay.
    active=null;
    return store.transaction(()=>{
      const at=now(),expiresAt=at+CREDENTIAL_TTL;
      if(at>=issued.expiresAt)fail('invitation_denied');
      const found=byFingerprint(fingerprint),token=secret();
      let id;
      if(i.mode==='enroll'){
        if(legacyBearer!==null||found)fail('identity_exists');
        id='remote-'+randomUUID();
        db.prepare('INSERT INTO devices(id,name,role,token_hash,created_at,expires_at) VALUES(?,?,?,?,?,?)')
          .run(id,request.name,'approver',hash(token),at,expiresAt);
        putScope(id,scope);
        db.prepare(`INSERT INTO ${TABLE}(actor_id,fingerprint,public_key,credential_issued_at,generation) VALUES(?,?,?,?,1)`)
          .run(id,fingerprint,request.publicKey,at);
      }else{
        id=i.target;
        const d=row(id),bound=identity(id);
        if(!d||d.role!=='approver'||d.revoked_at!==null||!safeTime(d.created_at)||d.created_at>at||!hex(storedScope(id)))fail('target_denied');
        if(i.mode==='rotate'){
          if(legacyBearer!==null||!bound||found?.actor_id!==id||bound.public_key!==request.publicKey)fail('target_denied');
          if(bound.generation!==issued.generation||bound.generation===Number.MAX_SAFE_INTEGER)fail('target_changed');
          if(db.prepare(`UPDATE ${TABLE} SET credential_issued_at=?,generation=generation+1 WHERE actor_id=? AND generation=?`)
            .run(at,id,issued.generation).changes!==1)fail('target_changed');
        }else{
          if(bound||found||!bytes(legacyBearer,32)||!equal(d.token_hash,hash(legacyBearer))||
             d.expires_at<=at||!equal(storedScope(id),digest(scope)))fail('target_denied');
          db.prepare(`INSERT INTO ${TABLE}(actor_id,fingerprint,public_key,credential_issued_at,generation) VALUES(?,?,?,?,1)`)
            .run(id,fingerprint,request.publicKey,at);
        }
        if(db.prepare('UPDATE devices SET name=?,token_hash=?,expires_at=? WHERE id=? AND revoked_at IS NULL')
          .run(request.name,hash(token),expiresAt,id).changes!==1)fail('target_changed');
        changeScope(id,scope);
      }
      // Keep old audit principal/receipts. Never place token, installation
      // fingerprint/public key, or user device label in an audit event.
      db.prepare('INSERT INTO events(kind,action_id,actor,at,detail) VALUES(?,NULL,?,?,?)')
        .run(i.mode==='enroll'?'device_paired':'device_credential_rotated',id,at,i.mode==='bind-legacy'?'v2_legacy_bind':'v2');
      return {device:rowOut(row(id)),token,credentialIssuedAt:at};
    });
  }
  // Preserve normal host admin revocation and all historical records. The
  // retained identity FK + UNIQUE fingerprint acts as a permanent tombstone;
  // no delete/rebind primitive is exposed. Any stale invite also rechecks
  // revoked_at in the consume transaction, including other registry instances.
  function revoke(bearer,id){
    const admin=trustedAdmin(bearer);
    if(closed||!actorId(id))fail('target_denied');
    now();
    const result=store.revoke(admin,id);
    if(active?.target===id)active=null;
    return result;
  }
  return Object.freeze({issue,consume,revoke,close(){active=null;closed=true;}});
}
