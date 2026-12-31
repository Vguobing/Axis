import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import path from 'node:path';
import os from 'node:os';
import {createHash} from 'node:crypto';
import {createLocalModelArtifactRegistry,reopenLocalModelArtifactRegistry,hasLocalArtifactStorageCapacity,isLocalModelArtifactRegistry,createSyntheticLocalModelArtifactRegistry,reopenSyntheticLocalModelArtifactRegistry,createSyntheticLocalArtifactDescriptorTransfer} from '../services/host/local_model_artifact_registry.mjs';

const limits={contextTokens:1024,maxOutputTokens:128,requestTimeoutMs:120000};
const selected=(filePath,displayName='Synthetic GGUF fixture')=>({filePath,displayName,limits});
const fixture=(fill=1)=>Buffer.concat([Buffer.from('GGUF'),Buffer.alloc(64,fill)]);
async function setup(){
  const src=await fs.mkdtemp(path.join(os.tmpdir(),'axis-local-artifact-source-fixture-'));
  const reg=await createLocalModelArtifactRegistry();
  return {src,reg,async cleanup(){await reg.close();await fs.rm(reg.registryPath,{recursive:true,force:true});await fs.rm(src,{recursive:true,force:true});}};
}

test('explicit synthetic import produces stable descriptor, no model execution; files private, duplicate unchanged',async()=>{
  const {src,reg,cleanup}=await setup();
  try{
    const file=path.join(src,'one.gguf'),bytes=fixture();
    await fs.writeFile(file,bytes,{mode:0o600});
    const first=await reg.importSelectedFile(selected(file));
    assert.equal(first.deduplicated,false);
    assert.equal(first.profile.descriptor.artifact.weightSha256,createHash('sha256').update(bytes).digest('hex'));
    assert.equal(first.profile.descriptor.artifact.sizeBytes,bytes.length);
    assert.equal(first.profile.executionStatus,'not_tested');
    assert.equal(first.profile.productionAllowed,false);
    assert.equal(first.profile.usage.remaining,null);
    const rows=await reg.list();
    assert.deepEqual(rows,[first.profile]);
    assert.equal(JSON.stringify(rows).includes(file),false);
    assert.equal(JSON.stringify(rows).includes(reg.registryPath),false);
    const resolved=await reg.resolvePreparedProfile({profileId:first.profile.profileId,descriptorDigest:first.profile.descriptorDigest});
    assert.deepEqual(await fs.readFile(resolved.artifactPath),bytes);
    assert.equal((await fs.stat(reg.registryPath)).mode&0o777,0o700);
    assert.equal((await fs.stat(path.join(reg.registryPath,'registry.sqlite'))).mode&0o777,0o600);
    assert.equal((await fs.stat(resolved.artifactPath)).mode&0o777,0o600);
    assert.equal((await fs.stat(resolved.artifactPath)).nlink,1);
    const dup=await reg.importSelectedFile(selected(file,'Changed label'));
    assert.equal(dup.deduplicated,true);assert.deepEqual(dup.profile,first.profile);
    assert.deepEqual(await fs.readFile(file),bytes);
    await assert.rejects(reg.resolvePreparedProfile({profileId:first.profile.profileId,descriptorDigest:'f'.repeat(64)}),/unknown or stale/);
  }finally{await cleanup();}
});

test('reopen keeps indexed profile; wrong identity, concurrent lock and close reject',async()=>{
  const {src,reg,cleanup}=await setup();let reopened;
  try{
    const file=path.join(src,'one.gguf');await fs.writeFile(file,fixture(),{mode:0o600});
    const first=await reg.importSelectedFile(selected(file));
    const options={registryPath:reg.registryPath,registryId:reg.registryId};
    await assert.rejects(reopenLocalModelArtifactRegistry({...options,registryId:'a'.repeat(64)}),/identity mismatch/);
    await assert.rejects(reopenLocalModelArtifactRegistry(options),/Another Axis host/);
    await reg.close();
    assert.throws(()=>reg.importSelectedFile(selected(file)),/closed or busy/);
    assert.throws(()=>reg.list(),/closed or busy/);
    reopened=await reopenLocalModelArtifactRegistry(options);
    assert.deepEqual(await reopened.list(),[first.profile]);
    const again=await reopened.importSelectedFile(selected(file));
    assert.equal(again.deduplicated,true);assert.deepEqual(again.profile,first.profile);
  }finally{await reopened?.close();await cleanup();}
});

test('bad magic, too small, symlink, hardlink, directory, unknown root or fields never imported',async()=>{
  const {src,reg,cleanup}=await setup();
  try{
    const good=path.join(src,'good.gguf'),bad=path.join(src,'bad.gguf'),small=path.join(src,'small.gguf'),sym=path.join(src,'sym.gguf'),hard=path.join(src,'hard.gguf');
    await fs.writeFile(good,fixture(),{mode:0o600});await fs.writeFile(bad,Buffer.alloc(64,2));await fs.writeFile(small,Buffer.from('GGUF'));
    await fs.symlink(good,sym);await fs.link(good,hard);
    for(const p of [good,hard,sym,small,src])await assert.rejects(reg.importSelectedFile(selected(p)),/invalid source identity or size/);
    await assert.rejects(reg.importSelectedFile(selected(bad)),/invalid GGUF magic/);
    await assert.rejects(reg.importSelectedFile({...selected(bad),endpoint:'http://127.0.0.1:11434'}),/invalid registry fields/);
    await assert.rejects(reopenLocalModelArtifactRegistry({registryPath:src,registryId:reg.registryId}),/invalid private registry path/);
    assert.deepEqual(await reg.list(),[]);
    assert.deepEqual(await fs.readdir(path.join(reg.registryPath,'artifacts')),[]);
  }finally{await cleanup();}
});

test('orphan is not adopted on reopen; fresh exact explicit import verifies it, tamper/hardlink deny',async()=>{
  const {src,reg,cleanup}=await setup();let reopened;
  try{
    const file=path.join(src,'two.gguf'),bytes=fixture(3);await fs.writeFile(file,bytes,{mode:0o600});
    const digest=createHash('sha256').update(bytes).digest('hex');
    const orphan=path.join(reg.registryPath,'artifacts','sha256-'+digest+'.gguf');
    await fs.writeFile(orphan,bytes,{mode:0o600});
    const options={registryPath:reg.registryPath,registryId:reg.registryId};
    await reg.close();reopened=await reopenLocalModelArtifactRegistry(options);
    assert.deepEqual(await reopened.list(),[]);
    const imported=await reopened.importSelectedFile(selected(file));
    assert.equal(imported.deduplicated,false);
    assert.equal((await reopened.list()).length,1);
    await fs.writeFile(orphan,fixture(4),{mode:0o600});
    await assert.rejects(reopened.importSelectedFile(selected(file)),/stored artifact digest mismatch/);
    await fs.link(orphan,path.join(src,'tamper-link'));
    await assert.rejects(reopened.list(),/unsafe private registry file/);
  }finally{await reopened?.close();await cleanup();}
});

test('disk reserve arithmetic is conservative and oversized sparse source denied without copying',async()=>{
  const bytes=24n,reserve=64n*1024n*1024n;
  assert.equal(hasLocalArtifactStorageCapacity(reserve+bytes,1n,bytes),true);
  assert.equal(hasLocalArtifactStorageCapacity(reserve+bytes-1n,1n,bytes),false);
  assert.equal(hasLocalArtifactStorageCapacity(10n,4096n,0n),false);
  assert.equal(hasLocalArtifactStorageCapacity(10,4096n,bytes),false);
  const {src,reg,cleanup}=await setup();
  try{
    const f=path.join(src,'oversized-sparse.gguf');await fs.writeFile(f,fixture(),{mode:0o600});
    await fs.truncate(f,8*1024**3+1);
    await assert.rejects(reg.importSelectedFile(selected(f)),/invalid source identity or size/);
    assert.deepEqual(await reg.list(),[]);
    assert.deepEqual(await fs.readdir(path.join(reg.registryPath,'artifacts')),[]);
  }finally{await cleanup();}
});
test('close racing an explicit import prevents new index write and rejects resolve/list',async()=>{
  const {src,reg,cleanup}=await setup();let reopened;
  try{
    const f=path.join(src,'tiny.gguf');await fs.writeFile(f,fixture(),{mode:0o600});
    const importing=reg.importSelectedFile(selected(f));
    const observed=assert.rejects(importing,/registry closing/);
    await reg.close();await observed;
    reopened=await reopenLocalModelArtifactRegistry({registryPath:reg.registryPath,registryId:reg.registryId});
    assert.deepEqual(await reopened.list(),[]);
    assert.deepEqual(await fs.readdir(path.join(reg.registryPath,'artifacts')),[]);
  }finally{await reopened?.close();await cleanup();}
});

const descriptorSelected=transfer=>({transfer,displayName:'Synthetic descriptor fixture',limits});
test('descriptor fixture imports exact owned read-only handle once, indexes and reopens in separate namespace',async()=>{
  const reg=await createSyntheticLocalModelArtifactRegistry();let reopened,fixtureTransfer;
  try{
    const bytes=fixture(9);
    fixtureTransfer=await createSyntheticLocalArtifactDescriptorTransfer({fixtureBytes:bytes});
    const first=await reg.importSelectedDescriptor(descriptorSelected(fixtureTransfer.transfer));
    assert.equal(first.artifactStatus,'synthetic_fixture_only');
    assert.equal(first.profile.descriptor.artifact.weightSha256,createHash('sha256').update(bytes).digest('hex'));
    assert.equal(first.profile.productionAllowed,false);
    assert.equal(fixtureTransfer.statusForTest().state,'closed');
    assert.equal(fixtureTransfer.statusForTest().closeCount,1);
    await assert.rejects(reg.importSelectedDescriptor(descriptorSelected(fixtureTransfer.transfer)),/unissued or consumed/);
    await fixtureTransfer.cancel();assert.equal(fixtureTransfer.statusForTest().closeCount,1);
    assert.equal(isLocalModelArtifactRegistry(reg),false);
    assert.equal(reg.mode,'synthetic-fixture');
    await assert.rejects(reg.resolvePreparedProfile({profileId:first.profile.profileId,descriptorDigest:first.profile.descriptorDigest}),/cannot resolve execution/);
    assert.deepEqual(await reg.list(),[first.profile]);
    const ref={registryPath:reg.registryPath,registryId:reg.registryId};
    await reg.close();
    await assert.rejects(reopenLocalModelArtifactRegistry(ref),/invalid private registry path/);
    reopened=await reopenSyntheticLocalModelArtifactRegistry(ref);
    assert.deepEqual(await reopened.list(),[first.profile]);
    const duplicate=await createSyntheticLocalArtifactDescriptorTransfer({fixtureBytes:bytes});
    try{
      const second=await reopened.importSelectedDescriptor(descriptorSelected(duplicate.transfer));
      assert.equal(second.deduplicated,true);assert.equal(second.artifactStatus,'synthetic_fixture_only');
      assert.equal(duplicate.statusForTest().closeCount,1);
    }finally{await duplicate.cancel();}
  }finally{await fixtureTransfer?.cancel();await reopened?.close();await reg.close();await fs.rm(reg.registryPath,{recursive:true,force:true});}
});
test('actual registry rejects synthetic transfer and bare FD without adopting or closing it',async()=>{
  const reg=await createLocalModelArtifactRegistry(),t=await createSyntheticLocalArtifactDescriptorTransfer({fixtureBytes:fixture()});
  try{
    assert.equal(isLocalModelArtifactRegistry(reg),true);
    await assert.rejects(reg.importSelectedDescriptor(descriptorSelected(t.transfer)),/native descriptor broker unavailable/);
    await assert.rejects(reg.importSelectedDescriptor({fd:0,displayName:'bad',limits}),/invalid registry fields/);
    assert.equal(t.statusForTest().closeCount,0);assert.equal(t.statusForTest().state,'prepared');
    assert.deepEqual(await reg.list(),[]);
  }finally{await t.cancel();assert.equal(t.statusForTest().closeCount,1);await reg.close();await fs.rm(reg.registryPath,{recursive:true,force:true});}
});
test('fixture descriptor mutation, invalid magic, cancellation, and invalid metadata close exact owned handle once',async()=>{
  const reg=await createSyntheticLocalModelArtifactRegistry();
  const changed=await createSyntheticLocalArtifactDescriptorTransfer({fixtureBytes:fixture()});
  const bad=await createSyntheticLocalArtifactDescriptorTransfer({fixtureBytes:Buffer.alloc(64,1)});
  const cancelled=await createSyntheticLocalArtifactDescriptorTransfer({fixtureBytes:fixture()});
  const during=await createSyntheticLocalArtifactDescriptorTransfer({fixtureBytes:fixture()});
  const metadata=await createSyntheticLocalArtifactDescriptorTransfer({fixtureBytes:fixture()});
  try{
    await changed.mutateFixtureForTest(fixture(2));
    await assert.rejects(reg.importSelectedDescriptor(descriptorSelected(changed.transfer)),/source changed before reading/);
    await assert.rejects(reg.importSelectedDescriptor(descriptorSelected(bad.transfer)),/invalid GGUF magic/);
    await cancelled.cancel();
    await assert.rejects(reg.importSelectedDescriptor(descriptorSelected(cancelled.transfer)),/unissued or consumed/);
    const copying=reg.importSelectedDescriptor(descriptorSelected(during.transfer));
    const reject=assert.rejects(copying,/descriptor transfer cancelled/);
    await during.cancel();await reject;
    await assert.rejects(reg.importSelectedDescriptor({...descriptorSelected(metadata.transfer),displayName:'--invalid'}),/profile schema or label/);
    for(const t of [changed,bad,cancelled,during,metadata])assert.equal(t.statusForTest().closeCount,1);
    assert.deepEqual(await reg.list(),[]);
  }finally{
    for(const t of [changed,bad,cancelled,during,metadata])await t.cancel();
    await reg.close();await fs.rm(reg.registryPath,{recursive:true,force:true});
  }
});
