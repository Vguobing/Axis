import test from 'node:test';
import assert from 'node:assert/strict';
import {execFileSync,spawnSync} from 'node:child_process';
import {mkdtempSync,chmodSync,rmSync,existsSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
const gate={skip:process.platform!=='darwin'?'Apple SDK required':false};
test('fixed light chat pure prompt and result contract, fake tokenizer only',gate,t=>{
  const root=mkdtempSync(join(tmpdir(),'axis-local-chat-contract-'));chmodSync(root,0o700);t.after(()=>rmSync(root,{recursive:true,force:true}));const probe=join(root,'probe');
  execFileSync('/usr/bin/clang',['-Wall','-Wextra','-Werror','-O2',resolve('tests/native-local-chat-contract-test.c'),resolve('services/host/native/local_chat_contract.c'),'-o',probe],{stdio:'inherit'});
  const output=execFileSync(probe,[],{encoding:'utf8',env:{PATH:'/usr/bin:/bin'}});assert.match(output,/PASS literal chat tokenization and normalized output contract \(fake backend only\)/);
});
test('actual chat C API compiles against installed exact llama SDK but refuses default 7B profile', {...gate,skip:process.platform!=='darwin'||!existsSync('/opt/homebrew/Cellar/llama.cpp/1.0.0/include/llama.h')?'Exact installed Apple llama headers required':false},()=>{
  const source=resolve('services/host/native/local_chat_inference.c'),flags=['-Wall','-Wextra','-Werror','-Wno-deprecated-declarations','-I/opt/homebrew/Cellar/llama.cpp/1.0.0/include','-I/opt/homebrew/opt/ggml/include','-fsyntax-only'];
  execFileSync('/usr/bin/clang',[...flags,'-DAXIS_LOCAL_MODEL_PROFILE_LIGHT=1',source],{stdio:'inherit'});
  const wrong=spawnSync('/usr/bin/clang',[...flags,source],{encoding:'utf8'});assert.notEqual(wrong.status,0);assert.match(wrong.stderr,/fixed to separately authorized light profile only/);
});
