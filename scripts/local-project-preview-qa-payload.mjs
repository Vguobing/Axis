// Post-sign canonical public manifest payload only. Does not sign, launch,
// access a container, or read a bearer/file content.
import fs from 'node:fs';
const [scopePath,team,cdhash,revision,expiry,qaId]=process.argv.slice(2);
if(process.argv.length!==8)process.exit(77);
const hex=(s,n)=>typeof s==='string'&&s.length===n&&/^[0-9a-f]+$/.test(s);
const uuid=s=>typeof s==='string'&&s.length===36&&/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(s);
const dec=s=>typeof s==='string'&&/^(0|[1-9][0-9]*)$/.test(s)&&s.length<=20;
const ts=s=>typeof s==='string'&&/^[1-9][0-9]*\.(0|[1-9][0-9]*)$/.test(s)&&Number(s.split('.')[1])<1e9;
const now=Math.floor(Date.now()/1000);
// Match the explicit receipt from the fresh unsigned stage. This is only
// public payload construction; the signed app independently requires its
// exact compile-time identifier, Apple signature and publisher key.
const qaPrefix='com.axis.qa.localProjectPreview.';
if(typeof qaId!=='string'||!qaId.startsWith(qaPrefix)||!uuid(qaId.slice(qaPrefix.length)))process.exit(77);
if(!/^[A-Z0-9]{10}$/.test(team??'')||!hex(cdhash,40)||!hex(revision,40)||!dec(expiry)||Number(expiry)<=now||Number(expiry)>now+3600)process.exit(77);
// Reject an arbitrary pathname before any filesystem call. The only
// accepted input is the canonical descriptor created by the private fixture.
const scopeMatch=/^\/private\/tmp\/axis-local-preview-qa-([0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12})\/public-scope\.json$/.exec(scopePath??'');
if(!scopeMatch||scopeMatch[0]!==scopePath)process.exit(77);
const base=scopePath.slice(0,-'/public-scope.json'.length);
const rootBefore=fs.lstatSync(base,{bigint:true});
if(!rootBefore.isDirectory()||rootBefore.isSymbolicLink()||rootBefore.uid!==BigInt(process.getuid())||(rootBefore.mode&0o777n)!==0o700n||
   fs.realpathSync.native(base)!==base||fs.realpathSync.native(scopePath)!==scopePath)process.exit(77);
const fd=fs.openSync(scopePath,fs.constants.O_RDONLY|fs.constants.O_NOFOLLOW|fs.constants.O_NONBLOCK);
let raw;
const identity=s=>[s.dev,s.ino,s.birthtimeNs,s.mtimeNs,s.ctimeNs,s.mode,s.uid,s.nlink,s.size].join(':');
try {
 const before=fs.fstatSync(fd,{bigint:true}), atPath=fs.lstatSync(scopePath,{bigint:true});
 if(!before.isFile()||before.uid!==BigInt(process.getuid())||before.nlink!==1n||(before.mode&0o777n)!==0o600n||before.size<=0n||before.size>4096n||
    identity(before)!==identity(atPath))process.exit(77);
 const data=Buffer.alloc(Number(before.size)),extra=Buffer.alloc(1);
 let offset=0;while(offset<data.length){const n=fs.readSync(fd,data,offset,data.length-offset,null);if(n<=0)process.exit(77);offset+=n;}
 if(fs.readSync(fd,extra,0,1,null)!==0||identity(before)!==identity(fs.fstatSync(fd,{bigint:true}))||
    identity(before)!==identity(fs.lstatSync(scopePath,{bigint:true}))||identity(rootBefore)!==identity(fs.lstatSync(base,{bigint:true})))process.exit(77);
 raw=data.toString('utf8');if(!Buffer.from(raw,'utf8').equals(data))process.exit(77);
} finally {fs.closeSync(fd);}
const d=JSON.parse(raw),s=d.scope,r=d.rootIdentity,f=d.fileIdentity;
if(JSON.stringify(d)!==raw||Object.keys(s??{}).length!==6||Object.keys(r??{}).length!==5||Object.keys(f??{}).length!==8||r?.path!==base+'/project')process.exit(77);
const prefix='/private/tmp/axis-local-preview-qa-';
if(!s||!r||!f||Object.keys(d).length!==3||!hex(s.runtimeId,64)||!hex(s.instanceId,64)||!hex(s.journalId,64)||!Number.isInteger(s.port)||s.port<1024||s.port>65535||!uuid(s.projectId)||!uuid(s.sessionId)||
 typeof r.path!=='string'||!r.path.startsWith(prefix)||!r.path.endsWith('/project')||!uuid(r.path.slice(prefix.length,-8))||!dec(r.device)||!dec(r.inode)||!ts(r.birthSeconds+'.'+r.birthNanos)||
 f.name!=='README.md'||f.device!==r.device||!dec(f.inode)||!ts(f.birth)||!ts(f.mtime)||!ts(f.ctime)||!dec(f.size)||!hex(f.sha256,64))process.exit(77);
process.stdout.write(['axis/native-local-file-preview-qa/v1',qaId,'synthetic-read-only-powerbox',team,cdhash,revision,s.runtimeId,s.instanceId,s.journalId,String(s.port),s.projectId,s.sessionId,r.path,r.device,r.inode,r.birthSeconds+'.'+r.birthNanos,expiry,f.name,f.device,f.inode,f.birth,f.size,f.mtime,f.ctime,f.sha256].join('\n')+'\n');
