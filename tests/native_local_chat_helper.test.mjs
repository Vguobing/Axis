// This suite does not construct, link, sign or launch a local-model helper.
// The only executed binary is a pure synthetic private-file protocol fixture.
import test from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync,spawnSync} from 'node:child_process';
import {mkdtempSync,chmodSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
const gate={skip:process.platform!=='darwin'?'Apple SDK required':false};
test('local chat isolated wire controls, exact bounded terminal and private file atomicity',gate,t=>{
  const root=mkdtempSync(join(tmpdir(),'axis-native-chat-helper-contract-'));chmodSync(root,0o700);t.after(()=>rmSync(root,{recursive:true,force:true}));
  const fixture=join(root,'fixture');
  execFileSync('/usr/bin/clang',['-Wall','-Wextra','-Werror','-Wno-deprecated-declarations','-O2',resolve('tests/native-local-chat-container-test.c'),resolve('services/host/native/local_chat_contract.c'),'-o',fixture],{stdio:'inherit'});
  const output=execFileSync(fixture,[],{encoding:'utf8',env:{PATH:'/usr/bin:/bin'}});
  assert.match(output,/PASS bounded signed control/);assert.match(output,/PASS exact EOG\/length terminal/);assert.match(output,/PASS isolated private file protocol/);
});
test('actual AppKit local chat helper SDK typecheck, default disabled and future linkage only',gate,()=>{
  const source=resolve('services/host/native/local_chat_qa_app.m');
  const common=['-Wall','-Wextra','-Werror','-Wno-deprecated-declarations','-fobjc-arc','-fsyntax-only'];
  execFileSync('/usr/bin/clang',[...common,'-DAXIS_LOCAL_MODEL_PROFILE_LIGHT=1',source],{stdio:'inherit'});
  // This checks types only; deliberately does not provide a verifier/key,
  // link, sign, run native helper or read a model. Macro alone must not
  // be sufficient for a real link (extern receiver functions unresolved).
  execFileSync('/usr/bin/clang',[...common,'-DAXIS_LOCAL_MODEL_PROFILE_LIGHT=1','-DAXIS_LOCAL_CHAT_TRUSTED_RECEIVER_V1=1',source],{stdio:'inherit'});
  const wrong=spawnSync('/usr/bin/clang',[...common,source],{encoding:'utf8'});
  assert.notEqual(wrong.status,0);assert.match(wrong.stderr,/fixed to the separately authorized LIGHT profile only/);
});
