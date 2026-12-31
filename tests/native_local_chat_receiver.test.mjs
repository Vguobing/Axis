import test from 'node:test';
import assert from 'node:assert/strict';
import {createHash,generateKeyPairSync,verify} from 'node:crypto';
import {readFileSync,writeFileSync,existsSync,unlinkSync,symlinkSync,linkSync,chmodSync,mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {execFileSync} from 'node:child_process';
import {createNativeLocalChatPreviewJournal as makeJournal} from '../services/host/native_local_chat_journal.mjs';
import {createSyntheticLocalChatReceiver as makeReceiver,createNativeLocalChatReceiver,canonicalLocalChatBinding,CHAT_WIRE_PREFIX,CHAT_MODEL_SHA256,signLocalChatControl,verifyLocalChatControl,parseLocalChatReceipt,localChatReceiverTransition} from '../services/host/native_local_chat_receiver.mjs';
const SOURCE='synthetic_local_chat_adapter',PROMPT='合成：2 + 2？🌱',BODY='合成结果：四。🌳';
const hash=x=>createHash('sha256').update(x,'utf8').digest('hex');
const REQUIRED=491400064+3.5*1073741824;
const NOW=1798642800000;
function fixture(t,prompt=PROMPT){
  const journal=makeJournal({previewOnly:true,manifestDigest:'a'.repeat(64),evidenceMode:SOURCE});
  t.after(()=>journal.close());
  const binding=journal.binding(journal.owner,prompt);journal.decide(journal.owner,binding,{choice:'approve',prompt});
  let wall=NOW,mono=1000;
  const r=makeReceiver({fixtureOnly:true,journal,owner:journal.owner,binding,clock:{wall:()=>wall,mono:()=>mono}});t.after(()=>r.close());
  const path=n=>join(r.fixtureDirectory,n),read=n=>readFileSync(path(n));
  const advance=(w,m=w)=>{wall+=w;mono+=m;};
  const head=[r.scope.nonce,r.scope.bindingDigest,r.scope.manifestDigest,CHAT_MODEL_SHA256,r.scope.inputDigest].join(' ');
  const line=(verb,extra='')=>Buffer.from(CHAT_WIRE_PREFIX+' '+verb+' '+head+(extra?' '+extra:'')+'\n','ascii');
  const write=(name,bytes)=>writeFileSync(path(name),bytes,{mode:0o600,flag:'wx'});
  const result=(body=BODY,end='eog',generated=10)=>line('RESULT',[end,generated,Buffer.byteLength(body,'utf8'),body.length,hash(body),Buffer.from(body,'utf8').toString('hex')].join(' '));
  const history=()=>journal.history(journal.desktop,journal.readScope).messages;
  const status=()=>journal.recover(journal.owner,binding);
  function probe(){r.recordSyntheticIsolation([1,1,1,1,1]);write('01-probe.txt',line('PROBE','EPERM EACCES EPERM EACCES EPERM'));assert.equal(r.poll().state,'await_selected');}
  function select(){write('02-selected.txt',line('SELECTED','491400064 '+(REQUIRED+1000)+' '+REQUIRED));assert.equal(r.poll().state,'await_run');}
  function run(){write('03-run.txt',line('RUN'));assert.equal(r.poll().state,'await_result');}
  return {r,journal,binding,path,read,advance,write,line,result,history,status,probe,select,run,now:()=>wall};
}
test('full real Ed25519 wire and one durable synthetic journal turn; hard production gate',t=>{
  assert.throws(()=>createNativeLocalChatReceiver());assert.throws(()=>createNativeLocalChatReceiver({enabled:true,key:'anything',manifest:'anything'}));
  const f=fixture(t),{r,binding}=f;
  assert.equal(r.source,SOURCE);assert.equal(f.status().technical,'dispatch_committed');
  assert.throws(()=>f.journal.claim(f.journal.owner,binding));
  const reversed=Object.fromEntries(Object.entries(binding).reverse());
  assert.equal(canonicalLocalChatBinding(binding),canonicalLocalChatBinding(reversed));assert.equal(r.scope.bindingDigest,hash(canonicalLocalChatBinding(binding)));
  for(const changed of [{profile:'other'},{modelBytes:0},{actorId:'host-admin'},{extra:'x'}])assert.throws(()=>canonicalLocalChatBinding({...binding,...changed}));
  assert.throws(()=>localChatReceiverTransition('await_probe','RESULT'));assert.deepEqual(localChatReceiverTransition('await_run','RUN').controls,['RUN_GRANT']);
  assert.equal(r.poll().state,'await_probe');assert.equal(existsSync(f.path('input.txt')),false);
  f.probe();
  for(const [name,verb] of [['grant.txt','GRANT'],['input.txt','INPUT'],['heartbeat.txt','HEARTBEAT']]){
    const bytes=f.read(name),value=verifyLocalChatControl(bytes,{verb,scope:r.scope,now:f.now(),publicKey:r.publicKey()});
    assert.equal(value.issued,f.now());if(verb==='INPUT')assert.equal(value.prompt,PROMPT);
  }
  const originalGrant=f.read('grant.txt'),originalInput=f.read('input.txt'),originalHeartbeat=f.read('heartbeat.txt');
  f.advance(2000);assert.equal(r.pulse().state,'await_selected');
  assert.deepEqual(f.read('grant.txt'),originalGrant);assert.deepEqual(f.read('input.txt'),originalInput);assert.notDeepEqual(f.read('heartbeat.txt'),originalHeartbeat);
  f.select();f.run();
  assert.ok(verifyLocalChatControl(f.read('run-grant.txt'),{verb:'RUN_GRANT',scope:r.scope,now:f.now(),publicKey:r.publicKey()}));
  f.write('04-result.txt',f.result());const terminal=r.poll();
  assert.equal(terminal.technical,'completed');assert.equal(terminal.outputDigest,hash(BODY));assert.equal(terminal.source,SOURCE);assert.equal(Object.hasOwn(terminal,'output'),false);
  assert.deepEqual(r.poll(),terminal);assert.deepEqual(r.cancel(),terminal);assert.equal(f.history().at(-1).body,BODY);
  f.journal.reopen(f.journal.owner);assert.equal(f.status().technical,'completed');assert.throws(()=>f.journal.claim(f.journal.owner,binding));
});
test('signatures bind exact purpose, scope, content, time and key',t=>{
  const f=fixture(t);f.probe();const bytes=f.read('input.txt'),other=generateKeyPairSync('ed25519').publicKey;
  const opts={verb:'INPUT',scope:f.r.scope,now:f.now(),publicKey:f.r.publicKey()};
  assert.throws(()=>verifyLocalChatControl(bytes,{...opts,publicKey:other}));
  assert.throws(()=>verifyLocalChatControl(bytes,{...opts,scope:{...f.r.scope,nonce:'e'.repeat(64)}}));
  assert.throws(()=>verifyLocalChatControl(bytes,{...opts,now:f.now()+300000}));
  assert.throws(()=>verifyLocalChatControl(bytes,{...opts,now:f.now()-1}));
  assert.throws(()=>verifyLocalChatControl(bytes,{...opts,verb:'GRANT'}));
  const tampered=Buffer.from(bytes);tampered[tampered.length-2]=tampered[tampered.length-2]===97?98:97;
  assert.throws(()=>verifyLocalChatControl(tampered,opts));
  const parts=bytes.toString().trimEnd().split(' ');assert.equal(verify(null,bytes.subarray(0,-130),opts.publicKey,Buffer.from(parts.at(-1),'hex')),true);
  assert.throws(()=>signLocalChatControl({verb:'INPUT',scope:f.r.scope,issued:f.now(),expires:f.now()+2000,prompt:'not the bound text',privateKey:generateKeyPairSync('ed25519').privateKey}));
});
test('early/malformed/foreign/expired/run grant/contradictory output never publish and cannot replay',t=>{
  const scenarios=[
    f=>f.write('04-result.txt',f.result()),
    f=>f.write('01-probe.txt',f.line('PROBE','EPERM EPERM EPERM EPERM EPERM')), // no independent fixture transcript
    f=>{f.probe();f.advance(4000);f.r.pulse();},
    f=>{f.probe();f.advance(-1,1);f.r.pulse();},
    f=>{f.probe();f.advance(1,-1);f.r.pulse();},
    f=>{f.probe();f.r.recordSyntheticIsolation([1,1,2,1,1]);},
    f=>{f.probe();f.select();f.write('04-result.txt',f.result());}, // RUN_GRANT absent
    f=>{f.probe();f.select();f.run();f.write('04-result.txt',f.result(BODY,'length',127));},
    f=>{f.probe();f.select();f.run();const bad=f.result().toString().replace(hash(BODY),'f'.repeat(64));f.write('04-result.txt',bad);},
    f=>{f.probe();f.select();f.run();const bad=f.result().toString().replace(f.r.scope.nonce,'f'.repeat(64));f.write('04-result.txt',bad);},
    f=>{f.probe();f.select();f.run();f.write('04-result.txt',f.result('bad\u0000'));},
    f=>{f.probe();f.select();f.run();f.write('04-result.txt',f.result('x'.repeat(2001)));},
    f=>{f.probe();f.select();f.run();f.journal.reopen(f.journal.owner);f.write('04-result.txt',f.result());},
    f=>{f.probe();f.select();f.run();f.write('99-fail.txt',f.line('FAIL','run_unconfirmed'));f.write('04-result.txt',f.result());}
  ];
  for(const scenario of scenarios){
    const f=fixture(t);scenario(f);const receipt=f.r.poll();
    assert.equal(receipt.technical,'unknown');assert.deepEqual(f.r.poll(),receipt);
    assert.equal(f.status().technical,'unknown');assert.ok(!f.history().some(m=>m.body===BODY||m.body.includes('bad\u0000')));
    assert.throws(()=>f.journal.claim(f.journal.owner,f.binding));f.r.close();f.journal.close();
  }
});
test('run grant absolute deadline never extends with healthy heartbeat; explicit cancellation is final',t=>{
  const f=fixture(t);f.probe();f.select();f.run();
  for(let i=0;i<44;i++){f.advance(3000);assert.equal(f.r.pulse().state,'await_result');}
  f.advance(3000);f.write('04-result.txt',f.result());
  assert.equal(f.r.poll().technical,'unknown');assert.equal(f.status().technical,'unknown');
  const another=fixture(t);another.probe();another.select();another.run();
  const terminal=another.r.cancel();assert.equal(terminal.technical,'unknown');
  another.write('04-result.txt',another.result());assert.deepEqual(another.r.poll(),terminal);
  assert.equal(another.history().at(-1).role,'system');
});
test('file controls fail closed on pre-existing/symlink/hardlink/wrong mode/tamper and result mismatch',t=>{
  for(const change of [
    f=>f.write('grant.txt','foreign\n'),
    f=>symlinkSync(f.path('01-probe.txt'),f.path('grant.txt')),
    f=>{f.probe();unlinkSync(f.path('grant.txt'));f.write('grant.txt','foreign\n');},
    f=>{f.probe();chmodSync(f.path('heartbeat.txt'),0o644);},
    f=>{f.probe();f.select();f.run();f.write('04-result.txt',f.result());linkSync(f.path('04-result.txt'),f.path('extra'));},
  ]){
    const f=fixture(t);
    // First two need actual current PROBE receipt present, but not advance yet.
    change(f);
    if(!existsSync(f.path('01-probe.txt'))){f.r.recordSyntheticIsolation([1,1,1,1,1]);f.write('01-probe.txt',f.line('PROBE','EPERM EPERM EPERM EPERM EPERM'));}
    assert.equal(f.r.poll().technical,'unknown');assert.equal(f.status().technical,'unknown');assert.equal(f.history().at(-1).role,'system');f.r.close();f.journal.close();
  }
});
test('actual C wire parser and CryptoKit Ed25519 interop; C result accepted by synthetic receiver', {skip:process.platform!=='darwin'?'Apple SDK required':false}, t=>{
  const f=fixture(t);f.probe();f.select();f.run();
  const dir=mkdtempSync(join(tmpdir(),'axis-chat-receiver-parity-'));chmodSync(dir,0o700);t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const objects=['main.o','contract.o'].map(n=>join(dir,n));
  const common=['-Wall','-Wextra','-Werror','-Wno-deprecated-declarations','-O2','-c'];
  execFileSync('/usr/bin/clang',[...common,resolve('tests/native-local-chat-receiver-parity.c'),'-o',objects[0]],{stdio:'inherit'});
  execFileSync('/usr/bin/clang',[...common,resolve('services/host/native/local_chat_contract.c'),'-o',objects[1]],{stdio:'inherit'});
  const bin=join(dir,'parity');
  execFileSync('/usr/bin/swiftc',['-parse-as-library',resolve('tests/native-local-chat-receiver-parity.swift'),...objects,'-o',bin],{stdio:'inherit'});
  const key=f.r.publicKey().export({type:'spki',format:'der'}).subarray(-32).toString('hex');
  const input=f.read('input.txt'),expected=Buffer.from(PROMPT,'utf8').toString('hex');
  const args=[f.r.fixtureDirectory,f.r.scope.nonce,f.r.scope.bindingDigest,f.r.scope.manifestDigest,f.r.scope.inputDigest,key,String(f.now()),expected];
  // C parser reads full exact actual signed files with CryptoKit verification.
  // C constructs result with actual formatter and publishes via rename EXCL.
  assert.equal(execFileSync(bin,args,{encoding:'utf8',env:{PATH:'/usr/bin:/bin'}}).trim(),'PASS C parser/CryptoKit signature and result wire');
  assert.equal(verifyLocalChatControl(input,{verb:'INPUT',scope:f.r.scope,now:f.now(),publicKey:f.r.publicKey()}).prompt,PROMPT);
  const forged=Buffer.from(input);forged[forged.length-2]=forged[forged.length-2]===97?98:97;
  writeFileSync(f.path('input.txt'),forged,{flag:'w',mode:0o600});
  assert.equal(execFileSync(bin,[...args,'reject-input'],{encoding:'utf8',env:{PATH:'/usr/bin:/bin'}}).trim(),'PASS C parser rejects forged signature');
  writeFileSync(f.path('input.txt'),input,{flag:'w',mode:0o600});
  const receipt=parseLocalChatReceipt(f.read('04-result.txt'),f.r.scope,'RESULT');
  assert.equal(receipt.output,'合成 C 🌱');assert.equal(f.r.poll().technical,'completed');assert.equal(f.history().at(-1).body,'合成 C 🌱');
});
