// V2 identity registry boundary; explicit host opt-in only.
// Accepts an existing trusted AxisStore only, never opens paths/listeners.
// Callers must hold the real single-host lock, take a consistent private
// backup before first migration, and supply authoritative frozen TLS scope.
// Existing v1 devices/auth and journal tables remain unchanged.
import { DatabaseSync } from 'node:sqlite';
import { createHash, createPublicKey, randomBytes, randomUUID, timingSafeEqual, verify } from 'node:crypto';
import { REMOTE_WORKSPACE_GUARD_SCHEMA, REMOTE_WORKSPACE_PRODUCT_SCHEMA } from './remote_workspace_guard_schema.mjs';
export { REMOTE_WORKSPACE_GUARD_SCHEMA } from './remote_workspace_guard_schema.mjs';
import { validateRemoteEndpoint } from './remote_pairing.mjs';
import { installationFingerprint, enrollmentTranscript, renewalProof, verifyRenewalProof } from './remote_device_identity_contract.mjs';

const TABLE='axis_remote_device_identity_v2', MARKER='remote_device_identity_v2_schema';
const CREATE=`CREATE TABLE axis_remote_device_identity_v2(
  actor_id TEXT PRIMARY KEY NOT NULL REFERENCES devices(id) ON DELETE RESTRICT,
  fingerprint TEXT UNIQUE NOT NULL CHECK(length(fingerprint)=64 AND fingerprint NOT GLOB '*[^0-9a-f]*'),
  public_key TEXT UNIQUE NOT NULL CHECK(length(public_key)=87),
  credential_issued_at INTEGER NOT NULL CHECK(credential_issued_at>=0),
  generation INTEGER NOT NULL CHECK(generation>=1 AND generation<=9007199254740991)
) STRICT`;
export const REMOTE_V2_IDENTITY_SCHEMA=Object.freeze({table:TABLE,marker:MARKER,sql:CREATE});
// A distinct, explicit test-only migration barrier; versions 4-9 belong
// to other fixture ledgers. Ordinary product startup cannot open version 10.
export const REMOTE_RENEWAL_FIXTURE_VERSION=10;
// Marker/table presence (including partial state) excludes the old generic
// V2 route bridge from the new guarded internal journal. V10 still not public.
export function remoteWorkspaceGuardSchemaPresent(db){
  const {marker,grant,burn,receipt}=REMOTE_WORKSPACE_GUARD_SCHEMA;
  return !!db.prepare('SELECT 1 FROM sqlite_schema WHERE name IN (?,?,?)').get(grant,burn,receipt)||
    (!!db.prepare("SELECT 1 FROM sqlite_schema WHERE name='axis_metadata' AND type='table'").get()&&
     !!db.prepare('SELECT 1 FROM axis_metadata WHERE key=?').get(marker));
}

const GRANTS='axis_remote_renewal_grants_v1',CHALLENGES='axis_remote_renewal_challenges_v1',
  RENEW_MARKER='remote_credential_renewal_fixture_v1',CLOCK='remote_credential_renewal_clock_v1';
const GRANT_CREATE=`CREATE TABLE axis_remote_renewal_grants_v1(
  actor_id TEXT PRIMARY KEY NOT NULL REFERENCES axis_remote_device_identity_v2(actor_id) ON DELETE RESTRICT,
  fingerprint TEXT NOT NULL CHECK(length(fingerprint)=64),
  scope_digest TEXT NOT NULL CHECK(length(scope_digest)=64),
  epoch INTEGER NOT NULL CHECK(epoch>=1 AND epoch<=9007199254740991),
  generation INTEGER NOT NULL CHECK(generation>=1 AND generation<=9007199254740991),
  expires_at INTEGER NOT NULL CHECK(expires_at>=0),
  revoked_at INTEGER
) STRICT`;
const CHALLENGE_CREATE=`CREATE TABLE axis_remote_renewal_challenges_v1(
  actor_id TEXT NOT NULL REFERENCES axis_remote_renewal_grants_v1(actor_id) ON DELETE RESTRICT,
  client_hash TEXT NOT NULL CHECK(length(client_hash)=64),
  host_hash TEXT UNIQUE NOT NULL CHECK(length(host_hash)=64),
  listener_epoch TEXT NOT NULL CHECK(length(listener_epoch)=43),
  grant_epoch INTEGER NOT NULL CHECK(grant_epoch>=1),
  generation INTEGER NOT NULL CHECK(generation>=1),
  scope_digest TEXT NOT NULL CHECK(length(scope_digest)=64),
  client_expires_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  issued_at INTEGER NOT NULL,
  burned_at INTEGER,
  PRIMARY KEY(actor_id,client_hash)
) STRICT`;
const RENEW_TTL=60_000,GRANT_MAX=90*86_400_000,RENEW_MAX_ROWS=1000;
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
// Shared exact V2 scope/identity evidence. The callers independently enforce
// their authority, current transaction, clock, and operation-specific grant.
function boundIdentityRow(db,actor,scope,keyFingerprint){
  const row=db.prepare(`SELECT d.*,i.public_key,i.fingerprint,i.generation,i.credential_issued_at,m.value AS scope_digest
    FROM devices d JOIN ${TABLE} i ON i.actor_id=d.id
    JOIN axis_metadata m ON m.key='remote_scope:'||d.id WHERE d.id=?`).get(actor);
  if(!row||row.role!=='approver'||row.revoked_at!==null||!actorId(row.id)||
    (keyFingerprint!==null&&!equal(row.fingerprint,keyFingerprint))||!equal(row.scope_digest,digest(scope))||
    !equal(row.fingerprint,installationFingerprint(row.public_key))||!safeTime(row.credential_issued_at)||
    !safeTime(row.created_at)||row.created_at>row.credential_issued_at||row.expires_at!==row.credential_issued_at+CREDENTIAL_TTL||
    !Number.isSafeInteger(row.generation)||row.generation<1)return null;
  return row;
}
function advanceV10Clock(store,last){
  const db=store.db;
  assertRemoteIdentitySchemaVersion(db);
  if(!db.isTransaction||db.prepare('PRAGMA user_version').get().user_version!==REMOTE_RENEWAL_FIXTURE_VERSION||
    store.remoteCredentialRenewalFixture!==true)fail('clock_unavailable');
  const at=store.clock(),persisted=Number(db.prepare('SELECT value FROM axis_metadata WHERE key=?').get(CLOCK).value);
  const latest=db.prepare(`SELECT coalesce(max(credential_issued_at),0) n FROM ${TABLE}`).get().n;
  if(!safeTime(at)||at<last||at<persisted||at<latest||
    db.prepare('UPDATE axis_metadata SET value=? WHERE key=?').run(String(at),CLOCK).changes!==1)fail('clock_unavailable');
  return at;
}
// Internal host boundary only: v10 exact clock/identity transaction helpers.
// No listener, production admission, grant or write authority is conferred.
export function createRemoteWorkspaceCredentialFenceV2(store,scope){
  assertStore(store);verifySchemaAndRows(store);
  if(store.remoteCredentialRenewalFixture!==true||store.db.prepare('PRAGMA user_version').get().user_version!==REMOTE_RENEWAL_FIXTURE_VERSION||
    !exact(scope,SCOPE)||!Object.isFrozen(scope)||scope.runtimeId!==store.runtimeId||scope.journalId!==store.journalId||
    !hex(scope.tlsFingerprint)||validateRemoteEndpoint(scope.endpoint)===null)fail('workspace_credential_scope_denied');
  let last=-1,faulted=false;
  const db=store.db;
  function observe(){
    if(faulted)fail('clock_unavailable');
    try{return last=advanceV10Clock(store,last);}catch{faulted=true;fail('clock_unavailable');}
  }
  function read({actor,token},at){
    if(faulted||!db.isTransaction||at!==last||Number(db.prepare('SELECT value FROM axis_metadata WHERE key=?').get(CLOCK)?.value)!==at)
      fail('workspace_credential_scope_denied');
    if(token!==undefined){
      if(!bytes(token,32))return null;
      const tokenRow=db.prepare('SELECT id FROM devices WHERE token_hash=?').get(hash(token));
      if(!tokenRow||(actor!==undefined&&actor!==tokenRow.id))return null;
      actor=tokenRow.id;
    }
    if(!actorId(actor))return null;
    const current=boundIdentityRow(db,actor,scope,null);
    if(!current||current.expires_at<=at||current.credential_issued_at>at||
      (token!==undefined&&!equal(current.token_hash,hash(token))))return null;
    return Object.freeze({actor:current.id,keyFingerprint:current.fingerprint,
      generation:current.generation,credentialIssuedAt:current.credential_issued_at,expiresAt:current.expires_at});
  }
  return Object.freeze({observe,read,scopeDigest:digest(scope)});
}
const rowOut=r=>({id:r.id,name:r.name,role:r.role,createdAt:r.created_at,expiresAt:r.expires_at,revokedAt:r.revoked_at});
function assertStore(store){
  if(!(store?.db instanceof DatabaseSync)||!hex(store.runtimeId)||!hex(store.journalId)||typeof store.clock!=='function'||
     typeof store.transaction!=='function'||typeof store.auth!=='function'||typeof store.admin!=='function')fail('invalid_store');
  const {db}=store;
  if(![2,3,REMOTE_RENEWAL_FIXTURE_VERSION].includes(db.prepare('PRAGMA user_version').get().user_version)||db.prepare('PRAGMA foreign_keys').get().foreign_keys!==1||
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
  const renewDefs=[GRANTS,CHALLENGES].map(name=>db.prepare('SELECT type,sql FROM sqlite_schema WHERE name=?').get(name));
  const renewMarker=metadata?.type==='table'?db.prepare('SELECT value FROM axis_metadata WHERE key=?').get(RENEW_MARKER):undefined;
  const high=metadata?.type==='table'?db.prepare('SELECT value FROM axis_metadata WHERE key=?').get(CLOCK):undefined;
  // Production-compatible source schema is deliberately not admitted by this
  // ordinary or fixture registry. A partial/downgraded product marker is also
  // denied rather than implicitly opening its old broad listener.
  if(metadata?.type==='table'&&db.prepare('SELECT 1 FROM axis_metadata WHERE key IN (?,?)').get(
      REMOTE_WORKSPACE_PRODUCT_SCHEMA.marker,REMOTE_WORKSPACE_PRODUCT_SCHEMA.clock))fail('workspace_product_schema_not_admitted');
  if(version!==REMOTE_RENEWAL_FIXTURE_VERSION&&remoteWorkspaceGuardSchemaPresent(db))fail('workspace_guard_internal_only');
  if(version===REMOTE_RENEWAL_FIXTURE_VERSION){
    if(renewMarker?.value!=='1'||renewDefs.some((d,i)=>d?.type!=='table'||d.sql!==[GRANT_CREATE,CHALLENGE_CREATE][i])||
      typeof high?.value!=='string'||String(Number(high.value))!==high.value||!safeTime(Number(high.value)))fail('invalid_renewal_schema');
  }else if(renewMarker||high||renewDefs.some(Boolean))fail('invalid_renewal_schema');
  if(version===3||version===REMOTE_RENEWAL_FIXTURE_VERSION){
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
  verifyRemoteV2IdentityRows(db);
}
// Read-only exact row invariant shared with the independent v11 schema
// verifier. This alone does NOT admit any version or authorize a credential.
export function verifyRemoteV2IdentityRows(db){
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

// Explicit fixture-only migration. Caller owns the disposable store and a
// consistent private backup; never invoked by listener startup or HTTP.
export function migrateRemoteCredentialRenewalFixture(store,{backupBeforeMigration}={}){
  assertStore(store);verifySchemaAndRows(store);
  if(store.remoteCredentialRenewalFixture!==true)fail('renewal_fixture_only');
  const db=store.db,version=db.prepare('PRAGMA user_version').get().user_version;
  if(version===REMOTE_RENEWAL_FIXTURE_VERSION)return;
  if(version!==3||typeof backupBeforeMigration!=='function'||backupBeforeMigration(store)!==true)fail('migration_backup_required');
  store.transaction(()=>{
    if(db.prepare('PRAGMA user_version').get().user_version!==3)fail('invalid_renewal_schema');
    const at=store.clock(),latest=db.prepare(`SELECT coalesce(max(credential_issued_at),0) n FROM ${TABLE}`).get().n;
    if(!safeTime(at)||at<latest)fail('clock_unavailable');
    db.exec(GRANT_CREATE);db.exec(CHALLENGE_CREATE);
    db.prepare('INSERT INTO axis_metadata(key,value) VALUES(?,?)').run(RENEW_MARKER,'1');
    db.prepare('INSERT INTO axis_metadata(key,value) VALUES(?,?)').run(CLOCK,String(at));
    db.exec('PRAGMA user_version='+REMOTE_RENEWAL_FIXTURE_VERSION);
    assertRemoteIdentitySchemaVersion(db);
  });
}
export function createDurableRemoteDeviceIdentityRegistry(store,{allowTestLoopback=false}={}){
  assertStore(store);verifySchemaAndRows(store);
  const {db}=store;
  if(db.prepare('PRAGMA user_version').get().user_version===REMOTE_RENEWAL_FIXTURE_VERSION&&store.remoteCredentialRenewalFixture!==true)fail('renewal_fixture_only');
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
    assertRemoteIdentitySchemaVersion(db);
    const persisted=Math.max(db.prepare(`SELECT coalesce(max(credential_issued_at),0) AS latest FROM ${TABLE}`).get().latest,
      Number(db.prepare('SELECT value FROM axis_metadata WHERE key=?').get(CLOCK)?.value??0));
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

// Isolated host renewal service; exact same authoritative V2 actor journal.
// No new actor, client key, bearer replay, user vault or production enablement.
export function createRemoteCredentialRenewalFixture(store,{allowTestLoopback=false}={}){
  assertStore(store);verifySchemaAndRows(store);
  if(store.remoteCredentialRenewalFixture!==true||allowTestLoopback!==true||
     store.db.prepare('PRAGMA user_version').get().user_version!==REMOTE_RENEWAL_FIXTURE_VERSION)fail('renewal_fixture_only');
  const {db}=store, listenerEpoch=secret();
  let closed=false,faulted=false,last=-1;
  class RenewalDenial extends Error {}
  const deny=()=>{throw new RenewalDenial('renewal_denied');};
  const capacity=()=>{throw new RenewalDenial('renewal_capacity');};
  function scopeOK(scope){
    return exact(scope,SCOPE)&&Object.isFrozen(scope)&&scope.runtimeId===store.runtimeId&&
      scope.journalId===store.journalId&&hex(scope.tlsFingerprint)&&validateRemoteEndpoint(scope.endpoint,{allowTestLoopback:true})!==null&&
      new URL(scope.endpoint).hostname==='127.0.0.1';
  }
  function checkScope(scope){if(closed||!scopeOK(scope))deny();}
  function checkedTime(){
    try{
      if(closed||faulted)throw Error();
      return last=advanceV10Clock(store,last);
    }catch{faulted=true;fail('clock_unavailable');}
  }
  // Commit the monotonic observation even when a logical authorization
  // denial follows, so an observed expiry cannot be undone by wall-clock
  // rollback. Unexpected DB failures abort and become unknown, not retryable.
  function timed(fn){
    const result=store.transaction(()=>{
      const at=checkedTime();
      try{return {value:fn(at)};}
      catch(error){if(error instanceof RenewalDenial)return {error};throw error;}
    });
    if(result.error)throw result.error;
    return result.value;
  }
  function binding(actor,scope,keyFingerprint){
    if(!hex(keyFingerprint))deny();
    const row=boundIdentityRow(db,actor,scope,keyFingerprint);
    if(!row)deny();
    return row;
  }
  const grantFor=actor=>db.prepare(`SELECT * FROM ${GRANTS} WHERE actor_id=?`).get(actor);
  function allowed(actor,scope,fingerprint,at){
    const row=binding(actor,scope,fingerprint),grant=grantFor(actor);
    if(!grant||grant.revoked_at!==null||grant.expires_at<=at||grant.generation!==row.generation||
       !equal(grant.scope_digest,digest(scope))||!equal(grant.fingerprint,fingerprint)||
       !safeTime(grant.expires_at)||!Number.isSafeInteger(grant.epoch)||grant.epoch<1||
       row.generation===Number.MAX_SAFE_INTEGER)deny();
    return {row,grant};
  }
  function admin(token){store.admin(store.auth(token));}
  function grant(token,scope,request){
    admin(token);checkScope(scope);
    if(!exact(request,['actor','keyFingerprint','expiresAt'])||!actorId(request.actor)||!hex(request.keyFingerprint)||!safeTime(request.expiresAt))deny();
    return timed(at=>{
      const row=binding(request.actor,scope,request.keyFingerprint),prior=grantFor(row.id);
      if(request.expiresAt<=at||request.expiresAt-at>GRANT_MAX||prior?.epoch===Number.MAX_SAFE_INTEGER)deny();
      const epoch=(prior?.epoch??0)+1;
      if(!prior&&db.prepare(`SELECT count(*) n FROM ${GRANTS}`).get().n>=RENEW_MAX_ROWS)capacity();
      db.prepare(`INSERT INTO ${GRANTS}(actor_id,fingerprint,scope_digest,epoch,generation,expires_at,revoked_at)
        VALUES(?,?,?,?,?,?,NULL) ON CONFLICT(actor_id) DO UPDATE SET fingerprint=excluded.fingerprint,
        scope_digest=excluded.scope_digest,epoch=excluded.epoch,generation=excluded.generation,expires_at=excluded.expires_at,revoked_at=NULL`)
        .run(row.id,row.fingerprint,digest(scope),epoch,row.generation,request.expiresAt);
      db.prepare('INSERT INTO events(kind,action_id,actor,at,detail) VALUES(?,NULL,?,?,?)')
        .run('device_renewal_granted',row.id,at,'renewal_v1');
      return {v:1,actor:row.id,grantEpoch:epoch,expiresAt:request.expiresAt};
    });
  }
  function disable(token,scope,request){
    admin(token);checkScope(scope);
    if(!exact(request,['actor','keyFingerprint','grantEpoch'])||!actorId(request.actor)||!hex(request.keyFingerprint)||
      !Number.isSafeInteger(request.grantEpoch)||request.grantEpoch<1)deny();
    return timed(at=>{
      const row=binding(request.actor,scope,request.keyFingerprint),prior=grantFor(row.id);
      if(!prior||prior.epoch!==request.grantEpoch||prior.revoked_at!==null||!equal(prior.scope_digest,digest(scope)))deny();
      db.prepare(`UPDATE ${GRANTS} SET revoked_at=? WHERE actor_id=? AND epoch=?`).run(at,row.id,prior.epoch);
      db.prepare('INSERT INTO events(kind,action_id,actor,at,detail) VALUES(?,NULL,?,?,?)')
        .run('device_renewal_disabled',row.id,at,'renewal_v1');
      return {v:1,actor:row.id,grantEpoch:prior.epoch,disabled:true};
    });
  }
  function readGrant(token,scope,request){
    admin(token);checkScope(scope);
    if(!exact(request,['actor','keyFingerprint'])||!actorId(request.actor)||!hex(request.keyFingerprint))deny();
    return timed(at=>{
      const row=binding(request.actor,scope,request.keyFingerprint),g=grantFor(row.id);
      if(!g)return {v:1,actor:row.id,state:'not_granted',grantEpoch:null,expiresAt:null};
      if(!hex(g.scope_digest)||!equal(g.fingerprint,request.keyFingerprint)||
         !safeTime(g.expires_at)||!Number.isSafeInteger(g.epoch)||g.epoch<1)deny();
      return {v:1,actor:row.id,state:g.revoked_at!==null?'disabled':g.expires_at<=at?'expired':
        (g.generation!==row.generation||!equal(g.scope_digest,digest(scope)))?'superseded':'active',
        grantEpoch:g.epoch,expiresAt:g.expires_at};
    });
  }
  function readDevices(token,scope){
    admin(token);checkScope(scope);
    return timed(at=>{
      const rows=db.prepare(`SELECT d.id,i.fingerprint FROM devices d JOIN ${TABLE} i ON i.actor_id=d.id
        JOIN axis_metadata m ON m.key='remote_scope:'||d.id
        WHERE d.revoked_at IS NULL AND m.value=? ORDER BY d.created_at,d.id LIMIT ?`).all(digest(scope),RENEW_MAX_ROWS+1);
      if(rows.length>RENEW_MAX_ROWS)capacity();
      const devices=rows.map(r=>{
        const row=binding(r.id,scope,r.fingerprint),g=grantFor(row.id);
        if(g&&(!hex(g.scope_digest)||!equal(g.fingerprint,r.fingerprint)||
          !safeTime(g.expires_at)||!Number.isSafeInteger(g.epoch)||g.epoch<1))deny();
        if(typeof row.name!=='string'||!row.name.trim()||row.name.length>64||/[\x00-\x1f\x7f]/.test(row.name)||!row.name.isWellFormed())deny();
        const grantState=!g?'not_granted':g.revoked_at!==null?'disabled':g.expires_at<=at?'expired':(g.generation!==row.generation||!equal(g.scope_digest,digest(scope)))?'superseded':'active';
        return {actor:row.id,name:row.name,keyFingerprint:r.fingerprint,generation:row.generation,
          credentialIssuedAt:row.credential_issued_at,expiresAt:row.expires_at,grantState,grantEpoch:g?.epoch??null,grantExpiresAt:g?.expires_at??null};
      });
      return {v:1,devices};
    });
  }
  function decode(data,phase,scope){
    checkScope(scope);
    let proof;
    try{proof=renewalProof(data,phase);}catch{deny();}
    if(SCOPE.some(k=>proof.fields[k]!==scope[k]))deny();
    return proof;
  }
  function start(data,scope){
    const proof=decode(data,'start',scope),x=proof.fields;
    return timed(at=>{
      const {row,grant}=allowed(x.actor,scope,x.keyFingerprint,at);
      if(x.clientExpiresAt<=at||x.clientExpiresAt-at>RENEW_TTL||!verifyRenewalProof(proof,row.public_key))deny();
      // Never evict live or recently spent attempts to make room. A signed
      // start cannot be replayed after its own tight expiry.
      db.prepare(`DELETE FROM ${CHALLENGES} WHERE client_expires_at<=? AND expires_at<=? AND issued_at<=?`)
        .run(at,at,at-RENEW_TTL);
      const clientHash=hash(x.clientNonce);
      if(db.prepare(`SELECT 1 FROM ${CHALLENGES} WHERE actor_id=? AND client_hash=?`).get(row.id,clientHash)||
        db.prepare(`SELECT 1 FROM ${CHALLENGES} WHERE actor_id=? AND burned_at IS NULL AND expires_at>?`).get(row.id,at))deny();
      if(db.prepare(`SELECT count(*) n FROM ${CHALLENGES} WHERE actor_id=? AND issued_at>?`).get(row.id,at-RENEW_TTL).n>=4||
         db.prepare(`SELECT count(*) n FROM ${CHALLENGES}`).get().n>=RENEW_MAX_ROWS)capacity();
      const hostNonce=secret(),expiresAt=Math.min(at+RENEW_TTL,grant.expires_at);
      db.prepare(`INSERT INTO ${CHALLENGES}(actor_id,client_hash,host_hash,listener_epoch,grant_epoch,
        generation,scope_digest,client_expires_at,expires_at,issued_at,burned_at) VALUES(?,?,?,?,?,?,?,?,?,?,NULL)`)
        .run(row.id,clientHash,hash(hostNonce),listenerEpoch,grant.epoch,row.generation,digest(scope),x.clientExpiresAt,expiresAt,at);
      const {clientExpiresAt,...base}=x;
      return {...base,hostNonce,grantEpoch:grant.epoch,currentGeneration:row.generation,listenerEpoch,expiresAt};
    });
  }
  function complete(data,scope){
    const proof=decode(data,'finish',scope),x=proof.fields,clientHash=hash(x.clientNonce);
    // A committed burn survives rotation rollback, process crash and lost
    // response. A fresh explicit user gesture must use a different nonce.
    timed(at=>{
      const {row,grant}=allowed(x.actor,scope,x.keyFingerprint,at);
      const c=db.prepare(`SELECT * FROM ${CHALLENGES} WHERE actor_id=? AND client_hash=?`).get(row.id,clientHash);
      if(!c||c.burned_at!==null||c.expires_at<=at||x.expiresAt!==c.expires_at||
         x.listenerEpoch!==listenerEpoch||c.listener_epoch!==listenerEpoch||
         x.grantEpoch!==grant.epoch||c.grant_epoch!==grant.epoch||
         x.currentGeneration!==row.generation||c.generation!==row.generation||
         !equal(c.scope_digest,digest(scope))||!equal(c.host_hash,hash(x.hostNonce))||
         !verifyRenewalProof(proof,row.public_key))deny();
      if(db.prepare(`UPDATE ${CHALLENGES} SET burned_at=? WHERE actor_id=? AND client_hash=? AND burned_at IS NULL`)
        .run(at,row.id,clientHash).changes!==1)deny();
    });
    return timed(at=>{
      const {row,grant}=allowed(x.actor,scope,x.keyFingerprint,at);
      if(x.expiresAt<=at||x.grantEpoch!==grant.epoch||x.currentGeneration!==row.generation)deny();
      const c=db.prepare(`SELECT * FROM ${CHALLENGES} WHERE actor_id=? AND client_hash=?`).get(row.id,clientHash);
      if(!c||c.burned_at===null||c.listener_epoch!==listenerEpoch||c.grant_epoch!==grant.epoch||c.generation!==row.generation)deny();
      const token=secret(),generation=row.generation+1,expiresAt=at+CREDENTIAL_TTL;
      // No logical denial after mutation begins: any failed CAS must roll
      // back the entire rotation, not commit a partially replaced credential.
      if(db.prepare(`UPDATE ${TABLE} SET credential_issued_at=?,generation=? WHERE actor_id=? AND generation=?`)
          .run(at,generation,row.id,row.generation).changes!==1||
         db.prepare('UPDATE devices SET token_hash=?,expires_at=? WHERE id=? AND revoked_at IS NULL AND token_hash=?')
          .run(hash(token),expiresAt,row.id,row.token_hash).changes!==1||
         db.prepare(`UPDATE ${GRANTS} SET generation=? WHERE actor_id=? AND epoch=? AND generation=? AND revoked_at IS NULL`)
          .run(generation,row.id,grant.epoch,row.generation).changes!==1)throw Error('renewal_transaction_failed');
      db.prepare('INSERT INTO events(kind,action_id,actor,at,detail) VALUES(?,NULL,?,?,?)')
        .run('device_credential_rotated',row.id,at,'renewal_v1');
      const device=rowOut(db.prepare('SELECT * FROM devices WHERE id=?').get(row.id));
      return {v:1,device,token,credentialIssuedAt:at,generation};
    });
  }
  function status(token,scope){
    checkScope(scope);
    if(!bytes(token,32))deny();
    return timed(at=>{
      // Re-authentication occurs within the same read/write transaction and
      // clock fence. Never report current generation for an older token.
      const row=db.prepare(`SELECT d.*,i.fingerprint,i.generation,i.credential_issued_at FROM devices d
        JOIN ${TABLE} i ON d.id=i.actor_id WHERE d.token_hash=?`).get(hash(token));
      if(!row||row.expires_at<=at)deny();
      const current=binding(row.id,scope,row.fingerprint);
      if(!equal(current.token_hash,hash(token)))deny();
      return {v:1,actor:current.id,credentialIssuedAt:current.credential_issued_at,expiresAt:current.expires_at,generation:current.generation};
    });
  }
  return Object.freeze({grant,disable,readGrant,readDevices,start,complete,status,checkClock(){timed(()=>{});},close(){closed=true;}});
}
