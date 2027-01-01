// Explicit source-only schema migration contract. Actual product entry is
// hard-denied: Node SQLite does not prove its actual open main-file FD. Only
// this module's self-created disposable ordinary journal can exercise the
// owner/backup/transaction mechanics. No CLI/listener/ordinary v11 open.
import fs from 'node:fs';
import path from 'node:path';
import {tmpdir} from 'node:os';
import { pathToFileURL } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { createHash,randomBytes,timingSafeEqual } from 'node:crypto';
import { AxisStore } from './store.mjs';
import { acquireRuntimeLock,isCurrentRuntimeLock,runtimeIdentity } from './lifecycle.mjs';
import { WORKSPACE_V11,makeWorkspaceV11Marker,validateOrdinaryWorkspaceMigrationSource,
  validateWorkspaceSchema11,verifyWorkspaceSchema11Unwritten,installWorkspaceSchema11InTransaction } from './remote_workspace_schema_v11.mjs';

const PLANS=new WeakMap(),TEST_SCOPES=new WeakMap(),TTL=5*60_000,MONOTONIC_TTL=BigInt(TTL)*1_000_000n,MAX_BACKUP_BYTES=8n*1024n*1024n*1024n;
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

// Node DatabaseSync exposes a pathname, not the SQLite main-file FD.
// Pre/post lstat, location('main'), OS FD scans or a caller's lock cannot
// attest which inode the same SQLite connection actually owns. Production
// cannot enter these operations until a signed native authority controls the
// exact main-file/VFS witness, quiescence and irrevocable host retirement.
export function prepareWorkspaceMigrationV11(){fail('workspace_v11_native_db_identity_unavailable');}
export function applyWorkspaceMigrationV11(){fail('workspace_v11_native_db_identity_unavailable');}
export function verifyMigratedWorkspaceV11(){fail('workspace_v11_native_db_identity_unavailable');}
function testState(scope,requireSource=false){
  const state=TEST_SCOPES.get(scope);
  check(state&&!state.closed&&!state.poisoned&&(!requireSource||(!state.retired&&state.store?.db.isOpen)),
    'workspace_v11_source_test_scope_denied');
  return state;
}
// Phase 1: explicit owner requests a private backup and exact proposed source
// migration; never writes the source schema or grants. A real owner proof UI
// is not currently registered. Backup verification is not a callback promise.
function prepareSourceMigration(scope,input){
  try{
    const state=testState(scope,true);
    check(exact(input,['store','runtimeDir','lock','ownerBearer','confirm'])&&input.confirm===true);
    const {store,runtimeDir:root,lock,ownerBearer}=input;
    check(store===state.store&&root===state.root&&lock===state.lock,'workspace_v11_source_test_scope_denied');
    const r=runtime(root,lock,ownerBearer,store);
    check(equalData(r.witness,state.witness)&&r.runtimeId===state.runtimeId&&store.journalId===state.journalId,'workspace_v11_runtime_changed');
    check(!store.db.isTransaction,'workspace_v11_transaction_required');
    const lease={root,lock,store,witness:r.witness,runtimeId:r.runtimeId,journalId:store.journalId};
    const before=store.transaction(()=>source(lease,ownerBearer)),preparedAt=store.clock(),monotonicPreparedAt=process.hrtime.bigint();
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
    PLANS.set(plan,{...lease,before,scope,monotonicPreparedAt,monotonicDeadline:monotonicPreparedAt+MONOTONIC_TTL,backupIdentity:Object.freeze(backup.identity)});
    return plan;
  }catch(error){redact(error);}
}

// Phase 2: one distinct exact owner confirmation of that specific verified
// backup. It cannot be replayed, reconstructed or applied after source drift.
function applySourceMigration(scope,input){
  let committed=false,attempted=false,activeLease=null,state=null;
  try{
    state=testState(scope,true);
    check(exact(input,['plan','ownerBearer','confirmation']));
    const {plan,ownerBearer,confirmation}=input,lease=PLANS.get(plan);
    if(lease?.scope===scope)PLANS.delete(plan); // attempted apply consumes this test scope's private plan
    check(lease&&lease.scope===scope&&confirmPlan(plan,confirmation),'workspace_v11_confirmation_denied');
    activeLease=lease;
    const r=ensureRuntime(lease,ownerBearer),store=lease.store;
    check(!store.db.isTransaction,'workspace_v11_transaction_required');
    const expected={...plan,backupIdentity:lease.backupIdentity};
    backupEvidence(lease.root,r.r,plan.backupName,lease.journalId,expected);
    attempted=true;
    const result=store.transaction(()=>{
      const at=store.clock(),elapsedNow=process.hrtime.bigint();check(safeTime(at)&&at>=plan.preparedAt&&at<plan.expiresAt&&elapsedNow>=lease.monotonicPreparedAt&&elapsedNow<lease.monotonicDeadline,'workspace_v11_plan_expired');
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
      // The transaction helper's next step is COMMIT. Source test methods
      // cannot reopen or reuse this state after this irreversible boundary.
      state.retired=true;
      return migrated;
    });
    committed=true;
    const after=ensureRuntime(lease,ownerBearer);
    backupEvidence(lease.root,after.r,plan.backupName,lease.journalId,expected);
    const checked=verifyWorkspaceSchema11Unwritten(store.db,plan.journalId,plan.runtimeId);
    check(checked.marker.migrationId===result.marker.migrationId,'workspace_v11_commit_unconfirmed');
    // Never leave a legacy live AxisStore usable against a newly upgraded
    // database. Keep the caller's actual runtime lock, retire the store, and
    // verify the persisted source via the independent read-only entry.
    store.close();
    check(store.db.isOpen===false,'workspace_v11_commit_unconfirmed');
    const reopened=verifySourceMigrated(scope,{runtimeDir:lease.root,lock:lease.lock,ownerBearer,expectedJournalId:lease.journalId});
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
    if(uncertain||state?.retired){
      if(state)state.retired=true;
      try{if(activeLease?.store.db.isOpen)activeLease.store.close();}catch{if(state)state.poisoned=true;}
      try{if(activeLease?.store.db.isOpen&&state)state.poisoned=true;}catch{if(state)state.poisoned=true;}
      // A poisoned test scope never releases the runtime lock or allows any
      // other operation in this process. The test supervisor must stop it.
      if(state?.poisoned)fail('workspace_v11_source_retired_requires_process_exit');
      fail('workspace_v11_commit_unconfirmed');
    }
    redact(error);
  }
}

// Independent process can acquire the actual runtime lock and verify the
// prepared ordinary journal read-only, using the current owner token and
// expected journal. No AxisStore v11 reopen, automatic restoration, write
// listener or native/signed authorization is implied by this evidence.
function verifySourceMigrated(scope,input){
  try{
    const state=testState(scope);
    check(exact(input,['runtimeDir','lock','ownerBearer','expectedJournalId'])&&hex(input.expectedJournalId));
    const {runtimeDir:root,lock,ownerBearer,expectedJournalId}=input;
    check(root===state.root&&lock===state.lock&&expectedJournalId===state.journalId,'workspace_v11_source_test_scope_denied');
    const r=runtime(root,lock,ownerBearer);
    check(equalData(state.witness,r.witness)&&r.runtimeId===state.runtimeId,'workspace_v11_runtime_changed');
    const evidence=readonly(r.dbPath,db=>verifyWorkspaceSchema11Unwritten(db,expectedJournalId,r.runtimeId));
    check(equalData(state.witness,r.witness)&&equalData(evidence.marker.runtimeWitness,r.witness)&&r.runtimeId===state.runtimeId,'workspace_v11_runtime_changed');
    backupEvidence(root,r.r,evidence.marker.backupName,expectedJournalId,evidence.marker);
    const after=runtime(root,lock,ownerBearer);
    check(equalData(after.witness,r.witness)&&after.runtimeId===r.runtimeId,'workspace_v11_runtime_changed');
    return Object.freeze({state:'schema11_verified_readonly_source_only',schemaVersion:WORKSPACE_V11,migrationId:evidence.marker.migrationId,
      runtimeId:r.runtimeId,journalId:expectedJournalId,sourceVersion:evidence.marker.sourceVersion,backupSha256:evidence.marker.backupSha256,
      productionAllowed:false,listenerAllowed:false,writeAllowed:false});
  }catch(error){redact(error);}
}

// Source-test authority only. Neither mode accepts a user-supplied runtime
// path, arbitrary AxisStore, production admission flag or native proof. A
// disposable ordinary store is self-created in the local temporary directory;
// the private descriptor permits an independent test process to resume ONLY
// this source-test instance after acquiring its real OS lock. This is not a
// native SQLite FD witness and cannot authorize product operations.
const TEST_FORMAT='axis-v11-source-test-only-v1',TEST_MARK='.source-test-owner-v1.json';
const TEST_DESCRIPTOR_KEYS=['format','outer','nonce','runtimeId','journalId','witness','markerIdentity'];
const TEST_DESCRIPTOR_BASE=TEST_DESCRIPTOR_KEYS.filter(k=>k!=='markerIdentity');
function testDescriptorBytes(d){
  // The random test resume capability is given privately to the test parent,
  // not written into the marker. Its hash is not a native attestation.
  return Buffer.from(JSON.stringify(Object.fromEntries(TEST_DESCRIPTOR_BASE.map(k=>k==='nonce'?['nonceHash',hash(d.nonce)]:[k,d[k]])))+'\n','utf8');
}
function testOuter(dir){
  const base=fs.realpathSync.native(tmpdir());
  check(typeof dir==='string'&&path.dirname(dir)===base&&/^axis-v11-source-qa-[A-Za-z0-9]{6}$/.exec(path.basename(dir))?.[0]===path.basename(dir)&&
    fs.realpathSync.native(dir)===dir,'workspace_v11_source_test_scope_denied');
  const s=stat(dir);check(s.isDirectory()&&!s.isSymbolicLink()&&s.uid===BigInt(process.getuid())&&(s.mode&0o777n)===0o700n,
    'workspace_v11_source_test_scope_denied');return s;
}
function testMarkerRead(outer,descriptor){
  const parent=testOuter(outer),file=path.join(outer,TEST_MARK),before=privateRegular(file,parent.dev);
  check(before.size>0n&&before.size<=4096n&&equalData(identity(before),descriptor.markerIdentity),'workspace_v11_source_test_scope_denied');
  const fd=fs.openSync(file,fs.constants.O_RDONLY|fs.constants.O_NOFOLLOW|fs.constants.O_NONBLOCK);
  try{
    const start=fs.fstatSync(fd,{bigint:true});check(sameSnapshot(before,start),'workspace_v11_source_test_scope_denied');
    const bytes=fs.readFileSync(fd);
    check(bytes.equals(testDescriptorBytes(descriptor))&&sameSnapshot(start,fs.fstatSync(fd,{bigint:true}))&&
      sameSnapshot(start,privateRegular(file,parent.dev)),'workspace_v11_source_test_scope_denied');
  }finally{fs.closeSync(fd);}
}
function testFacade(state){
  const scope=Object.freeze({}),base={store:state.store,runtimeDir:state.root,lock:state.lock,ownerBearer:state.admin,confirm:true};
  TEST_SCOPES.set(scope,state);
  return Object.freeze({
    root:state.root,outer:state.outer,ownerBearer:state.admin,descriptor:state.descriptor,
    get store(){return testState(scope,true).store;},
    get lock(){return testState(scope).lock;},
    prepare(overrides={}){return prepareSourceMigration(scope,{...base,...overrides});},
    apply(plan,confirmation,overrides={}){return applySourceMigration(scope,{plan,confirmation,ownerBearer:state.admin,...overrides});},
    verify(overrides={}){return verifySourceMigrated(scope,{runtimeDir:state.root,lock:state.lock,ownerBearer:state.admin,expectedJournalId:state.journalId,...overrides});},
    close(){
      if(state.closed)return;
      if(state.poisoned)fail('workspace_v11_source_retired_requires_process_exit');
      try{if(state.store?.db.isOpen)state.store.close();}
      catch{state.poisoned=true;state.retired=true;fail('workspace_v11_source_retired_requires_process_exit');}
      if(state.store?.db.isOpen){state.poisoned=true;state.retired=true;fail('workspace_v11_source_retired_requires_process_exit');}
      state.closed=true;state.lock.release();TEST_SCOPES.delete(scope);
    }
  });
}
function closeFailedTestSetup(store,lock){
  try{if(store?.db.isOpen)store.close();}
  catch{fail('workspace_v11_source_retired_requires_process_exit');}
  if(store?.db.isOpen)fail('workspace_v11_source_retired_requires_process_exit');
  lock?.release();
}
export function createWorkspaceMigrationV11SourceTest(options={}){
  let outer,createdOuterStat,lock,store;
  try{
    check(exact(options,[])||exact(options,['clock']),'workspace_v11_source_test_scope_denied');
    const clock=Object.hasOwn(options,'clock')?options.clock:Date.now;check(typeof clock==='function','workspace_v11_source_test_scope_denied');
    outer=fs.mkdtempSync(path.join(fs.realpathSync.native(tmpdir()),'axis-v11-source-qa-'));const parent=createdOuterStat=testOuter(outer);
    const root=path.join(outer,'runtime');fs.mkdirSync(root,{mode:0o700});
    const admin=randomBytes(32).toString('base64url'),dbPath=path.join(root,'axis.sqlite');
    fs.writeFileSync(path.join(root,'admin-token'),admin+'\n',{flag:'wx',mode:0o600});
    fs.closeSync(fs.openSync(dbPath,'wx',0o600));const dbBefore=stat(dbPath);
    lock=acquireRuntimeLock(root);
    store=new AxisStore(dbPath,admin,{clock}); // ordinary version 2; NO fixture flag
    check(sameIdentity(dbBefore,stat(dbPath)),'workspace_v11_source_test_scope_denied');
    const r=runtime(root,lock,admin,store),base={format:TEST_FORMAT,outer,nonce:randomBytes(32).toString('hex'),
      runtimeId:store.runtimeId,journalId:store.journalId,witness:r.witness};
    const marker=path.join(outer,TEST_MARK),fd=fs.openSync(marker,fs.constants.O_CREAT|fs.constants.O_EXCL|fs.constants.O_WRONLY|fs.constants.O_NOFOLLOW,0o600);
    try{fs.writeFileSync(fd,testDescriptorBytes(base));fs.fsyncSync(fd);}finally{fs.closeSync(fd);}
    fsyncRoot(outer,parent);
    const descriptor=Object.freeze({...base,markerIdentity:Object.freeze(identity(privateRegular(marker,parent.dev)))});
    testMarkerRead(outer,descriptor);
    return testFacade({root,outer,admin,store,lock,descriptor,runtimeId:store.runtimeId,journalId:store.journalId,witness:r.witness,
      retired:false,poisoned:false,closed:false});
  }catch(error){
    closeFailedTestSetup(store,lock);
    // Only our own just-created test root is eligible for cleanup, not a
    // caller-supplied path. A failed identity check leaves it untouched.
    if(outer&&createdOuterStat)try{if(sameIdentity(createdOuterStat,testOuter(outer)))fs.rmSync(outer,{recursive:true,force:true});}catch{}
    redact(error);
  }
}
export function resumeWorkspaceMigrationV11SourceTest(input){
  let lock,store;
  try{
    check(exact(input,['descriptor','ownerBearer','mode','clock'])&&['source','verify'].includes(input.mode)&&
      typeof input.clock==='function','workspace_v11_source_test_scope_denied');
    const d=input.descriptor;check(exact(d,TEST_DESCRIPTOR_KEYS)&&d.format===TEST_FORMAT&&hex(d.nonce)&&hex(d.runtimeId)&&hex(d.journalId),
      'workspace_v11_source_test_scope_denied');
    testMarkerRead(d.outer,d);
    // Clone the descriptor, then revalidate bytes after acquiring the new
    // actual lock. No product root or arbitrary path argument is accepted.
    const descriptor=Object.freeze(JSON.parse(JSON.stringify(d))),outer=descriptor.outer,root=path.join(outer,'runtime');
    lock=acquireRuntimeLock(root,{existingOnly:true});testMarkerRead(outer,descriptor);
    const r=runtime(root,lock,input.ownerBearer);
    check(equalData(r.witness,descriptor.witness)&&r.runtimeId===descriptor.runtimeId,'workspace_v11_source_test_scope_denied');
    if(input.mode==='source'){
      readonly(r.dbPath,db=>validateOrdinaryWorkspaceMigrationSource(db,descriptor.journalId));
      // Actual connection remains limited to this self-created source-test
      // DB, with the before/after path identity checked as a test precaution.
      store=new AxisStore(r.dbPath,input.ownerBearer,{clock:input.clock});
      const after=runtime(root,lock,input.ownerBearer,store);
      check(equalData(after.witness,descriptor.witness)&&store.journalId===descriptor.journalId,'workspace_v11_source_test_scope_denied');
    }
    return testFacade({root,outer,admin:input.ownerBearer,store,lock,descriptor,runtimeId:descriptor.runtimeId,journalId:descriptor.journalId,
      witness:r.witness,retired:input.mode==='verify',poisoned:false,closed:false});
  }catch(error){
    closeFailedTestSetup(store,lock);
    redact(error);
  }
}
