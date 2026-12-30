// Explicit test-only runtime witness. No production host imports this module
// or accepts a recovery reopen permit. Caller is the trusted test parent.
import fs from 'node:fs';
import path from 'node:path';
import {tmpdir} from 'node:os';
import {DatabaseSync} from 'node:sqlite';
import {createHash,randomBytes} from 'node:crypto';
import {runtimeIdentity,acquireRuntimeLock} from './lifecycle.mjs';
const deny=()=>{throw Object.assign(Error('Provider recovery fixture runtime unavailable'),{code:'PROVIDER_RECOVERY_RUNTIME_DENIED'});};
const hex=/^[a-f0-9]{64}$/;
const match=(x,p)=>typeof x==='string'&&p.exec(x)?.[0]===x;
const exact=(v,ks)=>!!v&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&Reflect.ownKeys(v).length===ks.length&&ks.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(v,k)??{},'value'));
const digest=v=>createHash('sha256').update(v).digest('hex');
const hostFiles=new Set(['admin-token','axis.sqlite','axis.sqlite-wal','axis.sqlite-shm','axis.sqlite-journal',
  '.host-lock.sqlite','.host-lock.sqlite-wal','.host-lock.sqlite-shm','.host-lock.sqlite-journal']);
const registryFiles=new Set(['provider.sqlite','provider.sqlite-wal','provider.sqlite-shm','provider.sqlite-journal']);
const identityKeys=['root','host','registry','token','hostDB','lock','providerDB','runtimeId','journalId','hostSchema','providerSchema'];
function fingerprint(p,dir){
  const s=fs.lstatSync(p,{bigint:true});
  if(fs.realpathSync.native(p)!==p||s.uid!==BigInt(process.getuid())||
     (dir?(!s.isDirectory()||(s.mode&0o777n)!==0o700n):(!s.isFile()||s.nlink!==1n||(s.mode&0o777n)!==0o600n)))deny();
  return Object.freeze({dev:s.dev.toString(),ino:s.ino.toString()});
}
function same(x,y){return exact(x,['dev','ino'])&&exact(y,['dev','ino'])&&x.dev===y.dev&&x.ino===y.ino;}
function names(dir,allowed,required=[]){
  const values=fs.readdirSync(dir);
  if(values.some(n=>!allowed.has(n))||required.some(n=>!values.includes(n)))deny();
  for(const n of values)fingerprint(path.join(dir,n),false);
}
function dirs(root){
  if(typeof root!=='string'||path.dirname(root)!==fs.realpathSync.native(tmpdir())||
     !/^axis-provider-account-recovery-http-fixture-[A-Za-z0-9]{6}$/.test(path.basename(root)))deny();
  const rootID=fingerprint(root,true),host=path.join(root,'host'),registry=path.join(root,'registry');
  return {root,rootID,host,registry,token:path.join(host,'admin-token'),hostDB:path.join(host,'axis.sqlite'),
    lock:path.join(host,'.host-lock.sqlite'),providerDB:path.join(registry,'provider.sqlite')};
}
function fixed(d){
  const values=fs.readdirSync(d.root);
  if(values.length!==2||!values.includes('host')||!values.includes('registry'))deny();
  const host=fingerprint(d.host,true),registry=fingerprint(d.registry,true);
  names(d.host,hostFiles,['admin-token','axis.sqlite','.host-lock.sqlite']);
  names(d.registry,registryFiles,['provider.sqlite']);
  return Object.freeze({root:fingerprint(d.root,true),host,registry,token:fingerprint(d.token,false),
    hostDB:fingerprint(d.hostDB,false),lock:fingerprint(d.lock,false),providerDB:fingerprint(d.providerDB,false)});
}
function metadata(d){
  const host=new DatabaseSync(d.hostDB,{readOnly:true});let provider;
  try{
    provider=new DatabaseSync(d.providerDB,{readOnly:true});
    const token=fs.readFileSync(d.token,'utf8');
    if(!/^[A-Za-z0-9_-]{43}\n$/.test(token)||Buffer.from(token.trim(),'base64url').toString('base64url')!==token.trim())deny();
    const runtimeId=runtimeIdentity(token.trim()),journalId=host.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get()?.value;
    const m=provider.prepare('SELECT version,runtime_id,journal_id FROM axis_provider_meta').all();
    if(host.prepare('PRAGMA user_version').get().user_version!==2||host.prepare('PRAGMA journal_mode').get().journal_mode!=='wal'||
       provider.prepare('PRAGMA journal_mode').get().journal_mode!=='wal'||!match(journalId,hex)||m.length!==1||
       m[0].version!==2||m[0].runtime_id!==runtimeId||m[0].journal_id!==journalId)deny();
    const schema=db=>digest(JSON.stringify(db.prepare("SELECT name,type,sql FROM sqlite_schema WHERE name NOT LIKE 'sqlite_%' ORDER BY name,type").all()));
    return Object.freeze({runtimeId,journalId,hostSchema:schema(host),providerSchema:schema(provider)});
  }finally{provider?.close();host.close();}
}
function checkWitness(d,witness,{withMetadata=true}={}){
  if(!exact(witness,identityKeys))deny();
  const current=fixed(d);
  for(const k of ['root','host','registry','token','hostDB','lock','providerDB'])if(!same(current[k],witness[k]))deny();
  for(const k of ['runtimeId','journalId','hostSchema','providerSchema'])if(!match(witness[k],hex))deny();
  if(withMetadata){const m=metadata(d);if(Object.keys(m).some(k=>m[k]!==witness[k]))deny();}
}
// Lock is acquired only after exact fixture path and, on reopen, existing
// file identity witness checks. No missing token/DB/lock is recreated.
export function prepareProviderRecoveryFixture(root,mode,witness){
  let d,lock;
  try{
    d=dirs(root);
    if(mode==='create'){
      if(witness!==undefined||fs.readdirSync(root).length!==0)deny();
      fs.mkdirSync(d.host,{mode:0o700});fs.mkdirSync(d.registry,{mode:0o700});
      if(!same(fingerprint(root,true),d.rootID))deny();
      lock=acquireRuntimeLock(d.host);
      fs.writeFileSync(d.token,randomBytes(32).toString('base64url')+'\n',{flag:'wx',mode:0o600});
      for(const p of [d.hostDB,d.providerDB])fs.closeSync(fs.openSync(p,'wx',0o600));
      fixed(d);
    }else if(mode==='open'){
      checkWitness(d,witness,{withMetadata:false});
      lock=acquireRuntimeLock(d.host);
      checkWitness(d,witness);
    }else deny();
    const token=fs.readFileSync(d.token,'utf8').trim();
    return Object.freeze({hostDB:d.hostDB,providerDB:d.providerDB,token,release:()=>lock.release(),
      witness(){
        const f=fixed(d),m=metadata(d),w=Object.freeze({...f,...m});
        if(mode==='open')checkWitness(d,witness);
        return w;
      }});
  }catch{try{lock?.release();}catch{}deny();}
}
