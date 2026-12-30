// Stub is signed but never launched. Swift test CLI uses fake opener only.
import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,chmodSync,writeFileSync,rmSync,mkdirSync,copyFileSync,realpathSync} from 'node:fs';
import {createServer} from 'node:net';
import {once} from 'node:events';
import {spawnSync} from 'node:child_process';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {createHash} from 'node:crypto';
import {signedFixture,command} from './native_model_signed_stub_fixture.mjs';
test('native Swift SDK launcher: actual signed stub manifest and fake opener, no actual app/model', {skip:process.platform!=='darwin'},async t=>{
  const i=signedFixture(t);
  const socketRoot=mkdtempSync('/private/tmp/axis-offline-probe.');chmodSync(socketRoot,0o700);
  const socket=join(socketRoot,'proxy.sock'),server=createServer(()=>{assert.fail('guard must never connect');});
  server.listen(socket);await once(server,'listening');chmodSync(socket,0o600);
  t.after(async()=>{await new Promise(r=>server.close(r));rmSync(socketRoot,{recursive:true,force:true});});
  writeFileSync(join(i.root,'test-manifest.json'),JSON.stringify(i),{mode:0o600});
  // Signed outer stub profiles are inspected as Bundle objects only,
  // never launched. No real runtime or credential is created/read.
  const runtime=mkdtempSync(join(tmpdir(),'axis-native-qa-http-fixture-'));
  chmodSync(runtime,0o700);t.after(()=>rmSync(runtime,{recursive:true,force:true}));
  const wrongRoot=mkdtempSync(join(tmpdir(),'axis-nonfixture-root-'));
  t.after(()=>rmSync(wrongRoot,{recursive:true,force:true}));
  const scope={journalId:'a'.repeat(64),runtimeId:'b'.repeat(64),instanceId:'c'.repeat(64),actorId:'host-admin',
    projectId:'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',sessionId:'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    requestId:'d'.repeat(64),approvalId:'a'.repeat(64),engineId:'llama-cpp-local',modelId:'qwen2.5-coder:0.5b-instruct-q4_k_m',
    modelDigest:'1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32',modelBytes:491400064,
    inputDigest:createHash('sha256').update('Return only the integer: 17 + 25 = ?').digest('hex'),manifestDigest:i.manifestDigest};
  function outer(name,id,root,mode='launch'){
    const app=join(i.root,name+'.app'),mac=join(app,'Contents/MacOS');mkdirSync(mac,{recursive:true});
    copyFileSync(join(i.root,'AxisLocalModelQA.app/Contents/MacOS/AxisLocalModelQA'),join(mac,'Stub'));
    const plist=join(app,'Contents/Info.plist');
    writeFileSync(plist,JSON.stringify({CFBundleIdentifier:id,CFBundleExecutable:'Stub',CFBundlePackageType:'APPL',
      AxisNativeModelQATestEnabled:true,AxisNativeModelQATestMode:mode,AxisNativeModelQATestManifest:i,AxisNativeModelQATestScope:scope,
      AxisNativeModelQATestPort:8788,AxisNativeModelQATestRuntimeRoot:realpathSync.native(root)}));
    command('/usr/bin/plutil',['-convert','xml1',plist]);command('/usr/bin/codesign',['--force','--sign','-',app]);
    return app;
  }
  const dedicated=outer('DedicatedQA','com.axis.local.nativeModelQAClient',runtime);
  const ordinary=outer('Ordinary','com.axis.local.axisClient',runtime);
  const wrong=outer('WrongRuntime','com.axis.local.nativeModelQAClient',wrongRoot);
  const availabilityRoot=mkdtempSync('/private/tmp/axis-native-qa-http-fixture-');chmodSync(availabilityRoot,0o700);t.after(()=>rmSync(availabilityRoot,{recursive:true,force:true}));
  const availability=outer('AvailabilityOnly','com.axis.local.nativeModelQAClient',availabilityRoot,'availability-only');
  const executable=join(i.root,'swift-launcher-unit-test');
  command('/usr/bin/xcrun',['swiftc','-parse-as-library','-warnings-as-errors','-D','AXIS_NATIVE_QA_CHANNEL_TEST','apps/axis_client/macos/Runner/AxisNativeModelQALauncher.swift','apps/axis_client/macos/Runner/AxisNativeModelQAChannel.swift','apps/axis_client/macos/Runner/AxisNativeModelQAVerifier.swift',
    'tests/native-model-qa-launcher-test.swift','-o',executable]);
  const result=spawnSync(executable,[i.root,socket,dedicated,ordinary,wrong,availability],{encoding:'utf8',timeout:10000});
  assert.equal(result.status,0,(result.stderr??'').split('\n').slice(0,3).join('\n'));
  assert.match(result.stdout,/PASS .*NO APP\/MODEL/);
});
