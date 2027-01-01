// Production-compatible schema source only. No runtime, listener, fixture
// promotion, account or native admission. AxisStore deliberately cannot open
// v11 yet; the only installed source migration must hold its explicit lock/
// owner/verified-backup gate, and use BEGIN IMMEDIATE.
import { createHash } from 'node:crypto';
import { ORDINARY_AXIS_SCHEMAS,schemaEvidence } from './ordinary_schema_evidence.mjs';
import { REMOTE_V2_IDENTITY_SCHEMA,assertRemoteIdentitySchemaVersion,verifyRemoteV2IdentityRows } from './remote_device_identity_registry.mjs';
import { REMOTE_WORKSPACE_GUARD_SCHEMA,REMOTE_WORKSPACE_PRODUCT_SCHEMA,GRANT_SQL,BURN_SQL,RECEIPT_SQL } from './remote_workspace_guard_schema.mjs';

export const WORKSPACE_V11=REMOTE_WORKSPACE_PRODUCT_SCHEMA.version;
const PRODUCT_MARKER=REMOTE_WORKSPACE_PRODUCT_SCHEMA.marker,CLOCK=REMOTE_WORKSPACE_PRODUCT_SCHEMA.clock;
const FORMAT='axis-remote-workspace-product-schema-v11';
const V11_EVIDENCE=Object.freeze({count:40,sha:'00634f0b810f86620e172468658b6c493f5a28451fb5625f35ee44619062d147'});
const MARKER_KEYS=['format','migrationId','sourceVersion','targetVersion','runtimeId','journalId','sourceSchemaDigest',
  'sourceDataDigest','backupSha256','backupName','backupIdentity','runtimeWitness','preparedAt','migratedAt'];
const WITNESS_KEYS=['rootDevice','rootInode','dbDevice','dbInode','tokenDevice','tokenInode','lockDevice','lockInode','ownerUid','rootPathDigest'];
const BACKUP_KEYS=['device','inode','size'];
const oldTables=Object.freeze(['actions','axis_metadata','decisions','devices','effects','events','pair_codes','sessions',
  'sqlite_sequence','workspace_messages','workspace_projects','workspace_requests','workspace_sessions']);
const tablesFor=version=>version===2?oldTables:[...oldTables,REMOTE_V2_IDENTITY_SCHEMA.table].sort();
const MAX_ROWS=1_000_000;
const hex=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.exec(v)?.[0]===v;
const migrationID=v=>typeof v==='string'&&/^[0-9a-f]{32}$/.exec(v)?.[0]===v;
const digits=v=>typeof v==='string'&&/^(0|[1-9][0-9]{0,24})$/.exec(v)?.[0]===v;
const safeTime=v=>Number.isSafeInteger(v)&&v>=0&&v<=Number.MAX_SAFE_INTEGER-86_400_000;
const actor=v=>typeof v==='string'&&/^remote-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.exec(v)?.[0]===v;
function fail(code){throw Object.assign(Error(code),{code});}
const check=(v,code='workspace_v11_schema_denied')=>{if(!v)fail(code);};
const exact=(v,keys)=>v!==null&&typeof v==='object'&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&
  Reflect.ownKeys(v).length===keys.length&&keys.every(k=>{const d=Object.getOwnPropertyDescriptor(v,k);return d?.enumerable&&Object.hasOwn(d,'value');});
function canonicalMarker(m){
  return JSON.stringify({...Object.fromEntries(MARKER_KEYS.filter(k=>!['backupIdentity','runtimeWitness','preparedAt','migratedAt'].includes(k)).map(k=>[k,m[k]])),
    backupIdentity:Object.fromEntries(BACKUP_KEYS.map(k=>[k,m.backupIdentity[k]])),
    runtimeWitness:Object.fromEntries(WITNESS_KEYS.map(k=>[k,m.runtimeWitness[k]])),
    preparedAt:m.preparedAt,migratedAt:m.migratedAt});
}
function validateMarker(m){
  check(exact(m,MARKER_KEYS)&&m.format===FORMAT&&migrationID(m.migrationId)&&[2,3].includes(m.sourceVersion)&&
    m.targetVersion===WORKSPACE_V11&&['runtimeId','journalId','sourceSchemaDigest','sourceDataDigest','backupSha256'].every(k=>hex(m[k]))&&
    m.sourceSchemaDigest===ORDINARY_AXIS_SCHEMAS[m.sourceVersion].sha&&m.backupName==='axis.pre-workspace-v11-'+m.migrationId+'.sqlite'&&
    exact(m.backupIdentity,BACKUP_KEYS)&&BACKUP_KEYS.every(k=>digits(m.backupIdentity[k]))&&BigInt(m.backupIdentity.size)>0n&&
    exact(m.runtimeWitness,WITNESS_KEYS)&&hex(m.runtimeWitness.rootPathDigest)&&WITNESS_KEYS.filter(k=>k!=='rootPathDigest').every(k=>digits(m.runtimeWitness[k]))&&
    safeTime(m.preparedAt)&&safeTime(m.migratedAt)&&m.migratedAt>=m.preparedAt,'workspace_v11_marker_denied');
}
export function makeWorkspaceV11Marker(fields){
  const value={format:FORMAT,...fields};
  validateMarker(value);
  return Object.freeze(JSON.parse(canonicalMarker(value)));
}
function ordinaryVersion(db){return db.prepare('PRAGMA user_version').get().user_version;}
function exactSchema(db,expected){
  const s=schemaEvidence(db);check(s.count===expected.count&&s.sha===expected.sha,'workspace_v11_schema_denied');return s;
}
function integrity(db){
  const rows=db.prepare('PRAGMA integrity_check(1)').all();
  check(rows.length===1&&Object.values(rows[0])[0]==='ok'&&
    db.prepare('PRAGMA foreign_key_check').get()===undefined,'workspace_v11_integrity_denied');
}
function journal(db,expected){
  const value=db.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get()?.value;
  check(hex(value)&&value===expected,'workspace_v11_journal_denied');
}
function metadata(db,version){
  for(const row of db.prepare('SELECT key,value FROM axis_metadata').iterate()){
    if(row.key==='journal_id'){check(hex(row.value));continue;}
    if(version!==2&&row.key===REMOTE_V2_IDENTITY_SCHEMA.marker){check(row.value==='1');continue;}
    if(version===WORKSPACE_V11&&[PRODUCT_MARKER,CLOCK].includes(row.key))continue;
    const id=typeof row.key==='string'&&row.key.startsWith('remote_scope:')?row.key.slice(13):null;
    check(actor(id)&&hex(row.value)&&db.prepare('SELECT 1 AS ok FROM devices WHERE id=?').get(id)?.ok===1,
      'workspace_v11_metadata_denied');
  }
  for(const row of db.prepare("SELECT id FROM devices WHERE substr(id,1,7)='remote-'").iterate())
    check(actor(row.id)&&hex(db.prepare("SELECT value FROM axis_metadata WHERE key=?").get('remote_scope:'+row.id)?.value),'workspace_v11_metadata_denied');
}
function maxAuthTime(db,version){
  let max=0;
  for(const row of db.prepare('SELECT created_at,revoked_at FROM devices').iterate()){
    check(safeTime(row.created_at)&&(row.revoked_at===null||(safeTime(row.revoked_at)&&row.revoked_at>=row.created_at)),'workspace_v11_clock_denied');
    max=Math.max(max,row.created_at,row.revoked_at??0);
  }
  if(version!==2)for(const row of db.prepare('SELECT i.credential_issued_at,d.revoked_at FROM axis_remote_device_identity_v2 i JOIN devices d ON d.id=i.actor_id').iterate()){
    check(safeTime(row.credential_issued_at)&&(row.revoked_at===null||row.revoked_at>=row.credential_issued_at),'workspace_v11_clock_denied');
    max=Math.max(max,row.credential_issued_at);
  }
  // Ordinary v2 has no auth high-water record; persisted event/request times
  // are additional lower bounds. No claim of retroactive rollback detection.
  for(const [table,column] of [['events','at'],['workspace_requests','created_at'],['workspace_messages','created_at']]){
    const value=db.prepare(`SELECT coalesce(max(${column}),0) AS value FROM ${table}`).get().value;
    check(safeTime(value),'workspace_v11_clock_denied');max=Math.max(max,value);
  }
  return max;
}
function typed(value){
  if(value===null)return ['null'];
  if(typeof value==='string')return ['text',value];
  if(typeof value==='bigint')return ['integer',value.toString()];
  if(typeof value==='number'&&Number.isFinite(value))return ['real',String(value)];
  if(value instanceof Uint8Array)return ['blob',Buffer.from(value).toString('hex')];
  fail('workspace_v11_data_type_denied');
}
const quote=name=>{check(typeof name==='string'&&/^[a-z_][a-z_0-9]*$/.exec(name)?.[0]===name);return '"'+name+'"';};
// Stream canonical ordered typed rows, not data disclosure. SQLite VACUUM
// may reorder rowids, so use all column values as the deterministic key.
// Exact source schema is required before selecting from these fixed tables.
export function ordinaryWorkspaceDataEvidence(db,sourceVersion,{afterMigration=false}={}){
  check([2,3].includes(sourceVersion));const hash=createHash('sha256');
  let total=0;const counts={};
  for(const table of tablesFor(sourceVersion)){
    const cols=db.prepare(`PRAGMA table_info(${quote(table)})`).all().map(row=>row.name);
    check(cols.length>0&&cols.length<40);
    const select=cols.map(quote).join(','),order=cols.map((_,i)=>String(i+1)).join(',');
    const excluded=[PRODUCT_MARKER,CLOCK,...(sourceVersion===2?[REMOTE_V2_IDENTITY_SCHEMA.marker]:[])];
    const filter=afterMigration&&table==='axis_metadata';
    const statement=db.prepare(`SELECT ${select} FROM ${quote(table)}${filter?' WHERE key NOT IN ('+excluded.map(()=>'?').join(',')+')':''} ORDER BY ${order}`);
    statement.setReadBigInts(true);
    hash.update(JSON.stringify([table,cols])+'\n');let n=0;
    for(const row of statement.iterate(...(filter?excluded:[]))){
      check(++total<=MAX_ROWS,'workspace_v11_data_bound_exceeded');n++;
      hash.update(JSON.stringify(cols.map(c=>typed(row[c])))+'\n');
    }
    counts[table]=n;hash.update(JSON.stringify(['rowCount',n])+'\n');
  }
  return Object.freeze({sha:hash.digest('hex'),rowCount:total,counts:Object.freeze(counts)});
}
export function validateOrdinaryWorkspaceMigrationSource(db,expectedJournal){
  const version=ordinaryVersion(db);check([2,3].includes(version),'workspace_v11_source_version_denied');
  const schema=exactSchema(db,ORDINARY_AXIS_SCHEMAS[version]);
  try{assertRemoteIdentitySchemaVersion(db);if(version===3)verifyRemoteV2IdentityRows(db);}catch{fail('workspace_v11_source_identity_denied');}
  journal(db,expectedJournal);metadata(db,version);integrity(db);
  return Object.freeze({version,schema,data:ordinaryWorkspaceDataEvidence(db,version),minimumClock:maxAuthTime(db,version)});
}
export function validateWorkspaceSchema11(db,expectedJournal,expectedRuntime){
  check(ordinaryVersion(db)===WORKSPACE_V11,'workspace_v11_version_denied');const schema=exactSchema(db,V11_EVIDENCE);
  journal(db,expectedJournal);metadata(db,WORKSPACE_V11);integrity(db);
  check(db.prepare('SELECT value FROM axis_metadata WHERE key=?').get(REMOTE_V2_IDENTITY_SCHEMA.marker)?.value==='1');
  try{verifyRemoteV2IdentityRows(db);}catch{fail('workspace_v11_source_identity_denied');}
  const raw=db.prepare('SELECT value FROM axis_metadata WHERE key=?').get(PRODUCT_MARKER)?.value;
  let marker;try{marker=JSON.parse(raw);}catch{fail('workspace_v11_marker_denied');}
  validateMarker(marker);check(raw===canonicalMarker(marker)&&marker.journalId===expectedJournal&&marker.runtimeId===expectedRuntime,'workspace_v11_marker_denied');
  const clock=db.prepare('SELECT value FROM axis_metadata WHERE key=?').get(CLOCK)?.value,at=Number(clock);
  check(typeof clock==='string'&&String(at)===clock&&safeTime(at)&&at>=marker.migratedAt&&at>=maxAuthTime(db,WORKSPACE_V11),'workspace_v11_clock_denied');
  return Object.freeze({version:WORKSPACE_V11,schema,marker,clock:at,productionAllowed:false});
}
// Source migration verification is not a generic product-open path. The
// ordinary pre-migration typed rows must still be identical and all new
// authority/effect tables empty. A future live-business verifier must be a
// separate admitted capability, never a relaxation of this zero-write gate.
export function verifyWorkspaceSchema11Unwritten(db,expectedJournal,expectedRuntime){
  const evidence=validateWorkspaceSchema11(db,expectedJournal,expectedRuntime);
  const current=ordinaryWorkspaceDataEvidence(db,evidence.marker.sourceVersion,{afterMigration:true});
  check(current.sha===evidence.marker.sourceDataDigest&&evidence.clock===evidence.marker.migratedAt,'workspace_v11_source_rows_changed');
  if(evidence.marker.sourceVersion===2)check(db.prepare('SELECT count(*) AS n FROM axis_remote_device_identity_v2').get().n===0,'workspace_v11_implicit_authority_denied');
  for(const table of [REMOTE_WORKSPACE_GUARD_SCHEMA.grant,REMOTE_WORKSPACE_GUARD_SCHEMA.burn,REMOTE_WORKSPACE_GUARD_SCHEMA.receipt])
    check(db.prepare(`SELECT count(*) AS n FROM ${quote(table)}`).get().n===0,'workspace_v11_implicit_authority_denied');
  return evidence;
}
// Internal schema primitive; caller alone owns the real migration lease,
// verified backup and encompassing BEGIN IMMEDIATE. It does not activate the
// store, any permissions or listener. A failure rolls back version and DDL.
export function installWorkspaceSchema11InTransaction(db,marker,sourceEvidence){
  check(db.isTransaction&&db.prepare('PRAGMA foreign_keys').get().foreign_keys===1,'workspace_v11_transaction_required');
  validateMarker(marker);
  const source=validateOrdinaryWorkspaceMigrationSource(db,marker.journalId);
  check(source.version===marker.sourceVersion&&source.schema.sha===marker.sourceSchemaDigest&&
    source.data.sha===marker.sourceDataDigest&&source.data.sha===sourceEvidence.data.sha&&marker.migratedAt>=source.minimumClock,
    'workspace_v11_source_changed');
  if(source.version===2){
    db.exec(REMOTE_V2_IDENTITY_SCHEMA.sql);
    db.prepare('INSERT INTO axis_metadata(key,value) VALUES(?,?)').run(REMOTE_V2_IDENTITY_SCHEMA.marker,'1');
  }
  db.exec(GRANT_SQL);db.exec(BURN_SQL);db.exec(RECEIPT_SQL);
  db.prepare('INSERT INTO axis_metadata(key,value) VALUES(?,?)').run(PRODUCT_MARKER,canonicalMarker(marker));
  db.prepare('INSERT INTO axis_metadata(key,value) VALUES(?,?)').run(CLOCK,String(marker.migratedAt));
  db.exec('PRAGMA user_version='+WORKSPACE_V11);
  const final=validateWorkspaceSchema11(db,marker.journalId,marker.runtimeId);
  const preserved=ordinaryWorkspaceDataEvidence(db,source.version,{afterMigration:true});
  check(preserved.sha===source.data.sha&&preserved.rowCount===source.data.rowCount,'workspace_v11_source_rows_changed');
  for(const table of [REMOTE_WORKSPACE_GUARD_SCHEMA.grant,REMOTE_WORKSPACE_GUARD_SCHEMA.burn,REMOTE_WORKSPACE_GUARD_SCHEMA.receipt])
    check(db.prepare(`SELECT count(*) AS n FROM ${quote(table)}`).get().n===0,'workspace_v11_implicit_authority_denied');
  return final;
}
