// Test-only independent durable metadata store. Never a production channel,
// no host database, credential, token, API, provider amounts or network.
import {createInterface} from 'node:readline';
import fs from 'node:fs';
import path from 'node:path';
import {tmpdir} from 'node:os';
import {DatabaseSync} from 'node:sqlite';
import {createHash} from 'node:crypto';
const fields=Object.freeze({
 add_begin:['provider','intentId'],
 binding_complete:['accountRef','expectedEpoch','attemptId','authorizationExpiresAt','intentId'],
 attempt_cancel:['accountRef','expectedEpoch','attemptId','intentId'],
 reauthorize_begin:['accountRef','expectedEpoch','intentId'],disable:['accountRef','expectedEpoch','intentId'],revoke:['accountRef','expectedEpoch','intentId']
});
const MAX=8640000000000000-35000,uuid=/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/,hex=/^[a-f0-9]{64}$/;
const match=(v,r)=>typeof v==='string'&&r.exec(v)?.[0]===v;
const time=v=>Number.isSafeInteger(v)&&v>0&&v<=MAX;
const epoch=v=>Number.isSafeInteger(v)&&v>0;
const account=v=>typeof v==='string'&&v.startsWith('account-')&&match(v.slice(8),uuid);
const exact=(v,k)=>!!v&&Object.getPrototypeOf(v)===Object.prototype&&Object.keys(v).length===k.length&&k.every(x=>Object.hasOwn(v,x));
const fail=()=>{throw Error('fixture outbox unavailable');};
const hash=x=>createHash('sha256').update(x).digest('hex');
const schemas={
 meta:'CREATE TABLE meta(version INTEGER PRIMARY KEY CHECK(version=2)) STRICT',
 entries:`CREATE TABLE entries(intent_id TEXT PRIMARY KEY,metadata TEXT NOT NULL,state TEXT NOT NULL CHECK(state IN('pending','confirmed','rejected'))) STRICT`
};
function parse(text){
 if(typeof text!=='string'||text.length>2048)fail();
 const x=JSON.parse(text);
 if(!exact(x,['version','actorId','runtimeId','journalId','operation','binding','createdAt','digest'])||x.version!==2||x.actorId!=='host-admin'||
    !match(x.runtimeId,hex)||!match(x.journalId,hex)||!Object.hasOwn(fields,x.operation)||!time(x.createdAt)||
    !exact(x.binding,fields[x.operation]))fail();
 const b=Object.fromEntries(fields[x.operation].map(k=>[k,x.binding[k]]));
 if(!match(b.intentId,uuid)||(x.operation==='add_begin'?b.provider!=='deepseek':!account(b.accountRef)||!epoch(b.expectedEpoch))||
    (['binding_complete','attempt_cancel'].includes(x.operation)&&!match(b.attemptId,uuid))||
    (x.operation==='binding_complete'&&!time(b.authorizationExpiresAt)))fail();
 const digest=hash(JSON.stringify(['axis/provider-account-recovery/v2','host-admin',x.runtimeId,x.journalId,x.operation,fields[x.operation].map(k=>b[k])]));
 if(x.digest!==digest||JSON.stringify({version:2,actorId:'host-admin',runtimeId:x.runtimeId,journalId:x.journalId,operation:x.operation,binding:b,createdAt:x.createdAt,digest})!==text)fail();
 return x;
}
function fingerprint(p,dir){
 const s=fs.lstatSync(p,{bigint:true});
 if(fs.realpathSync.native(p)!==p||s.uid!==BigInt(process.getuid())||
   (dir?(!s.isDirectory()||(s.mode&0o777n)!==0o700n):(!s.isFile()||s.nlink!==1n||(s.mode&0o777n)!==0o600n)))fail();
 return {dev:s.dev.toString(),ino:s.ino.toString()};
}
function same(a,b){return exact(a,['dev','ino'])&&exact(b,['dev','ino'])&&a.dev===b.dev&&a.ino===b.ino;}
const rl=createInterface({input:process.stdin}),lines=rl[Symbol.asyncIterator](),out=v=>console.log(JSON.stringify(v));
let db,root,file,witness;
function syncPath(p){const fd=fs.openSync(p,'r');try{fs.fsyncSync(fd);}finally{fs.closeSync(fd);}}
function filesFixed(){
 const r=fingerprint(root,true),f=fingerprint(file,false);
 if(!same(r,witness.root)||!same(f,witness.file))fail();
 const names=fs.readdirSync(root);
 if(!names.includes('outbox.sqlite')||names.some(n=>!['outbox.sqlite','outbox.sqlite-wal','outbox.sqlite-shm','outbox.sqlite-journal'].includes(n)))fail();
 for(const n of names)fingerprint(path.join(root,n),false);
}
function fixed(){
 filesFixed();
 if(db.prepare('PRAGMA journal_mode').get().journal_mode!=='wal'||db.prepare('PRAGMA synchronous').get().synchronous<2||
    db.prepare('PRAGMA foreign_keys').get().foreign_keys!==1)fail();
}
function schema(){
 const rows=db.prepare("SELECT name,type,sql FROM sqlite_schema WHERE name NOT LIKE 'sqlite_%' ORDER BY name").all();
 if(rows.length!==2||rows.some(r=>r.type!=='table'||!Object.hasOwn(schemas,r.name)||r.sql!==schemas[r.name])||
    db.prepare('SELECT version FROM meta').all().length!==1||db.prepare('SELECT version FROM meta').get().version!==2)fail();
}
function transact(fn,read=false){
 fixed();db.exec(read?'BEGIN':'BEGIN IMMEDIATE');
 try{fixed();schema();const value=fn();fixed();db.exec('COMMIT');return value;}
 catch(e){try{db.exec('ROLLBACK')}catch{}throw e;}
}
function rows(){
 const all=db.prepare('SELECT * FROM entries ORDER BY intent_id').all();
 if(all.length>512)fail();
 for(const r of all){
   const x=parse(r.metadata);
   if(x.binding.intentId!==r.intent_id||!['pending','confirmed','rejected'].includes(r.state))fail();
 }
 if(all.filter(r=>r.state==='pending').length>1)fail();
 return all;
}
try{
 const line=await lines.next();if(line.done)fail();
 const cfg=JSON.parse(line.value);
 if(!['create','open'].includes(cfg.mode)||typeof cfg.root!=='string'||path.dirname(cfg.root)!==fs.realpathSync.native(tmpdir())||
    !/^axis-provider-recovery-client-outbox-[A-Za-z0-9]+$/.test(path.basename(cfg.root)))fail();
 root=cfg.root;file=path.join(root,'outbox.sqlite');
 const r=fingerprint(root,true);
 if(cfg.mode==='create'){
   if(cfg.witness!==undefined||fs.readdirSync(root).length!==0)fail();
   fs.closeSync(fs.openSync(file,'wx',0o600));syncPath(file);syncPath(root);witness={root:r,file:fingerprint(file,false)};
 }else{
   witness=cfg.witness;
   if(!exact(witness,['root','file'])||!same(r,witness.root)||!same(fingerprint(file,false),witness.file))fail();
 }
 filesFixed();
 if(cfg.mode==='open'){
   // Read-only validation of exact durable schema before mutable open; any
   // SQLite WAL/SHM auxiliaries remain confined to this disposable directory.
   db=new DatabaseSync(file,{readOnly:true});
   try{if(db.prepare('PRAGMA journal_mode').get().journal_mode!=='wal')fail();schema();}finally{db.close();db=null;}
   filesFixed();
 }
 db=new DatabaseSync(file);db.exec('PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON');
 fixed();
 if(cfg.mode==='create'){
   db.exec('BEGIN IMMEDIATE');
   try{for(const s of Object.values(schemas))db.exec(s);db.exec('INSERT INTO meta VALUES(2)');db.exec('COMMIT');}
   catch(e){db.exec('ROLLBACK');throw e;}
 }
 schema();if(cfg.mode==='create'){syncPath(file);syncPath(root);}out({type:'ready',witness});
 for(;;){
   const line=await lines.next();if(line.done||line.value==='stop')break;
   try{
     const x=JSON.parse(line.value);
     if(exact(x,['type'])&&x.type==='pending'){
       const entries=transact(()=>rows().filter(r=>r.state==='pending').map(r=>r.metadata),true);
       out({type:'pending',entries});
     }else if(exact(x,['type','entry'])&&x.type==='put'){
       const e=parse(x.entry);
       transact(()=>{
         const all=rows();if(all.length>=512||all.some(r=>r.intent_id===e.binding.intentId||r.state==='pending'))fail();
         db.prepare("INSERT INTO entries VALUES(?,?,'pending')").run(e.binding.intentId,x.entry);
       });
       out({type:'put'});
     }else if(exact(x,['type','entry','disposition'])&&x.type==='terminalize'){
       const e=parse(x.entry);if(!['confirmed','rejected'].includes(x.disposition)||x.disposition==='rejected'&&e.operation==='binding_complete')fail();
       transact(()=>{
         rows();
         if(db.prepare("UPDATE entries SET state=? WHERE intent_id=? AND metadata=? AND state='pending'").run(x.disposition,e.binding.intentId,x.entry).changes!==1)fail();
       });
       out({type:'terminalized'});
     }else fail();
   }catch{out({type:'denied'});}
 }
 db.close();rl.close();process.stdin.destroy();
}catch{try{db?.close()}catch{};out({type:'denied'});rl.close();process.stdin.destroy();process.exitCode=1;}
