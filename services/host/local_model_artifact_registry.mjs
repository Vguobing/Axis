// Explicit in-process owner-selected local file import candidate, NOT an HTTP
// route, native selection grant or inference authority. No external service.
// A private registry can be reopened only with its exact path + identity.
// GGUF magic/minimum header is a format gate, NOT a complete parser or a
// guarantee that an untrusted model is usable/safe to load.
import fs from 'node:fs/promises';
import {constants as F} from 'node:fs';
import {createHash,randomBytes} from 'node:crypto';
import {DatabaseSync} from 'node:sqlite';
import os from 'node:os';
import path from 'node:path';
import {acquireRuntimeLock} from './lifecycle.mjs';
import {canonicalLocalModelProfileDescriptor} from './local_model_profile_contract.mjs';

const MAX=8n*1024n*1024n*1024n;
const RESERVE=64n*1024n*1024n;
const MAGIC=Buffer.from('GGUF');
const MIN=24n;
const MASK=0o077n;
const INDEX='registry.sqlite';
const DIR='artifacts';
const HEX=/^[a-f0-9]{64}$/;
const SCHEMA='axis-local-artifact-registry-v1';
const SYNTHETIC_SCHEMA='axis-local-artifact-registry-synthetic-v1';
const fixtureTransfers=new WeakMap();
const registryHandles=new WeakSet();
export function isLocalModelArtifactRegistry(value){return value!==null&&typeof value==='object'&&registryHandles.has(value);}
const fail=label=>{throw Error(label);};
const check=(ok,label)=>{if(!ok)fail(label);};
const hex=x=>typeof x==='string'&&HEX.exec(x)?.[0]===x;
const random=()=>randomBytes(32).toString('hex');
function exact(value,keys){
  check(value&&Object.getPrototypeOf(value)===Object.prototype,'invalid registry input');
  const d=Object.getOwnPropertyDescriptors(value);
  check(Reflect.ownKeys(d).length===keys.length&&keys.every(k=>Object.hasOwn(d,k)&&d[k].enumerable&&Object.hasOwn(d[k],'value')),'invalid registry fields');
  return Object.fromEntries(keys.map(k=>[k,d[k].value]));
}
const same=(a,b)=>a.dev===b.dev&&a.ino===b.ino;
const unchanged=(a,b)=>same(a,b)&&a.uid===b.uid&&a.nlink===b.nlink&&a.size===b.size&&a.mtimeNs===b.mtimeNs&&a.ctimeNs===b.ctimeNs;
const owned=s=>s.uid===BigInt(process.getuid());
function sourceIdentity(s){check(s.isFile()&&owned(s)&&s.nlink===1n&&s.size>=MIN&&s.size<=MAX,'invalid source identity or size');}
function privateDir(s){check(s.isDirectory()&&!s.isSymbolicLink()&&owned(s)&&(s.mode&MASK)===0n,'unsafe private registry directory');}
function privateFile(s){check(s.isFile()&&!s.isSymbolicLink()&&owned(s)&&s.nlink===1n&&(s.mode&MASK)===0n,'unsafe private registry file');}
async function existing(p){try{return await fs.lstat(p,{bigint:true});}catch(e){if(e.code==='ENOENT')return null;throw e;}}
async function syncDir(p){const fd=await fs.open(p,F.O_RDONLY);try{await fd.sync();}finally{await fd.close();}}
async function checkedPrivateFile(p){const s=await fs.lstat(p,{bigint:true});privateFile(s);return s;}
const artifactName=sha=>'sha256-'+sha+'.gguf';
// Pure arithmetic only; statfs is checked in the importer before bytes copy.
export function hasLocalArtifactStorageCapacity(availableBlocks,blockBytes,weightBytes){
  return [availableBlocks,blockBytes,weightBytes].every(x=>typeof x==='bigint'&&x>=0n)&&blockBytes>0n&&weightBytes>=MIN&&weightBytes<=MAX&&availableBlocks*blockBytes>=weightBytes+RESERVE;
}
function descriptor({displayName,limits},referenceId,weightSha256,sizeBytes){
  return canonicalLocalModelProfileDescriptor({schema:'axis-local-model-profile-v1',displayName,
    artifact:{kind:'owner-selected-gguf',referenceId,weightSha256,sizeBytes},
    engine:{kind:'ollama-macos-signed',version:'0.40.26'},limits});
}
function validStored(row){
  const value=canonicalLocalModelProfileDescriptor(JSON.parse(row.descriptor));
  check(value.profileId===row.profile_id&&value.descriptorDigest===row.descriptor_digest&&
    value.descriptor.artifact.weightSha256===row.weight_sha&&value.descriptor.artifact.sizeBytes===row.size_bytes&&
    value.descriptor.artifact.referenceId===row.reference_id,'registry descriptor mismatch');
  return value;
}
async function hashArtifact(p,expectedSize,expectedHash){
  const before=await checkedPrivateFile(p);check(before.size===BigInt(expectedSize),'stored artifact size mismatch');
  const fd=await fs.open(p,F.O_RDONLY|F.O_NOFOLLOW|F.O_NONBLOCK);
  try{
    const start=await fd.stat({bigint:true});privateFile(start);check(unchanged(before,start),'stored artifact identity changed');
    const hash=createHash('sha256'),buf=Buffer.allocUnsafe(1024*1024);let count=0;
    while(true){const {bytesRead}=await fd.read(buf,0,buf.length,null);if(!bytesRead)break;count+=bytesRead;check(count<=expectedSize,'stored artifact grew');hash.update(buf.subarray(0,bytesRead));}
    const end=await fd.stat({bigint:true}),latest=await checkedPrivateFile(p);
    check(unchanged(start,end)&&unchanged(end,latest)&&count===expectedSize&&hash.digest('hex')===expectedHash,'stored artifact digest mismatch');
  }finally{await fd.close();}
}
function checkIndexIdentity(db,id,schemaVersion=SCHEMA){
  const meta=db.prepare('SELECT key,value FROM metadata ORDER BY key').all();
  check(meta.length===2&&meta[0].key==='registry_id'&&meta[0].value===id&&meta[1].key==='schema'&&meta[1].value===schemaVersion,'registry identity mismatch');
  const schema=db.prepare("SELECT type,name FROM sqlite_master WHERE name NOT LIKE 'sqlite_autoindex_%' ORDER BY name").all();
  check(schema.length===2&&schema[0].type==='table'&&schema[0].name==='metadata'&&schema[1].type==='table'&&schema[1].name==='profiles','registry schema mismatch');
}
async function openRegistry(root,expectedId,create,synthetic=false){
  const schemaVersion=synthetic?SYNTHETIC_SCHEMA:SCHEMA;
  check(typeof process.getuid==='function','local POSIX registry only');
  check(typeof root==='string'&&path.isAbsolute(root)&&path.dirname(root)===await fs.realpath(os.tmpdir())&&(synthetic?/^axis-local-artifact-fd-fixture-[a-zA-Z0-9]{6}$/:/^axis-local-artifact-candidate-[a-zA-Z0-9]{6}$/).test(path.basename(root))&&await fs.realpath(root)===root,'invalid private registry path');
  const rs=await fs.lstat(root,{bigint:true});privateDir(rs);
  const artifactDir=path.join(root,DIR),index=path.join(root,INDEX);
  if(create){
    await fs.mkdir(artifactDir,{mode:0o700});
    const file=await fs.open(index,'wx',0o600);await file.close();
  }
  const as=await fs.lstat(artifactDir,{bigint:true});privateDir(as);
  const ix=await checkedPrivateFile(index);
  // Check preexisting SQLite auxiliaries before opening index/lock. Do not
  // adopt an arbitrary regular database/root or silently recreate lost data.
  for(const name of ['registry.sqlite-journal','registry.sqlite-wal','registry.sqlite-shm','.host-lock.sqlite','.host-lock.sqlite-journal','.host-lock.sqlite-wal','.host-lock.sqlite-shm']){
    const found=await existing(path.join(root,name));if(found)privateFile(found);
  }
  if(!create){
    await checkedPrivateFile(path.join(root,'.host-lock.sqlite'));
    const preflight=new DatabaseSync(index,{readOnly:true});
    try{checkIndexIdentity(preflight,expectedId,schemaVersion);}finally{preflight.close();}
  }
  const lock=acquireRuntimeLock(root);
  let db;
  try{
    check(same(ix,await checkedPrivateFile(index)),'registry index replaced');
    db=new DatabaseSync(index);
    if(!create)checkIndexIdentity(db,expectedId,schemaVersion);
    db.exec('PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON;');
    if(create){
      db.exec('BEGIN IMMEDIATE; CREATE TABLE metadata (key TEXT PRIMARY KEY,value TEXT NOT NULL); CREATE TABLE profiles (profile_id TEXT PRIMARY KEY,descriptor_digest TEXT NOT NULL,weight_sha TEXT UNIQUE NOT NULL,size_bytes INTEGER NOT NULL,reference_id TEXT UNIQUE NOT NULL,descriptor TEXT NOT NULL);');
      db.prepare('INSERT INTO metadata VALUES (?,?)').run('schema',schemaVersion);
      db.prepare('INSERT INTO metadata VALUES (?,?)').run('registry_id',expectedId);
      db.exec('COMMIT;');
      await syncDir(root);
    }
    checkIndexIdentity(db,expectedId,schemaVersion);
    check(db.prepare('PRAGMA quick_check').get()?.quick_check==='ok','registry integrity check failed');
    let closed=false,active=null,closePromise,handle;
    async function ensureCurrent(){
      const r=await fs.lstat(root,{bigint:true}),a=await fs.lstat(artifactDir,{bigint:true}),i=await checkedPrivateFile(index);
      privateDir(r);privateDir(a);
      check(same(r,rs)&&same(a,as)&&same(i,ix),'registry path replaced');
    }
    async function storedRows(){
      await ensureCurrent();
      const rows=db.prepare('SELECT * FROM profiles ORDER BY profile_id LIMIT 129').all();
      check(rows.length<=128,'registry profile limit');
      const values=[];
      for(const row of rows){
        const v=validStored(row);
        const st=await checkedPrivateFile(path.join(artifactDir,artifactName(row.weight_sha)));
        check(st.size===BigInt(row.size_bytes),'registered artifact size mismatch');
        values.push(v);
      }
      check(!closed,'registry closing');
      return Object.freeze(values);
    }
    function runExclusive(fn){
      check(!closed&&!active,'registry closed or busy');
      const work=fn();
      active=work.finally(()=>{active=null;});
      return active;
    }
    function list(){return runExclusive(storedRows);}
    function resolvePreparedProfile(options){
      return runExclusive(async()=>{
        check(!synthetic,'synthetic fixture cannot resolve execution artifact');
        const {profileId,descriptorDigest}=exact(options,['profileId','descriptorDigest']);
        check(hex(profileId)&&hex(descriptorDigest),'invalid prepared profile identity');
        await ensureCurrent();
        const row=db.prepare('SELECT * FROM profiles WHERE profile_id=?').get(profileId);
        check(row&&row.descriptor_digest===descriptorDigest,'prepared profile unknown or stale');
        const profile=validStored(row);
        const artifactPath=path.join(artifactDir,artifactName(row.weight_sha));
        const st=await checkedPrivateFile(artifactPath);
        check(st.size===BigInt(row.size_bytes),'registered artifact size mismatch');
        await ensureCurrent();check(!closed,'registry closing');
        // PRIVATE in-process path only: downstream runtime must open nofollow
        // and rehash all bytes immediately before use. No execution permission.
        return Object.freeze({artifactPath,profile});
      });
    }
    // Validate all indexed entries at reopen, but no weight bytes are read
    // until explicit import/verification. No orphan is automatically adopted.
    await storedRows();
    async function importSource(options){
      check(!synthetic,'synthetic registry accepts descriptor fixtures only');
      const {filePath,displayName,limits}=exact(options,['filePath','displayName','limits']);
      check(typeof filePath==='string'&&path.isAbsolute(filePath),'explicit absolute local source required');
      const referenceId=random();
      descriptor({displayName,limits},referenceId,'0'.repeat(64),Number(MIN));
      await ensureCurrent();check(!closed,'registry closing');
      const before=await fs.lstat(filePath,{bigint:true});sourceIdentity(before);check(!closed,'registry closing');
      const input=await fs.open(filePath,F.O_RDONLY|F.O_NOFOLLOW|F.O_NONBLOCK);
      try{return await importOwnedInput({input,before,displayName,limits,referenceId,checkSource:async current=>{
        const latest=await fs.lstat(filePath,{bigint:true});sourceIdentity(latest);
        check(unchanged(current,latest),'source path identity changed');
      },isCancelled:()=>false});}finally{await input.close();}
    }
    // Shared byte-copy/index path. Caller owns the already-open read handle;
    // this core never opens an arbitrary path nor closes another owner's FD.
    async function importOwnedInput({input,before,displayName,limits,referenceId,checkSource,isCancelled}){
      const current=()=>{check(!closed,'registry closing');check(!isCancelled(),'descriptor transfer cancelled');};
      let output,temp,tempIdentity;
      try{
        current();
        const start=await input.stat({bigint:true});sourceIdentity(start);check(unchanged(before,start),'source changed before reading');
        await checkSource(start);current();
        const header=Buffer.alloc(4);
        check((await input.read(header,0,4,0)).bytesRead===4&&header.equals(MAGIC),'invalid GGUF magic');
        const space=await fs.statfs(artifactDir,{bigint:true});
        check(hasLocalArtifactStorageCapacity(space.bavail,space.bsize,start.size),'insufficient private storage');
        current();
        temp=path.join(artifactDir,'.pending-'+random());
        output=await fs.open(temp,'wx',0o600);tempIdentity=await output.stat({bigint:true});privateFile(tempIdentity);
        const hash=createHash('sha256'),buf=Buffer.allocUnsafe(1024*1024);
        let count=0;
        while(true){
          current();
          const {bytesRead}=await input.read(buf,0,buf.length,count);
          if(!bytesRead)break;
          count+=bytesRead;
          check(BigInt(count)<=start.size&&BigInt(count)<=MAX,'source grew while reading');
          hash.update(buf.subarray(0,bytesRead));
          let offset=0;while(offset<bytesRead){const w=await output.write(buf,offset,bytesRead-offset);check(w.bytesWritten>0,'artifact write failed');offset+=w.bytesWritten;}
        }
        const end=await input.stat({bigint:true});
        sourceIdentity(end);
        check(unchanged(start,end)&&BigInt(count)===start.size,'source changed while reading');
        await checkSource(end);current();
        await output.sync();await output.close();output=null;
        const digest=hash.digest('hex');
        const v=descriptor({displayName,limits},referenceId,digest,count);
        await ensureCurrent();current();
        const old=db.prepare('SELECT * FROM profiles WHERE weight_sha=?').get(digest);
        const target=path.join(artifactDir,artifactName(digest));
        if(old){
          const prior=validStored(old);
          check(prior.profileId===v.profileId,'registry duplicate identity conflict');
          await hashArtifact(target,count,digest);
          const final=await input.stat({bigint:true});check(unchanged(start,final),'source changed while reading');await checkSource(final);current();
          return Object.freeze({profile:prior,deduplicated:true,artifactStatus:synthetic?'synthetic_fixture_only':'prepared_candidate'});
        }
        check(db.prepare('SELECT count(*) AS count FROM profiles').get().count<128,'registry profile limit');
        // Atomic no-clobber publication. If a prior interrupted import left
        // an unindexed final file, only this fresh explicit source selection
        // can prove it again; never adopt an orphan during startup.
        const orphan=await existing(target);
        if(orphan){privateFile(orphan);await hashArtifact(target,count,digest);}
        else {
          current();
          check(same(tempIdentity,await checkedPrivateFile(temp)),'temporary artifact replaced');
          await fs.link(temp,target);
          const linked=await fs.lstat(target,{bigint:true}),pending=await fs.lstat(temp,{bigint:true});
          check(same(tempIdentity,linked)&&same(linked,pending)&&linked.nlink===2n&&pending.nlink===2n,'artifact publication identity mismatch');
          await fs.unlink(temp);temp=null;
          await hashArtifact(target,count,digest);
          await syncDir(artifactDir);
        }
        await ensureCurrent();current();
        const final=await input.stat({bigint:true});check(unchanged(start,final),'source changed while reading');await checkSource(final);current();
        db.exec('BEGIN IMMEDIATE;');
        try{
          db.prepare('INSERT INTO profiles VALUES (?,?,?,?,?,?)').run(v.profileId,v.descriptorDigest,digest,count,referenceId,JSON.stringify(v.descriptor));
          db.exec('COMMIT;');
        }catch(e){db.exec('ROLLBACK;');throw e;}
        await syncDir(root);
        return Object.freeze({profile:v,deduplicated:false,artifactStatus:synthetic?'synthetic_fixture_only':'prepared_candidate'});
      }finally{
        if(output)await output.close().catch(()=>{});
        if(temp){const st=await existing(temp);if(st&&tempIdentity&&same(st,tempIdentity)&&st.isFile()&&owned(st)&&st.nlink===1n)await fs.unlink(temp);}
      }
    }
    function importSelectedFile(options){return runExclusive(()=>importSource(options));}
    function importSelectedDescriptor(options){return runExclusive(async()=>{
      const {transfer,displayName,limits}=exact(options,['transfer','displayName','limits']);
      // No real native sender exists yet. Never accept bare fd numbers, caller
      // asserted flags, or even synthetic transfers in the actual registry.
      check(synthetic,'native descriptor broker unavailable');
      const t=fixtureTransfers.get(transfer);
      check(t&&t.state==='prepared','unissued or consumed descriptor transfer');
      t.state='consumed';
      try{
        const referenceId=random();
        descriptor({displayName,limits},referenceId,'0'.repeat(64),Number(MIN));
        await ensureCurrent();
        return await importOwnedInput({input:t.input,before:t.before,displayName,limits,referenceId,
          checkSource:async()=>{},isCancelled:()=>t.cancelled});
      }finally{await t.finish();}
    });}
    function close(){
      if(closePromise)return closePromise;
      closed=true;registryHandles.delete(handle);
      closePromise=(async()=>{if(active)await active.catch(()=>{});try{db.close();}finally{lock.release();}})();
      return closePromise;
    }
    handle=Object.freeze({registryPath:root,registryId:expectedId,mode:synthetic?'synthetic-fixture':'local-artifact-candidate',importSelectedFile,importSelectedDescriptor,list,resolvePreparedProfile,close});
    if(!synthetic)registryHandles.add(handle);return handle;
  }catch(e){try{db?.close();}finally{lock.release();}throw e;}
}

export async function createLocalModelArtifactRegistry(){
  check(typeof process.getuid==='function','local POSIX registry only');
  const root=await fs.mkdtemp(path.join(os.tmpdir(),'axis-local-artifact-candidate-'));
  await fs.chmod(root,0o700);
  return openRegistry(await fs.realpath(root),random(),true);
}

export async function reopenLocalModelArtifactRegistry(options){
  const {registryPath,registryId}=exact(options,['registryPath','registryId']);
  check(hex(registryId),'invalid registry identity');
  return openRegistry(registryPath,registryId,false);
}

// The synthetic lane creates its own tiny fixture bytes and opens them from
// scratch with O_RDONLY. It cannot receive native/user file handles or import
// into the actual registry, and its journal namespace is not branded.
export async function createSyntheticLocalModelArtifactRegistry(){
  check(typeof process.getuid==='function','local POSIX registry only');
  const root=await fs.mkdtemp(path.join(os.tmpdir(),'axis-local-artifact-fd-fixture-'));
  await fs.chmod(root,0o700);
  return openRegistry(await fs.realpath(root),random(),true,true);
}
export async function reopenSyntheticLocalModelArtifactRegistry(options){
  const {registryPath,registryId}=exact(options,['registryPath','registryId']);
  check(hex(registryId),'invalid registry identity');
  return openRegistry(registryPath,registryId,false,true);
}
export async function createSyntheticLocalArtifactDescriptorTransfer(options){
  const {fixtureBytes}=exact(options,['fixtureBytes']);
  check(Buffer.isBuffer(fixtureBytes)&&fixtureBytes.length<=65536,'bounded synthetic fixture bytes required');
  const root=await fs.mkdtemp(path.join(os.tmpdir(),'axis-fd-transfer-fixture-'));
  await fs.chmod(root,0o700);
  const file=path.join(root,'fixture.gguf');
  await fs.writeFile(file,Buffer.from(fixtureBytes),{mode:0o600,flag:'wx'});
  const input=await fs.open(file,F.O_RDONLY|F.O_NOFOLLOW|F.O_NONBLOCK);
  const before=await input.stat({bigint:true});
  const transfer=Object.freeze({});
  let finishPromise,closeCount=0,doneResolve,doneReject;
  const done=new Promise((resolve,reject)=>{doneResolve=resolve;doneReject=reject;});
  // Do not create an unhandled rejection if caller never waits after IO error.
  done.catch(()=>{});
  const t={input,before,state:'prepared',cancelled:false,finish(){
    if(finishPromise)return finishPromise;
    t.state='closed';
    finishPromise=(async()=>{
      try{
        closeCount++;await input.close();
        // Own dedicated fixture file/root only, never a caller-selected path.
        const current=await fs.lstat(file,{bigint:true});
        if(same(current,before)&&current.isFile()&&owned(current)&&current.nlink===1n){await fs.unlink(file);await fs.rmdir(root);}
        doneResolve();
      }catch(e){doneReject(e);throw e;}
    })();
    return finishPromise;
  }};
  fixtureTransfers.set(transfer,t);
  return Object.freeze({transfer,
    cancel(){t.cancelled=true;if(t.state==='prepared')return t.finish();return done;},
    statusForTest:()=>Object.freeze({state:t.state,cancelled:t.cancelled,closeCount,source:'synthetic-read-only-open'}),
    // Exercise transfer-time FD identity checks with explicit fixture mutation.
    async mutateFixtureForTest(bytes){
      check(t.state==='prepared'&&Buffer.isBuffer(bytes)&&bytes.length<=65536,'invalid fixture mutation');
      await fs.writeFile(file,Buffer.from(bytes));
    }
  });
}
