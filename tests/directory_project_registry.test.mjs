import assert from 'node:assert/strict';
import test from 'node:test';
import { DatabaseSync } from 'node:sqlite';
import {
  mkdtempSync, mkdirSync, renameSync, rmdirSync, symlinkSync, realpathSync,
  rmSync, chmodSync, writeFileSync, readFileSync, existsSync,
} from 'node:fs';
import { randomBytes } from 'node:crypto';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  createDirectoryProjectRegistry, DirectoryProjectError,
} from '../services/host/directory_project_registry.mjs';

const journal = () => randomBytes(32).toString('hex');
const code = expected => error =>
  error instanceof DirectoryProjectError && error.code === expected;

function fixture(t, userVersion = 2) {
  const temporary = mkdtempSync(join(tmpdir(), 'axis-directory-registry-'));
  const root = realpathSync.native(temporary);
  const dbPath = join(root, 'fixture.sqlite');
  const journalId = journal(), localAdmin = Object.freeze({}), calls = [];
  let db, registry, allowed = () => true;
  function authorizeLocalAdmin(ctx, intent) {
    // Represents a trusted local-IPC authority, NOT request body role fields.
    calls.push({ctx, intent});
    return ctx === localAdmin && allowed(intent) === true;
  }
  function reopen() {
    db?.close();
    db = new DatabaseSync(dbPath);
    chmodSync(dbPath, 0o600);
    db.exec(`PRAGMA synchronous=FULL; PRAGMA journal_mode=WAL; PRAGMA user_version=${userVersion};`);
    registry = createDirectoryProjectRegistry({db, journalId, authorizeLocalAdmin});
    return registry;
  }
  reopen();
  t.after(() => {
    db?.close();
    rmSync(temporary, {recursive:true, force:true});
  });
  const project = name => {
    const p = join(root, name);
    mkdirSync(p, {recursive:true});
    return p;
  };
  const register = (projectId, p) =>
    registry.register(localAdmin, {projectId, ...registry.inspect(localAdmin, p)});
  return {
    root, dbPath, journalId, localAdmin, calls, project, register, reopen,
    get db() { return db; },
    get registry() { return registry; },
    setAllowed(fn) { allowed = fn; },
  };
}

test('durable exact registration survives reopening, directory contents unchanged and not a read grant', t => {
  const f = fixture(t), p = f.project('Project');
  const item = join(p, 'fixture.txt');
  writeFileSync(item, 'synthetic content');
  const record = f.register('p1', p);
  assert.deepEqual(Object.keys(record).sort(), ['canonicalPath','identity','projectId','state']);
  assert.equal(record.canonicalPath, p);
  assert.equal(record.state, 'active');
  assert.ok(Object.isFrozen(record) && Object.isFrozen(record.identity));
  assert.match(record.identity.device, /^[1-9][0-9]*$/);
  assert.match(record.identity.inode, /^[1-9][0-9]*$/);
  assert.match(record.identity.birthtimeNs, /^[1-9][0-9]*$/);
  assert.match(record.identity.lineage, /^[0-9a-f]{64}$/);
  assert.equal(f.registry.isCurrent('p1'), true);
  assert.equal(f.registry.isCurrent('missing'), false);
  // Adding ordinary children doesn't change registered directory identity.
  writeFileSync(join(p, 'new.txt'), 'new fixture-only item');
  assert.equal(f.registry.isCurrent('p1'), true);
  assert.equal(readFileSync(item, 'utf8'), 'synthetic content');
  const reopened = f.reopen();
  assert.deepEqual(reopened.getRegistration(f.localAdmin, 'p1'), record);
  assert.equal(reopened.isCurrent('p1'), true);
  assert.equal(f.db.prepare('PRAGMA user_version').get().user_version, 2);
});

test('coherent v3 caller journal remains v3; mismatched journal and incomplete registry rejected', t => {
  const f = fixture(t, 3);
  f.register('p1', f.project('Project'));
  assert.equal(f.db.prepare('PRAGMA user_version').get().user_version, 3);
  assert.throws(() => createDirectoryProjectRegistry({
    db:f.db, journalId:journal(), authorizeLocalAdmin:() => true,
  }), code('invalid_registry'));
  assert.equal(f.registry.isCurrent('p1'), true);
  const bad = new DatabaseSync(':memory:');
  try {
    bad.exec('CREATE TABLE axis_directory_projects (id TEXT)');
    assert.throws(() => createDirectoryProjectRegistry({
      db:bad, journalId:journal(), authorizeLocalAdmin:() => true,
    }), code('invalid_registry'));
  } finally { bad.close(); }
});

test('requires explicit local admin authority before probing valid path or changing durable state', t => {
  const f = fixture(t), p = f.project('Project'), fake = {id:'host-admin',role:'admin',local:true};
  const {registry:r, localAdmin:admin} = f;
  assert.throws(() => r.inspect(fake, p), code('local_admin_required'));
  // Missing path still denies before filesystem probing instead of existence disclosure.
  assert.throws(() => r.inspect(fake, join(f.root, 'missing')), code('local_admin_required'));
  const inspected = r.inspect(admin, p);
  assert.equal(f.calls.at(-1).intent.operation, 'inspect-directory');
  assert.throws(() => r.register(fake, {projectId:'p1', ...inspected}), code('local_admin_required'));
  f.setAllowed(intent => intent.operation === 'inspect-directory');
  assert.throws(() => r.register(admin, {projectId:'p1', ...inspected}), code('local_admin_required'));
  f.setAllowed(intent => intent.operation === 'register-directory' &&
    intent.projectId === 'p1' && intent.canonicalPath === p &&
    intent.identity.lineage === inspected.identity.lineage);
  const record = r.register(admin, {projectId:'p1', ...inspected});
  assert.deepEqual(record.identity, inspected.identity);
  assert.ok(Object.isFrozen(f.calls.at(-1).intent));
  assert.throws(() => r.getRegistration(admin, 'p1'), code('local_admin_required'));
  assert.throws(() => r.revoke(admin, 'p1'), code('local_admin_required'));
  assert.throws(() => r.getRegistration(fake, 'p1'), code('local_admin_required'));
  assert.throws(() => r.revoke(fake, 'p1'), code('local_admin_required'));
  assert.equal(r.isCurrent('p1'), true);
  const asyncDb = new DatabaseSync(':memory:');
  try {
    const asyncRegistry = createDirectoryProjectRegistry({
      db:asyncDb, journalId:journal(), authorizeLocalAdmin:async () => true,
    });
    assert.throws(() => asyncRegistry.inspect(admin, p), code('local_admin_required'));
  } finally { asyncDb.close(); }
});

test('lexical aliases, symlink final/ancestor, case alias, file and removed paths are rejected', t => {
  const f = fixture(t), p = f.project('MixedName'), r = f.registry, admin = f.localAdmin;
  const child = join(p, 'Child');
  mkdirSync(child);
  const link = join(f.root, 'alias');
  symlinkSync(p, link);
  const file = join(f.root, 'file');
  writeFileSync(file, 'fixture');
  for (const candidate of [
    '..', '.', '/', 'relative', p+'/', p+'/../MixedName',
    f.root+'//MixedName', f.root+'/./MixedName', link, link+'/Child',
    file, join(f.root,'absent'), p+'\u0000', p+'\n',
  ]) {
    assert.throws(() => r.inspect(admin, candidate), code('invalid_directory'));
  }
  // APFS case/Unicode normalization aliases cannot silently enlarge scope.
  const alias = join(f.root, 'mixedname');
  assert.throws(() => r.inspect(admin, alias), code('invalid_directory'));
  // Input through a symlink in an ancestor outside the final component fails.
  assert.throws(() => r.inspect(admin, link+'/Child'), code('invalid_directory'));
  assert.ok(!existsSync(join(f.root, 'absent')));
  assert.equal(r.isCurrent('p1'), false);
});

test('registration rejects a changed directory after inspection, and active aliases/nested overlap', t => {
  const f = fixture(t), p = f.project('Project'), r = f.registry, admin = f.localAdmin;
  const inspected = r.inspect(admin, p);
  renameSync(p, join(f.root, 'Old'));
  mkdirSync(p);
  assert.throws(() => r.register(admin, {projectId:'p1',...inspected}), code('directory_changed'));
  assert.equal(r.isCurrent('p1'), false);
  const registered = f.register('p1', p);
  assert.notEqual(registered.identity.inode, inspected.identity.inode);
  assert.throws(() => f.register('p1', p), code('project_conflict'));
  assert.throws(() => f.register('p2', p), code('project_conflict'));
  const child = join(p, 'Child');
  mkdirSync(child);
  assert.throws(() => f.register('p3', child), code('project_conflict'));
  assert.throws(() => f.register('p4', f.root), code('project_conflict'));
});

test('detected rename/replacement permanently stales original ID across reopening; explicit new ID only', t => {
  const f = fixture(t), p = f.project('Project'), original = f.register('p1', p);
  const moved = join(f.root, 'Moved');
  renameSync(p, moved);
  mkdirSync(p);
  assert.equal(f.registry.isCurrent('p1'), false);
  assert.equal(f.registry.getRegistration(f.localAdmin,'p1').state, 'stale');
  rmdirSync(p);
  renameSync(moved, p);
  assert.deepEqual(f.registry.inspect(f.localAdmin,p).identity, original.identity);
  const r = f.reopen();
  assert.equal(r.isCurrent('p1'), false);
  assert.equal(r.getRegistration(f.localAdmin,'p1').state, 'stale');
  assert.throws(() => f.register('p1', p), code('project_conflict'));
  const newRecord = f.register('p2', p);
  assert.equal(newRecord.state, 'active');
  assert.equal(r.isCurrent('p2'), true);
  assert.equal(r.isCurrent('p1'), false);
});

test('removed directory, symlink substitution and ancestor replacement invalidate metadata', t => {
  const f = fixture(t), p = f.project('Parent/Leaf'), other = f.project('Other');
  f.register('removed', other);
  rmdirSync(other);
  assert.equal(f.registry.isCurrent('removed'), false);
  mkdirSync(other);
  assert.equal(f.registry.isCurrent('removed'), false);
  f.register('nested', p);
  // Move original ancestor aside, create new parent and move exact leaf back.
  const parent = join(f.root,'Parent'), prior = join(f.root,'Prior');
  const previous = f.registry.getRegistration(f.localAdmin,'nested').identity;
  renameSync(parent, prior);
  mkdirSync(parent);
  renameSync(join(prior,'Leaf'), p);
  const now = f.registry.inspect(f.localAdmin,p).identity;
  assert.equal(now.inode, previous.inode);
  assert.equal(now.device, previous.device);
  assert.notEqual(now.lineage, previous.lineage);
  assert.equal(f.registry.isCurrent('nested'), false);
  const another = f.project('Another');
  f.register('symlinked', another);
  rmdirSync(another);
  symlinkSync(p, another);
  assert.equal(f.registry.isCurrent('symlinked'), false);
});

test('explicit revoke is durable, old ID cannot be revived and invalid fields cannot alter state', t => {
  const f = fixture(t), p = f.project('Project'), r = f.registry, admin = f.localAdmin;
  const inspected = r.inspect(admin,p);
  assert.throws(() => r.register(admin, {projectId:'#label',...inspected}), code('invalid_registration'));
  assert.throws(() => r.register(admin, {projectId:'p1',...inspected,role:'admin'}), code('invalid_registration'));
  assert.throws(() => r.register(admin, {projectId:'p1',...inspected,
    identity:{...inspected.identity, inode:'0'}}), code('invalid_registration'));
  assert.throws(() => r.register(admin, {projectId:'p1',...inspected,
    identity:{...inspected.identity, lineage:'a'.repeat(64)}}), code('directory_changed'));
  assert.equal(r.isCurrent('p1'), false);
  f.register('p1',p);
  assert.equal(r.revoke(admin,'p1'), true);
  assert.equal(r.revoke(admin,'p1'), true);
  assert.equal(r.revoke(admin,'absent'), false);
  assert.equal(f.reopen().getRegistration(admin,'p1').state, 'revoked');
  assert.equal(f.registry.isCurrent('p1'), false);
  assert.throws(() => f.register('p1',p), code('project_conflict'));
  assert.equal(f.registry.isCurrent('p1'), false);
});

test('corrupted registry fails closed without returning path access', t => {
  const f = fixture(t), p = f.project('Project');
  f.register('p1',p);
  // Simulate an invalid identity row; this is a trusted disposable DB fixture.
  f.db.prepare("UPDATE axis_directory_projects SET identity='malformed' WHERE project_id='p1'").run();
  assert.equal(f.registry.isCurrent('p1'), false);
  assert.throws(() => f.registry.inspect(f.localAdmin,p), code('registry_unavailable'));
  assert.equal(f.registry.isCurrent('p1'), false);
});

test('live journal replacement invalidates the registry and closed connection never approves', t => {
  const f = fixture(t), p = f.project('Project');
  f.register('p1', p);
  f.db.prepare('UPDATE axis_directory_registry_meta SET journal_id=? WHERE singleton=1').run(journal());
  assert.equal(f.registry.isCurrent('p1'), false);
  // Even restoration of the expected value does not re-enable a poisoned instance.
  f.db.prepare('UPDATE axis_directory_registry_meta SET journal_id=? WHERE singleton=1').run(f.journalId);
  assert.equal(f.registry.isCurrent('p1'), false);
  assert.throws(() => f.registry.getRegistration(f.localAdmin,'p1'), code('registry_unavailable'));
  const closed = new DatabaseSync(':memory:');
  const r = createDirectoryProjectRegistry({
    db:closed, journalId:journal(), authorizeLocalAdmin:() => true,
  });
  const approved = r.inspect(null,p);
  r.register(null,{projectId:'p1',...approved});
  closed.close();
  assert.equal(r.isCurrent('p1'), false);
  assert.throws(() => r.inspect(null,p), code('registry_unavailable'));
});
