// Axis local host lifecycle helpers. No PID-based process takeover.
// This lock DB is separate from the user's conversation database; the OS
// releases SQLite's lock when the process dies, including SIGKILL.
import fs from 'node:fs';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { createHmac, randomBytes, timingSafeEqual } from 'node:crypto';

function lifecycleError(code, message) {
  return Object.assign(new Error(message), { code });
}

export function privateDirectory(dir, { create = true } = {}) {
  if (create) fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const info = fs.lstatSync(dir);
  if (!info.isDirectory() || info.isSymbolicLink()) {
    throw lifecycleError('UNSAFE_RUNTIME', 'Runtime must be a regular directory');
  }
  if (process.getuid && info.uid !== process.getuid()) {
    throw lifecycleError('UNSAFE_RUNTIME', 'Runtime belongs to another user');
  }
  if (process.platform !== 'win32') {
    if(create)fs.chmodSync(dir, 0o700);
    else if(info.mode&0o077)throw lifecycleError('UNSAFE_RUNTIME','Runtime must be private');
  }
  return fs.realpathSync(dir);
}

// For an existing regular file only, reject symlinks, hard links, non-owner
// paths and special devices. The private owner directory is the trust boundary.
export function privateFile(file, { optional = false, restrict = false } = {}) {
  let info;
  try { info = fs.lstatSync(file); }
  catch (err) { if (optional && err.code === 'ENOENT') return false; throw err; }
  if (!info.isFile() || info.isSymbolicLink() || info.nlink !== 1 ||
      (process.getuid && info.uid !== process.getuid())) {
    throw lifecycleError('UNSAFE_RUNTIME', 'Runtime file is not a private regular file');
  }
  if (restrict && process.platform !== 'win32') fs.chmodSync(file, 0o600);
  return true;
}

export function assertRuntimeFiles(dir) {
  for (const name of ['admin-token', 'axis.sqlite', 'axis.sqlite-wal',
    'axis.sqlite-shm', 'axis.sqlite-journal', '.host-lock.sqlite',
    '.host-lock.sqlite-journal', '.host-lock.sqlite-wal', '.host-lock.sqlite-shm']) {
    privateFile(path.join(dir, name), { optional: true });
  }
}

// In-process witness only. Never grant a new lock from an arbitrary caller
// object/path; the existing exclusive SQLite connection is the sole owner.
// Portable admission will use this while production native trust is off.
const heldRuntimeLocks = new WeakMap();
function lockIdentity(dir) {
  try {
    const canonical=fs.realpathSync.native(dir);
    const root=fs.lstatSync(canonical,{bigint:true});
    const file=fs.lstatSync(path.join(canonical,'.host-lock.sqlite'),{bigint:true});
    if(!root.isDirectory()||!file.isFile()||file.nlink!==1n||root.dev!==file.dev||
       (process.getuid&&(root.uid!==BigInt(process.getuid())||file.uid!==BigInt(process.getuid()))))return null;
    return {canonical,rootDev:root.dev,rootIno:root.ino,lockDev:file.dev,lockIno:file.ino};
  }catch{return null;}
}
const sameLockIdentity=(a,b)=>a&&b&&a.canonical===b.canonical&&a.rootDev===b.rootDev&&a.rootIno===b.rootIno&&a.lockDev===b.lockDev&&a.lockIno===b.lockIno;
export function isCurrentRuntimeLock(handle,canonicalDir) {
  if(typeof canonicalDir!=='string'||!handle||typeof handle!=='object')return false;
  const evidence=heldRuntimeLocks.get(handle);
  if(!evidence||canonicalDir!==evidence.identity.canonical)return false;
  try{return evidence.active()&&sameLockIdentity(evidence.identity,lockIdentity(canonicalDir))===true;}
  catch{return false;}
}

export function acquireRuntimeLock(dir,{existingOnly=false}={}) {
  if(typeof existingOnly!=='boolean')throw lifecycleError('UNSAFE_RUNTIME','Invalid runtime lock mode');
  const lockPath = path.join(dir, '.host-lock.sqlite');
  // Create with restrictive mode; never remove the persistent lock file.
  if(!existingOnly){
    try { const fd = fs.openSync(lockPath, fs.constants.O_CREAT|fs.constants.O_EXCL|fs.constants.O_WRONLY, 0o600); fs.closeSync(fd); }
    catch (e) { if (e.code !== 'EEXIST') throw e; }
  }
  privateFile(lockPath, { restrict: !existingOnly });
  if(existingOnly&&process.platform!=='win32'&&(fs.lstatSync(lockPath).mode&0o777)!==0o600)
    throw lifecycleError('UNSAFE_RUNTIME','Existing lock must be private');
  const beforeIdentity=lockIdentity(dir);
  let db;
  try {
    db = new DatabaseSync(lockPath);
    db.exec('PRAGMA busy_timeout=0; BEGIN EXCLUSIVE;');
  } catch (e) {
    try { db?.close(); } catch {}
    if (e.errcode === 5 || e.errcode === 6 || /locked|busy/i.test(String(e.message))) {
      throw lifecycleError('RUNTIME_IN_USE', 'Another Axis host owns this runtime');
    }
    throw e;
  }
  let released = false;
  const handle = {
    release() {
      if (released) return;
      released = true;
      heldRuntimeLocks.delete(handle);
      try { db.exec('ROLLBACK'); } finally { db.close(); }
    },
  };
  const afterIdentity=lockIdentity(dir);
  if(sameLockIdentity(beforeIdentity,afterIdentity))
    heldRuntimeLocks.set(handle,{identity:afterIdentity,active:()=>!released&&db.isTransaction===true});
  return handle;
}

export const challenge = () => randomBytes(32).toString('hex');
const mac = (key, value) => createHmac('sha256', key).update(value,'utf8').digest('hex');
const validHex = value => typeof value === 'string' && /^[0-9a-f]{64}$/.test(value);
function equal(a,b) {
  return validHex(a) && validHex(b) && timingSafeEqual(Buffer.from(a,'hex'),Buffer.from(b,'hex'));
}
export function runtimeIdentity(token) {
  return mac(token, 'axis/runtime-identity/v1');
}
function proofText(runtimeId, instanceId, port, nonce) {
  return ['axis/host-proof/v1',runtimeId,instanceId,String(port),nonce].join('\n');
}
function stopText(runtimeId, instanceId, port, nonce) {
  return ['axis/host-stop/v1',runtimeId,instanceId,String(port),nonce].join('\n');
}
function journalProofText(runtimeId, instanceId, port, nonce, journalId) {
  return ['axis/journal-proof/v1',runtimeId,instanceId,String(port),nonce,journalId].join('\n');
}

export function makeHostIdentity(token, port, instanceId = challenge(), journalId = null) {
  if(!validHex(instanceId))throw lifecycleError('BAD_INSTANCE','Invalid host instance');
  if(journalId!==null&&!validHex(journalId))throw lifecycleError('BAD_JOURNAL','Invalid journal identity');
  const runtimeId = runtimeIdentity(token);
  let stopping = false;
  return {
    runtimeId, instanceId, port, journalId,
    proof(nonce) {
      if (!validHex(nonce)) throw lifecycleError('BAD_CHALLENGE','Invalid host challenge');
      const v1={runtimeId,instanceId,port,nonce,proof:mac(token,proofText(runtimeId,instanceId,port,nonce))};
      if(journalId===null)return v1;
      return {...v1,journalId,journalProof:mac(token,journalProofText(runtimeId,instanceId,port,nonce,journalId))};
    },
    authorizeStop(request) {
      if (stopping || request?.runtimeId !== runtimeId || request?.instanceId !== instanceId ||
          request?.port !== port || !validHex(request?.nonce) ||
          !equal(request?.proof,mac(token,stopText(runtimeId,instanceId,port,request.nonce)))) return false;
      stopping = true;
      return true;
    }
  };
}

export function verifyHostProof(token, port, nonce, reply) {
  const expectedId = runtimeIdentity(token);
  return validHex(nonce) && reply?.runtimeId === expectedId && validHex(reply?.instanceId) &&
    reply?.port === port && reply?.nonce === nonce &&
    equal(reply?.proof,mac(token,proofText(expectedId,reply.instanceId,port,nonce)));
}

export function verifyJournalProof(token,port,nonce,reply) {
  return verifyHostProof(token,port,nonce,reply) && validHex(reply?.journalId) &&
    equal(reply?.journalProof,mac(token,journalProofText(reply.runtimeId,reply.instanceId,port,nonce,reply.journalId)));
}

export function makeStopProof(token, identity, nonce = challenge()) {
  if (identity.runtimeId !== runtimeIdentity(token) || !validHex(identity.instanceId) ||
      !validHex(nonce) || !Number.isInteger(identity.port)) throw lifecycleError('UNKNOWN_HOST','Cannot stop unverified host');
  return {
    runtimeId: identity.runtimeId, instanceId: identity.instanceId, port: identity.port, nonce,
    proof: mac(token,stopText(identity.runtimeId,identity.instanceId,identity.port,nonce))
  };
}
