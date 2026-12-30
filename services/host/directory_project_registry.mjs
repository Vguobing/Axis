// Isolated host-side registration metadata boundary. No route, engine, file
// listing, content reads, cwd changes, or sandbox grant. Authority callbacks
// belong to trusted local IPC/UI and MUST validate a local authenticated admin
// and explicit intent bound to the operation payload, not client role strings.
// Callers own a private, transactional SQLite connection and its durability.
// The existing AxisStore journal and user_version are deliberately untouched.
//
// Identity is the exact native canonical POSIX path and dev/inode/birthtime
// of every ancestor, including the final directory. Refuse missing identity,
// symlinks, aliases and observable replacement. Node's path-based APIs cannot
// atomically traverse/openat each component or fence a *future* file access;
// this module is metadata attestation only, not a filesystem security sandbox.
// Any eventual use must implement a separately reviewed descriptor-based
// access gate (including child symlinks), never trust registration alone.
import {
  constants, lstatSync, fstatSync, openSync, closeSync, realpathSync,
} from 'node:fs';
import { posix as path } from 'node:path';
import { createHash } from 'node:crypto';

const ID = /^[A-Za-z0-9_-]{1,128}$/;
const HEX = /^[0-9a-f]{64}$/;
const DECIMAL = /^[1-9][0-9]{0,31}$/;
const MAX_PATH_BYTES = 4096;
const MAX_DEPTH = 256;
const validId = value => typeof value === 'string' && ID.exec(value)?.[0] === value;
const sha256 = value => createHash('sha256').update(value).digest('hex');

export class DirectoryProjectError extends Error {
  constructor(code) {
    super(code); // do not expose raw fs/SQL errors or private path names
    this.name = 'DirectoryProjectError';
    this.code = code;
  }
}
const fail = code => { throw new DirectoryProjectError(code); };
function fields(value, keys) {
  if (!value || typeof value !== 'object' ||
      ![Object.prototype, null].includes(Object.getPrototypeOf(value))) return null;
  const descriptors = Object.getOwnPropertyDescriptors(value);
  if (Reflect.ownKeys(descriptors).length !== keys.length ||
      keys.some(key => !Object.hasOwn(descriptors, key) ||
        !Object.hasOwn(descriptors[key], 'value'))) return null;
  return Object.fromEntries(keys.map(key => [key, descriptors[key].value]));
}
function validPath(p) {
  return typeof p === 'string' && p.startsWith('/') && p !== '/' &&
    !p.includes('\\') && !/[\u0000-\u001f\u007f]/.test(p) &&
    // No lossy UTF-8 encoding of unpaired surrogates.
    Buffer.from(p, 'utf8').toString('utf8') === p &&
    Buffer.byteLength(p, 'utf8') <= MAX_PATH_BYTES &&
    !p.endsWith('/') && path.normalize(p) === p &&
    p.split('/').slice(1).every(s => s && s !== '.' && s !== '..') &&
    p.split('/').length <= MAX_DEPTH + 1;
}
function identityInput(value) {
  const data = fields(value, ['device', 'inode', 'birthtimeNs', 'lineage']);
  return data &&
    [data.device, data.inode, data.birthtimeNs].every(v => typeof v === 'string' && DECIMAL.exec(v)?.[0] === v) &&
    typeof data.lineage === 'string' && HEX.exec(data.lineage)?.[0] === data.lineage
    ? Object.freeze(data) : null;
}
function identityFromStat(s) {
  if (!s.isDirectory() || s.isSymbolicLink()) fail('invalid_directory');
  const values = [s.dev, s.ino, s.birthtimeNs];
  if (values.some(v => typeof v !== 'bigint' || v <= 0n || !(DECIMAL.exec(v.toString())?.[0] === v.toString()))) {
    fail('invalid_directory');
  }
  return values.map(String);
}
function lineage(p) {
  let current = '/';
  const chain = [[current, ...identityFromStat(lstatSync(current, {bigint:true}))]];
  for (const segment of p.slice(1).split('/')) {
    current = path.join(current, segment);
    chain.push([current, ...identityFromStat(lstatSync(current, {bigint:true}))]);
  }
  return chain;
}
function capture(p) {
  if (!validPath(p) || process.platform === 'win32' ||
      !constants.O_DIRECTORY || !constants.O_NOFOLLOW) fail('invalid_directory');
  let fd;
  try {
    const before = lineage(p); // lstat rejects even a symlink in an ancestor
    if (realpathSync.native(p) !== p) fail('invalid_directory');
    // Open a directory descriptor for fstat only; no read/readdir or traversal
    // of its children. O_NOFOLLOW is for the final component only.
    fd = openSync(p, constants.O_RDONLY | constants.O_DIRECTORY | constants.O_NOFOLLOW);
    const observed = identityFromStat(fstatSync(fd, {bigint:true}));
    const after = lineage(p);
    if (realpathSync.native(p) !== p ||
        JSON.stringify(before) !== JSON.stringify(after) ||
        JSON.stringify(after.at(-1).slice(1)) !== JSON.stringify(observed)) {
      fail('invalid_directory');
    }
    const [device, inode, birthtimeNs] = observed;
    const ids = after.map(row => sha256(JSON.stringify(row.slice(1))));
    // A repeated identity in a directory lineage is ambiguous (e.g. certain
    // mount aliases). Refuse rather than infer independent workspace roots.
    if (new Set(ids).size !== ids.length) fail('invalid_directory');
    return Object.freeze({
      identity:Object.freeze({device, inode, birthtimeNs, lineage:sha256(JSON.stringify(after))}),
      ancestors:Object.freeze(ids.slice(0,-1)),
    });
  } catch {
    fail('invalid_directory');
  } finally {
    if (fd !== undefined) { try { closeSync(fd); } catch { fail('invalid_directory'); } }
  }
}
const sameIdentity = (a, b) =>
  a.device === b.device && a.inode === b.inode && a.birthtimeNs === b.birthtimeNs && a.lineage === b.lineage;
const sameObject = (a, b) =>
  a.device === b.device && a.inode === b.inode && a.birthtimeNs === b.birthtimeNs;
const objectKey = identity => sha256(JSON.stringify([identity.device, identity.inode, identity.birthtimeNs]));
const overlaps = (a, b) => a === b || a.startsWith(b + '/') || b.startsWith(a + '/');

export function createDirectoryProjectRegistry({db, journalId, authorizeLocalAdmin} = {}) {
  if (!db || typeof db.exec !== 'function' || typeof db.prepare !== 'function' ||
      typeof journalId !== 'string' || HEX.exec(journalId)?.[0] !== journalId ||
      typeof authorizeLocalAdmin !== 'function') fail('invalid_registry');
  let poisoned = false;
  function transaction(fn) {
    if (poisoned) fail('registry_unavailable');
    let active = false;
    try {
      db.exec('BEGIN IMMEDIATE');
      active = true;
      const result = fn();
      db.exec('COMMIT');
      active = false;
      return result;
    } catch (error) {
      if (active) {
        try { db.exec('ROLLBACK'); } catch { poisoned = true; }
      }
      if (error instanceof DirectoryProjectError && !poisoned) throw error;
      poisoned = true;
      fail('registry_unavailable');
    }
  }
  transaction(() => {
    const schema = db.prepare(
      "SELECT name,type FROM sqlite_schema WHERE name IN ('axis_directory_registry_meta','axis_directory_projects')"
    ).all();
    if (schema.length === 0) {
      db.exec(`
        CREATE TABLE axis_directory_registry_meta (
          singleton INTEGER PRIMARY KEY CHECK(singleton=1),
          journal_id TEXT NOT NULL,
          version INTEGER NOT NULL CHECK(version=1)
        );
        CREATE TABLE axis_directory_projects (
          project_id TEXT PRIMARY KEY,
          canonical_path TEXT NOT NULL,
          identity TEXT NOT NULL,
          ancestor_ids TEXT NOT NULL,
          state TEXT NOT NULL CHECK(state IN ('active','stale','revoked'))
        );
      `);
      db.prepare('INSERT INTO axis_directory_registry_meta VALUES (1,?,1)').run(journalId);
    } else {
      if (schema.length !== 2 || schema.some(r => r.type !== 'table')) fail('invalid_registry');
      assertJournal(false);
    }
  });
  function assertJournal(poisonOnMismatch = true) {
    const rows = db.prepare('SELECT singleton,journal_id,version FROM axis_directory_registry_meta').all();
    if (rows.length !== 1 || rows[0].singleton !== 1 ||
        rows[0].version !== 1 || rows[0].journal_id !== journalId) {
      if (poisonOnMismatch) poisoned = true;
      fail('invalid_registry');
    }
  }
  function scopedTransaction(fn) {
    return transaction(() => { assertJournal(); return fn(); });
  }

  // Fail closed on every operation if this connection's durable state cannot
  // be trusted. A DB writer is trusted, not an arbitrary/public caller.
  function requireAuthority(context, intent) {
    if (poisoned) fail('registry_unavailable');
    let decision;
    try { decision = authorizeLocalAdmin(context, Object.freeze(intent)); }
    catch { fail('local_admin_required'); }
    if (decision instanceof Promise) {
      Promise.prototype.then.call(decision, undefined, () => {});
    }
    if (decision !== true) fail('local_admin_required');
  }
  function decode(row) {
    if (!row) return null;
    let identity, ancestors;
    try {
      identity = identityInput(JSON.parse(row.identity));
      ancestors = JSON.parse(row.ancestor_ids);
    } catch { fail('invalid_registry'); }
    if (!validId(row.project_id) || !validPath(row.canonical_path) || !identity ||
        !Array.isArray(ancestors) || ancestors.length !== row.canonical_path.split('/').length-1 ||
        ancestors.some(a => typeof a !== 'string' || HEX.exec(a)?.[0] !== a) ||
        new Set(ancestors).size !== ancestors.length || ancestors.includes(objectKey(identity)) ||
        !['active', 'stale', 'revoked'].includes(row.state)) fail('invalid_registry');
    return Object.freeze({
      projectId:row.project_id, canonicalPath:row.canonical_path, identity,
      ancestors:Object.freeze(ancestors), state:row.state,
    });
  }
  const publicRecord = record => record ? Object.freeze({
    projectId:record.projectId, canonicalPath:record.canonicalPath,
    identity:record.identity, state:record.state,
  }) : null;
  const find = id => decode(db.prepare('SELECT * FROM axis_directory_projects WHERE project_id=?').get(id));
  function refresh(record) {
    if (!record || record.state !== 'active') return record;
    let matches = false;
    try {
      const observed = capture(record.canonicalPath);
      matches = sameIdentity(record.identity, observed.identity) &&
        JSON.stringify(record.ancestors) === JSON.stringify(observed.ancestors);
    }
    catch { /* inaccessible/missing/replaced path is never silently authorized */ }
    if (matches) return record;
    db.prepare("UPDATE axis_directory_projects SET state='stale' WHERE project_id=? AND state='active'").run(record.projectId);
    return Object.freeze({...record, state:'stale'});
  }

  function inspect(context, canonicalPath) {
    if (!validPath(canonicalPath)) fail('invalid_directory');
    requireAuthority(context, {operation:'inspect-directory', canonicalPath});
    return scopedTransaction(() => Object.freeze({canonicalPath, identity:capture(canonicalPath).identity}));
  }
  function register(context, request) {
    const data = fields(request, ['projectId', 'canonicalPath', 'identity']);
    const identity = data && identityInput(data.identity);
    if (!data || !validId(data.projectId) || !validPath(data.canonicalPath) || !identity) {
      fail('invalid_registration');
    }
    const {projectId, canonicalPath} = data;
    requireAuthority(context, {operation:'register-directory', projectId, canonicalPath, identity});
    return scopedTransaction(() => {
      if (find(projectId)) fail('project_conflict'); // permanent ID tombstones
      const observed = capture(canonicalPath);
      if (!sameIdentity(identity, observed.identity)) fail('directory_changed');
      for (const row of db.prepare("SELECT * FROM axis_directory_projects WHERE state='active'").all()) {
        const prior = decode(row);
        // Do not associate the same directory or nested workspace with two
        // active project IDs, even if the user supplies a different label.
        if (sameObject(prior.identity, observed.identity) ||
            observed.ancestors.includes(objectKey(prior.identity)) ||
            prior.ancestors.includes(objectKey(observed.identity)) ||
            overlaps(prior.canonicalPath, canonicalPath)) {
          fail('project_conflict');
        }
      }
      // Re-sample before the durable commit. This is evidence of the identity
      // observed now, not a lock against subsequent filesystem mutation.
      if (!sameIdentity(observed.identity, capture(canonicalPath).identity)) fail('directory_changed');
      db.prepare("INSERT INTO axis_directory_projects VALUES (?,?,?,?,'active')")
        .run(projectId, canonicalPath, JSON.stringify(observed.identity), JSON.stringify(observed.ancestors));
      return publicRecord(find(projectId));
    });
  }
  // Internal status gate only; never returns a path, descriptor or read grant.
  // Persist stale state on first observed mismatch. No automatic revival even
  // if the original path and inode later reappear.
  function isCurrent(projectId) {
    if (!validId(projectId) || poisoned) return false;
    try { return scopedTransaction(() => refresh(find(projectId))?.state === 'active'); }
    catch { poisoned = true; return false; }
  }
  function getRegistration(context, projectId) {
    if (!validId(projectId)) fail('invalid_registration');
    requireAuthority(context, {operation:'view-directory-registration', projectId});
    return scopedTransaction(() => publicRecord(refresh(find(projectId))));
  }
  function revoke(context, projectId) {
    if (!validId(projectId)) fail('invalid_registration');
    requireAuthority(context, {operation:'revoke-directory-registration', projectId});
    return scopedTransaction(() => {
      const record = find(projectId);
      if (!record) return false;
      if (record.state !== 'revoked') {
        db.prepare("UPDATE axis_directory_projects SET state='revoked' WHERE project_id=?").run(projectId);
      }
      return true;
    });
  }
  return Object.freeze({inspect, register, isCurrent, getRegistration, revoke});
}
