// Explicit source-only schema migration contract. No call sites in the normal
// host/CLI/listener, and no v11 AxisStore-open admission. The caller supplies
// the already owned ordinary AxisStore, the actual held runtime lock, and an
// explicit owner admin confirmation. Future signed product admission must
// decide whether to expose this operation at all.
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { createHash,randomBytes,timingSafeEqual } from 'node:crypto';
import { AxisStore } from './store.mjs';
import { isCurrentRuntimeLock,runtimeIdentity } from './lifecycle.mjs';
import { WORKSPACE_V11,makeWorkspaceV11Marker,validateOrdinaryWorkspaceMigrationSource,
  validateWorkspaceSchema11,installWorkspaceSchema11InTransaction } from './remote_workspace_schema_v11.mjs';

const PLANS=new WeakMap(),TTL=5*60_000,MAX_BACKUP_BYTES=8n*1024n*1024n*1024n;
const hash=s=>createHash('sha256').update(s).digest('hex');
const exact=(v,keys)=>v!==null&&typeof v==='object'&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&
  Reflect.ownKeys(v).length===keys.length&&keys.every(k=>{const d=Object.getOwnPropertyDescriptor(v,k);return d?.enumerable&&Object.hasOwn(d,'value');});
const hex=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.exec(v)?.[0]===v;
const safeTime=v=>Number.isSafeInteger(v)&&v>=0&&v<=Number.MAX_SAFE_INTEGER-86_400_000;
const secret=v=>typeof v==='string'&&/^[A-Za-z0-9_-]{43}$/.exec(v)?.[0]===v&&Buffer.from(v,'base64url').length===32&&Buffer.from(v,'base64url').toString('base64url')===v;
const fail=code=>{throw Object.assign(Error(code),{code});};
const check=(v,code='workspace_v11_migration_denied')=>{if(!v)fail(code);};
const redact=error=>{if(typeof error?.code==='string'&&/^workspace_v11_[a-z_]+$/.exec(error.code)?.[0]===error.code)throw error;fail('workspace_v11_migration_unavailable');};
const stat=p=>fs.lstatSync(p,{bigint:true});
const identity=s=>({device:String(s.dev),inode:String(s.ino),size:String(s.size)});
const sameIdentity=(a,b)=>a.dev===b.dev&&a.ino===b.ino&&a.uid===b.uid;
const sameSnapshot=(a,b)=>sameIdentity(a,b)&&a.mode===b.mode&&a.nlink===b.nlink&&a.size===b.size&&a.mtimeNs===b.mtimeNs&&a.ctimeNs===b.ctimeNs;
const equalData=(a,b)=>JSON.stringify(a)===JSON.stringify(b);
const equalSecret=(a,b)=>secret(a)&&secret(b)&&timingSafeEqual(Buffer.from(a),Buffer.from(b));
const sidecars=['axis.sqlite-wal','axis.sqlite-shm','axis.sqlite-journal','.host-lock.sqlite-journal','.host-lock.sqlite-wal','.host-lock.sqlite-shm'];
function privateRegular(file,rootDevice){
  const s=stat(file);
  check(s.isFile()&&!s.isSymbolicLink()&&s.nlink===1n&&s.uid===BigInt(process.getuid())&&
    (s.mode&0o777n)===0o600n&&s.dev===rootDevice,'workspace_v11_private_file_denied');return s;
}
function inspectRoot(root,lock){
  check(typeof process.getuid==='function'&&typeof root==='string'&&path.isAbsolute(root)&&
    fs.realpathSync.native(root)===root&&isCurrentRuntimeLock(lock,root),'workspace_v11_runtime_lock_denied');
  const r=stat(root);
  check(r.isDirectory()&&!r.isSymbolicLink()&&r.uid===BigInt(process.getuid())&&(r.mode&0o777n)===0o700n,'workspace_v11_private_root_denied');
  for(const name of sidecars){
    const file=path.join(root,name);
    try{const s=privateRegular(file,r.dev);check(s.size<=MAX_BACKUP_BYTES,'workspace_v11_private_file_denied');}catch(error){if(error?.code!=='ENOENT')throw error;}
  }
  return r;
}
function tokenAt(root,rootDevice,expected){
  check(secret(expected),'workspace_v11_owner_denied');
  const file=path.join(root,'admin-token'),before=privateRegular(file,rootDevice);
  check(before.size===43n||before.size===44n,'workspace_v11_owner_denied');
  const fd=fs.openSync(file,fs.constants.O_RDONLY|fs.constants.O_NOFOLLOW|fs.constants.O_NONBLOCK);
  try{
    const start=fs.fstatSync(fd,{bigint:true});check(sameSnapshot(before,start),'workspace_v11_private_file_changed');
    const bytes=Buffer.alloc(Number(start.size));let offset=0;
    while(offset<bytes.length){const n=fs.readSync(fd,bytes,offset,bytes.length-offset,offset);check(n>0);offset+=n;}
    const raw=bytes.toString('ascii'),token=raw.endsWith('\n')?raw.slice(0,-1):raw;
    check(fs.readSync(fd,Buffer.alloc(1),0,1,offset)===0&&Buffer.from(raw,'ascii').equals(bytes)&&equalSecret(token,expected)&&
      sameSnapshot(start,fs.fstatSync(fd,{bigint:true}))&&sameSnapshot(start,privateRegular(file,rootDevice)),'workspace_v11_owner_denied');
    return {stat:start,runtimeId:runtimeIdentity(token)};
  }finally{fs.closeSync(fd);}
}
function runtime(root,lock,ownerBearer,store=null){
  const r=inspectRoot(root,lock),dbPath=path.join(root,'axis.sqlite'),db=privateRegular(dbPath,r.dev),
    lockFile=privateRegular(path.join(root,'.host-lock.sqlite'),r.dev),token=tokenAt(root,r.dev,ownerBearer);
  check(db.size>=512n&&db.size<=MAX_BACKUP_BYTES,'workspace_v11_private_file_denied');
  if(store){
    check(store instanceof AxisStore&&store.remoteCredentialRenewalFixture===false&&store.inferencePublicationFixture===false&&
      store.db.location('main')===dbPath&&store.runtimeId===token.runtimeId&&hex(store.journalId),'workspace_v11_source_store_denied');
    try{store.admin(store.auth(ownerBearer));}catch{fail('workspace_v11_owner_denied');}
  }
  const again=inspectRoot(root,lock);
  check(sameIdentity(r,again)&&sameIdentity(db,privateRegular(dbPath,r.dev))&&
    sameIdentity(token.stat,privateRegular(path.join(root,'admin-token'),r.dev))&&
    sameIdentity(lockFile,privateRegular(path.join(root,'.host-lock.sqlite'),r.dev)),'workspace_v11_runtime_changed');
  return {r,dbPath,runtimeId:token.runtimeId,witness:Object.freeze({rootDevice:String(r.dev),rootInode:String(r.ino),
    dbDevice:String(db.dev),dbInode:String(db.ino),tokenDevice:String(token.stat.dev),tokenInode:String(token.stat.ino),
    lockDevice:String(lockFile.dev),lockInode:String(lockFile.ino),ownerUid:String(r.uid),rootPathDigest:hash(root)})};
}
function ensureRuntime(lease,ownerBearer){
  const value=runtime(lease.root,lease.lock,ownerBearer,lease.store);
  check(equalData(value.witness,lease.witness)&&value.runtimeId===lease.runtimeId&&lease.store.journalId===lease.journalId,
    'workspace_v11_runtime_changed');
  return value;
}
function assertNoSidecars(file){
  for(const suffix of ['-wal','-shm','-journal']){
    try{stat(file+suffix);fail('workspace_v11_backup_sidecar_denied');}catch(e){if(e?.code!=='ENOENT')throw e;}
  }
}
function verifiedFileSha(file,rootDevice,{synchronize=false}={}){
  const before=privateRegular(file,rootDevice);
  check(before.size>=512n&&before.size<=MAX_BACKUP_BYTES,'workspace_v11_backup_denied');
  const fd=fs.openSync(file,(synchronize?fs.constants.O_RDWR:fs.constants.O_RDONLY)|fs.constants.O_NOFOLLOW|fs.constants.O_NONBLOCK);
  try{
    check(sameSnapshot(before,fs.fstatSync(fd,{bigint:true})),'workspace_v11_private_file_changed');
    if(synchronize)fs.fsyncSync(fd);
    const sha=createHash('sha256'),buffer=Buffer.alloc(65536);let offset=0;
    for(;;){const n=fs.readSync(fd,buffer,0,buffer.length,offset);if(!n)break;offset+=n;sha.update(buffer.subarray(0,n));}
    check(BigInt(offset)===before.size&&sameSnapshot(before,fs.fstatSync(fd,{bigint:true}))&&
      sameSnapshot(before,privateRegular(file,rootDevice)),'workspace_v11_private_file_changed');
    return {sha:sha.digest('hex'),identity:identity(before),stat:before};
  }finally{fs.closeSync(fd);}
}
function readonly(file,fn,{immutable=false}={}){
  let db;
  try{
    db=new DatabaseSync(immutable?pathToFileURL(file).href+'?mode=ro&immutable=1':file,{readOnly:true});
    db.exec('PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; PRAGMA foreign_keys=ON;');
    check(db.prepare('PRAGMA query_only').get().query_only===1&&db.prepare('PRAGMA foreign_keys').get().foreign_keys===1,
      'workspace_v11_readonly_denied');
    // One SQLite read transaction protects the complete ordered snapshot.
    db.exec('BEGIN');
    try{const result=fn(db);db.exec('COMMIT');return result;}
    catch(error){try{db.exec('ROLLBACK');}catch{}throw error;}
  }finally{db?.close();}
}
function fsyncRoot(root,r){
  const fd=fs.openSync(root,fs.constants.O_RDONLY|fs.constants.O_DIRECTORY|fs.constants.O_NOFOLLOW);
  try{check(sameIdentity(r,fs.fstatSync(fd,{bigint:true})),'workspace_v11_runtime_changed');fs.fsyncSync(fd);}
  finally{fs.closeSync(fd);}
}
function backupEvidence(root,r,name,journalId,expected=null,{synchronize=false}={}){
  check(/^axis\.pre-workspace-v11-[0-9a-f]{32}\.sqlite$/.exec(name)?.[0]===name,'workspace_v11_backup_denied');
  const file=path.join(root,name);
  assertNoSidecars(file);
  const first=verifiedFileSha(file,r.dev,{synchronize});
  if(synchronize)fsyncRoot(root,r);
  if(expected)check(first.sha===expected.backupSha256&&equalData(first.identity,expected.backupIdentity),'workspace_v11_backup_changed');
  const evidence=readonly(file,db=>validateOrdinaryWorkspaceMigrationSource(db,journalId),{immutable:true});
  assertNoSidecars(file);
  const after=verifiedFileSha(file,r.dev);
  check(first.sha===after.sha&&sameSnapshot(first.stat,after.stat),'workspace_v11_backup_changed');
  if(expected)check(evidence.version===expected.sourceVersion&&evidence.schema.sha===expected.sourceSchemaDigest&&
    evidence.data.sha===expected.sourceDataDigest,'workspace_v11_backup_changed');
  return {sha:first.sha,identity:first.identity,evidence};
}
function source(lease,ownerBearer){
  ensureRuntime(lease,ownerBearer);
  return validateOrdinaryWorkspaceMigrationSource(lease.store.db,lease.journalId);
}
function confirmPlan(plan,input){
  return exact(input,['confirm','migrationId','sourceVersion','targetVersion','runtimeId','journalId','sourceSchemaDigest','sourceDataDigest','backupSha256'])&&
    input.confirm===true&&Object.keys(input).filter(k=>k!=='confirm').every(k=>input[k]===plan[k]);
}

// Phase 1: explicit owner requests a private backup and exact proposed source
// migration; never writes the source schema or grants. A real owner proof UI
// is not currently registered. Backup verification is not a callback promise.
export function prepareWorkspaceMigrationV11(input){
  try{
    check(exact(input,['store','runtimeDir','lock','ownerBearer','confirm'])&&input.confirm===true);
    const {store,runtimeDir:root,lock,ownerBearer}=input,r=runtime(root,lock,ownerBearer,store);
    check(!store.db.isTransaction,'workspace_v11_transaction_required');
    const lease={root,lock,store,witness:r.witness,runtimeId:r.runtimeId,journalId:store.journalId};
    const before=store.transaction(()=>source(lease,ownerBearer)),preparedAt=store.clock();
    check(safeTime(preparedAt)&&preparedAt>=before.minimumClock,'workspace_v11_clock_denied');
    const migrationId=randomBytes(16).toString('hex'),backupName='axis.pre-workspace-v11-'+migrationId+'.sqlite',file=path.join(root,backupName);
    const fd=fs.openSync(file,fs.constants.O_CREAT|fs.constants.O_EXCL|fs.constants.O_WRONLY|fs.constants.O_NOFOLLOW,0o600);
    let blank;try{blank=fs.fstatSync(fd,{bigint:true});}finally{fs.closeSync(fd);}
    check(blank.size===0n&&sameIdentity(blank,privateRegular(file,r.r.dev)),'workspace_v11_backup_denied');
    // VACUUM INTO is outside an SQLite transaction, but the same managed
    // runtime lock remains held. Verify both resulting snapshot AND source
    // rows against the before-evidence, not just a successful return code.
    ensureRuntime(lease,ownerBearer);
    store.db.prepare('VACUUM INTO ?').run(file);
    check(sameIdentity(blank,privateRegular(file,r.r.dev)),'workspace_v11_backup_changed');
    const backup=backupEvidence(root,r.r,backupName,lease.journalId,null,{synchronize:true});
    const after=store.transaction(()=>source(lease,ownerBearer));
    check(before.version===after.version&&before.schema.sha===after.schema.sha&&before.data.sha===after.data.sha&&
      before.version===backup.evidence.version&&before.schema.sha===backup.evidence.schema.sha&&before.data.sha===backup.evidence.data.sha,
      'workspace_v11_source_changed');
    const plan=Object.freeze({migrationId,sourceVersion:before.version,targetVersion:WORKSPACE_V11,runtimeId:lease.runtimeId,journalId:lease.journalId,
      sourceSchemaDigest:before.schema.sha,sourceDataDigest:before.data.sha,backupSha256:backup.sha,backupName,
      preparedAt,expiresAt:preparedAt+TTL,productionAllowed:false});
    PLANS.set(plan,{...lease,before,backupIdentity:Object.freeze(backup.identity)});
    return plan;
  }catch(error){redact(error);}
}

// Phase 2: one distinct exact owner confirmation of that specific verified
// backup. It cannot be replayed, reconstructed or applied after source drift.
export function applyWorkspaceMigrationV11(input){
  let committed=false,attempted=false,activeLease=null;
  try{
    check(exact(input,['plan','ownerBearer','confirmation']));
    const {plan,ownerBearer,confirmation}=input,lease=PLANS.get(plan);
    if(lease)PLANS.delete(plan); // any attempted apply consumes this private plan
    check(lease&&confirmPlan(plan,confirmation),'workspace_v11_confirmation_denied');
    activeLease=lease;
    const r=ensureRuntime(lease,ownerBearer),store=lease.store;
    check(!store.db.isTransaction,'workspace_v11_transaction_required');
    const expected={...plan,backupIdentity:lease.backupIdentity};
    backupEvidence(lease.root,r.r,plan.backupName,lease.journalId,expected);
    attempted=true;
    const result=store.transaction(()=>{
      const at=store.clock();check(safeTime(at)&&at>=plan.preparedAt&&at<plan.expiresAt,'workspace_v11_plan_expired');
      const before=source(lease,ownerBearer);
      check(before.version===plan.sourceVersion&&before.schema.sha===plan.sourceSchemaDigest&&before.data.sha===plan.sourceDataDigest,
        'workspace_v11_source_changed');
      const inside=ensureRuntime(lease,ownerBearer);
      backupEvidence(lease.root,inside.r,plan.backupName,lease.journalId,expected);
      const marker=makeWorkspaceV11Marker({migrationId:plan.migrationId,sourceVersion:plan.sourceVersion,targetVersion:WORKSPACE_V11,
        runtimeId:plan.runtimeId,journalId:plan.journalId,sourceSchemaDigest:plan.sourceSchemaDigest,sourceDataDigest:plan.sourceDataDigest,
        backupSha256:plan.backupSha256,backupName:plan.backupName,backupIdentity:lease.backupIdentity,runtimeWitness:lease.witness,
        preparedAt:plan.preparedAt,migratedAt:at});
      const migrated=installWorkspaceSchema11InTransaction(store.db,marker,before);
      ensureRuntime(lease,ownerBearer); // runtime lock and exact DB/token still current
      backupEvidence(lease.root,inside.r,plan.backupName,lease.journalId,expected);
      return migrated;
    });
    committed=true;
    const after=ensureRuntime(lease,ownerBearer);
    backupEvidence(lease.root,after.r,plan.backupName,lease.journalId,expected);
    const checked=validateWorkspaceSchema11(store.db,plan.journalId,plan.runtimeId);
    check(checked.marker.migrationId===result.marker.migrationId,'workspace_v11_commit_unconfirmed');
    // Never leave a legacy live AxisStore usable against a newly upgraded
    // database. Keep the caller's actual runtime lock, retire the store, and
    // verify the persisted source via the independent read-only entry.
    store.close();
    check(store.db.isOpen===false,'workspace_v11_commit_unconfirmed');
    const reopened=verifyMigratedWorkspaceV11({runtimeDir:lease.root,lock:lease.lock,ownerBearer,expectedJournalId:lease.journalId});
    check(reopened.migrationId===plan.migrationId&&reopened.backupSha256===plan.backupSha256,'workspace_v11_commit_unconfirmed');
    return Object.freeze({state:'schema11_migrated_source_only',schemaVersion:WORKSPACE_V11,migrationId:plan.migrationId,
      runtimeId:plan.runtimeId,journalId:plan.journalId,backupSha256:plan.backupSha256,
      productionAllowed:false,listenerAllowed:false,writeAllowed:false});
  }catch(error){
    // COMMIT can be unconfirmed even when the transaction helper throws.
    // Retire a store with an unreadable/open transaction or non-original
    // version; never attempt automatic old-backup restoration.
    let uncertain=committed;
    if(attempted&&activeLease&&!uncertain){
      try{const d=activeLease.store.db;uncertain=!d.isOpen||d.isTransaction||
        d.prepare('PRAGMA user_version').get().user_version!==activeLease.before.version;}
      catch{uncertain=true;}
    }
    if(uncertain){
      try{if(activeLease?.store.db.isOpen)activeLease.store.close();}catch{}
      fail('workspace_v11_commit_unconfirmed');
    }
    redact(error);
  }
}

// Independent process can acquire the actual runtime lock and verify the
// prepared ordinary journal read-only, using the current owner token and
// expected journal. No AxisStore v11 reopen, automatic restoration, write
// listener or native/signed authorization is implied by this evidence.
export function verifyMigratedWorkspaceV11(input){
  try{
    check(exact(input,['runtimeDir','lock','ownerBearer','expectedJournalId'])&&hex(input.expectedJournalId));
    const {runtimeDir:root,lock,ownerBearer,expectedJournalId}=input,r=runtime(root,lock,ownerBearer);
    const evidence=readonly(r.dbPath,db=>validateWorkspaceSchema11(db,expectedJournalId,r.runtimeId));
    check(equalData(evidence.marker.runtimeWitness,r.witness),'workspace_v11_runtime_changed');
    backupEvidence(root,r.r,evidence.marker.backupName,expectedJournalId,evidence.marker);
    const after=runtime(root,lock,ownerBearer);
    check(equalData(after.witness,r.witness)&&after.runtimeId===r.runtimeId,'workspace_v11_runtime_changed');
    return Object.freeze({state:'schema11_verified_readonly_source_only',schemaVersion:WORKSPACE_V11,migrationId:evidence.marker.migrationId,
      runtimeId:r.runtimeId,journalId:expectedJournalId,sourceVersion:evidence.marker.sourceVersion,backupSha256:evidence.marker.backupSha256,
      productionAllowed:false,listenerAllowed:false,writeAllowed:false});
  }catch(error){redact(error);}
}
