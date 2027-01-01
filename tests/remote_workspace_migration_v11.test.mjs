// Real ordinary v2/v3 file-backed SQLite, real current OS runtime lock, exact
// private backup and signed V2 enrollment. No fixture flag, network, product
// startup, device, real account or arbitrary user path.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {join,resolve} from 'node:path';
import {once} from 'node:events';
import {spawn} from 'node:child_process';
import {createHash,randomBytes,randomUUID,generateKeyPairSync,sign} from 'node:crypto';
import {DatabaseSync} from 'node:sqlite';
import {AxisStore} from '../services/host/store.mjs';
import {acquireRuntimeLock} from '../services/host/lifecycle.mjs';
import {migrateRemoteDeviceIdentityV2,createDurableRemoteDeviceIdentityRegistry,assertRemoteIdentitySchemaVersion} from '../services/host/remote_device_identity_registry.mjs';
import {enrollmentTranscript,installationFingerprint} from '../services/host/remote_device_identity_contract.mjs';
import {validateOrdinaryWorkspaceMigrationSource,validateWorkspaceSchema11,ordinaryWorkspaceDataEvidence} from '../services/host/remote_workspace_schema_v11.mjs';
import {prepareWorkspaceMigrationV11,applyWorkspaceMigrationV11,verifyMigratedWorkspaceV11,createWorkspaceMigrationV11SourceTest,resumeWorkspaceMigrationV11SourceTest} from '../services/host/remote_workspace_migration_v11.mjs';
import {REMOTE_WORKSPACE_GUARD_SCHEMA,REMOTE_WORKSPACE_PRODUCT_SCHEMA} from '../services/host/remote_workspace_guard_schema.mjs';
const SHA=b=>createHash('sha256').update(b).digest('hex');
const rejected=(fn,code)=>assert.throws(fn,e=>typeof e.code==='string'&&(code?e.code===code:e.code.startsWith('workspace_v11_')));
const backupFiles=root=>fs.readdirSync(root).filter(n=>n.startsWith('axis.pre-workspace-v11-'));
const table=(db,name)=>!!db.prepare('SELECT 1 AS n FROM sqlite_schema WHERE name=?').get(name);
const confirm=plan=>({confirm:true,...Object.fromEntries(['migrationId','sourceVersion','targetVersion','runtimeId','journalId','sourceSchemaDigest','sourceDataDigest','backupSha256'].map(k=>[k,plan[k]]))});
function fixture(t,{version=2}={}){
  let clock=1_800_000_000_000;
  const harness=createWorkspaceMigrationV11SourceTest({clock:()=>clock}),outer=harness.outer,root=harness.root,
    admin=harness.ownerBearer,dbPath=join(root,'axis.sqlite'),descriptor=harness.descriptor;
  // Cached DB reference exists only in this test for seeding/assertions. The
  // production entry cannot accept it, and the private facade retires it.
  let store=harness.store,lock=harness.lock;
  let journal=store.journalId,runtimeId=store.runtimeId;
  const owner=store.auth(admin),scope=Object.freeze({endpoint:'https://192.168.40.8:8789',tlsFingerprint:'a'.repeat(64),runtimeId,journalId:journal});
  const project=store.workbench.createProject(owner,{requestId:randomUUID(),name:'Synthetic project 😀'}).projectId;
  const session=store.workbench.createSession(owner,project,{requestId:randomUUID(),title:'Existing conversation'}).sessionId;
  const remote=store.issueRemoteDevice('Legacy remote',scope);
  store.workbench.send(store.auth(remote.token,{remoteScope:scope}),session,{requestId:randomUUID(),body:'Existing user text\n 中文 U+2028 \u2028'});
  let actor=null;
  if(version===3){
    migrateRemoteDeviceIdentityV2(store,{backupBeforeMigration(s){
      const dest=join(root,'v2-private-backup.sqlite');fs.closeSync(fs.openSync(dest,'wx',0o600));s.db.prepare('VACUUM INTO ?').run(dest);
      const fd=fs.openSync(dest,'r+');try{fs.fsyncSync(fd);}finally{fs.closeSync(fd);}return true;
    }});
    const r=createDurableRemoteDeviceIdentityRegistry(store),{privateKey,publicKey}=generateKeyPairSync('ec',{namedCurve:'prime256v1'}),jwk=publicKey.export({format:'jwk'});
    const pub=Buffer.concat([Buffer.from([4]),Buffer.from(jwk.x,'base64url'),Buffer.from(jwk.y,'base64url')]).toString('base64url'),name='Existing V2 phone';
    const enroll=target=>{
      const invitation=r.issue(admin,scope,{mode:target?'rotate':'enroll',target}),signature=sign('sha256',enrollmentTranscript(invitation,pub,name),{key:privateKey,dsaEncoding:'ieee-p1363'}).toString('base64url');
      return r.consume({invitation,publicKey:pub,name,signature},scope);
    };
    const first=enroll(null);clock+=5;actor=enroll(first.device.id);
    store.workbench.send(store.auth(actor.token,{remoteScope:scope}),session,{requestId:randomUUID(),body:'Existing protected actor receipt'});r.close();
  }
  function close(){harness.close();store=null;lock=null;}
  t.after(()=>{close();fs.rmSync(outer,{recursive:true,force:true});});
  return {root,outer,admin,dbPath,journal,runtimeId,project,session,actor,remote,scope,close,confirm,
    get store(){return store;},get lock(){return lock;},get now(){return clock;},advance(ms){clock+=ms;},
    prepare(overrides={}){return harness.prepare(overrides);},
    apply(plan,confirmation=confirm(plan),overrides={}){return harness.apply(plan,confirmation,overrides);},
    check(){return harness.verify();},
    childInput(mode,overrides={}){const input=join(outer,'child-'+randomUUID()+'.json');fs.writeFileSync(input,JSON.stringify({mode,descriptor,admin,journal,clock,...overrides}),{mode:0o600,flag:'wx'});return input;}
  };
}
async function child(file){
  const p=spawn(process.execPath,[resolve('tests/remote_workspace_migration_v11_worker.mjs'),file],{stdio:['ignore','pipe','pipe']});let out='';
  p.stdout.on('data',x=>out+=x);p.stderr.resume();
  const timer=setTimeout(()=>p.kill('SIGKILL'),15_000);
  try{const [code]=await once(p,'close');return {code,result:out?JSON.parse(out):null};}finally{clearTimeout(timer);}
}
for(const version of [2,3])test('ordinary schema '+version+' migrates atomically with exact original data/backup, no implied grants or ordinary reopen',async t=>{
  const f=fixture(t,{version}),sourceDb=f.store.db,before=validateOrdinaryWorkspaceMigrationSource(sourceDb,f.journal);
  const plan=f.prepare();
  assert.equal(plan.sourceVersion,version);assert.equal(plan.targetVersion,11);assert.equal(plan.productionAllowed,false);
  assert.equal(plan.sourceDataDigest,before.data.sha);assert.deepEqual(validateOrdinaryWorkspaceMigrationSource(sourceDb,f.journal),before);
  const backup=join(f.root,plan.backupName);assert.equal(SHA(fs.readFileSync(backup)),plan.backupSha256);assert.equal(fs.statSync(backup).mode&0o777,0o600);
  const backupDb=new DatabaseSync(backup,{readOnly:true});
  assert.deepEqual(validateOrdinaryWorkspaceMigrationSource(backupDb,f.journal),before);backupDb.close();
  const migrated=f.apply(plan);
  assert.equal(migrated.schemaVersion,11);assert.equal(migrated.productionAllowed,false);assert.equal(migrated.writeAllowed,false);
  assert.equal(sourceDb.isOpen,false);
  assert.throws(()=>f.store.workbench.send({id:'host-admin',role:'admin'},f.session,{requestId:randomUUID(),body:'Closed source must not write'}));
  const db=new DatabaseSync(f.dbPath,{readOnly:true});
  const result=validateWorkspaceSchema11(db,f.journal,f.runtimeId);
  assert.deepEqual(ordinaryWorkspaceDataEvidence(db,version,{afterMigration:true}),before.data);
  assert.equal(result.marker.backupSha256,plan.backupSha256);assert.equal(result.marker.sourceVersion,version);
  assert.equal(result.clock,f.now);
  assert.equal(db.prepare("SELECT value FROM axis_metadata WHERE key='remote_credential_renewal_fixture_v1'").get(),undefined);
  assert.equal(db.prepare('SELECT value FROM axis_metadata WHERE key=?').get(REMOTE_WORKSPACE_GUARD_SCHEMA.marker),undefined);
  for(const n of ['grant','burn','receipt'])assert.equal(db.prepare('SELECT count(*) AS n FROM '+REMOTE_WORKSPACE_GUARD_SCHEMA[n]).get().n,0);
  if(version===3)assert.equal(db.prepare('SELECT generation FROM axis_remote_device_identity_v2 WHERE actor_id=?').get(f.actor.device.id).generation,2);
  else assert.equal(db.prepare('SELECT count(*) AS n FROM axis_remote_device_identity_v2').get().n,0);
  assert.throws(()=>assertRemoteIdentitySchemaVersion(db),/workspace_product_schema_not_admitted/);db.close();
  rejected(()=>f.apply(plan),'workspace_v11_source_test_scope_denied');
  assert.equal(f.check().state,'schema11_verified_readonly_source_only');
  const childFile=f.childInput('verify');f.close();
  // Existing ordinary host refuses before exposing any operation. Verify
  // independently under a newly acquired real runtime lock after this refusal.
  assert.throws(()=>new AxisStore(f.dbPath,f.admin),/Unsupported database version/);
  const dbSha=SHA(fs.readFileSync(f.dbPath));
  const observed=await child(childFile);
  assert.equal(observed.code,0);assert.equal(observed.result.state,'schema11_verified_readonly_source_only');
  assert.equal(observed.result.migrationId,plan.migrationId);assert.equal(observed.result.backupSha256,plan.backupSha256);
  assert.equal(observed.result.productionAllowed,false);assert.equal(SHA(fs.readFileSync(f.dbPath)),dbSha);
});
test('wrong owner, no actual lock, forged plan, mismatched confirmation and expiration are denied before any source change',t=>{
  const f=fixture(t),orig=validateOrdinaryWorkspaceMigrationSource(f.store.db,f.journal);
  for(const action of [
    ()=>prepareWorkspaceMigrationV11({store:f.store,runtimeDir:f.root,lock:f.lock,ownerBearer:f.admin,confirm:true}),
    ()=>applyWorkspaceMigrationV11({plan:null,ownerBearer:f.admin,confirmation:{confirm:true}}),
    ()=>verifyMigratedWorkspaceV11({runtimeDir:f.root,lock:f.lock,ownerBearer:f.admin,expectedJournalId:f.journal})])
    rejected(action,'workspace_v11_native_db_identity_unavailable');
  rejected(()=>createWorkspaceMigrationV11SourceTest({runtimeDir:f.root}),'workspace_v11_source_test_scope_denied');
  const descriptor=JSON.parse(fs.readFileSync(f.childInput('verify'),'utf8')).descriptor;
  rejected(()=>resumeWorkspaceMigrationV11SourceTest({descriptor:{...descriptor,nonce:'0'.repeat(64)},
    ownerBearer:f.admin,mode:'verify',clock:()=>f.now}),'workspace_v11_source_test_scope_denied');
  rejected(()=>resumeWorkspaceMigrationV11SourceTest({descriptor:{...descriptor,outer:f.root},
    ownerBearer:f.admin,mode:'verify',clock:()=>f.now}),'workspace_v11_source_test_scope_denied');
  rejected(()=>f.prepare({ownerBearer:randomBytes(32).toString('base64url')}));
  rejected(()=>f.prepare({lock:{}}));rejected(()=>f.prepare({confirm:false}));
  assert.equal(backupFiles(f.root).length,0);
  const p=f.prepare();rejected(()=>f.apply({...p}));rejected(()=>f.apply(p,{...confirm(p),backupSha256:'f'.repeat(64)}));
  rejected(()=>f.apply(p));
  const q=f.prepare();f.advance(300_001);rejected(()=>f.apply(q),'workspace_v11_plan_expired');
  const monotonicPlan=f.prepare(),originalHrtime=process.hrtime.bigint,afterDeadline=originalHrtime()+301_000_000_000n;
  try{process.hrtime.bigint=()=>afterDeadline;rejected(()=>f.apply(monotonicPlan),'workspace_v11_plan_expired');}
  finally{process.hrtime.bigint=originalHrtime;}
  assert.deepEqual(validateOrdinaryWorkspaceMigrationSource(f.store.db,f.journal),orig);
});
test('backup replacement/tamper and ordinary source drift require a fresh explicit plan, never automatic rollback',t=>{
  const f=fixture(t),before=validateOrdinaryWorkspaceMigrationSource(f.store.db,f.journal);
  const p=f.prepare();fs.appendFileSync(join(f.root,p.backupName),Buffer.from([1]));
  rejected(()=>f.apply(p),'workspace_v11_backup_changed');
  assert.deepEqual(validateOrdinaryWorkspaceMigrationSource(f.store.db,f.journal),before);
  const q=f.prepare();
  f.store.workbench.send(f.store.auth(f.admin),f.session,{requestId:randomUUID(),body:'New write after backup'});
  rejected(()=>f.apply(q),'workspace_v11_source_changed');
  assert.equal(f.store.db.prepare('PRAGMA user_version').get().user_version,2);
  assert.equal(table(f.store.db,REMOTE_WORKSPACE_GUARD_SCHEMA.burn),false);
  const r=f.prepare(),file=join(f.root,r.backupName),moved=file+'.saved';
  fs.renameSync(file,moved);fs.symlinkSync(moved,file);
  rejected(()=>f.apply(r));
  assert.equal(f.store.db.prepare('PRAGMA user_version').get().user_version,2);
});
test('ordinary unreviewed/fixture/partially marked schema and metadata are denied before backup, transaction DDL failure rolls back',t=>{
  const f=fixture(t),db=f.store.db,before=validateOrdinaryWorkspaceMigrationSource(db,f.journal);
  for(const version of [4,10,99]){
    db.exec('PRAGMA user_version='+version);rejected(()=>f.prepare(),'workspace_v11_source_version_denied');db.exec('PRAGMA user_version=2');
  }
  db.prepare('INSERT INTO axis_metadata(key,value) VALUES(?,?)').run('inference_publication_fixture_v1',f.journal);
  rejected(()=>f.prepare(),'workspace_v11_metadata_denied');db.prepare("DELETE FROM axis_metadata WHERE key='inference_publication_fixture_v1'").run();
  db.prepare('INSERT INTO axis_metadata(key,value) VALUES(?,?)').run(REMOTE_WORKSPACE_PRODUCT_SCHEMA.marker,'partial');
  rejected(()=>f.prepare());db.prepare('DELETE FROM axis_metadata WHERE key=?').run(REMOTE_WORKSPACE_PRODUCT_SCHEMA.marker);
  assert.equal(backupFiles(f.root).length,0);
  const p=f.prepare(),exec=db.exec.bind(db);
  // Real transactional DDL first executes; fail before user_version update.
  db.exec=sql=>{if(sql==='PRAGMA user_version=11')throw Error('injected failure before schema version commit');return exec(sql);};
  try{rejected(()=>f.apply(p),'workspace_v11_migration_unavailable');}finally{db.exec=exec;}
  assert.deepEqual(validateOrdinaryWorkspaceMigrationSource(db,f.journal),before);
  for(const n of ['grant','burn','receipt'])assert.equal(table(db,REMOTE_WORKSPACE_GUARD_SCHEMA[n]),false);
  assert.equal(backupFiles(f.root).length,1);
});
test('real child process exits after commit before SQLite close; new process verifies the actual committed WAL without restore',async t=>{
  const f=fixture(t,{version:3}),input=f.childInput('apply-crash');f.close();
  const crashed=await child(input);assert.equal(crashed.code,77);assert.equal(crashed.result.targetVersion,11);
  assert.ok(fs.statSync(f.dbPath+'-wal').size>0,'actual committed WAL remains after process death');
  const observed=await child(f.childInput('verify'));
  assert.equal(observed.code,0);assert.equal(observed.result.state,'schema11_verified_readonly_source_only');
  assert.equal(observed.result.migrationId,crashed.result.migrationId);assert.equal(observed.result.backupSha256,crashed.result.backupSha256);
});

test('post-COMMIT reporting failure retires source and preserves migrated journal; no auto restore',t=>{
  const f=fixture(t),db=f.store.db,plan=f.prepare(),exec=db.exec.bind(db);
  db.exec=sql=>{
    const result=exec(sql);
    if(sql==='COMMIT'&&db.prepare('PRAGMA user_version').get().user_version===11)throw Error('lost commit acknowledgement');
    return result;
  };
  rejected(()=>f.apply(plan),'workspace_v11_commit_unconfirmed');
  assert.equal(db.isOpen,false);
  const verified=f.check();assert.equal(verified.schemaVersion,11);assert.equal(verified.migrationId,plan.migrationId);
  assert.equal(backupFiles(f.root).length,1);
});

test('replaced runtime DB inode and missing/tampered backup deny read-only verification, preserve v11',t=>{
  const f=fixture(t),plan=f.prepare();f.apply(plan);
  const backup=join(f.root,plan.backupName);
  fs.renameSync(backup,backup+'.held');rejected(()=>f.check());fs.renameSync(backup+'.held',backup);
  fs.appendFileSync(backup,Buffer.from([0]));
  rejected(()=>f.check(),'workspace_v11_backup_changed');
  // Restoring an exact test backup byte is test setup only; the migration
  // exposes no restoration API. Next verify the live DB cannot be substituted.
  fs.truncateSync(backup,fs.statSync(backup).size-1);
  assert.equal(f.check().schemaVersion,11);
  const substitute=join(f.root,'substitute.sqlite');
  fs.copyFileSync(f.dbPath,substitute);fs.chmodSync(substitute,0o600);fs.renameSync(substitute,f.dbPath);
  rejected(()=>f.check(),'workspace_v11_runtime_changed');
  const db=new DatabaseSync(f.dbPath,{readOnly:true});assert.equal(db.prepare('PRAGMA user_version').get().user_version,11);db.close();
});
test('a released runtime lock cannot authorize a prepared plan, even if another lock is acquired on the same directory',t=>{
  const f=fixture(t),plan=f.prepare();f.lock.release();
  const other=acquireRuntimeLock(f.root,{existingOnly:true});
  try{rejected(()=>f.apply(plan),'workspace_v11_runtime_lock_denied');assert.equal(f.store.db.prepare('PRAGMA user_version').get().user_version,2);}
  finally{other.release();}
});

test('zero-write source verifier denies changed original rows and any grant, burn, or origin activity',t=>{
  const f=fixture(t,{version:3}),plan=f.prepare();f.apply(plan);
  const db=new DatabaseSync(f.dbPath),id=f.actor.device.id;
  // Preserve valid schema/marker but mutate one ordinary row; source-only
  // verification must not accept this as a zero-write migrated DB.
  const message=db.prepare('SELECT id,body FROM workspace_messages ORDER BY seq LIMIT 1').get();
  db.prepare('UPDATE workspace_messages SET body=? WHERE id=?').run(message.body+' modified',message.id);
  rejected(()=>f.check(),'workspace_v11_source_rows_changed');
  db.prepare('UPDATE workspace_messages SET body=? WHERE id=?').run(message.body,message.id);
  assert.equal(f.check().schemaVersion,11);
  db.prepare('UPDATE axis_metadata SET value=? WHERE key=?').run(String(f.now+1),REMOTE_WORKSPACE_PRODUCT_SCHEMA.clock);
  rejected(()=>f.check(),'workspace_v11_source_rows_changed');
  db.prepare('UPDATE axis_metadata SET value=? WHERE key=?').run(String(f.now),REMOTE_WORKSPACE_PRODUCT_SCHEMA.clock);
  const gen=db.prepare('SELECT generation,fingerprint FROM axis_remote_device_identity_v2 WHERE actor_id=?').get(id);
  const scopeDigest=db.prepare('SELECT value FROM axis_metadata WHERE key=?').get('remote_scope:'+id).value;
  const grant='f'.repeat(48),key='e'.repeat(48),digest='d'.repeat(64),g=REMOTE_WORKSPACE_GUARD_SCHEMA;
  db.prepare('INSERT INTO '+g.grant+' VALUES(1,?,?,?,?,?,?,?,?,NULL)').run(grant,id,gen.fingerprint,scopeDigest,f.project,f.session,gen.generation,f.now+1000);
  rejected(()=>f.check(),'workspace_v11_implicit_authority_denied');db.prepare('DELETE FROM '+g.grant).run();
  db.prepare('INSERT INTO '+g.burn+' VALUES(?,?,?,?,?,?,?,?,?)').run(key,grant,id,scopeDigest,f.project,f.session,gen.generation,digest,f.now);
  rejected(()=>f.check(),'workspace_v11_implicit_authority_denied');db.prepare('DELETE FROM '+g.burn).run();
  // Existing ordinary rows supply all foreign-key targets for a fake origin;
  // the burn is deliberately reinserted. Any future business-open path must
  // use a different verifier; this zero-write stage cannot bless an origin.
  const request=db.prepare("SELECT id FROM workspace_requests WHERE actor=? AND kind='message' LIMIT 1").get(id).id;
  const msgs=db.prepare('SELECT id FROM workspace_messages WHERE session_id=? ORDER BY seq LIMIT 2').all(f.session);
  const event=db.prepare('SELECT seq FROM events ORDER BY seq LIMIT 1').get().seq;
  db.prepare('INSERT INTO '+g.burn+' VALUES(?,?,?,?,?,?,?,?,?)').run(request,grant,id,scopeDigest,f.project,f.session,gen.generation,digest,f.now);
  db.prepare('INSERT INTO '+g.receipt+' VALUES(?,?,?,?,?,?,?,?,?,?,?,?)').run(request,grant,id,scopeDigest,f.project,f.session,gen.generation,digest,msgs[0].id,msgs[1].id,event,f.now);
  rejected(()=>f.check(),'workspace_v11_implicit_authority_denied');db.close();
});
test('close failure poisons the private test facade, retains actual runtime lock until process exit',async t=>{
  const f=fixture(t,{version:3}),input=f.childInput('close-fail');f.close();
  const stopped=await child(input);
  assert.equal(stopped.code,78);assert.equal(stopped.result.error,'workspace_v11_source_retired_requires_process_exit');
  assert.equal(stopped.result.lockStillHeld,true);assert.equal(stopped.result.otherProcessDenied,true);assert.equal(stopped.result.facadeDenied,true);assert.equal(stopped.result.closeDenied,true);
  const verified=await child(f.childInput('verify'));
  assert.equal(verified.code,0);assert.equal(verified.result.schemaVersion,11);
});

test('v2 source-only verifier denies a later installation bind even without ordinary-row or business-table changes',t=>{
  const f=fixture(t),plan=f.prepare();f.apply(plan);
  const db=new DatabaseSync(f.dbPath),jwk=generateKeyPairSync('ec',{namedCurve:'prime256v1'}).publicKey.export({format:'jwk'});
  const key=Buffer.concat([Buffer.from([4]),Buffer.from(jwk.x,'base64url'),Buffer.from(jwk.y,'base64url')]).toString('base64url');
  db.prepare('INSERT INTO axis_remote_device_identity_v2 VALUES(?,?,?,?,1)').run(f.remote.device.id,installationFingerprint(key),key,f.remote.device.createdAt);
  rejected(()=>f.check(),'workspace_v11_implicit_authority_denied');db.close();
});
