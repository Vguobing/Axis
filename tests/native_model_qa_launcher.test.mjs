// Stub is signed but never launched. Swift test CLI uses fake opener only.
import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,chmodSync,writeFileSync,rmSync} from 'node:fs';
import {createServer} from 'node:net';
import {once} from 'node:events';
import {spawnSync} from 'node:child_process';
import {join} from 'node:path';
import {signedFixture,command} from './native_model_signed_stub_fixture.mjs';
test('native Swift SDK launcher: actual signed stub manifest and fake opener, no actual app/model', {skip:process.platform!=='darwin'},async t=>{
  const i=signedFixture(t);
  const socketRoot=mkdtempSync('/private/tmp/axis-offline-probe.');chmodSync(socketRoot,0o700);
  const socket=join(socketRoot,'proxy.sock'),server=createServer(()=>{assert.fail('guard must never connect');});
  server.listen(socket);await once(server,'listening');chmodSync(socket,0o600);
  t.after(async()=>{await new Promise(r=>server.close(r));rmSync(socketRoot,{recursive:true,force:true});});
  writeFileSync(join(i.root,'test-manifest.json'),JSON.stringify(i),{mode:0o600});
  const executable=join(i.root,'swift-launcher-unit-test');
  command('/usr/bin/xcrun',['swiftc','-parse-as-library','-warnings-as-errors','-D','AXIS_NATIVE_QA_CHANNEL_TEST','apps/axis_client/macos/Runner/AxisNativeModelQALauncher.swift','apps/axis_client/macos/Runner/AxisNativeModelQAChannel.swift',
    'tests/native-model-qa-launcher-test.swift','-o',executable]);
  const result=spawnSync(executable,[i.root,socket],{encoding:'utf8',timeout:10000});
  assert.equal(result.status,0,(result.stderr??'').split('\n').slice(0,3).join('\n'));
  assert.match(result.stdout,/PASS .*NO APP\/MODEL/);
});
