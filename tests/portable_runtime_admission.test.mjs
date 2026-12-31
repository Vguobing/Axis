import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {acquireRuntimeLock,isCurrentRuntimeLock} from '../services/host/lifecycle.mjs';
import {admitPortableRuntimeProduction,createSyntheticPortableRuntimeAdmissionFixture} from '../services/host/portable_runtime_admission.mjs';

function fixture(scenario){return createSyntheticPortableRuntimeAdmissionFixture({scenario});}
const code=x=>e=>e?.code===x;
function compareSnapshot(f,before){assert.deepEqual(f.snapshotForTest(),before);}
test('actual existing SQLite lock witness rejects fake, wrong root, released and replaced path',()=>{
  const initial=fs.mkdtempSync(path.join(os.tmpdir(),'axis-portable-lock-fixture-'));
  const root=fs.realpathSync.native(initial),a=path.join(root,'a'),b=path.join(root,'b');let lock,other;
  fs.mkdirSync(a,{mode:0o700});fs.mkdirSync(b,{mode:0o700});
  try{
    lock=acquireRuntimeLock(a);other=acquireRuntimeLock(b);
    assert.equal(isCurrentRuntimeLock(lock,a),true);
    assert.equal(isCurrentRuntimeLock(other,b),true);
    assert.equal(isCurrentRuntimeLock(lock,b),false);
    assert.equal(isCurrentRuntimeLock({release(){}},a),false);
    assert.throws(()=>acquireRuntimeLock(a),e=>e?.code==='RUNTIME_IN_USE');
    other.release();assert.equal(isCurrentRuntimeLock(other,b),false);
    fs.renameSync(a,path.join(root,'moved'));fs.mkdirSync(a,{mode:0o700});
    assert.equal(isCurrentRuntimeLock(lock,a),false);
  }finally{try{lock?.release();}finally{other?.release();fs.rmSync(root,{recursive:true,force:true});}}
});
test('production native attestation unavailable without opening any caller path/flag',()=>{
  for(const value of [undefined,{runtimeDir:'/untrusted',approved:true},{lock:{release(){}}}])
    assert.throws(()=>admitPortableRuntimeProduction(value),code('native_attestation_unconfigured'));
});
test('real synthetic bound v2 and v3 SQLite identity/schema admissions are immutable with no sidecars or writes',()=>{
  for(const [scenario,schemaVersion] of [['bound-v2',2],['bound-v3',3]]){
    const f=fixture(scenario);
    try{
      const before=f.snapshotForTest(),r=f.admit();
      assert.equal(r.state,'synthetic_bound_readonly_verified');
      assert.equal(r.schemaVersion,schemaVersion);assert.equal(r.productionAllowed,false);assert.equal(r.authorizedToInitialize,false);
      compareSnapshot(f,before);assert.equal(before.names.some(n=>/^axis\.sqlite-(wal|shm|journal)$/.test(n)),false);
      assert.equal(typeof before.dbHash,'string');assert.equal(typeof before.tokenHash,'string');
    }finally{f.close();}
  }
});
test('prepared only fresh real lock with one synthetic lease, never creates token/DB or retry authority',()=>{
  const f=fixture('prepared-fresh');
  try{
    const before=f.snapshotForTest(),r=f.admit();
    assert.equal(r.state,'synthetic_prepared_empty_verified');assert.equal(r.authorizedToInitialize,false);
    assert.equal(r.productionAllowed,false);assert.equal(r.schemaVersion,null);
    assert.equal(before.dbHash,null);assert.equal(before.tokenHash,null);compareSnapshot(f,before);
    assert.throws(()=>f.admit(),code('prepared_owner_lease_required'));compareSnapshot(f,before);
  }finally{f.close();}
  for(const [scenario,expected] of [['prepared-no-lease','prepared_owner_lease_required'],['prepared-partial','prepared_runtime_not_empty']]){
    const a=fixture(scenario);
    try{const before=a.snapshotForTest();assert.throws(()=>a.admit(),code(expected));compareSnapshot(a,before);
      assert.throws(()=>a.admit(),code('prepared_owner_lease_required'));compareSnapshot(a,before);
    }finally{a.close();}
  }
});
test('bound bad/missing token, DB, marker, journal or schema rejected without mutation',()=>{
  const cases={
    'missing-token':'runtime_pair_missing','missing-db':'runtime_pair_missing','bad-token':'token_invalid',
    'token-mismatch':'runtime_identity_mismatch','journal-mismatch':'journal_identity_mismatch',
    'missing-journal':'journal_identity_mismatch','old-schema':'runtime_schema_requires_migration',
    'schema-mismatch':'runtime_schema_mismatch','marker-replay':'marker_scope_mismatch','marker-duplicate':'marker_invalid',
    'token-hardlink':'unsafe_runtime_file','token-symlink':'unsafe_runtime_file','unknown-file':'runtime_inventory_unknown',
    'wrong-lock':'runtime_lock_unconfirmed','released-lock':'runtime_lock_unconfirmed'
  };
  for(const [scenario,expected] of Object.entries(cases)){
    const f=fixture(scenario);
    try{const before=f.snapshotForTest();assert.throws(()=>f.admit(),code(expected),scenario);compareSnapshot(f,before);}
    finally{f.close();}
  }
});
test('any WAL/SHM/journal sidecar forces recovery and is never removed or replayed',()=>{
  for(const scenario of ['wal','shm','db-journal']){
    const f=fixture(scenario);
    try{const before=f.snapshotForTest();assert.throws(()=>f.admit(),code('recovery_required_sidecar'));compareSnapshot(f,before);}
    finally{f.close();}
  }
});
