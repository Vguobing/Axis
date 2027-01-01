// Post-sign canonical public manifest payload only. Does not sign, launch,
// access a container, or read a bearer/file content.
import fs from 'node:fs';
const [scopePath,team,cdhash,revision,expiry]=process.argv.slice(2);
if(process.argv.length!==7)process.exit(77);
const hex=(s,n)=>typeof s==='string'&&s.length===n&&/^[0-9a-f]+$/.test(s);
const uuid=s=>typeof s==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(s);
const dec=s=>typeof s==='string'&&/^(0|[1-9][0-9]*)$/.test(s)&&s.length<=20;
const ts=s=>typeof s==='string'&&/^[1-9][0-9]*\.(0|[1-9][0-9]*)$/.test(s)&&Number(s.split('.')[1])<1e9;
const now=Math.floor(Date.now()/1000);
if(!/^[A-Z0-9]{10}$/.test(team??'')||!hex(cdhash,40)||!hex(revision,40)||!dec(expiry)||Number(expiry)<=now||Number(expiry)>now+3600)process.exit(77);
const d=JSON.parse(fs.readFileSync(scopePath,'utf8')),s=d.scope,r=d.rootIdentity,f=d.fileIdentity;
const prefix='/private/tmp/axis-local-preview-qa-';
if(!s||!r||!f||Object.keys(d).length!==3||!hex(s.runtimeId,64)||!hex(s.instanceId,64)||!hex(s.journalId,64)||!Number.isInteger(s.port)||s.port<1024||s.port>65535||!uuid(s.projectId)||!uuid(s.sessionId)||
 typeof r.path!=='string'||!r.path.startsWith(prefix)||!r.path.endsWith('/project')||!uuid(r.path.slice(prefix.length,-8))||!dec(r.device)||!dec(r.inode)||!ts(r.birthSeconds+'.'+r.birthNanos)||
 f.name!=='README.md'||f.device!==r.device||!dec(f.inode)||!ts(f.birth)||!ts(f.mtime)||!ts(f.ctime)||!dec(f.size)||!hex(f.sha256,64))process.exit(77);
process.stdout.write(['axis/native-local-file-preview-qa/v1','com.axis.qa.localProjectPreview.20270101.v1','synthetic-read-only-powerbox',team,cdhash,revision,s.runtimeId,s.instanceId,s.journalId,String(s.port),s.projectId,s.sessionId,r.path,r.device,r.inode,r.birthSeconds+'.'+r.birthNanos,expiry,f.name,f.device,f.inode,f.birth,f.size,f.mtime,f.ctime,f.sha256].join('\n')+'\n');
