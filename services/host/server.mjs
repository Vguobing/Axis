import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { tmpdir } from 'node:os';
import { createHmac,randomBytes,timingSafeEqual } from 'node:crypto';
import { DatabaseSync } from 'node:sqlite';
import { fileURLToPath } from 'node:url';
import { AxisStore,Fault } from './store.mjs';
import { privateDirectory,privateFile,assertRuntimeFiles,acquireRuntimeLock,isCurrentRuntimeLock,makeHostIdentity,runtimeIdentity } from './lifecycle.mjs';
import { createDirectoryProjectAdminGate } from './directory_project_admin.mjs';
import { createLocalModelInventoryAdmin } from './local_model_inventory_admin.mjs';
import { createNativeModelQAAdminGate } from './native_model_qa_admin.mjs';
import { createProviderAccountAdminGate,createProviderRecoveryAdminGate } from './provider_account_admin.mjs';
import { createRemoteControlGate,executeRemoteControl } from './remote_control.mjs';
import { readRemoteDeviceAuthorizationsV2 } from './remote_device_list_v2.mjs';
import { createRemoteListenerManager } from './remote_listener.mjs';
import { assertRemoteIdentitySchemaVersion,REMOTE_RENEWAL_FIXTURE_VERSION } from './remote_device_identity_registry.mjs';
import { loadOrCreateRemoteCertificate } from './remote_certificate.mjs';
import { assertCredentialOnlyFixtureProfile } from './remote_store_bridge_v2.mjs';
// A trusted injection alone is insufficient: the server independently checks
// disposable fixture path/identity before opening a host DB, then privately
// associates that exact controller with the store and identity it created.
// Module-private admission. createServer and public start() cannot enable
// renewal control using a caller-supplied Boolean, runtime path or manager.
const RENEWAL_FIXTURE_ADMISSION=Symbol('isolated managed renewal fixture admission');
const renewalFixtureDenied=()=>Object.assign(Error('Remote renewal fixture unavailable'),{code:'REMOTE_RENEWAL_FIXTURE_DENIED'});
const renewalMarkerName='.axis-renewal-fixture-v1';
const identityFields=['root','token','database','lock','marker'];
const descriptorKeys=['v','path',...identityFields,'runtimeId','journalId','permit'];
const credentialOnlyDescriptorKeys=[...descriptorKeys,'profile'];
const fixtureExact=(v,keys)=>v!==null&&typeof v==='object'&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&
  Reflect.ownKeys(v).length===keys.length&&keys.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(v,k)??{},'value'));
const fixtureHex=v=>typeof v==='string'&&v.length===64&&/^[0-9a-f]{64}$/.test(v);
const fixtureCounter=v=>typeof v==='string'&&/^(0|[1-9][0-9]{0,29})$/.exec(v)?.[0]===v;
const fixtureIdentityValid=v=>fixtureExact(v,['dev','ino'])&&fixtureCounter(v.dev)&&fixtureCounter(v.ino);
const samePrivateIdentity=(a,b)=>fixtureIdentityValid(a)&&fixtureIdentityValid(b)&&a.dev===b.dev&&a.ino===b.ino;
function pathIdentity(p,directory=false,{privateMode=true}={}){
  const s=fs.lstatSync(p,{bigint:true});
  if(fs.realpathSync.native(p)!==p||s.uid!==BigInt(process.getuid())||
    (directory?(!s.isDirectory()||(s.mode&0o777n)!==0o700n):(!s.isFile()||s.nlink!==1n||
      (privateMode?(s.mode&0o777n)!==0o600n:(s.mode&0o022n)!==0n))))throw renewalFixtureDenied();
  return Object.freeze({dev:s.dev.toString(),ino:s.ino.toString()});
}
function fixturePath(root){
  if(typeof root!=='string'||path.dirname(root)!==fs.realpathSync.native(tmpdir())||
    /^axis-remote-renewal-managed-[A-Za-z0-9]{6}$/.exec(path.basename(root))?.[0]!==path.basename(root))throw renewalFixtureDenied();
  return root;
}
// Preserve exact v1 evidence for the wider isolated fixture. Credential-only
// descriptors have a distinct version, domain and explicit profile.
const descriptorEvidence=d=>JSON.stringify([d.v,d.path,...identityFields.map(k=>[d[k].dev,d[k].ino]),d.runtimeId,d.journalId,...(d.v===2?[d.profile]:[])]);
const permitProof=d=>createHmac('sha256',Buffer.from(d.permit,'base64url')).update('axis/managed-renewal-resume/v'+d.v+'\n'+descriptorEvidence(d)).digest('hex');
function readFixedPrivateText(file,expected,maxBytes){
  const fd=fs.openSync(file,fs.constants.O_RDONLY|fs.constants.O_NOFOLLOW);
  try{
    const valid=s=>s.isFile()&&s.nlink===1n&&s.uid===BigInt(process.getuid())&&(s.mode&0o777n)===0o600n&&
      samePrivateIdentity(expected,{dev:s.dev.toString(),ino:s.ino.toString()})&&s.size>=1n&&s.size<=BigInt(maxBytes);
    const before=fs.fstatSync(fd,{bigint:true});if(!valid(before))throw renewalFixtureDenied();
    const bytes=Buffer.alloc(Number(before.size));
    if(fs.readSync(fd,bytes,0,bytes.length,0)!==bytes.length)throw renewalFixtureDenied();
    const after=fs.fstatSync(fd,{bigint:true});
    if(!valid(after)||before.size!==after.size||before.mtimeNs!==after.mtimeNs||!samePrivateIdentity(expected,pathIdentity(file)))throw renewalFixtureDenied();
    return new TextDecoder('utf-8',{fatal:true,ignoreBOM:true}).decode(bytes);
  }finally{fs.closeSync(fd);}
}
function tokenText(root,expected){
  const raw=readFixedPrivateText(path.join(root,'admin-token'),expected,44);
  if(raw.length!==44||!/^[A-Za-z0-9_-]{43}\n$/.test(raw)||Buffer.from(raw.trim(),'base64url').toString('base64url')!==raw.trim())throw renewalFixtureDenied();
  return raw.trim();
}
function fixedFixtureEvidence(root){
  return {root:pathIdentity(root,true),token:pathIdentity(path.join(root,'admin-token')),database:pathIdentity(path.join(root,'axis.sqlite')),
    lock:pathIdentity(path.join(root,'.host-lock.sqlite')),marker:pathIdentity(path.join(root,renewalMarkerName))};
}
// Fixed exact, self-created runtime layout; no arbitrary paths, links,
// missing credentials, or unexpected files admitted. WAL/SHM created by
// SQLite may inherit umask 0644 within the 0700 owner-only root.
function checkFixtureLayout(root,{resume=false}={}){
  const allowed=new Set(['admin-token','axis.sqlite','axis.sqlite-wal','axis.sqlite-shm','axis.sqlite-journal','.host-lock.sqlite',
    '.host-lock.sqlite-journal','.host-lock.sqlite-wal','.host-lock.sqlite-shm',renewalMarkerName]);
  const names=fs.readdirSync(root);
  const backupNames=names.filter(n=>/^axis\.pre-(enrollment-v2|renewal-v1)-[a-f0-9]{32}\.sqlite$/.exec(n)?.[0]===n);
  for(const n of names){
    const p=path.join(root,n);
    if(n==='remote-tls-v1'){
      pathIdentity(p,true);
      const tls=fs.readdirSync(p).sort();
      if(tls.join(',')!=='certificate.pem,key.pem,manifest.json')throw renewalFixtureDenied();
      for(const member of tls)pathIdentity(path.join(p,member));
    }else if(backupNames.includes(n))pathIdentity(p);
    else if(allowed.has(n))pathIdentity(p,false,{privateMode:!/(?:-wal|-shm|-journal)$/.test(n)});
    else throw renewalFixtureDenied();
  }
  if(resume&&(!names.includes('remote-tls-v1')||['admin-token','axis.sqlite','.host-lock.sqlite',renewalMarkerName].some(n=>!names.includes(n))||
    ['axis.pre-enrollment-v2-','axis.pre-renewal-v1-'].some(p=>backupNames.filter(n=>n.startsWith(p)).length!==1)))throw renewalFixtureDenied();
}
function checkResumeDescriptor(d,{layout=true,credentialOnlyFixture=false}={}){
  if(typeof credentialOnlyFixture!=='boolean'||!fixtureExact(d,credentialOnlyFixture?credentialOnlyDescriptorKeys:descriptorKeys)||
     d.v!==(credentialOnlyFixture?2:1)||(credentialOnlyFixture&&d.profile!=='credential-only')||!fixtureHex(d.runtimeId)||!fixtureHex(d.journalId)||
     typeof d.permit!=='string'||d.permit.length!==43||Buffer.from(d.permit,'base64url').toString('base64url')!==d.permit)throw renewalFixtureDenied();
  const root=fixturePath(d.path),current=fixedFixtureEvidence(root);
  if(identityFields.some(k=>!samePrivateIdentity(d[k],current[k])))throw renewalFixtureDenied();
  const markerPath=path.join(root,renewalMarkerName),raw=readFixedPrivateText(markerPath,d.marker,64);
  if(!fixtureHex(raw)||!timingSafeEqual(Buffer.from(raw,'hex'),Buffer.from(permitProof(d),'hex')))throw renewalFixtureDenied();
  if(layout)checkFixtureLayout(root,{resume:true});
  return root;
}
function issueResumeDescriptor(root,identity,credentialOnlyFixture){
  const file=path.join(root,renewalMarkerName),fd=fs.openSync(file,'wx',0o600);
  try{
    const descriptor=Object.freeze({v:credentialOnlyFixture?2:1,...(credentialOnlyFixture?{profile:'credential-only'}:{}),path:root,...fixedFixtureEvidence(root),runtimeId:identity.runtimeId,journalId:identity.journalId,
      permit:randomBytes(32).toString('base64url')});
    fs.writeFileSync(fd,permitProof(descriptor),'utf8');fs.fsyncSync(fd);
    const dir=fs.openSync(root,'r');try{fs.fsyncSync(dir);}finally{fs.closeSync(dir);}
    return descriptor;
  }finally{fs.closeSync(fd);}
}
function verifyResumeMetadata(descriptor,credentialOnlyFixture){
  const root=checkResumeDescriptor(descriptor,{credentialOnlyFixture}),token=tokenText(root,descriptor.token);
  if(runtimeIdentity(token)!==descriptor.runtimeId)throw renewalFixtureDenied();
  const db=new DatabaseSync(path.join(root,'axis.sqlite'),{readOnly:true});
  try{
    assertRemoteIdentitySchemaVersion(db);
    const journal=db.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get()?.value;
    if(db.prepare('PRAGMA user_version').get().user_version!==REMOTE_RENEWAL_FIXTURE_VERSION||journal!==descriptor.journalId||
       db.prepare('PRAGMA journal_mode').get().journal_mode!=='wal'||db.prepare('PRAGMA quick_check').get().quick_check!=='ok'||
       db.prepare('PRAGMA foreign_key_check').get()!==undefined)throw renewalFixtureDenied();
    // Read-only verification before opening the managed store; never create or
    // repair the profile based on a surviving descriptor.
    try{assertCredentialOnlyFixtureProfile(db,journal,credentialOnlyFixture);}catch{throw renewalFixtureDenied();}
  }finally{db.close();}
  // The two pre-DDL backups must still describe the same exact journal.
  // Resume never regenerates them or runs a schema migration.
  for(const [prefix,version] of [['axis.pre-enrollment-v2-',2],['axis.pre-renewal-v1-',3]]){
    const name=fs.readdirSync(root).find(n=>n.startsWith(prefix));
    const file=path.join(root,name);pathIdentity(file);
    const backup=new DatabaseSync(file,{readOnly:true});
    try{
      assertRemoteIdentitySchemaVersion(backup);
      if(backup.prepare('PRAGMA user_version').get().user_version!==version||
        backup.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get()?.value!==descriptor.journalId)throw renewalFixtureDenied();
    }finally{backup.close();}
  }
  if(checkResumeDescriptor(descriptor,{credentialOnlyFixture})!==root)throw renewalFixtureDenied();
  return token;
}

const providerFixtureStarts=new WeakMap();
const providerRecoveryFixtureStarts=new WeakMap();
function providerFixtureRoot(candidate){
  try{
    const root=fs.realpathSync.native(candidate),stat=fs.lstatSync(root);
    if(!/^axis-provider-account-http-fixture-[A-Za-z0-9]{6}$/.test(path.basename(root))||
       path.dirname(root)!==fs.realpathSync.native(tmpdir())||!stat.isDirectory()||
       stat.uid!==process.getuid()||(stat.mode&0o777)!==0o700||fs.readdirSync(root).length!==0)return null;
    return {root,dev:stat.dev,ino:stat.ino};
  }catch{return null;}
}
const providerRuntimeDenied=()=>Object.assign(Error('Provider account fixture unavailable'),{code:'PROVIDER_FIXTURE_RUNTIME_DENIED'});
const LIMIT=16*1024;
async function body(req,{canonical=false}={}){
  if(!String(req.headers['content-type']??'').toLowerCase().startsWith('application/json'))throw new Fault(415,'json_required','Use application/json');
  const parts=[];let len=0;
  for await (const part of req){len+=part.length;if(len>LIMIT)throw new Fault(413,'too_large','Request too large');parts.push(part);}
  try { const text=canonical?new TextDecoder('utf-8',{fatal:true,ignoreBOM:true}).decode(Buffer.concat(parts)):Buffer.concat(parts).toString('utf8');const val=JSON.parse(text);if(!val||typeof val!=='object'||Array.isArray(val)||(canonical&&JSON.stringify(val)!==text))throw Error();return val;}
  catch{throw new Fault(400,'bad_json','Expected JSON object');}
}
function reply(res,status,obj){
  res.writeHead(status,{'content-type':'application/json; charset=utf-8','cache-control':'no-store','x-content-type-options':'nosniff'});
  res.end(JSON.stringify(obj));
}
// A controller close failure is evidence of an unconfirmed stop, not a
// successful resolution. Preserve synchronous outcomes and observe async
// failures without unhandled rejections or leaking controller data.
function closeOutcome(close,label){
  // Existing controller close() completes with void or an explicit true.
  // An unknown object/false is not a positive close acknowledgement.
  const confirmed=value=>{const ok=value===undefined||value===true;if(!ok)console.error(label);return ok;};
  try{
    const value=close();
    if(value&&typeof value.then==='function')
      return Promise.resolve(value).then(confirmed,()=>{console.error(label);return false;});
    return confirmed(value);
  }catch{console.error(label);return false;}
}
export function createServer(storeOrProvider,{identity:identityProvider=()=>null,onStopBegin=()=>{},onStop=()=>{},remoteManager:remoteManagerProvider=null,remoteClock=Date.now,enableEnrollmentV2=false,remoteRenewalAdmission=null,directoryProjectAdmin=null,directoryClock=Date.now,localModelInventoryAdmin=null,nativeModelController=null,nativeModelClock=Date.now,providerAccountController=null,providerAccountClock=Date.now,providerRecoveryController=null,providerRecoveryClock=Date.now}={}){
  if(typeof enableEnrollmentV2!=='boolean'||(enableEnrollmentV2&&typeof remoteManagerProvider!=='function'))throw TypeError('Invalid enrollment control configuration');
  if(directoryProjectAdmin!==null&&(typeof directoryProjectAdmin.dispatch!=='function'||typeof directoryProjectAdmin.close!=='function'))
    throw TypeError('Invalid directory project admin configuration');
  const enableRenewalFixture=remoteRenewalAdmission?.marker===RENEWAL_FIXTURE_ADMISSION&&
    typeof remoteRenewalAdmission.current==='function'&&enableEnrollmentV2;
  if(remoteRenewalAdmission!==null&&(!enableRenewalFixture||typeof remoteRenewalAdmission.credentialOnlyFixture!=='boolean'))throw renewalFixtureDenied();
  const credentialOnlyFixture=enableRenewalFixture&&remoteRenewalAdmission.credentialOnlyFixture===true;
  function renewalCurrent(store,identity){
    try{return enableRenewalFixture&&remoteRenewalAdmission.current(store,identity)===true;}catch{return false;}
  }
  const directoryGate=createDirectoryProjectAdminGate({clock:directoryClock});
  let directoryClosed=false,directoryClose=null;
  const closeDirectory=()=>{
    if(directoryClosed||!directoryProjectAdmin)return directoryClose;
    directoryClosed=true;
    return directoryClose=closeOutcome(()=>directoryProjectAdmin.close(),'Axis directory registry shutdown could not be confirmed');
  };
  if(localModelInventoryAdmin!==null&&(typeof localModelInventoryAdmin.dispatch!=='function'||typeof localModelInventoryAdmin.close!=='function'))
    throw TypeError('Invalid local model inventory admin configuration');
  let inventoryClosed=false,inventoryClose=null;
  const closeInventory=()=>{
    if(inventoryClosed||!localModelInventoryAdmin)return inventoryClose;
    inventoryClosed=true;
    return inventoryClose=closeOutcome(()=>localModelInventoryAdmin.close(),'Axis model inventory shutdown could not be confirmed');
  };
  if(nativeModelController!==null&&['dispatch','close','interrupt','supportsHost'].some(k=>typeof nativeModelController[k]!=='function'))
    throw TypeError('Invalid native model QA controller');
  const nativeGate=createNativeModelQAAdminGate({clock:nativeModelClock});let nativeClosed=false,nativeClose=null;
  const closeNative=()=>{
    if(nativeClosed||!nativeModelController)return nativeClose;
    nativeClosed=true;
    return nativeClose=closeOutcome(()=>nativeModelController.close(),'Axis native QA shutdown could not be confirmed');
  };
  const nativeSupports=store=>!nativeClosed&&nativeModelController?.supportsStatus===true&&nativeModelController.supportsHost(store)===true;
  // Default-off account control. The managed application and CLI never
  // construct a provider controller, fixture, native vault or provider API.
  if(providerAccountController!==null&&['dispatch','close','interrupt','supportsHost','validateStartRuntime'].some(k=>typeof providerAccountController[k]!=='function'))
    throw TypeError('Invalid provider account controller');
  const providerGate=createProviderAccountAdminGate({clock:providerAccountClock});let providerClosed=false,providerClose=null;
  const closeProvider=()=>{
    if(providerClosed||!providerAccountController)return providerClose;
    providerClosed=true;
    const bound=providerFixtureStarts.get(providerAccountController);
    if(bound&&bound.server!==server)return providerClose;
    providerFixtureStarts.delete(providerAccountController);
    return providerClose=closeOutcome(()=>providerAccountController.close(),'Axis account control shutdown could not be confirmed');
  };
  const providerSupports=store=>{
    if(providerClosed||!providerAccountController)return false;
    const bound=providerFixtureStarts.get(providerAccountController);
    try{return !!bound&&bound.server===server&&bound.store===store&&bound.identity===identityProvider()&&
      providerAccountController.supportsStatus===true&&providerAccountController.supportsHost(store)===true;}catch{return false;}
  };
  // This separate lane can only be attached by the explicit recovery fixture
  // startup below. Ordinary start/CLI never inject it or load its controller.
  if(providerRecoveryController!==null&&['dispatch','close','interrupt','supportsHost'].some(k=>typeof providerRecoveryController[k]!=='function'))
    throw TypeError('Invalid provider recovery controller');
  const recoveryGate=providerRecoveryController?createProviderRecoveryAdminGate({clock:providerRecoveryClock}):null;
  let recoveryClosed=false,recoveryClose=null;
  const closeRecovery=()=>{
    if(recoveryClosed||!providerRecoveryController)return recoveryClose;
    recoveryClosed=true;
    const bound=providerRecoveryFixtureStarts.get(providerRecoveryController);
    if(bound&&bound.server!==server)return recoveryClose;
    providerRecoveryFixtureStarts.delete(providerRecoveryController);
    return recoveryClose=closeOutcome(()=>providerRecoveryController.close(),'Axis recovery fixture shutdown could not be confirmed');
  };
  const recoverySupports=store=>{
    if(recoveryClosed||!providerRecoveryController)return false;
    const bound=providerRecoveryFixtureStarts.get(providerRecoveryController);
    try{return !!bound&&bound.server===server&&bound.store===store&&bound.identity===identityProvider()&&
      providerRecoveryController.supportsStatus===true&&providerRecoveryController.supportsHost(store)===true;}catch{return false;}
  };
  const remoteGate=createRemoteControlGate({clock:remoteClock,enableEnrollmentV2,enableRenewalFixture});
  let accepting=true,activeRequests=0,drainWaiters=[];
  const retireRequests=()=>{accepting=false;};
  const settleRequests=()=>{if(activeRequests===0){const waiting=drainWaiters;drainWaiters=[];for(const resolve of waiting)resolve(true);}};
  const requestDrain=()=>!accepting?(activeRequests===0?true:new Promise(resolve=>drainWaiters.push(resolve))):false;
  const closeControls=()=>{retireRequests();return [closeDirectory(),closeInventory(),closeNative(),closeProvider(),closeRecovery()].filter(v=>v!==null&&v!==undefined);};
  const server=http.createServer({requestTimeout:10000,headersTimeout:5000,maxHeaderSize:8192}, async(req,res)=>{
    activeRequests++;
    try{
      if(!accepting)throw new Fault(503,'host_stopping','Host control unavailable');
      const store=typeof storeOrProvider==='function'?storeOrProvider():storeOrProvider;
      const isAdmitted=()=>accepting&&(typeof storeOrProvider==='function'?storeOrProvider():storeOrProvider)===store;
      const requireAdmitted=()=>{if(!isAdmitted())throw new Fault(503,'host_stopping','Host control unavailable');};
      const readCurrentBody=async(options)=>{const data=await body(req,options);requireAdmitted();return data;};
      if(!store)throw new Fault(503,'host_starting','Host has not finished starting');
      // Native clients only; this milestone intentionally denies browser cross-origin calls and arbitrary Host headers.
      if(req.headers.origin || req.headers['sec-fetch-site'])throw new Fault(403,'browser_origin','Only native clients at this milestone');
      if(!/^127\.0\.0\.1(?::\d{1,5})?$/.test(req.headers.host??''))throw new Fault(403,'bad_host','Loopback host required');
      const url=new URL(req.url,'http://127.0.0.1'),p=url.pathname,m=req.method;
      // Reject raw/decoded aliases before URL normalization can fall into
      // generic host routes. The renewal control lane is never a generic API.
      const rawPath=req.url.split('?')[0];
      let decodedPath=rawPath;try{decodedPath=decodeURIComponent(rawPath);}catch{}
      if((rawPath.startsWith('/api/host/remote/')||decodedPath.startsWith('/api/host/remote/'))&&rawPath!==p)
        throw new Fault(403,'remote_control_denied','Local verified administrator confirmation required');
      const identity=identityProvider();
      // Never sign an identity for a journal other than the actual open store.
      if(identity?.journalId!=null&&identity.journalId!==store.journalId)
        throw new Fault(503,'journal_identity_mismatch','Host journal identity could not be confirmed');
      // Credential-only local control is not a workbench, even for the
      // trusted fixture administrator. Exact control/public routes only.
      if(credentialOnlyFixture){
        const localPublic=m==='GET'&&(req.url==='/api/health'||/^\/api\/host\/identity\?challenge=[0-9a-f]{64}$/.test(req.url));
        const localStop=m==='POST'&&req.url==='/api/host/stop';
        const localControl=m==='POST'&&/^\/api\/host\/remote\/(status|interfaces|stop|invite|revoke|prepare-v2|devices-v2|prepare-renewal-v1|start-renewal-v1|grant-renewal-v1|disable-renewal-v1|grant-status-renewal-v1|renewal-devices-v1)$/.test(req.url);
        if(!(localPublic||localStop||localControl))throw new Fault(403,'route_denied','Credential-only fixture route denied');
        if(!localStop&&!renewalCurrent(store,identity))throw new Fault(503,'scope_unavailable','Credential-only fixture unavailable');
        if(req.url==='/api/health')return reply(res,200,{ok:true,protocol:1,mode:'credential-only-fixture',host:'127.0.0.1',
          capabilities:['host-proof-v1','journal-proof-v1','remote-control-v1','remote-control-v2','remote-device-list-v2','remote-credential-renewal-fixture-v1','remote-credential-only-fixture-v1']});
      }
      // Separate canonical recovery fixture lane. Raw namespace aliases never
      // fall through to ordinary host routes. Lookup is authenticated but
      // does not create any mutation claim or native/provider activity.
      let rawRecoveryNamespace=false;
      try{rawRecoveryNamespace=decodeURIComponent(req.url.split('?')[0]).startsWith('/api/host/provider-account-recovery-v2');}catch{}
      if(p.startsWith('/api/host/provider-account-recovery-v2')||req.url.startsWith('/api/host/provider-account-recovery-v2')||rawRecoveryNamespace){
        const match=/^\/api\/host\/provider-account-recovery-v2\/(status|begin|add|cancel|reauthorize|disable|revoke|lookup)$/.exec(req.url);
        const countHeader=name=>req.rawHeaders.filter((_,i)=>i%2===0&&req.rawHeaders[i].toLowerCase()===name).length;
        const denied=()=>{throw new Fault(403,'provider_recovery_denied','Verified local recovery fixture authorization required');};
        if(!recoverySupports(store))throw new Fault(404,'not_found','Provider recovery fixture unavailable');
        if(m!=='POST'||!match||match[0]!==req.url||!identity?.journalId||
           req.socket.localAddress!=='127.0.0.1'||req.socket.remoteAddress!=='127.0.0.1'||req.socket.localPort!==identity.port||
           req.headers.host!==`127.0.0.1:${identity.port}`||req.headers['x-axis-journal-id']!==store.journalId||
           ['host','authorization','x-axis-journal-id','content-type','content-length'].some(k=>countHeader(k)!==1)||
           ['origin','sec-fetch-site','proxy-authorization','expect','transfer-encoding'].some(k=>countHeader(k)!==0)||
           req.headers['content-type']!=='application/json'||!/^([1-9][0-9]{0,3})$/.test(req.headers['content-length']??'')||
           Number(req.headers['content-length'])>4096)denied();
        const header=req.headers.authorization;if(typeof header!=='string'||header.length!==50||!header.startsWith('Bearer '))denied();
        const data=await readCurrentBody({canonical:true}),token=header.slice(7),action=match[1];
        const isHostCurrent=()=>isAdmitted()&&!recoveryClosed&&identityProvider()===identity&&(typeof storeOrProvider==='function'?storeOrProvider():storeOrProvider)===store;
        const isRequestCurrent=()=>isHostCurrent()&&!req.aborted&&!res.destroyed;
        if(!isRequestCurrent())denied();
        const params=recoveryGate.authorize({token,identity,store,action,data});
        const context={token,identity,store,action,params,isHostCurrent,isRequestCurrent};
        res.once('close',()=>{if(!res.writableFinished)try{providerRecoveryController.interrupt(context);}catch{}});
        const result=await providerRecoveryController.dispatch(context);
        if(!isRequestCurrent())denied();
        return reply(res,200,result);
      }
      // Classify raw account namespace before normalized generic routes.
      // No traversal/query alias may reach health, host stop or another path.
      let rawAccountNamespace=false;
      try{rawAccountNamespace=decodeURIComponent(req.url.split('?')[0]).startsWith('/api/host/provider-accounts');}catch{}
      if(p.startsWith('/api/host/provider-accounts')||req.url.startsWith('/api/host/provider-accounts')||rawAccountNamespace){
        const match=/^\/api\/host\/provider-accounts\/(status|begin|add|cancel|reauthorize|disable|revoke|refresh)$/.exec(req.url);
        const countHeader=name=>req.rawHeaders.filter((_,i)=>i%2===0&&req.rawHeaders[i].toLowerCase()===name).length;
        const denied=()=>{throw new Fault(403,'provider_account_denied','Verified local account authorization required');};
        if(!providerSupports(store))throw new Fault(404,'not_found','Provider account control unavailable');
        if(m!=='POST'||!match||match[0]!==req.url||!identity?.journalId||
           req.socket.localAddress!=='127.0.0.1'||req.socket.remoteAddress!=='127.0.0.1'||req.socket.localPort!==identity.port||
           req.headers.host!==`127.0.0.1:${identity.port}`||req.headers['x-axis-journal-id']!==store.journalId||
           ['host','authorization','x-axis-journal-id','content-type','content-length'].some(k=>countHeader(k)!==1)||
           ['origin','sec-fetch-site','proxy-authorization','expect','transfer-encoding'].some(k=>countHeader(k)!==0)||
           req.headers['content-type']!=='application/json'||!/^([1-9][0-9]{0,3})$/.test(req.headers['content-length']??'')||
           Number(req.headers['content-length'])>4096)denied();
        const header=req.headers.authorization;if(typeof header!=='string'||header.length!==50||!header.startsWith('Bearer '))denied();
        const data=await readCurrentBody({canonical:true}),token=header.slice(7),action=match[1];
        const isHostCurrent=()=>isAdmitted()&&!providerClosed&&identityProvider()===identity&&(typeof storeOrProvider==='function'?storeOrProvider():storeOrProvider)===store;
        const isRequestCurrent=()=>isHostCurrent()&&!req.aborted&&!res.destroyed;
        if(!isRequestCurrent())denied();
        const params=providerGate.authorize({token,identity,store,action,data});
        const context={token,identity,store,action,params,isHostCurrent,isRequestCurrent};
        res.once('close',()=>{if(!res.writableFinished)try{providerAccountController.interrupt(context);}catch{}});
        const result=await providerAccountController.dispatch(context);
        if(!isRequestCurrent())denied();
        return reply(res,200,result);
      }
      if(m==='GET'&&p==='/api/health')return reply(res,200,{ok:true,protocol:1,mode:'local-demo-marker',host:'127.0.0.1',capabilities:['workbench-v1','request-recovery-v1','history-v1',...(identity?['host-proof-v1']:[]),...(identity?.journalId?['journal-proof-v1']:[]),...(identity?.journalId&&remoteManagerProvider?['remote-control-v1',...(enableEnrollmentV2?['remote-control-v2','remote-device-list-v2']:[]),...(renewalCurrent(store,identity)?['remote-credential-renewal-fixture-v1']:[])]:[]),...(identity?.journalId&&!directoryClosed&&directoryProjectAdmin?.supportsStatus?['directory-project-status-v1',...(directoryProjectAdmin.supportsRegister?['directory-project-register-v1']:[])]:[]),...(identity?.journalId&&!inventoryClosed&&localModelInventoryAdmin?.supportsStatus?['local-model-inventory-v1']:[]),...(identity?.journalId&&nativeSupports(store)?['native-model-qa-v1']:[]),...(identity?.journalId&&providerSupports(store)?['provider-account-fixture-v1']:[]),...(identity?.journalId&&recoverySupports(store)?['provider-account-recovery-fixture-v2']:[])]});
      if(m==='GET'&&p==='/api/host/identity'){
        if(!identity)throw new Fault(404,'not_found','Managed host identity unavailable');
        const nonce=url.searchParams.get('challenge');
        if(!nonce||!(/^[0-9a-f]{64}$/.test(nonce)))throw new Fault(400,'bad_challenge','Expected a 64 digit hex challenge');
        return reply(res,200,identity.proof(nonce));
      }
      if(m==='POST'&&p==='/api/host/stop'){
        // Stop is instance-bound and authenticated without transmitting the
        // admin token or trusting any health JSON/PID claim.
        if(!identity)throw new Fault(404,'not_found','Managed host control unavailable');
        const data=await readCurrentBody();
        if(!identity.authorizeStop(data))throw new Fault(403,'stop_denied','Invalid or stale host stop proof');
        // Invalidate remote scope immediately on accepted host stop, before
        // HTTP response/draining sockets. No new remote start during drain.
        retireRequests(); // synchronous admission retirement before any cleanup
        onStopBegin(); // invalidate remote scope immediately
        closeControls();
        let shutdownRequested=false;
        const shutdown=()=>{if(!shutdownRequested){shutdownRequested=true;onStop();}};
        res.once('finish',shutdown);res.once('close',shutdown);
        return reply(res,200,{accepted:true,instanceId:identity.instanceId});
      }
      // Explicit local read-only model inventory. Both status and refresh
      // require fresh signed local-admin proof, but status is cached/read-only
      // and never contacts a daemon. No address, path, model or account input.
      if(p.startsWith('/api/host/local-model-inventory/')){
        const match=/^\/api\/host\/local-model-inventory\/(status|refresh)$/.exec(req.url);
        const countHeader=name=>req.rawHeaders.filter((_,i)=>i%2===0&&req.rawHeaders[i].toLowerCase()===name).length;
        const inventoryDenied=()=>{throw new Fault(403,'model_inventory_admin_denied','Verified local model directory authorization required');};
        if(!localModelInventoryAdmin||inventoryClosed||!localModelInventoryAdmin.supportsStatus)
          throw new Fault(404,'not_found','Model inventory unavailable');
        if(m!=='POST'||!match||match[0]!==req.url||!identity||!identity.journalId||
           req.socket.localAddress!=='127.0.0.1'||req.socket.remoteAddress!=='127.0.0.1'||req.socket.localPort!==identity.port||
           req.headers.host!==`127.0.0.1:${identity.port}`||req.headers['x-axis-journal-id']!==store.journalId||
           ['host','authorization','x-axis-journal-id','content-type','content-length'].some(k=>countHeader(k)!==1)||
           ['origin','sec-fetch-site','proxy-authorization','expect','transfer-encoding'].some(k=>countHeader(k)!==0)||
           req.headers['content-type']!=='application/json'||!/^([1-9][0-9]{0,3})$/.test(req.headers['content-length']??'')||
           Number(req.headers['content-length'])>4096)inventoryDenied();
        const header=req.headers.authorization;
        if(typeof header!=='string'||header.length!==50||!header.startsWith('Bearer '))inventoryDenied();
        const data=await readCurrentBody({canonical:true});
        const isHostCurrent=()=>isAdmitted()&&!inventoryClosed&&!req.aborted&&!res.destroyed&&identityProvider()===identity&&
          (typeof storeOrProvider==='function'?storeOrProvider():storeOrProvider)===store;
        if(!isHostCurrent())inventoryDenied();
        const result=await localModelInventoryAdmin.dispatch({token:header.slice(7),identity,store,action:match[1],data,isHostCurrent});
        if(!isHostCurrent())inventoryDenied();
        return reply(res,200,result);
      }
      // Distinct default-off native QA route. No controller is constructed
      // from request input, default startup, CLI or remote listener.
      if(p.startsWith('/api/host/native-model-qa/')){
        const match=/^\/api\/host\/native-model-qa\/(status|prepare|start|ticket|cancel)$/.exec(req.url);
        const countHeader=name=>req.rawHeaders.filter((_,i)=>i%2===0&&req.rawHeaders[i].toLowerCase()===name).length;
        const denied=()=>{throw new Fault(403,'native_model_qa_denied','Verified local native model QA authorization required');};
        if(!nativeSupports(store))throw new Fault(404,'not_found','Native model QA unavailable');
        if(m!=='POST'||!match||match[0]!==req.url||!identity?.journalId||
           req.socket.localAddress!=='127.0.0.1'||req.socket.remoteAddress!=='127.0.0.1'||req.socket.localPort!==identity.port||
           req.headers.host!==`127.0.0.1:${identity.port}`||req.headers['x-axis-journal-id']!==store.journalId||
           ['host','authorization','x-axis-journal-id','content-type','content-length'].some(k=>countHeader(k)!==1)||
           ['origin','sec-fetch-site','proxy-authorization','expect','transfer-encoding'].some(k=>countHeader(k)!==0)||
           req.headers['content-type']!=='application/json'||!/^([1-9][0-9]{0,3})$/.test(req.headers['content-length']??'')||
           Number(req.headers['content-length'])>4096)denied();
        const header=req.headers.authorization;if(typeof header!=='string'||header.length!==50||!header.startsWith('Bearer '))denied();
        const data=await readCurrentBody({canonical:true}),token=header.slice(7),action=match[1];
        const isHostCurrent=()=>isAdmitted()&&!nativeClosed&&identityProvider()===identity&&(typeof storeOrProvider==='function'?storeOrProvider():storeOrProvider)===store;
        const isRequestCurrent=()=>isHostCurrent()&&!req.aborted&&!res.destroyed;
        if(!isRequestCurrent())denied();
        const params=nativeGate.authorize({token,identity,store,action,data});
        const context={token,identity,store,action,params,isHostCurrent,isRequestCurrent};
        // A lost response is not safe to replay: invalidate that exact
        // prepared/start/ticket operation before dropping the socket.
        res.once('close',()=>{if(!res.writableFinished)try{nativeModelController.interrupt(context);}catch{}});
        const result=await nativeModelController.dispatch(context);
        if(!isRequestCurrent())denied();
        return reply(res,200,result);
      }
      // Separate default-disconnected local directory metadata surface.
      // HTTP carries only opaque choice ID + digest; no path/identity input.
      if(p.startsWith('/api/host/directory-projects/')){
        const match=/^\/api\/host\/directory-projects\/(status|register)$/.exec(req.url);
        const countHeader=name=>req.rawHeaders.filter((_,i)=>i%2===0&&req.rawHeaders[i].toLowerCase()===name).length;
        if(!directoryProjectAdmin||directoryClosed||!directoryProjectAdmin.supportsStatus)
          throw new Fault(404,'not_found','Directory administration unavailable');
        if(m!=='POST'||!match||match[0]!==req.url||!identity||!identity.journalId||
           req.socket.localAddress!=='127.0.0.1'||req.socket.remoteAddress!=='127.0.0.1'||
           req.headers.host!==`127.0.0.1:${identity.port}`||req.headers['x-axis-journal-id']!==store.journalId||
           ['host','authorization','x-axis-journal-id','content-type'].some(k=>countHeader(k)!==1)||
           req.headers['content-type']!=='application/json')throw new Fault(403,'directory_admin_denied','Verified local project directory authorization required');
        const header=req.headers.authorization;
        if(typeof header!=='string'||header.length!==50||!header.startsWith('Bearer '))throw new Fault(403,'directory_admin_denied','Verified local project directory authorization required');
        const data=await readCurrentBody({canonical:true}),currentIdentity=identityProvider();
        if(directoryClosed||currentIdentity!==identity)throw new Fault(403,'directory_admin_denied','Verified local project directory authorization required');
        const action=match[1],token=header.slice(7),params=directoryGate.authorize({token,identity:currentIdentity,store,action,data});
        // Controller independently checks current local admin and actual project;
        // absent trusted native chooser is a denial, never HTTP-based approval.
        return reply(res,200,directoryProjectAdmin.dispatch({token,identity:currentIdentity,store,action,params}));
      }
      // Remote control is a distinct, local-only action surface. Neither
      // listener creation nor certificate generation occurs on host startup.
      // The path is exact (no queries, normalization, encoding, or aliases).
      if(p.startsWith('/api/host/remote/')){
        const match=/^\/api\/host\/remote\/(status|interfaces|start|stop|invite|revoke|prepare-v2|devices-v2|prepare-renewal-v1|start-renewal-v1|grant-renewal-v1|disable-renewal-v1|grant-status-renewal-v1|renewal-devices-v1)$/.exec(req.url);
        const countHeader=name=>req.rawHeaders.filter((_,i)=>i%2===0&&req.rawHeaders[i].toLowerCase()===name).length;
        if(m!=='POST'||!match||match[0]!==req.url||!identity||!identity.journalId||
           req.socket.localAddress!=='127.0.0.1'||req.socket.remoteAddress!=='127.0.0.1'||
           req.headers.host!==`127.0.0.1:${identity.port}`||req.headers['x-axis-journal-id']!==store.journalId||
           ['host','authorization','x-axis-journal-id','content-type'].some(k=>countHeader(k)!==1)||
           req.headers['content-type']!=='application/json')throw new Fault(403,'remote_control_denied','Local verified administrator confirmation required');
        const header=req.headers.authorization;
        if(typeof header!=='string'||header.length!==50||!header.startsWith('Bearer '))throw new Fault(403,'remote_control_denied','Local verified administrator confirmation required');
        if(enableRenewalFixture&&(!renewalCurrent(store,identity)||req.socket.localPort!==identity.port||
          countHeader('content-length')!==1||['origin','sec-fetch-site','proxy-authorization','expect','transfer-encoding'].some(k=>countHeader(k)!==0)||
          !/^[1-9][0-9]{0,3}$/.test(req.headers['content-length']??'')||Number(req.headers['content-length'])>4096))
          throw new Fault(403,'remote_control_denied','Local verified administrator confirmation required');
        const data=await readCurrentBody({canonical:true});
        // Recheck actual current instance after body receipt. Proof is
        // consumed before invoking any manager operation, including invite.
        const currentIdentity=identityProvider();
        if(enableRenewalFixture&&(!renewalCurrent(store,currentIdentity)||req.aborted||res.destroyed||
           req.socket.localPort!==identity.port||countHeader('content-length')!==1||
           ['origin','sec-fetch-site','proxy-authorization','expect','transfer-encoding'].some(k=>countHeader(k)!==0)||
           !/^[1-9][0-9]{0,3}$/.test(req.headers['content-length']??'')||Number(req.headers['content-length'])>4096))
          throw new Fault(403,'remote_control_denied','Local verified administrator confirmation required');
        if(currentIdentity!==identity)throw new Fault(403,'remote_control_denied','Local verified administrator confirmation required');
        const action=match[1],token=header.slice(7),params=remoteGate.authorize({token,identity:currentIdentity,store,action,data});
        if(action==='devices-v2')return reply(res,200,readRemoteDeviceAuthorizationsV2(store,token));
        const result=await executeRemoteControl(remoteManagerProvider?.(),token,action,params);
        requireAdmitted();
        if(enableRenewalFixture&&(!renewalCurrent(store,currentIdentity)||identityProvider()!==currentIdentity||req.aborted||res.destroyed))
          throw new Fault(503,'scope_unavailable','Remote control outcome must be reviewed');
        return reply(res,200,result);
      }
      if(m==='POST'&&p==='/api/pair')return reply(res,201,store.pair(await readCurrentBody()));
      const header=req.headers.authorization??'';
      // POST data read before auth: re-evaluate expiry/revocation after an async request body.
      const data=m==='POST'?await readCurrentBody():null;
      const actor=store.auth(header.startsWith('Bearer ')?header.slice(7):null);
      // Legacy clients may omit the field. A new managed client pins its
      // authenticated request to the exact verified SQLite journal. Reject
      // malformed/other-journal claims before any authorized read or mutation.
      const expectedJournal=req.headers['x-axis-journal-id'];
      if(expectedJournal!==undefined&&
        (typeof expectedJournal!=='string'||!/^[0-9a-f]{64}$/.test(expectedJournal)||expectedJournal!==store.journalId))
        throw new Fault(409,'journal_mismatch','The requested journal is not the current host journal; reconnect and review');
      if(m==='GET'&&p==='/api/state')return reply(res,200,store.snapshot(actor,url.searchParams.get("sessionId")));
      // Exact local history route, not exposed by the remote transport.
      // Validate raw spelling rather than allowing URL normalization, encoded
      // aliases, repeated keys or implicit numeric coercion of a cursor.
      const history=p.match(/^\/api\/sessions\/([a-zA-Z0-9-]{1,128})\/history$/);
      if(m==='GET'&&history){
        const match=/^\/api\/sessions\/([a-zA-Z0-9-]{1,128})\/history\?beforeSeq=([1-9][0-9]{0,15})&limit=([1-9][0-9]?)$/.exec(req.url);
        if(!match||match[0]!==req.url||match[1]!==history[1])throw new Fault(400,'invalid_history','Expected exact history path with beforeSeq and limit');
        return reply(res,200,store.workbench.history(history[1],Number(match[2]),Number(match[3])));
      }
      if(m==='POST'&&p==='/api/recovery/lookup')return reply(res,200,store.recovery(actor,data));
      if(m==='POST'&&p==='/api/pair-codes')return reply(res,201,store.pairCode(actor));
      if(m==='GET'&&p==='/api/devices')return reply(res,200,{devices:store.devices(actor)});
      if(m==='POST'&&p==='/api/demo')return reply(res,201,store.createDemo(actor));
      if(m==='POST'&&p==='/api/projects')return reply(res,201,store.workbench.createProject(actor,data));
      const projectSessions=p.match(/^\/api\/projects\/([a-zA-Z0-9-]+)\/sessions$/);
      if(m==='POST'&&projectSessions)return reply(res,201,store.workbench.createSession(actor,projectSessions[1],data));
      const messages=p.match(/^\/api\/sessions\/([a-zA-Z0-9-]+)\/messages$/);
      if(m==='POST'&&messages)return reply(res,201,store.workbench.send(actor,messages[1],data));
      const approvals=p.match(/^\/api\/sessions\/([a-zA-Z0-9-]+)\/demo-approval$/);
      if(m==='POST'&&approvals)return reply(res,201,store.workbench.requestApproval(actor,approvals[1],data));

      const revoke=p.match(/^\/api\/devices\/([a-zA-Z0-9-]+)\/revoke$/);
      if(m==='POST'&&revoke)return reply(res,200,store.revoke(actor,revoke[1]));
      const decision=p.match(/^\/api\/actions\/([a-zA-Z0-9-]+)\/decisions$/);
      if(m==='POST'&&decision)return reply(res,200,store.decide(actor,decision[1],data));
      throw new Fault(404,'not_found','Endpoint not found');
    }catch(err){
      if(res.headersSent){res.end();return;}
      if(err instanceof Fault){if(!res.destroyed&&!res.writableEnded)return reply(res,err.status,{error:err.code,message:err.message});return;}
      // Avoid printing request bodies or credentials, even on error.
      console.error('Axis internal error:',err?.name??'Error');
      if(!res.destroyed&&!res.writableEnded)reply(res,500,{error:'internal',message:'Host state could not be confirmed; refresh before taking any further action'});
    }finally{activeRequests--;settleRequests();}
  });
  // Optional local controls release before server drain and remain unavailable
  // to in-flight requests. Directory registration is opt-in; managed model
  // inventory is inert until a separately authenticated explicit refresh.
  const closeLocal=server.close.bind(server);
  server.close=(...args)=>{closeControls();return closeLocal(...args);};
  server.once('error',closeControls);
  server.once('close',closeControls);
  Object.defineProperty(server,'retireRequests',{value:retireRequests});
  Object.defineProperty(server,'requestDrain',{value:requestDrain});
  Object.defineProperty(server,'controlCloseOutcomes',{value:closeControls});
  Object.defineProperty(server,'nativeModelClose',{value:()=>nativeClose});
  Object.defineProperty(server,'providerAccountClose',{value:()=>providerClose});
  Object.defineProperty(server,'providerRecoveryClose',{value:()=>recoveryClose});
  return server;
}
export function start(options){return startManaged(options,null);}
function startManaged({runtimeDir,port=8788,instanceId,enableEnrollmentV2=false,localModelInventoryAdmin=undefined,nativeModelController=null,nativeModelClock=Date.now,providerAccountController=null,providerAccountClock=Date.now},renewalFixture){
  if(typeof enableEnrollmentV2!=='boolean')throw new TypeError('Invalid enrollment control configuration');
  // Managed hosts advertise the read-only feature; construction is inert.
  // A test owner may inject a fixture controller or explicitly disable it;
  // CLI/HTTP callers cannot supply a daemon address or source configuration.
  const modelInventory=localModelInventoryAdmin===undefined?createLocalModelInventoryAdmin():localModelInventoryAdmin;
  let store=null,lock=null,identity=null,runtime=null,remote=null,closing=false,remoteClose=null,shutdownSettled=false;
  // Snapshot fixed fixture-only paths after opening. Recheck the same
  // files, root and OS lock before each local proof and every HTTPS scope use.
  let fixtureDB=null,fixtureToken=null;
  function fixtureFile(name){
    const file=path.join(runtime,name),s=fs.lstatSync(file,{bigint:true});
    if(!s.isFile()||s.nlink!==1n||s.uid!==BigInt(process.getuid())||(s.mode&0o777n)!==0o600n)throw renewalFixtureDenied();
    return {dev:s.dev,ino:s.ino};
  }
  const sameFixtureFile=(a,b)=>!!a&&a.dev===b.dev&&a.ino===b.ino;
  function fixtureCurrent(expectedStore=store,expectedIdentity=identity){
    try{
      if(!renewalFixture||closing||!lock||store!==expectedStore||!store||identity!==expectedIdentity||!identity||
        runtime!==renewalFixture.root||renewalFixture.current()!==true||!isCurrentRuntimeLock(lock,runtime)||
        store.remoteCredentialRenewalFixture!==true||store.db.location('main')!==path.join(runtime,'axis.sqlite')||
        !sameFixtureFile(fixtureDB,fixtureFile('axis.sqlite'))||!sameFixtureFile(fixtureToken,fixtureFile('admin-token')))return false;
      assertRemoteIdentitySchemaVersion(store.db);
      const version=store.db.prepare('PRAGMA user_version').get().user_version,credentialOnlyFixture=renewalFixture.credentialOnlyFixture;
      assertCredentialOnlyFixtureProfile(store.db,store.journalId,credentialOnlyFixture&&version===REMOTE_RENEWAL_FIXTURE_VERSION);
      return !!renewalFixture.descriptor&&checkResumeDescriptor(renewalFixture.descriptor,{layout:false,credentialOnlyFixture})===runtime&&
        runtimeIdentity(tokenText(runtime,renewalFixture.descriptor.token))===identity.runtimeId&&
        store.db.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get()?.value===identity.journalId;
    }catch{return false;}
  }
  function backupMigration(prefix,actualStore){
    // Explicit local preparation holds the real runtime lock and this exact
    // open store. VACUUM INTO includes committed WAL state.
    if(closing||!lock||store!==actualStore||(renewalFixture&&!fixtureCurrent()))throw Error('Migration boundary unavailable');
    const backup=path.join(runtime,prefix+randomBytes(16).toString('hex')+'.sqlite');
    fs.closeSync(fs.openSync(backup,'wx',0o600));
    actualStore.db.prepare('VACUUM INTO ?').run(backup);
    const fd=fs.openSync(backup,'r+');try{fs.fsyncSync(fd);}finally{fs.closeSync(fd);}
    if(process.platform!=='win32'){
      const dirFd=fs.openSync(runtime,'r');try{fs.fsyncSync(dirFd);}finally{fs.closeSync(dirFd);}
    }
    if(renewalFixture&&!fixtureCurrent())throw Error('Migration boundary unavailable');
    return true;
  }
  const remoteManager=()=>{
    if(closing||!store||!runtime||renewalFixture&&!fixtureCurrent())throw new Fault(503,'host_stopping','Host control unavailable');
    // Lazy startup remains inert. The isolated fixture never binds a LAN
    // address and its certificate is generated only after explicit proof.
    if(!remote)remote=createRemoteListenerManager({store,certificateProvider:({address})=>loadOrCreateRemoteCertificate({runtime,host:address,allowTestLoopback:!!renewalFixture}),
      enableEnrollmentV2,...(enableEnrollmentV2?{backupBeforeV2Migration:actualStore=>backupMigration('axis.pre-enrollment-v2-',actualStore)}:{}),
      ...(renewalFixture?{allowTestLoopback:true,enableRenewalFixture:true,credentialOnlyFixture:renewalFixture.credentialOnlyFixture,backupBeforeRenewalMigration:actualStore=>backupMigration('axis.pre-renewal-v1-',actualStore),
        renewalRuntimeCurrent:()=>fixtureCurrent()}:{})});
    return remote;
  };
  const beginClosing=()=>{
    if(closing)return;
    closing=true;
    server.retireRequests();
    if(remote){
      // Invalidate the remote scope before local HTTP drain. A failed remote
      // close or outstanding owned work must not become a success signal.
      remoteClose=closeOutcome(async()=>{const result=await remote.close();return result?.state==='closed';},'Axis remote shutdown could not be confirmed');
    }
  };
  const server=createServer(()=>store,{identity:()=>identity,onStopBegin:beginClosing,onStop:()=>server.close(),remoteManager,enableEnrollmentV2,...(renewalFixture?{remoteRenewalAdmission:{marker:RENEWAL_FIXTURE_ADMISSION,current:fixtureCurrent,credentialOnlyFixture:renewalFixture.credentialOnlyFixture}}:{}),localModelInventoryAdmin:modelInventory,nativeModelController,nativeModelClock,providerAccountController,providerAccountClock});
  const closeLocal=server.close.bind(server);
  server.close=(...args)=>{beginClosing();return closeLocal(...args);};
  const lifecycleEvidence=()=>identity?.journalId?Object.freeze({instanceId:identity.instanceId,runtimeId:identity.runtimeId,
    journalId:identity.journalId,port:identity.port}):null;
  server.on('close',()=>{
    beginClosing();
    if(shutdownSettled)return;
    shutdownSettled=true;
    const unconfirmed=()=>server.emit('axis-close-unconfirmed',lifecycleEvidence());
    const finish=outcomes=>{
      if(outcomes.some(value=>value!==true)){unconfirmed();return;}
      try{
        if(store){store.close();if(store.db.isOpen!==false)throw Error();}
        // Do not finally-release this actual lock if close failed. A dying
        // owned process releases the OS lock; a live uncertain process keeps it.
        if(lock){lock.release();lock=null;}
      }catch{unconfirmed();return;}
      server.emit('axis-closed',lifecycleEvidence());
    };
    const outcomes=[...server.controlCloseOutcomes(),server.requestDrain(),...(remoteClose===null?[]:[remoteClose])];
    if(outcomes.every(value=>typeof value==='boolean')){finish(outcomes);return;}
    Promise.all(outcomes).then(finish,unconfirmed);
  });
  // Bind BEFORE touching runtime files; lock BEFORE token/DB migration.
  server.listen(port,'127.0.0.1',()=>{
    if(closing)return;
    try{
      // An explicitly injected fixture cannot even open an existing or
      // different host runtime. Check before privateDirectory/token/SQLite.
      let fixtureRoot=null;
      if(providerAccountController){
        fixtureRoot=providerFixtureRoot(runtimeDir);
        if(!fixtureRoot||providerAccountController.validateStartRuntime(runtimeDir)!==true)throw providerRuntimeDenied();
        const again=providerFixtureRoot(runtimeDir);
        if(!again||again.root!==fixtureRoot.root||again.dev!==fixtureRoot.dev||again.ino!==fixtureRoot.ino)throw providerRuntimeDenied();
      }
      if(renewalFixture&&(renewalFixture.current()!==true||runtimeDir!==renewalFixture.root||
        (renewalFixture.mode==='create'&&fs.readdirSync(runtimeDir).length!==0)))throw renewalFixtureDenied();
      const resuming=renewalFixture?.mode==='resume';
      if(resuming)checkResumeDescriptor(renewalFixture.descriptor,{credentialOnlyFixture:renewalFixture.credentialOnlyFixture});
      const dir=privateDirectory(runtimeDir,{create:!resuming});
      if(fixtureRoot){
        const s=fs.lstatSync(dir);
        if(fs.realpathSync.native(dir)!==fixtureRoot.root||s.dev!==fixtureRoot.dev||s.ino!==fixtureRoot.ino)throw providerRuntimeDenied();
      }
      runtime=dir;
      assertRuntimeFiles(dir);
      lock=acquireRuntimeLock(dir,{existingOnly:resuming});
      assertRuntimeFiles(dir);
      if(renewalFixture&&(dir!==renewalFixture.root||renewalFixture.current()!==true||!isCurrentRuntimeLock(lock,dir)||
        (!resuming&&fs.readdirSync(dir).some(n=>!['.host-lock.sqlite','.host-lock.sqlite-journal'].includes(n)))))throw renewalFixtureDenied();
      if(fixtureRoot&&fs.existsSync(path.join(dir,'axis.sqlite')))throw providerRuntimeDenied();
      const tokenPath=path.join(dir,'admin-token');
      let token;
      if(resuming)token=verifyResumeMetadata(renewalFixture.descriptor,renewalFixture.credentialOnlyFixture);
      else{
        try{fs.writeFileSync(tokenPath,randomBytes(32).toString('base64url')+'\n',{flag:'wx',mode:0o600});}
        catch(e){if(e.code!=='EEXIST'||renewalFixture)throw e;}
        privateFile(tokenPath,{restrict:true});
        token=fs.readFileSync(tokenPath,'utf8').trim();
      }
      if(!/^[A-Za-z0-9_-]{43}$/.test(token))throw Object.assign(Error('Invalid private token file'),{code:'INVALID_RUNTIME_TOKEN'});
      if(renewalFixture&&(renewalFixture.current()!==true||!isCurrentRuntimeLock(lock,dir)||(!resuming&&fs.existsSync(path.join(dir,'axis.sqlite')))))throw renewalFixtureDenied();
      if(providerAccountController&&fs.existsSync(path.join(dir,'axis.sqlite')))
        throw providerRuntimeDenied();
      store=new AxisStore(path.join(dir,'axis.sqlite'),token,renewalFixture?{clock:renewalFixture.clock,allowRemoteCredentialRenewalFixture:true}:{});
      if(renewalFixture){
        // Only the self-created fixture DB is restricted here, never a user DB.
        privateFile(path.join(dir,'axis.sqlite'),{restrict:!resuming});
        fixtureDB=fixtureFile('axis.sqlite');fixtureToken=fixtureFile('admin-token');
      }
      identity=makeHostIdentity(token,server.address().port,instanceId,store.journalId);
      if(renewalFixture){
        if(resuming){
          if(identity.runtimeId!==renewalFixture.descriptor.runtimeId||identity.journalId!==renewalFixture.descriptor.journalId||
             checkResumeDescriptor(renewalFixture.descriptor,{credentialOnlyFixture:renewalFixture.credentialOnlyFixture})!==dir)throw renewalFixtureDenied();
        }else renewalFixture.descriptor=issueResumeDescriptor(dir,identity,renewalFixture.credentialOnlyFixture);
        if(!fixtureCurrent())throw renewalFixtureDenied();
      }
      if(providerAccountController)providerFixtureStarts.set(providerAccountController,{server,store,identity});
      console.log('Axis local demo host: http://127.0.0.1:'+server.address().port+' (admin token stored privately in runtime directory)');
      server.emit('axis-ready',lifecycleEvidence());
    }catch(err){server.close();server.emit('error',err);}
  });
  return {server,get store(){return store;}};
}
// Creates its own fresh owner-private root, never accepts a caller DB/path.
// No CLI switch, no production runtime or remote network address. Tests may
// inspect the returned fixture root; the existing managed lock owns it until
// axis-closed. The owner can then remove only this disposable root.
export function startRemoteCredentialRenewalFixture(options={}){
  if(!options||![Object.prototype,null].includes(Object.getPrototypeOf(options))||
     Reflect.ownKeys(options).some(k=>!['fixtureOnly','port','clock','credentialOnlyFixture'].includes(k)||!Object.hasOwn(Object.getOwnPropertyDescriptor(options,k),'value')))throw renewalFixtureDenied();
  const {fixtureOnly,port=0,clock=Date.now,credentialOnlyFixture=false}=options;
  if(fixtureOnly!==true||typeof credentialOnlyFixture!=='boolean'||typeof clock!=='function'||!Number.isSafeInteger(port)||port<0||port>65535||(port>0&&port<1024)||
     typeof process.getuid!=='function')throw renewalFixtureDenied();
  const root=fs.mkdtempSync(path.join(fs.realpathSync.native(tmpdir()),'axis-remote-renewal-managed-'));
  const stat=fs.lstatSync(root,{bigint:true});
  const current=()=>{
    try{const s=fs.lstatSync(root,{bigint:true});return fs.realpathSync.native(root)===root&&s.isDirectory()&&s.uid===BigInt(process.getuid())&&
      (s.mode&0o777n)===0o700n&&s.dev===stat.dev&&s.ino===stat.ino;}catch{return false;}
  };
  if(!current())throw renewalFixtureDenied();
  const fixture={root,clock,current,mode:'create',descriptor:null,credentialOnlyFixture};
  const host=startManaged({runtimeDir:root,port,enableEnrollmentV2:true,localModelInventoryAdmin:null},fixture);
  return Object.freeze({server:host.server,root,get store(){return host.store;},get resumeDescriptor(){return fixture.descriptor;}});
}
// Trusted QA parent passes the exact opaque descriptor privately to an
// independent process. No CLI/ordinary start route, no path parameter,
// no recreation of missing DB/token/marker/lock or implicit listener start.
export function resumeRemoteCredentialRenewalFixture(options={}){
  if(!options||![Object.prototype,null].includes(Object.getPrototypeOf(options))||
     Reflect.ownKeys(options).some(k=>!['fixtureOnly','port','clock','descriptor','credentialOnlyFixture'].includes(k)||!Object.hasOwn(Object.getOwnPropertyDescriptor(options,k),'value')))throw renewalFixtureDenied();
  const {fixtureOnly,port=0,clock=Date.now,descriptor:input,credentialOnlyFixture=false}=options;
  if(fixtureOnly!==true||typeof credentialOnlyFixture!=='boolean'||typeof clock!=='function'||!Number.isSafeInteger(port)||port<0||port>65535||(port>0&&port<1024)||
     typeof process.getuid!=='function')throw renewalFixtureDenied();
  const root=checkResumeDescriptor(input,{credentialOnlyFixture});
  // Clone the data-only descriptor, preventing caller mutation while the
  // local bind/lock callback is pending.
  const descriptor=Object.freeze({...input,...Object.fromEntries(identityFields.map(k=>[k,Object.freeze({...input[k]})]))});
  const current=()=>{try{return checkResumeDescriptor(descriptor,{layout:false,credentialOnlyFixture})===root;}catch{return false;}};
  const fixture={root,clock,current,mode:'resume',descriptor,credentialOnlyFixture};
  const host=startManaged({runtimeDir:root,port,enableEnrollmentV2:true,localModelInventoryAdmin:null},fixture);
  return Object.freeze({server:host.server,root,get store(){return host.store;},get resumeDescriptor(){return descriptor;}});
}
// Separate, deliberately test-only managed loopback host. Not reachable via
// normal start()/CLI, no v1 provider/runtime reopen exception. Explicit trusted
// test parent provides witness via private inherited channel on reopen.
export async function startProviderAccountRecoveryFixture({fixtureOnly,root,mode,witness,port=0,controllerFactory}){
  if(fixtureOnly!==true||typeof controllerFactory!=='function'||!['create','open'].includes(mode)||
     !Number.isSafeInteger(port)||port<0||port>65535)throw providerRuntimeDenied();
  const {prepareProviderRecoveryFixture}=await import('./provider_recovery_runtime_fixture.mjs');
  const {DatabaseSync}=await import('node:sqlite');
  let store=null,identity=null,fixture=null,db=null,controller=null,closing=false,readyWitness=null;
  const proxy=Object.freeze({
    get supportsStatus(){return !!controller&&!closing&&controller.supportsStatus===true;},
    supportsHost:s=>controller?.supportsHost(s)===true,
    dispatch:c=>controller.dispatch(c),interrupt:c=>controller?.interrupt(c),
    close:()=>controller?.close()
  });
  const server=createServer(()=>store,{identity:()=>identity,providerRecoveryController:proxy,
    onStopBegin:()=>{closing=true;},onStop:()=>server.close()});
  const closeLocal=server.close.bind(server);
  server.close=(...args)=>{closing=true;return closeLocal(...args);};
  server.on('close',()=>{
    Promise.resolve(server.providerRecoveryClose()).finally(()=>{
      try{db?.close();}finally{try{store?.close();}finally{fixture?.release();server.emit('axis-closed');}}
    });
  });
  server.listen(port,'127.0.0.1',()=>{
    if(closing)return;
    try{
      // Bind before touching temp files. The independent witness helper
      // requires exact fixed root/files and pre-open read-only verification.
      fixture=prepareProviderRecoveryFixture(root,mode,witness);
      store=new AxisStore(fixture.hostDB,fixture.token);
      identity=makeHostIdentity(fixture.token,server.address().port,undefined,store.journalId);
      if(mode==='open'&&(identity.runtimeId!==witness.runtimeId||identity.journalId!==witness.journalId))throw providerRuntimeDenied();
      db=new DatabaseSync(fixture.providerDB);
      db.exec('PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON;');
      controller=controllerFactory({db,store,identity,mode});
      if(!controller||controller.supportsStatus!==true||controller.supportsHost(store)!==true||
         ['dispatch','close','interrupt'].some(k=>typeof controller[k]!=='function'))throw providerRuntimeDenied();
      readyWitness=fixture.witness();
      if(readyWitness.runtimeId!==identity.runtimeId||readyWitness.journalId!==identity.journalId)throw providerRuntimeDenied();
      providerRecoveryFixtureStarts.set(proxy,{server,store,identity});
      server.emit('axis-ready');
    }catch(err){server.close();server.emit('error',err);}
  });
  return Object.freeze({server,get store(){return store;},get witness(){return readyWitness;}});
}
if(process.argv[1]&&path.resolve(process.argv[1])===fileURLToPath(import.meta.url)){
  const args=process.argv.slice(2);
  const get=(flag,def)=>{const i=args.indexOf(flag);return i<0?def:args[i+1];};
  const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'../..');
  const port=Number(get('--port','8788'));
  if(!Number.isSafeInteger(port)||port<1024||port>65535)throw Error('Invalid local port');
  const {server}=start({runtimeDir:path.resolve(get('--runtime',path.join(root,'.axis-runtime'))),port,instanceId:get('--instance-id',undefined)});
  server.on('error',err=>{console.error('Axis host startup failed:',err?.code??err?.name);process.exitCode=1;});
  // The spawning supervisor can observe its own ChildProcess and these
  // private IPC receipts. Disconnected/legacy launchers receive no evidence;
  // this is never exposed as an HTTP proof or persistent PID.
  let pendingReceipts=0;
  function notify(phase,evidence){
    if(!evidence||typeof process.send!=='function'||!process.connected)return;
    const channel=process.channel;if(pendingReceipts++===0)channel?.ref();
    let completed=false;
    const done=()=>{if(completed)return;completed=true;if(--pendingReceipts===0)channel?.unref();};
    try{process.send({kind:'axis-managed-host-lifecycle-v1',phase,...evidence},done);}catch{done();}
  }
  process.channel?.unref();
  server.on('axis-ready',e=>notify('ready',e));
  server.on('axis-closed',e=>notify('closed',e));
  server.on('axis-close-unconfirmed',e=>{console.error('Axis host close unconfirmed; runtime lock retained until process exit');process.exitCode=1;notify('close_unconfirmed',e);});
  for(const sig of ['SIGINT','SIGTERM'])process.on(sig,()=>server.close());
}
