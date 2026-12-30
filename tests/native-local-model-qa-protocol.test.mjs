import test from 'node:test';
import assert from 'node:assert/strict';
import {createSyntheticQAProtocol,MODEL_LIGHT,MODEL_BYTES} from '../scripts/native-local-model-qa-protocol.mjs';
const nonce='a'.repeat(64),other='b'.repeat(64);
const prefix=kind=>`AXIS_QA1 ${kind} ${nonce} ${MODEL_LIGHT}`;
const probe=prefix('PROBE')+' EPERM EACCES EPERM EACCES EPERM';
const required=MODEL_BYTES+1.5*1073741824+2*1073741824;
const selected=prefix('SELECTED')+` ${MODEL_BYTES} ${required+1} ${required}`;
const run=prefix('RUN');
const result=prefix('RESULT')+' 1 1 3432';
test('fresh exact local receipt then five positive-only baseline, one grant, selection, explicit run, actual exact synthetic result',()=>{
  const p=createSyntheticQAProtocol(nonce);
  assert.throws(()=>p.grant([1,1,1,1,1]));
  assert.deepEqual(p.accept(probe),{kind:'probe',denials:['EPERM','EACCES','EPERM','EACCES','EPERM']});
  assert.throws(()=>p.accept(selected));
  for(const counts of [[1,1,1,1,2],[1,1,1,1,0],[1,1,1,1],[]])assert.throws(()=>p.grant(counts));
  assert.equal(p.grant([1,1,1,1,1]),`AXIS_QA1 GRANT ${nonce} ${MODEL_LIGHT}\n`);
  assert.throws(()=>p.grant([1,1,1,1,1]));
  assert.throws(()=>p.accept(run));
  assert.deepEqual(p.accept(selected),{kind:'selected',bytes:MODEL_BYTES,available:required+1,required});
  assert.deepEqual(p.accept(run),{kind:'run'});
  assert.deepEqual(p.accept(result),{kind:'result',generated:1,eog:true,exact:true});
  assert.equal(p.stage,'complete');assert.throws(()=>p.accept(result));
});
test('wrong nonce/digest/non-denial, missing fields, wrong resource threshold or extra data never authorize',()=>{
  for(const bad of [probe.replace(nonce,other),probe.replace(MODEL_LIGHT,other),probe.replace('EPERM','ECONNREFUSED'),
    probe+' EPERM',probe+' ',probe.replace('EPERM',''),probe.replace('EPERM','0'),probe.replace('AXIS_QA1','AXIS_QA0')]){
    const p=createSyntheticQAProtocol(nonce);assert.throws(()=>p.accept(bad));assert.throws(()=>p.grant([1,1,1,1,1]));
  }
  const p=createSyntheticQAProtocol(nonce);p.accept(probe);p.grant([1,1,1,1,1]);
  for(const bad of [prefix('SELECTED')+` ${MODEL_BYTES-1} ${required+1} ${required}`,
    prefix('SELECTED')+` ${MODEL_BYTES} ${required-1} ${required}`,
    prefix('SELECTED')+` ${MODEL_BYTES} ${required+1} 1`,selected+' /private/path',selected.replace(nonce,other)])assert.throws(()=>p.accept(bad));
  assert.throws(()=>p.accept(result));assert.equal(p.stage,'granted');
});
test('failure receipts terminal; wrong answer/truncation/zero or excess tokens cannot pass',()=>{
  const failure=createSyntheticQAProtocol(nonce);
  assert.deepEqual(failure.accept(prefix('FAIL')+' selection_cancelled'),{kind:'fail',reason:'selection_cancelled'});
  assert.throws(()=>failure.accept(probe));assert.throws(()=>failure.grant([1,1,1,1,1]));
  for(const bad of [prefix('RESULT')+' 1 0 3432',prefix('RESULT')+' 1 1 3433',prefix('RESULT')+' 1 1 343200',prefix('RESULT')+' 1 1 333432']){
    const p=createSyntheticQAProtocol(nonce);p.accept(probe);p.grant([1,1,1,1,1]);p.accept(selected);p.accept(run);
    assert.equal(p.accept(bad).exact,false);assert.equal(p.stage,'failed');
  }
  for(const bad of [prefix('RESULT')+' 0 1 3432',prefix('RESULT')+' 33 1 3432',prefix('RESULT')+' 1 1 zz',prefix('RESULT')+' 1 1 '+'a'.repeat(16385)]){
    const p=createSyntheticQAProtocol(nonce);p.accept(probe);p.grant([1,1,1,1,1]);p.accept(selected);p.accept(run);
    assert.throws(()=>p.accept(bad));
  }
});
