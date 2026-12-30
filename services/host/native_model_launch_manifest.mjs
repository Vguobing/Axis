// Fixed QA installation manifest verification. No caller-supplied command,
// runtime path, model path, open/launch or generic shell. Until deliberately
// packaged/trusted by the desktop, only a private disposable QA root is valid.
// Expected hashes must come from a separately reviewed signed build manifest,
// never learned at launch from whichever bundle happens to be present.
import {spawnSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {lstatSync,realpathSync,openSync,fstatSync,closeSync,readSync,readdirSync,constants} from 'node:fs';
import {join} from 'node:path';
const hex=x=>typeof x==='string'&&/^[0-9a-f]{64}$/.test(x);
export const NATIVE_QA_LEAVES=Object.freeze([
  'Contents/Frameworks/libggml-base.1.dylib','Contents/Frameworks/libggml.1.dylib',
  'Contents/Frameworks/libllama.1.dylib','Contents/Frameworks/libomp.dylib',
  'Contents/Info.plist','Contents/MacOS/AxisLocalModelQA',
  'Contents/Resources/CPU/libggml-cpu-apple_m1.so','Contents/_CodeSignature/CodeResources']);
const deny=()=>{throw Error('native_manifest_rejected');};
const exact=(v,keys)=>v&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&
  Reflect.ownKeys(v).length===keys.length&&keys.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(v,k)??{},'value'));
const uid=()=>process.getuid();
const snapshot=s=>[s.dev,s.ino,s.mode,s.uid,s.nlink,s.size,s.mtimeNs,s.ctimeNs].map(String).join(':');
function fileHash(path){
  if(realpathSync.native(path)!==path)deny();
  const before=lstatSync(path,{bigint:true});
  if(!before.isFile()||before.uid!==BigInt(uid())||before.nlink!==1n||(before.mode&0o022n)!==0n||
    before.size<1n||before.size>64n*1024n*1024n)deny();
  const fd=openSync(path,constants.O_RDONLY|constants.O_NOFOLLOW|constants.O_NONBLOCK);
  try{
    if(snapshot(fstatSync(fd,{bigint:true}))!==snapshot(before))deny();
    const h=createHash('sha256'),buf=Buffer.alloc(256*1024);
    let read=0;
    while(read<Number(before.size)){
      const n=readSync(fd,buf,0,Math.min(buf.length,Number(before.size)-read),read);
      if(n<=0)deny();h.update(buf.subarray(0,n));read+=n;
    }
    if(snapshot(fstatSync(fd,{bigint:true}))!==snapshot(before)||
      snapshot(lstatSync(path,{bigint:true}))!==snapshot(before))deny();
    return {digest:h.digest('hex'),identity:snapshot(before)};
  }finally{closeSync(fd);}
}
function call(exe,args,input){
  // Only two absolute Apple executables, with fixed bounded argument shapes in
  // this module; no user-controlled executable, flags, shell or stdin.
  const r=spawnSync(exe,args,{input,encoding:'utf8',timeout:8000,maxBuffer:16384,
    env:{PATH:'/usr/bin:/bin'},stdio:['pipe','pipe','pipe']});
  if(r.error||r.status!==0||r.signal)deny();
  return r.stdout;
}
function plistString(plist,key){
  return call('/usr/bin/plutil',['-extract',key,'raw','-o','-',plist]).trim();
}
function bundleTree(app){
  const files=[],directories=[];
  function visit(path,relative){
    if(realpathSync.native(path)!==path)deny();
    const s=lstatSync(path,{bigint:true});
    if(s.uid!==BigInt(uid())||(s.mode&0o022n)!==0n||s.isSymbolicLink())deny();
    if(s.isDirectory()){
      directories.push([relative,snapshot(s)]);
      for(const name of readdirSync(path).sort()){
        if(!/^[A-Za-z0-9._-]+$/.test(name))deny();
        visit(join(path,name),relative?relative+'/'+name:name);
      }
    }else if(s.isFile())files.push(relative);else deny();
    if(files.length>8||directories.length>8)deny();
  }
  visit(app,'');
  files.sort();if(JSON.stringify(files)!==JSON.stringify(NATIVE_QA_LEAVES)||JSON.stringify(directories.map(x=>x[0]).sort())!==JSON.stringify(['','Contents','Contents/Frameworks','Contents/MacOS','Contents/Resources','Contents/Resources/CPU','Contents/_CodeSignature']))deny();
  return directories;
}
export function createNativeModelLaunchManifest(config){
  if(process.platform!=='darwin'||!exact(config,['root','bundleId','files','manifestDigest'])||
    typeof config.root!=='string'||!/^\/private\/tmp\/axis-local-model-qa\.[A-Za-z0-9]{6}$/.test(config.root)||
    !/^com\.axis\.qa\.localmodel\.light-fixed\.[0-9a-f-]{36}$/.test(config.bundleId)||
    !exact(config.files,NATIVE_QA_LEAVES)||!NATIVE_QA_LEAVES.every(n=>hex(config.files[n]))||!hex(config.manifestDigest))deny();
  const root=config.root,bundleId=config.bundleId,app=join(root,'AxisLocalModelQA.app');
  const expected=Object.freeze(Object.fromEntries(NATIVE_QA_LEAVES.map(n=>[n,config.files[n]])));
  const digest=createHash('sha256').update(JSON.stringify(['axis-native-qa-manifest-v1',bundleId,
    NATIVE_QA_LEAVES.map(n=>[n,expected[n]])])).digest('hex');
  if(digest!==config.manifestDigest)deny();
  function verify(){
    const rs=lstatSync(root,{bigint:true});
    if(realpathSync.native(root)!==root||!rs.isDirectory()||rs.uid!==BigInt(uid())||(rs.mode&0o777n)!==0o700n)deny();
    const initialRoot=snapshot(rs),dirs=bundleTree(app), identities=[];
    for(const n of NATIVE_QA_LEAVES){
      const f=fileHash(join(app,n));if(f.digest!==expected[n])deny();identities.push([n,f.identity]);
    }
    // Verify exact sealed bytes and exact minimal entitlements. Ad-hoc QA
    // signatures and a private folder do not resist an actively malicious
    // same-user writer or constitute production notarization.
    call('/usr/bin/codesign',['--verify','--strict','--deep',app]);
    const plist=join(app,'Contents/Info.plist');
    if(plistString(plist,'CFBundleIdentifier')!==bundleId||
       plistString(plist,'CFBundleExecutable')!=='AxisLocalModelQA'||
       plistString(plist,'AxisQAReceiptProtocol')!=='container-model-v1'||
       plistString(plist,'AxisQAProfile')!=='light-fixed')deny();
    const entXml=call('/usr/bin/codesign',['-d','--entitlements',':-',app]);
    let e;try{e=JSON.parse(call('/usr/bin/plutil',['-convert','json','-o','-','-'],entXml));}catch{deny();}
    if(!exact(e,['com.apple.security.app-sandbox','com.apple.security.files.user-selected.read-only'])||
       e['com.apple.security.app-sandbox']!==true||e['com.apple.security.files.user-selected.read-only']!==true)deny();
    if(snapshot(lstatSync(root,{bigint:true}))!==initialRoot||JSON.stringify(bundleTree(app))!==JSON.stringify(dirs)||
       identities.some(([n,i])=>snapshot(lstatSync(join(app,n),{bigint:true}))!==i))deny();
    return Object.freeze({app,bundleId,manifestDigest:digest,profile:'light-fixed',protocol:'container-model-v1',
      identity:createHash('sha256').update(JSON.stringify([initialRoot,dirs,identities])).digest('hex')});
  }
  return Object.freeze({verify,bundleId,manifestDigest:digest});
}
