// Detect missing modules in the independent macOS helper's explicit copy list.
// Import only the packaged copy; no listener, user runtime, or real data.
import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, copyFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

test('macOS helper copy list includes the complete local server module graph', async t => {
  const script = await readFile(new URL('../scripts/package-host-helper.sh', import.meta.url), 'utf8');
  const line = /^for f in ([a-z0-9_. -]+); do$/m.exec(script);
  assert.ok(line, 'explicit source copy list changed; adapt the dependency test');
  const names = line[1].split(' ');
  const dir = await mkdtemp(join(tmpdir(), 'axis-packaged-host-test-'));
  t.after(() => rm(dir, {recursive:true, force:true}));
  for (const name of names) await copyFile(new URL('../services/host/'+name, import.meta.url), join(dir,name));
  const host = await import(pathToFileURL(join(dir,'server.mjs')));
  assert.equal(typeof host.start,'function');
  // Controller modules are packaged now, but ordinary startup remains
  // closed: import itself never binds a listener or creates material.
  for(const name of ['remote_transport.mjs','remote_store_bridge.mjs','remote_listener.mjs','remote_certificate.mjs','remote_control.mjs']) assert.ok(names.includes(name));
});
