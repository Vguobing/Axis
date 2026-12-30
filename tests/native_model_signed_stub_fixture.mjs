// Build/sign a disposable synthetic native stub only; NEVER execute it.
import assert from 'node:assert/strict';
import {mkdtempSync,mkdirSync,writeFileSync,copyFileSync,chmodSync,readFileSync,rmSync} from 'node:fs';
import {join} from 'node:path';
import {createHash,randomUUID} from 'node:crypto';
import {spawnSync} from 'node:child_process';
import {NATIVE_QA_LEAVES} from '../services/host/native_model_launch_manifest.mjs';
const sha=x=>createHash('sha256').update(x).digest('hex');
export function command(exe,args){const r=spawnSync(exe,args,{stdio:'pipe',timeout:10000});assert.equal(r.status,0,'build-only signed synthetic fixture failed');}
export function signedFixture(t,{onRoot=()=>{}}={}){
  const root=mkdtempSync('/private/tmp/axis-local-model-qa.'),app=join(root,'AxisLocalModelQA.app');
  chmodSync(root,0o700);onRoot(root);t.after(()=>rmSync(root,{recursive:true,force:true}));
  for(const leaf of NATIVE_QA_LEAVES){mkdirSync(join(app,leaf,'..'),{recursive:true});}
  const c=join(root,'synthetic.c'),exe=join(app,'Contents/MacOS/AxisLocalModelQA'),lib=join(root,'dummy.dylib');
  writeFileSync(c,'int main(void){return 0;}\n');
  command('/usr/bin/clang',[c,'-o',exe]);command('/usr/bin/clang',['-dynamiclib',c,'-o',lib]);
  for(const leaf of NATIVE_QA_LEAVES.filter(x=>x.endsWith('.dylib')||x.endsWith('.so'))){
    copyFileSync(lib,join(app,leaf));command('/usr/bin/codesign',['--force','--sign','-',join(app,leaf)]);
  }
  const bundleId='com.axis.qa.localmodel.light-fixed.'+randomUUID();
  const plist=(dict)=>'<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>'+dict+'</dict></plist>';
  const kv=(k,v)=>'<key>'+k+'</key><string>'+v+'</string>';
  writeFileSync(join(app,'Contents/Info.plist'),plist(kv('CFBundleIdentifier',bundleId)+kv('CFBundleExecutable','AxisLocalModelQA')+kv('CFBundlePackageType','APPL')+kv('AxisQAReceiptProtocol','container-model-v1')+kv('AxisQAProfile','light-fixed')));
  const ent=join(root,'entitlements.plist');writeFileSync(ent,plist('<key>com.apple.security.app-sandbox</key><true/><key>com.apple.security.files.user-selected.read-only</key><true/>'));
  command('/usr/bin/codesign',['--force','--sign','-','--entitlements',ent,app]);
  const files=Object.fromEntries(NATIVE_QA_LEAVES.map(n=>[n,sha(readFileSync(join(app,n)))]));
  const manifestDigest=sha(JSON.stringify(['axis-native-qa-manifest-v1',bundleId,NATIVE_QA_LEAVES.map(n=>[n,files[n]])]));
  return {root,bundleId,files,manifestDigest};
}
