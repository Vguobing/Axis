import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,mkdirSync,writeFileSync,readFileSync,chmodSync,symlinkSync,unlinkSync,rmSync,existsSync,realpathSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {locateOwnContainerSession,readContainerReceipt,writeContainerControl,cleanupContainerSession,createContainerSmokeProtocol,createContainerModelProtocol} from '../scripts/native-offline-container-receipt.mjs';
const nonce='a'.repeat(64),other='b'.repeat(64),bundle='com.axis.qa.offlinereceipt.11111111-1111-4111-8111-111111111111';
const probe='AXIS_CONTAINER_QA1 PROBE '+nonce+' EPERM EACCES EPERM EPERM EACCES';
test('specific synthetic own-container path, private bounded receipts, one grant/heartbeat/ack; cleanup cannot touch unrelated files',t=>{
  const tmp=mkdtempSync(join(tmpdir(),'axis-container-receipt-fixture-')),home=realpathSync.native(tmp);
  t.after(()=>rmSync(tmp,{recursive:true,force:true}));
  const session=join(home,'Library','Containers',bundle,'Data','axis-qa-receipts-v1',nonce);
  assert.equal(locateOwnContainerSession(home,bundle,nonce),null);
  mkdirSync(session,{recursive:true,mode:0o700});
  assert.equal(locateOwnContainerSession(home,bundle,nonce),session);
  assert.equal(readContainerReceipt(session,'01-probe.txt'),null);
  writeFileSync(join(session,'01-probe.txt'),probe+'\n',{mode:0o600});
  const p=createContainerSmokeProtocol(nonce);
  assert.deepEqual(p.accept(readContainerReceipt(session,'01-probe.txt')),{kind:'probe'});
  assert.throws(()=>p.grant([1,1,1,1,2]));
  const grant=p.grant([1,1,1,1,1]);
  writeContainerControl(session,'heartbeat.txt',p.heartbeat(Date.now()));
  writeContainerControl(session,'grant.txt',grant);
  assert.equal(readContainerReceipt(session,'grant.txt'),grant.trim());
  assert.throws(()=>writeContainerControl(session,'grant.txt',grant));
  writeFileSync(join(session,'02-ack.txt'),'AXIS_CONTAINER_QA1 ACK '+nonce+'\n',{mode:0o600});
  assert.deepEqual(p.accept(readContainerReceipt(session,'02-ack.txt')),{kind:'ack'});
  writeFileSync(join(session,'unrelated.txt'),'fixture only',{mode:0o600});
  cleanupContainerSession(session);assert.ok(existsSync(join(session,'unrelated.txt')));assert.equal(readFileSync(join(session,'unrelated.txt'),'utf8'),'fixture only');
});
test('wrong bundle/nonce, symlink, nonprivate file, oversized/noncanonical receipt rejected',t=>{
  const tmp=mkdtempSync(join(tmpdir(),'axis-container-receipt-fixture-')),home=realpathSync.native(tmp);
  t.after(()=>rmSync(tmp,{recursive:true,force:true}));
  assert.throws(()=>locateOwnContainerSession(home,'com.other.app',nonce));assert.throws(()=>locateOwnContainerSession(home,bundle,'../bad'));
  const base=join(home,'Library','Containers',bundle,'Data','axis-qa-receipts-v1');
  mkdirSync(base,{recursive:true,mode:0o700});const session=join(base,nonce),bad=join(base,other);
  mkdirSync(session,{mode:0o700});symlinkSync(session,bad);assert.throws(()=>locateOwnContainerSession(home,bundle,other));
  const p=join(session,'01-probe.txt');writeFileSync(p,probe+'\n',{mode:0o644});assert.throws(()=>readContainerReceipt(session,'01-probe.txt'));
  chmodSync(p,0o600);writeFileSync(p,'x'.repeat(2049));assert.throws(()=>readContainerReceipt(session,'01-probe.txt'));
  writeFileSync(p,probe+'\nextra\n');assert.throws(()=>readContainerReceipt(session,'01-probe.txt'));
  unlinkSync(p);symlinkSync('/dev/null',p);assert.throws(()=>readContainerReceipt(session,'01-probe.txt'));
  const state=createContainerSmokeProtocol(nonce);assert.throws(()=>state.grant([1,1,1,1,1]));
  assert.throws(()=>state.accept(probe.replace(nonce,other)));assert.throws(()=>state.accept(probe.replace('EPERM','ECONNREFUSED')));
  assert.throws(()=>state.accept('AXIS_CONTAINER_QA1 ACK '+nonce));
});

test('fixed light model container protocol requires all three independent one-use grants; arbitrary text not accepted',()=>{
  const hash='1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32';
  const base=kind=>'AXIS_CONTAINER_MODEL_QA1 '+kind+' '+nonce+' '+hash;
  const probe=base('PROBE')+' EPERM EACCES EPERM EACCES EPERM';
  const required=491400064+1.5*1073741824+2*1073741824;
  const selected=base('SELECTED')+' 491400064 '+(required+1)+' '+required;
  const run=base('RUN'),result=base('RESULT')+' 1 1 3432',counts=[1,1,1,1,1];
  const p=createContainerModelProtocol(nonce);
  assert.throws(()=>p.accept(run));assert.throws(()=>p.grant(counts));
  p.accept(probe);assert.throws(()=>p.accept(selected));assert.throws(()=>p.grant([1,1,1,1,2]));
  assert.equal(p.grant(counts),base('GRANT')+'\n');
  assert.throws(()=>p.runGrant(counts));assert.throws(()=>p.ready(counts));assert.throws(()=>p.accept(run));
  assert.equal(p.accept(selected).kind,'selected');
  assert.throws(()=>p.accept(run));assert.throws(()=>p.ready([1,1,1,1,0]));
  assert.equal(p.ready(counts),base('READY')+'\n');
  assert.throws(()=>p.ready(counts));assert.equal(p.accept(run).kind,'run');
  assert.throws(()=>p.accept(result));assert.equal(p.runGrant(counts),base('RUN_GRANT')+'\n');
  assert.throws(()=>p.runGrant(counts));assert.throws(()=>p.accept(base('RESULT')+' 1 1 343200'));
  assert.throws(()=>p.accept(base('RESULT')+' 1 0 3432'));
  assert.throws(()=>p.accept(result.replace(nonce,other)));
  assert.equal(p.accept(result).exact,true);assert.equal(p.state,'complete');
  assert.throws(()=>p.heartbeat(Date.now()));assert.throws(()=>p.accept(result));
});

test('diagnostic terminal metadata only after RUN_GRANT; malformed, contradictions, replay and premature diagnostics never accepted',()=>{
  const hash='1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32';
  const base=kind=>'AXIS_CONTAINER_MODEL_QA1 '+kind+' '+nonce+' '+hash;
  const counts=[1,1,1,1,1],required=491400064+1.5*1073741824+2*1073741824;
  const diagnostic=base('DIAGNOSTIC')+' 4 1 1 contains42';
  const p=createContainerModelProtocol(nonce);
  assert.throws(()=>p.accept(diagnostic));
  p.accept(base('PROBE')+' EPERM EACCES EPERM EACCES EPERM');p.grant(counts);
  p.accept(base('SELECTED')+' 491400064 '+(required+1)+' '+required);p.ready(counts);
  p.accept(base('RUN'));assert.throws(()=>p.accept(diagnostic));
  p.runGrant(counts);
  for(const fields of ['0 1 1 other','33 1 1 other','032 0 1 exact42','1 0 1 exact42','32 1 1 other',
    '1 1 1 exact42','1 1 0 other','1 1 1 invalid_utf8','1 1 1 arbitrary_user_output','4 1 1 contains42 trailing',
    '4 2 1 contains42','4 1 2 contains42']){
    assert.throws(()=>p.accept(base('DIAGNOSTIC')+' '+fields));
  }
  assert.throws(()=>p.accept(diagnostic.replace(nonce,other)));
  assert.throws(()=>p.accept(diagnostic.replace(hash,'0'.repeat(64))));
  assert.deepEqual(p.accept(diagnostic),{kind:'diagnostic',generated:4,eog:true,utf8:true,answerClass:'contains42'});
  assert.equal(p.state,'failed');assert.throws(()=>p.accept(diagnostic));assert.throws(()=>p.accept(base('RESULT')+' 1 1 3432'));
  assert.throws(()=>p.heartbeat(Date.now()));
});
test('exact42 without EOG, invalid UTF8 and other integer remain diagnostic failures only',()=>{
  const hash='1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32';
  const base=kind=>'AXIS_CONTAINER_MODEL_QA1 '+kind+' '+nonce+' '+hash;
  const counts=[1,1,1,1,1],required=491400064+1.5*1073741824+2*1073741824;
  for(const [fields,answerClass] of [['32 0 1 exact42','exact42'],['1 1 0 invalid_utf8','invalid_utf8'],['3 1 1 other_integer','other_integer']]){
    const p=createContainerModelProtocol(nonce);
    p.accept(base('PROBE')+' EPERM EACCES EPERM EACCES EPERM');p.grant(counts);
    p.accept(base('SELECTED')+' 491400064 '+(required+1)+' '+required);p.ready(counts);
    p.accept(base('RUN'));p.runGrant(counts);
    assert.equal(p.accept(base('DIAGNOSTIC')+' '+fields).answerClass,answerClass);
    assert.equal(p.state,'failed');
  }
});
