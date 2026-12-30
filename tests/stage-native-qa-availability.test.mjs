// Pure staging contract and owned temp cleanup only; no Flutter build/host.
import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,chmodSync,renameSync,rmSync,existsSync,mkdirSync,writeFileSync} from 'node:fs';
import {execFileSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {NATIVE_QA_LEAVES} from '../services/host/native_model_launch_manifest.mjs';
import {ownDirectory,removeOwned,availabilityProfile,stagePreflight} from '../scripts/stage-native-qa-availability.mjs';
test('availability-only staging profile exposes no credentials and rejects mismatched scope',t=>{
  const path=mkdtempSync('/private/tmp/axis-native-qa-http-fixture-');chmodSync(path,0o700);
  const runtime=ownDirectory(path,'axis-native-qa-http-fixture-');t.after(()=>{if(existsSync(path))removeOwned(runtime);});
  const hex='a'.repeat(64),identity={runtimeId:hex,instanceId:hex,journalId:hex,port:12345};
  const bundleId='com.axis.qa.localmodel.light-fixed.aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',files=Object.fromEntries(NATIVE_QA_LEAVES.map(n=>[n,hex]));
  const manifestDigest=createHash('sha256').update(JSON.stringify(['axis-native-qa-manifest-v1',bundleId,NATIVE_QA_LEAVES.map(n=>[n,files[n]])])).digest('hex');
  const installation={root:'/private/tmp/axis-local-model-qa.AbCd12',bundleId,manifestDigest,files};
  const scope={journalId:hex,runtimeId:hex,instanceId:hex,actorId:'host-admin',projectId:'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    sessionId:'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',requestId:hex,approvalId:hex,engineId:'llama-cpp-local',
    modelId:'qwen2.5-coder:0.5b-instruct-q4_k_m',modelDigest:'1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32',
    modelBytes:491400064,inputDigest:createHash('sha256').update('Return only the integer: 17 + 25 = ?').digest('hex'),manifestDigest};
  const cfg=availabilityProfile({installation,identity,port:12345,runtime,scope});
  assert.equal(cfg.AxisNativeModelQATestMode,'availability-only');assert.equal(cfg.CFBundleIdentifier,'com.axis.local.nativeModelQAClient');
  assert.equal(cfg.AxisNativeModelQATestRuntimeRoot,path);assert.ok(!JSON.stringify(cfg).includes('admin-token'));
  for(const wrong of [{...scope,actorId:'device'},{...scope,manifestDigest:'b'.repeat(64)},{...scope,modelId:'anything'},
    {...scope,prompt:'arbitrary'},{...scope,token:'secret'}])assert.throws(()=>availabilityProfile({installation,identity,port:12345,runtime,scope:wrong}));
  assert.throws(()=>availabilityProfile({installation,identity,port:12346,runtime,scope}));
});
test('cleanup checks allocated canonical directory identity; replacement is preserved',t=>{
  const path=mkdtempSync('/private/tmp/axis-native-qa-http-fixture-');chmodSync(path,0o700);
  const r=ownDirectory(path,'axis-native-qa-http-fixture-');const moved=path+'-old';renameSync(path,moved);
  // Recreate only our own exact fixture path with different inode.
  mkdirSync(path,{mode:0o700});
  t.after(()=>{rmSync(path,{recursive:true,force:true});rmSync(moved,{recursive:true,force:true});});
  assert.equal(removeOwned(r),false);assert.ok(existsSync(path));
});

test('actual BSD shell mktemp bootstrap path and stat identity pass exact preflight',t=>{
  const commit='b'.repeat(40);
  const allocate=()=>{
    const path=execFileSync('/usr/bin/mktemp',['-d','/private/tmp/axis-native-client-qa-stage.XXXXXX'],{encoding:'utf8'}).trim();
    chmodSync(path,0o700);const root=ownDirectory(path,'axis-native-client-qa-stage.');
    t.after(()=>{if(existsSync(path))removeOwned(root);});
    const identity=execFileSync('/usr/bin/stat',['-f','%d:%i',path],{encoding:'utf8'}).trim();
    const source=path+'/source';mkdirSync(source,{mode:0o700});
    writeFileSync(path+'/.stage-commit',commit+'\n',{mode:0o600});
    return {path,identity,source,root};
  };
  const good=allocate();assert.deepEqual(stagePreflight(good.source,commit,good.identity,4,'/private/tmp').stage,good.root);
  assert.throws(()=>ownDirectory(good.path,'axis-native-client-qa-stage-'));
  assert.throws(()=>stagePreflight(good.source,commit,'0:0',4,'/private/tmp'),/unsafe_bootstrap_identity/);
  assert.ok(existsSync(good.path),'foreign bootstrap identity must not delete the root');
  for(const check of ['wrong-commit','missing-marker','wrong mode','invalid invocation','wrong tmpdir']){
    const x=allocate();
    if(check==='missing-marker')rmSync(x.path+'/.stage-commit');
    if(check==='wrong mode')chmodSync(x.path+'/.stage-commit',0o644);
    assert.throws(()=>stagePreflight(x.source,check==='wrong-commit'?'a'.repeat(40):commit,x.identity,check==='invalid invocation'?3:4,check==='wrong tmpdir'?'/tmp':'/private/tmp'));
    assert.ok(!existsSync(x.path),'verified, pre-build bootstrap root should be cleaned: '+check);
  }
});
