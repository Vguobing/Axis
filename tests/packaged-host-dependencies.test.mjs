// Detect missing modules in the independent macOS helper's explicit copy list.
// Import only the packaged copy; no listener, user runtime, or real data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, copyFile, rm, unlink } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

async function packagedNames() {
  const script = await readFile(new URL('../scripts/package-host-helper.sh', import.meta.url), 'utf8');
  const line = /^for f in ([a-z0-9_. -]+); do$/m.exec(script);
  assert.ok(line, 'explicit source copy list changed; adapt the dependency test');
  return line[1].split(' ');
}
async function packageCopy(t,names) {
  const dir = await mkdtemp(join(tmpdir(), 'axis-packaged-host-test-'));
  t.after(() => rm(dir, {recursive:true, force:true}));
  for (const name of names) await copyFile(new URL('../services/host/'+name, import.meta.url), join(dir,name));
  return dir;
}

test('macOS helper copy list includes the complete local server and manager module graph', async t => {
  const names=await packagedNames(),dir=await packageCopy(t,names);
  const manager=await import(pathToFileURL(join(dir,'host-manager.mjs')));
  assert.equal(typeof manager.ensure,'function');
  const host = await import(pathToFileURL(join(dir,'server.mjs')));
  assert.equal(typeof host.start,'function');
  // Controller modules are packaged now, but ordinary startup remains
  // closed: import itself never binds a listener or creates material.
  for(const name of ['remote_transport.mjs','remote_store_bridge.mjs','remote_listener.mjs','remote_certificate.mjs','remote_control.mjs']) assert.ok(names.includes(name));
});

test('ordinary helper omissions fail during actual packaged module import and fixtures stay excluded',async t=>{
  const names=await packagedNames();
  assert.ok(names.includes('remote_workspace_guard_schema.mjs'));
  for(const denied of ['remote_workspace_message_v2.mjs','remote_workspace_migration_v11.mjs','remote_workspace_schema_v11.mjs','ordinary_schema_evidence.mjs','portable_runtime_admission.mjs','provider_recovery_runtime_fixture.mjs']) assert.ok(!names.includes(denied));
  const dir=await packageCopy(t,names);
  await unlink(join(dir,'remote_workspace_guard_schema.mjs'));
  // The manager spawns server.mjs via a fixed new URL rather than importing it.
  // Import the packaged server directly to exercise the actual ESM loader.
  await assert.rejects(import(pathToFileURL(join(dir,'server.mjs'))),error=>error?.code==='ERR_MODULE_NOT_FOUND'&&String(error.message).includes('remote_workspace_guard_schema.mjs'));
});

test('development helper, portable stage, release audit and native resolver require exactly the same modules',async()=>{
  const names=(await packagedNames()).sort();
  assert.equal(names.length,new Set(names).size);
  const checks=[
    ['prepare-portable-host-stage.py',/^MODULES = tuple\(sorted\(\(([^]*?)\)\)\)/m],
    ['audit-release-artifact.py',/^MODULES = tuple\(sorted\(\(([^]*?)\)\)\)/m],
    ['AxisPortableHostResolver.swift',/private static let moduleNames = \[([^]*?)\]/]
  ];
  for(const [filename,pattern] of checks){
    const text=await readFile(new URL('../scripts/'+filename,import.meta.url),'utf8');
    const body=pattern.exec(text)?.[1];assert.ok(body,filename+' exact list missing');
    const actual=[...body.matchAll(/['"]([a-z0-9_.-]+\.mjs)['"]/g)].map(match=>match[1]).sort();
    assert.deepEqual(actual,names,filename+' closure mismatch');
  }
});
