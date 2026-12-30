// Explicit local directory metadata administration, default disconnected.
// Does not grant filesystem access, traversal, cwd, engine, remote ACL or
// actual native chooser authority. Broker must be trusted host-side IPC,
// never populated from HTTP or remote role strings.
import { DatabaseSync } from 'node:sqlite';
import { createHash,createHmac,randomBytes,timingSafeEqual } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { Fault } from './store.mjs';
import { runtimeIdentity,privateDirectory,privateFile } from './lifecycle.mjs';
import { createDirectoryProjectRegistry,DirectoryProjectError } from './directory_project_registry.mjs';

const actions=new Set(['status','register']);
const envelope=['runtimeId','instanceId','port','journalId','nonce','issuedAt','action','params','proof'];
const TTL=30000,SKEW=5000,CHOICE_TTL=300000,CAP=1024;
const exact=(v,keys)=>v!==null&&typeof v==='object'&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&
  Reflect.ownKeys(v).length===keys.length&&keys.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(v,k)??{},'value'));
const hex=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.exec(v)?.[0]===v;
const id=v=>typeof v==='string'&&/^[a-zA-Z0-9_-]{16,128}$/.exec(v)?.[0]===v;
const project=v=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.exec(v)?.[0]===v;
const tokenOK=v=>typeof v==='string'&&v.length===43&&/^[A-Za-z0-9_-]{43}$/.exec(v)?.[0]===v&&Buffer.from(v,'base64url').toString('base64url')===v;
const time=v=>Number.isSafeInteger(v)&&v>0&&v<=Number.MAX_SAFE_INTEGER-CHOICE_TTL;
const port=v=>Number.isInteger(v)&&v>=1024&&v<=65535;
const deny=()=>{throw new Fault(403,'directory_admin_denied','Verified local project directory authorization required');};
const unavailable=()=>{throw new Fault(409,'directory_registry_unavailable','Verified directory registry unavailable; review before retrying');};
const issueError=()=>{throw new Fault(409,'directory_selection_unavailable','Trusted native directory selection unavailable; review before retrying');};
const sha=v=>createHash('sha256').update(JSON.stringify(v),'utf8').digest('hex');
const mac=(token,v)=>createHmac('sha256',token).update(JSON.stringify(v),'utf8').digest('hex');
const equal=(a,b)=>hex(a)&&hex(b)&&timingSafeEqual(Buffer.from(a,'hex'),Buffer.from(b,'hex'));
const nativeIdentity=v=>exact(v,['device','inode','birthtimeNs','lineage'])&&
  ['device','inode','birthtimeNs'].every(k=>typeof v[k]==='string'&&/^[1-9][0-9]{0,31}$/.exec(v[k])?.[0]===v[k])&&hex(v.lineage);
const dirPath=v=>typeof v==='string'&&v.startsWith('/')&&v!=='/'&&Buffer.byteLength(v,'utf8')<=4096&&
  Buffer.from(v,'utf8').toString('utf8')===v&&!/[\x00-\x1f\x7f\\]/.test(v)&&path.posix.normalize(v)===v&&!v.endsWith('/');
const identityValues=i=>[i.device,i.inode,i.birthtimeNs,i.lineage];
function binding(action,params){
  if(action==='status'&&exact(params,['projectId'])&&project(params.projectId))return [params.projectId];
  if(action==='register'&&exact(params,['requestId','projectId','selectionId','selectionDigest','confirm'])&&
    id(params.requestId)&&project(params.projectId)&&hex(params.selectionId)&&hex(params.selectionDigest)&&params.confirm===true)
    return [params.requestId,params.projectId,params.selectionId,params.selectionDigest,true];
  deny();
}
function identityOK(i){return i&&hex(i.runtimeId)&&hex(i.instanceId)&&hex(i.journalId)&&port(i.port);}
function proofText(d,b){return ['axis/host-directory-project/v1',d.runtimeId,d.instanceId,d.port,d.journalId,d.nonce,d.issuedAt,d.action,b];}
// Trusted selection broker creates this digest after explicit native choice
// and display of exact project/path. HTTP receives only id+digest, never path.
export function directorySelectionDigest(s){
  if(!exact(s,['runtimeId','instanceId','journalId','projectId','requestId','selectionId','canonicalPath','identity','expiresAt'])||
    !hex(s.runtimeId)||!hex(s.instanceId)||!hex(s.journalId)||!project(s.projectId)||!id(s.requestId)||!hex(s.selectionId)||
    !dirPath(s.canonicalPath)||!nativeIdentity(s.identity)||!time(s.expiresAt))issueError();
  return sha(['axis/directory-choice/v1',s.runtimeId,s.instanceId,s.journalId,s.projectId,s.requestId,s.selectionId,s.expiresAt,s.canonicalPath,...identityValues(s.identity)]);
}
export function makeDirectoryAdminProof(token,identity,action,params,{nonce=randomBytes(32).toString('hex'),now=Date.now()}={}){
  if(!tokenOK(token)||!identityOK(identity)||identity.runtimeId!==runtimeIdentity(token)||!hex(nonce)||!time(now))deny();
  const b=binding(action,params),data={runtimeId:identity.runtimeId,instanceId:identity.instanceId,port:identity.port,
    journalId:identity.journalId,nonce,issuedAt:now,action,params:{...params}};
  return {...data,proof:mac(token,proofText(data,b))};
}
export function createDirectoryProjectAdminGate({clock=Date.now}={}){
  let last=0,instance=null;const seen=new Map();
  return Object.freeze({authorize({token,identity,store,action,data}){
    if(!actions.has(action)||!tokenOK(token)||!identityOK(identity)||identity.runtimeId!==runtimeIdentity(token)||
       identity.runtimeId!==store?.runtimeId||identity.journalId!==store?.journalId||!exact(data,envelope)||
       data.runtimeId!==identity.runtimeId||data.instanceId!==identity.instanceId||data.port!==identity.port||
       data.journalId!==identity.journalId||data.action!==action||!hex(data.nonce)||!time(data.issuedAt)||!hex(data.proof))deny();
    store.admin(store.auth(token));
    const b=binding(action,data.params);
    if(!equal(data.proof,mac(token,proofText(data,b))))deny();
    const at=clock();
    if(!time(at)||at<last||data.issuedAt>at+SKEW||data.issuedAt+TTL<=at)deny();
    if(instance!==identity.instanceId){instance=identity.instanceId;seen.clear();}
    last=at;
    for(const [nonce,end] of seen)if(end<=at)seen.delete(nonce);
    if(seen.has(data.nonce)||seen.size>=CAP)deny();
    seen.set(data.nonce,data.issuedAt+TTL);
    return Object.freeze({...data.params});
  }});
}
function openSidecar(directory,store){
  // Supplied by trusted owning host configuration, never from request. No
  // auto-creation of directories; do not chmod/repair a pre-existing unsafe
  // path. A private directory + no symlinks/hardlinks protects ordinary local
  // trust boundary (not a defense against compromised same-user host).
  if(process.platform==='win32'||typeof directory!=='string'||privateDirectory(directory,{create:false})!==directory)unavailable();
  const dirInfo=fs.lstatSync(directory);if((dirInfo.mode&0o777)!==0o700)unavailable();
  const file=path.join(directory,'axis-directory-registry.sqlite');
  const verifyPrivate=f=>{
    if(!privateFile(f,{optional:true}))return false;
    if((fs.lstatSync(f).mode&0o777)!==0o600)unavailable();return true;
  };
  // Never reuse the workbench journal file (even if aliases exist).
  const main=store.db.prepare('PRAGMA database_list').all().find(x=>x.name==='main')?.file;
  if(main&&fs.realpathSync.native(main)===file)unavailable();
  let created=false;
  try{fs.closeSync(fs.openSync(file,'wx',0o600));created=true;}catch(e){if(e.code!=='EEXIST')throw e;}
  if(!verifyPrivate(file))unavailable();
  for(const suffix of ['-journal','-wal','-shm'])verifyPrivate(file+suffix);
  const db=new DatabaseSync(file);
  try{
    // A pre-existing empty/unrelated/corrupt SQLite file is never treated as
    // permission to initialize a registry. No automatic repair or attachment.
    if(!created){
      const objects=db.prepare("SELECT name,type FROM sqlite_schema WHERE name NOT LIKE 'sqlite_%' ORDER BY name").all();
      if(JSON.stringify(objects.map(r=>[r.name,r.type]))!==JSON.stringify([['axis_directory_projects','table'],['axis_directory_registry_meta','table']])||
        db.prepare('PRAGMA user_version').get().user_version!==0||
        db.prepare('PRAGMA table_info(axis_directory_projects)').all().map(r=>r.name).join(',')!=='project_id,canonical_path,identity,ancestor_ids,state'||
        db.prepare('PRAGMA table_info(axis_directory_registry_meta)').all().map(r=>r.name).join(',')!=='singleton,journal_id,version')unavailable();
      const meta=db.prepare('SELECT singleton,journal_id,version FROM axis_directory_registry_meta').all();
      if(meta.length!==1||meta[0].singleton!==1||meta[0].journal_id!==store.journalId||meta[0].version!==1)unavailable();
    }
    db.exec('PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA busy_timeout=1000;');
    if(!verifyPrivate(file))unavailable();
    return db;
  }catch(e){db.close();throw e;}
}
// Opt-in owner creates this sidecar under existing single-host ownership.
// Closing the controller immediately denies any new dispatch and frees the
// sidecar synchronously. No actual native chooser broker exists by default.
export function createDirectoryProjectAdmin({store,sidecarDir,takeApprovedSelection=null,clock=Date.now}={}){
  if(!store||!hex(store.journalId)||!hex(store.runtimeId)||!(store.db instanceof DatabaseSync)||
     (takeApprovedSelection!==null&&typeof takeApprovedSelection!=='function')||typeof clock!=='function')unavailable();
  let db,registry,closed=false,active=null,lastTime=0;
  const usedSelections=new Set(),usedRequests=new Set();
  function now(){
    const at=clock();if(!time(at)||at<lastTime)unavailable();lastTime=at;return at;
  }
  try{
    db=openSidecar(sidecarDir,store);
    registry=createDirectoryProjectRegistry({db,journalId:store.journalId,authorizeLocalAdmin(ctx,intent){
      return !!active&&ctx===active.context&&active.intent===JSON.stringify(intent);
    }});
  }catch{try{db?.close();}catch{}unavailable();}
  function withAuthority(intent,fn){
    if(active||closed)unavailable();
    const context=Object.freeze({});
    active={context,intent:JSON.stringify(intent)};
    try{return fn(context);}finally{active=null;}
  }
  function publicStatus(record,projectId){
    return Object.freeze({version:1,projectId,state:record?.state??'unregistered',
      bindingDigest:record?sha(['axis/directory-binding/v1',store.journalId,record.projectId,
        record.canonicalPath,...identityValues(record.identity)]):null,
      metadataOnly:true,fileAccess:false,engineAccess:false});
  }
  function status(projectId){
    return publicStatus(withAuthority({operation:'view-directory-registration',projectId},ctx=>registry.getRegistration(ctx,projectId)),projectId);
  }
  function dispatch({token,identity,store:actualStore,action,params}){
    if(closed||actualStore!==store||!identityOK(identity)||identity.runtimeId!==store.runtimeId||
       identity.journalId!==store.journalId||!tokenOK(token)||identity.runtimeId!==runtimeIdentity(token))deny();
    store.admin(store.auth(token));
    binding(action,params);
    // Query the authoritative real workspace table, not a label, request
    // role, remote actor, path or ID alone. Default fixed demo ID isn't UUID.
    if(!store.db.prepare('SELECT 1 FROM workspace_projects WHERE id=?').get(params.projectId))
      throw new Fault(404,'directory_project_not_found','Selected workspace project not found');
    try{
      if(action==='status')return status(params.projectId);
      if(!takeApprovedSelection)issueError();
      const at=now();
      if(usedSelections.has(params.selectionId)||usedRequests.has(params.requestId)||usedSelections.size>=CAP)issueError();
      // Consume attempt before asking broker. No automatic replay on errors
      // or unknown outcome. Broker itself MUST consume atomically before
      // returning a trusted approved selection (including across restart).
      usedSelections.add(params.selectionId);usedRequests.add(params.requestId);
      const choice=takeApprovedSelection(Object.freeze({runtimeId:identity.runtimeId,instanceId:identity.instanceId,
        journalId:identity.journalId,projectId:params.projectId,requestId:params.requestId,
        selectionId:params.selectionId,selectionDigest:params.selectionDigest,confirm:true}));
      if(choice instanceof Promise){choice.catch(()=>{});issueError();}
      if(!choice||choice.runtimeId!==identity.runtimeId||choice.instanceId!==identity.instanceId||
        choice.journalId!==identity.journalId||choice.projectId!==params.projectId||choice.requestId!==params.requestId||
        choice.selectionId!==params.selectionId||!time(choice.expiresAt)||choice.expiresAt<=at||choice.expiresAt-at>CHOICE_TTL||
        !equal(directorySelectionDigest(choice),params.selectionDigest))issueError();
      const selected=Object.freeze({projectId:choice.projectId,canonicalPath:choice.canonicalPath,
        identity:Object.freeze({device:choice.identity.device,inode:choice.identity.inode,birthtimeNs:choice.identity.birthtimeNs,lineage:choice.identity.lineage})});
      const record=withAuthority({operation:'register-directory',...selected},ctx=>registry.register(ctx,selected));
      return publicStatus(record,params.projectId);
    }catch(error){
      if(error instanceof Fault)throw error;
      if(error instanceof DirectoryProjectError&&['project_conflict','directory_changed','invalid_directory'].includes(error.code))
        throw new Fault(409,'directory_registration_conflict','Selected directory changed or conflicts; review before retrying');
      unavailable();
    }
  }
  return Object.freeze({
    get supportsStatus(){return !closed;},
    // Missing actual trusted native-choice proof is not filled via HTTP.
    get supportsRegister(){return !closed&&takeApprovedSelection!==null;},
    dispatch,
    close(){if(!closed){closed=true;active=null;db.close();}}
  });
}
