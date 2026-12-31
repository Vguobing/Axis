// Read-only admission boundary, to be called under the one existing Axis
// SQLite lock before any token/DB write or AxisStore migration. Production
// native attestation is deliberately absent; this module cannot open or
// initialize a production runtime. The explicit synthetic fixture exercises
// actual current lock, SQLite and HMAC behavior without external data.
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import {pathToFileURL} from 'node:url';
import {DatabaseSync} from 'node:sqlite';
import {createHash,randomBytes,timingSafeEqual} from 'node:crypto';
import {acquireRuntimeLock,isCurrentRuntimeLock,runtimeIdentity} from './lifecycle.mjs';
import {AxisStore} from './store.mjs';
import {assertRemoteIdentitySchemaVersion,migrateRemoteDeviceIdentityV2} from './remote_device_identity_registry.mjs';

const FORMAT='axis-portable-runtime-v1',PARENT='com.axis.local.hostHelper',MARKER='portable-runtime-v1.json';
const APP='com.axis.local.axisClient';
const LOCK='.host-lock.sqlite',TOKEN='admin-token',DB='axis.sqlite';
const DB_AUX=['axis.sqlite-wal','axis.sqlite-shm','axis.sqlite-journal'];
const LOCK_AUX=['.host-lock.sqlite-journal','.host-lock.sqlite-wal','.host-lock.sqlite-shm'];
// Exact current fresh AxisStore schema and explicit enrollment-v2 schema.
// A modified/missing table is not silently repaired merely because version
// numbers agree. These hashes must change only with reviewed schema evolution.
const SCHEMAS=Object.freeze({
  2:Object.freeze({count:27,sha:'a4966e3137b3a78cda7c63d99237b50ebcfff0584775dc9b103f03cbc9d7985c'}),
  3:Object.freeze({count:31,sha:'0ef2501259424615ef9a18c73895a2c6ef73deaff5372b34b30a521bb012895e'})
});
const preparedLeases=new WeakMap();
const fixtureScopes=new WeakSet();
class AdmissionError extends Error{constructor(code){super(code);this.code=code;}}
const check=(ok,code)=>{if(!ok)throw new AdmissionError(code);};
const hex=s=>typeof s==='string'&&/^[0-9a-f]{64}$/.exec(s)?.[0]===s;
const random=()=>randomBytes(32).toString('hex');
const digest=b=>createHash('sha256').update(b).digest('hex');
const equalHex=(a,b)=>hex(a)&&hex(b)&&timingSafeEqual(Buffer.from(a,'hex'),Buffer.from(b,'hex'));
const stat=p=>fs.lstatSync(p,{bigint:true});
const same=(a,b)=>a.dev===b.dev&&a.ino===b.ino&&a.uid===b.uid&&a.mode===b.mode&&a.nlink===b.nlink&&
  a.size===b.size&&a.mtimeNs===b.mtimeNs&&a.ctimeNs===b.ctimeNs;
const owned=s=>s.uid===BigInt(process.getuid());
function privateDirectory(p,device=null){
  const s=stat(p);
  check(s.isDirectory()&&!s.isSymbolicLink()&&owned(s)&&(s.mode&0o777n)===0o700n&&(device===null||s.dev===device),'unsafe_runtime');
  return s;
}
function privateFile(p,device){
  const s=stat(p);
  check(s.isFile()&&!s.isSymbolicLink()&&owned(s)&&s.nlink===1n&&(s.mode&0o777n)===0o600n&&s.dev===device,'unsafe_runtime_file');
  return s;
}
function names(dir,before){
  const n=fs.readdirSync(dir).sort();
  check(n.length<=256&&same(before,stat(dir)),'runtime_inventory_changed');return n;
}
function readPrivate(p,device,max){
  const before=privateFile(p,device);check(before.size>0n&&before.size<=BigInt(max),'invalid_private_file_size');
  const fd=fs.openSync(p,fs.constants.O_RDONLY|fs.constants.O_NOFOLLOW|fs.constants.O_NONBLOCK);
  try{
    const start=fs.fstatSync(fd,{bigint:true});check(same(before,start),'runtime_file_changed');
    const b=Buffer.alloc(Number(before.size));let count=0;
    while(count<b.length){const n=fs.readSync(fd,b,count,b.length-count,count);check(n>0,'runtime_file_changed');count+=n;}
    check(fs.readSync(fd,Buffer.alloc(1),0,1,count)===0&&same(start,fs.fstatSync(fd,{bigint:true}))&&same(start,privateFile(p,device)),'runtime_file_changed');
    return b;
  }finally{fs.closeSync(fd);}
}
const keys=['appId','format','helperId','installationId','journalId','ownerUid','parentDevice','parentInode','runtimeDevice','runtimeId','runtimeInode','state'].sort();
function canonicalMarker(obj){
  return Buffer.from(JSON.stringify(Object.fromEntries(keys.map(k=>[k,obj[k]])))+'\n','utf8');
}
function markerFor(parent,runtime,p,r,bytes){
  let value;
  try{value=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(bytes));}catch{throw new AdmissionError('marker_invalid');}
  check(value&&Object.getPrototypeOf(value)===Object.prototype&&Object.keys(value).sort().join(' ')===keys.join(' ')&&
    canonicalMarker(value).equals(bytes),'marker_invalid');
  check(value.format===FORMAT&&value.appId===APP&&value.helperId===PARENT&&hex(value.installationId)&&
    value.ownerUid===String(process.getuid())&&value.parentDevice===String(p.dev)&&value.parentInode===String(p.ino)&&
    value.runtimeDevice===String(r.dev)&&value.runtimeInode===String(r.ino)&&
    path.dirname(runtime)===parent&&['prepared','bound'].includes(value.state),'marker_scope_mismatch');
  if(value.state==='prepared')check(value.runtimeId===null&&value.journalId===null,'marker_state_invalid');
  else check(hex(value.runtimeId)&&hex(value.journalId),'marker_state_invalid');
  return value;
}
function runtimeInventory(runtime,r,prepared){
  const found=names(runtime,r);
  // Never use immutable SQLite on a WAL/journal that might hold committed
  // data. Recovery is a separate explicit decision, not cleanup or retry.
  check(!DB_AUX.some(n=>found.includes(n)),'recovery_required_sidecar');
  for(const name of found){
    const file=path.join(runtime,name);
    if(name==='remote-tls-v1'&&!prepared){
      const d=privateDirectory(file,r.dev), expected=['certificate.pem','key.pem','manifest.json'];
      check(names(file,d).join(' ')===expected.join(' '),'runtime_inventory_unknown');
      const sizes={ 'certificate.pem':8192,'key.pem':4096,'manifest.json':512 };
      for(const f of expected){const s=privateFile(path.join(file,f),r.dev);check(s.size>0n&&s.size<=BigInt(sizes[f]),'unsafe_runtime_file');}
      continue;
    }
    const allowed=name===LOCK||LOCK_AUX.includes(name)||(!prepared&&
      (name===TOKEN||name===DB||/^axis\.pre-enrollment-v2-[0-9a-f]{32}\.sqlite$/.exec(name)?.[0]===name));
    check(allowed,prepared?'prepared_runtime_not_empty':'runtime_inventory_unknown');
    privateFile(file,r.dev);
  }
  check(found.includes(LOCK),'runtime_lock_missing');
  if(!prepared)check(found.includes(TOKEN)&&found.includes(DB),'runtime_pair_missing');
  return found;
}
function strictToken(runtime,r,expectedRuntimeId){
  const raw=readPrivate(path.join(runtime,TOKEN),r.dev,128),text=raw.toString('ascii');
  check(Buffer.from(text,'ascii').equals(raw)&&/^[A-Za-z0-9_-]{43}\n?$/.exec(text)?.[0]===text,'token_invalid');
  const token=text.endsWith('\n')?text.slice(0,-1):text;
  check(Buffer.from(token,'base64url').length===32&&Buffer.from(token,'base64url').toString('base64url')===token,'token_invalid');
  check(equalHex(runtimeIdentity(token),expectedRuntimeId),'runtime_identity_mismatch');
  return raw; // internal byte snapshot only, never returned/publicly logged.
}
function readBoundDatabase(runtime,r,expectedJournal){
  const file=path.join(runtime,DB),before=privateFile(file,r.dev);
  check(before.size>=512n,'runtime_db_invalid');
  let db;
  try{
    // Actual SQLite URI mode with readOnly true and immutable flag. The
    // fixture verifies no sidecars/data changes; unsupported URI fails closed.
    db=new DatabaseSync(pathToFileURL(file).href+'?mode=ro&immutable=1',{readOnly:true});
    db.exec('PRAGMA query_only=ON; PRAGMA trusted_schema=OFF;');
    check(db.prepare('PRAGMA query_only').get()?.query_only===1,'readonly_db_unconfirmed');
    const version=db.prepare('PRAGMA user_version').get()?.user_version;
    check(Object.hasOwn(SCHEMAS,version),'runtime_schema_requires_migration');
    const rows=db.prepare('SELECT type,name,tbl_name,sql FROM sqlite_schema ORDER BY type,name LIMIT 128').all()
      .map(row=>[row.type,row.name,row.tbl_name,row.sql]);
    check(rows.length===SCHEMAS[version].count&&digest(JSON.stringify(rows))===SCHEMAS[version].sha,'runtime_schema_mismatch');
    assertRemoteIdentitySchemaVersion(db);
    const journal=db.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get()?.value;
    check(equalHex(journal,expectedJournal),'journal_identity_mismatch');
    const integrity=db.prepare('PRAGMA quick_check(1)').all();
    check(integrity.length===1&&Object.values(integrity[0])[0]==='ok','runtime_db_integrity');
    db.close();db=null;
    check(same(before,privateFile(file,r.dev)),'runtime_db_changed');
    check(!DB_AUX.some(n=>fs.existsSync(path.join(runtime,n))),'recovery_required_sidecar');
    return version;
  }catch(e){if(e instanceof AdmissionError)throw e;throw new AdmissionError('readonly_db_unconfirmed');}
  finally{if(db)try{db.close();}catch{}}
}
function admit(scope,lease){
  // This private function has no production caller today. A synthetic scope
  // is created internally with a real lock; arbitrary objects/paths fail.
  check(fixtureScopes.has(scope),'native_attestation_unconfigured');
  const leaseScope=lease===undefined?undefined:preparedLeases.get(lease);
  if(lease!==undefined)preparedLeases.delete(lease);
  const {parent,runtime,lock}=scope;
  check(isCurrentRuntimeLock(lock,runtime),'runtime_lock_unconfirmed');
  check(path.basename(parent)===PARENT&&path.basename(runtime)==='runtime'&&path.dirname(runtime)===parent&&
    fs.realpathSync.native(parent)===parent&&fs.realpathSync.native(runtime)===runtime,'unsafe_runtime');
  const p=privateDirectory(parent),r=privateDirectory(runtime,p.dev);
  const parentNames=names(parent,p);
  check(parentNames.join(' ')===['portable-runtime-v1.json','runtime'].sort().join(' '),'runtime_inventory_unknown');
  const markerPath=path.join(parent,MARKER),markerBytes=readPrivate(markerPath,p.dev,4096);
  const marker=markerFor(parent,runtime,p,r,markerBytes);
  let prepared=marker.state==='prepared',schemaVersion=null,tokenBytes=null;
  if(prepared){
    check(leaseScope===scope,'prepared_owner_lease_required');
    runtimeInventory(runtime,r,true);
  }else{
    check(lease===undefined,'unexpected_prepared_owner_lease');
    runtimeInventory(runtime,r,false);
    tokenBytes=strictToken(runtime,r,marker.runtimeId);
    schemaVersion=readBoundDatabase(runtime,r,marker.journalId);
  }
  check(isCurrentRuntimeLock(lock,runtime)&&same(p,privateDirectory(parent))&&same(r,privateDirectory(runtime,p.dev))&&
    readPrivate(markerPath,p.dev,4096).equals(markerBytes),'runtime_admission_changed');
  runtimeInventory(runtime,r,prepared);
  if(!prepared)check(strictToken(runtime,r,marker.runtimeId).equals(tokenBytes),'runtime_admission_changed');
  return Object.freeze({state:prepared?'synthetic_prepared_empty_verified':'synthetic_bound_readonly_verified',
    schemaVersion,synthetic:true,productionAllowed:false,authorizedToInitialize:false});
}

// No caller path, boolean, proof, fake transport, config or lock can make
// this real entry open a runtime. Signed native peer provisioning is absent.
export function admitPortableRuntimeProduction(){throw new AdmissionError('native_attestation_unconfigured');}

const SCENARIOS=new Set(['prepared-fresh','prepared-no-lease','prepared-partial','bound-v2','bound-v3',
  'missing-token','missing-db','bad-token','token-mismatch','journal-mismatch','missing-journal','old-schema',
  'schema-mismatch','wal','shm','db-journal','marker-replay','marker-duplicate','token-hardlink','token-symlink',
  'unknown-file','wrong-lock','released-lock']);
function writePrivate(file,data){fs.writeFileSync(file,data,{flag:'wx',mode:0o600});}
function mk(dir){fs.mkdirSync(dir,{mode:0o700});}
// Explicit synthetic fixture. Never receives an external pathname, DB,
// token, lock, native assertion or authority. All fixture paths are new and
// private and every real AxisStore is created solely inside them.
export function createSyntheticPortableRuntimeAdmissionFixture(options){
  check(options&&Object.getPrototypeOf(options)===Object.prototype&&Reflect.ownKeys(options).length===1&&
    Object.hasOwn(Object.getOwnPropertyDescriptor(options,'scenario')??{},'value')&&SCENARIOS.has(options.scenario),'invalid_synthetic_admission_fixture');
  const scenario=options.scenario;
  let root=fs.mkdtempSync(path.join(os.tmpdir(),'axis-portable-admission-fixture-'));
  fs.chmodSync(root,0o700);root=fs.realpathSync.native(root);const rootIdentity=stat(root);
  let lock,otherLock,scope,lease,closed=false;
  function cleanup(){
    if(closed)return;closed=true;
    try{lock?.release();}finally{try{otherLock?.release();}finally{
      fixtureScopes.delete(scope);preparedLeases.delete(lease);
      const now=stat(root);
      check(now.dev===rootIdentity.dev&&now.ino===rootIdentity.ino,'fixture_cleanup_identity');
      fs.rmSync(root,{recursive:true,force:false});
      check(!fs.existsSync(root),'fixture_cleanup_unconfirmed');
    }}
  }
  try{
    const parent=path.join(root,PARENT),runtime=path.join(parent,'runtime');mk(parent);mk(runtime);
    const prepared=scenario.startsWith('prepared-');
    let rid=null,jid=null;
    if(!prepared){
      const token=randomBytes(32).toString('base64url');rid=runtimeIdentity(token);
      const file=path.join(runtime,DB),store=new AxisStore(file,token);
      try{
        jid=store.journalId;
        if(scenario==='bound-v3')migrateRemoteDeviceIdentityV2(store,{backupBeforeMigration(s){
          const backup=path.join(runtime,'axis.pre-enrollment-v2-'+randomBytes(16).toString('hex')+'.sqlite');
          fs.closeSync(fs.openSync(backup,'wx',0o600));s.db.prepare('VACUUM INTO ?').run(backup);
          const fd=fs.openSync(backup,'r+');try{fs.fsyncSync(fd);}finally{fs.closeSync(fd);}return true;
        }});
        if(scenario==='old-schema')store.db.exec('PRAGMA user_version=1');
        if(scenario==='schema-mismatch')store.db.exec('DROP TABLE workspace_requests');
        if(scenario==='missing-journal')store.db.prepare("DELETE FROM axis_metadata WHERE key='journal_id'").run();
      }finally{store.close();}
      fs.chmodSync(file,0o600);
      if(scenario==='missing-db')fs.unlinkSync(file);
      if(scenario!=='missing-token'){
        const bytes=scenario==='bad-token'?'not-a-token':scenario==='token-mismatch'?randomBytes(32).toString('base64url')+'\n':token+'\n';
        if(scenario==='token-symlink'){
          const target=path.join(root,'synthetic-token-target');writePrivate(target,bytes);fs.symlinkSync(target,path.join(runtime,TOKEN));
        }else writePrivate(path.join(runtime,TOKEN),bytes);
        if(scenario==='token-hardlink')fs.linkSync(path.join(runtime,TOKEN),path.join(root,'synthetic-token-link'));
      }
      if(scenario==='journal-mismatch')jid=random();
      if(scenario==='wal')writePrivate(path.join(runtime,DB_AUX[0]),'synthetic');
      if(scenario==='shm')writePrivate(path.join(runtime,DB_AUX[1]),'synthetic');
      if(scenario==='db-journal')writePrivate(path.join(runtime,DB_AUX[2]),'synthetic');
      if(scenario==='unknown-file')writePrivate(path.join(runtime,'unknown'),'synthetic');
    }else if(scenario==='prepared-partial')writePrivate(path.join(runtime,TOKEN),'synthetic');
    const p=stat(parent),r=stat(runtime);
    const marker={format:FORMAT,appId:APP,helperId:PARENT,installationId:random(),ownerUid:String(process.getuid()),
      parentDevice:String(p.dev),parentInode:String(p.ino),runtimeDevice:String(r.dev),runtimeInode:scenario==='marker-replay'?'0':String(r.ino),
      state:prepared?'prepared':'bound',runtimeId:rid,journalId:jid};
    let bytes=canonicalMarker(marker);
    if(scenario==='marker-duplicate')bytes=Buffer.from(bytes.toString('utf8').replace('{"appId":','{"appId":"duplicate","appId":'));
    writePrivate(path.join(parent,MARKER),bytes);
    lock=acquireRuntimeLock(runtime);
    if(scenario==='wrong-lock'){const other=path.join(root,'wrong-lock');mk(other);otherLock=acquireRuntimeLock(other);}
    scope={parent,runtime,lock:otherLock??lock};fixtureScopes.add(scope);
    if(prepared&&scenario!=='prepared-no-lease'){lease=Object.freeze({});preparedLeases.set(lease,scope);}
    if(scenario==='released-lock')lock.release();
    function snapshotForTest(){
      check(!closed,'fixture_closed');
      // Hash only own disposable synthetic files; caller cannot supply paths.
      const data={names:fs.readdirSync(runtime).sort(),dbHash:null,tokenHash:null,markerHash:digest(fs.readFileSync(path.join(parent,MARKER)))};
      for(const [name,key] of [[DB,'dbHash'],[TOKEN,'tokenHash']]){
        const f=path.join(runtime,name);
        if(fs.existsSync(f)){const s=stat(f);if(s.isFile()&&!s.isSymbolicLink()&&s.nlink===1n)data[key]=digest(fs.readFileSync(f));}
      }
      return Object.freeze(data);
    }
    return Object.freeze({admit:()=>{check(!closed,'fixture_closed');try{return admit(scope,lease);}catch(e){if(e instanceof AdmissionError)throw e;throw new AdmissionError('runtime_admission_unconfirmed');}},
      snapshotForTest,close:cleanup});
  }catch(e){try{cleanup();}catch{}throw e;}
}
