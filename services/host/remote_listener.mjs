import os from 'node:os';
import { createPrivateKey, X509Certificate } from 'node:crypto';
import { Fault } from './store.mjs';
import { validateRemoteEndpoint } from './remote_pairing.mjs';
import { createRemoteStoreBridge } from './remote_store_bridge.mjs';
import { createRemoteStoreBridgeV2,assertCredentialOnlyFixtureProfile,prepareCredentialOnlyFixtureProfile } from './remote_store_bridge_v2.mjs';
import { migrateRemoteDeviceIdentityV2, migrateRemoteCredentialRenewalFixture, assertRemoteIdentitySchemaVersion, REMOTE_RENEWAL_FIXTURE_VERSION } from './remote_device_identity_registry.mjs';
import { certificateFingerprint, closeRemoteTransport } from './remote_transport.mjs';

// Explicitly managed remote listener; constructing this manager does not even
// enumerate interfaces, create certificates or bind a socket. It owns only its
// HTTPS listener and exact supplied AxisStore, never the local host lifecycle.
const SERVER_AUTH='1.3.6.1.5.5.7.3.1';
const reject=(status,code,message)=>{throw new Fault(status,code,message);};
const unavailable=()=>reject(503,'remote_scope_unavailable','Remote listener scope unavailable');
const closeUnconfirmed=()=>reject(503,'remote_close_unconfirmed','Remote listener shutdown could not be confirmed');
const invalid=()=>reject(400,'invalid_remote_binding','Select one private IPv4 interface and unprivileged port');
function exact(value,keys){
  if(!value||typeof value!=='object'||Array.isArray(value)||![Object.prototype,null].includes(Object.getPrototypeOf(value)))return false;
  const own=Reflect.ownKeys(value);return own.length===keys.length&&keys.every(k=>{const d=Object.getOwnPropertyDescriptor(value,k);return d&&Object.hasOwn(d,'value')&&d.enumerable;});
}
function selection(input,allowTestLoopback){
  const renewal=exact(input,['interfaceName','address','port','pairingVersion','renewalFixture'])&&
    input.pairingVersion===2&&input.renewalFixture===true&&allowTestLoopback===true&&input.address==='127.0.0.1';
  const v2=renewal||(exact(input,['interfaceName','address','port','pairingVersion'])&&input.pairingVersion===2);
  if((!v2&&!exact(input,['interfaceName','address','port']))||typeof input.interfaceName!=='string'||input.interfaceName.length<1||input.interfaceName.length>32||/[\x00-\x20\x7f]/.test(input.interfaceName)||!/^[A-Za-z0-9_.:-]+$/.test(input.interfaceName)||typeof input.address!=='string'||!Number.isInteger(input.port))invalid();
  const loopback=input.address==='127.0.0.1';
  if(input.port===0&&!(allowTestLoopback&&loopback))invalid();
  const validated=validateRemoteEndpoint(`https://${input.address}:${input.port===0?1024:input.port}`,{allowTestLoopback});
  if(!validated)invalid();
  return Object.freeze({interfaceName:input.interfaceName,address:input.address,port:input.port,...(v2?{pairingVersion:2}:{}),...(renewal?{renewalFixture:true}:{})});
}
function findInterface(binding,readInterfaces,allowTestLoopback){
  let interfaces;try{interfaces=readInterfaces();}catch{unavailable();}
  if(!interfaces||typeof interfaces!=='object'||Array.isArray(interfaces))unavailable();
  const matches=[];
  for(const [name,records] of Object.entries(interfaces)){
    if(!Array.isArray(records))continue;
    for(const r of records){
      if(r&&(r.family==='IPv4'||r.family===4)&&r.address===binding.address)matches.push({name,r});
    }
  }
  if(matches.length!==1||matches[0].name!==binding.interfaceName)unavailable();
  const {r}=matches[0];
  const loopback=binding.address==='127.0.0.1';
  if(loopback?!(allowTestLoopback&&r.internal===true):r.internal!==false)unavailable();
  // Capture more than interface name/address. Changes to reported link or
  // subnet metadata invalidate enrollment instead of silently moving networks.
  // OS may omit some optional fields; a later change from null also invalidates.
  const details=[binding.interfaceName,r.address,r.internal,...['mac','netmask','cidr'].map(k=>{
    const value=r[k];if(value!==undefined&&value!==null&&typeof value!=='string')unavailable();return value??null;
  })];
  return JSON.stringify(details);
}
function certInfo(material,address){
  try {
    if(!material||!material.key||!material.certificate)throw Error();
    const cert=new X509Certificate(material.certificate),key=createPrivateKey(material.key);
    const fingerprint=certificateFingerprint(material.certificate),from=Date.parse(cert.validFrom),until=Date.parse(cert.validTo),now=Date.now();
    if(!cert.checkPrivateKey(key)||cert.checkIP(address)!==address||cert.ca||!cert.keyUsage?.includes(SERVER_AUTH)||!Number.isFinite(from)||!Number.isFinite(until)||now<from||now>=until||
      (material.tlsFingerprint!==undefined&&material.tlsFingerprint!==fingerprint))throw Error();
    return {key:material.key,certificate:material.certificate,fingerprint,from,until};
  }catch{reject(503,'remote_certificate_unavailable','Remote certificate could not be verified');}
}
function sameSelection(a,b){return a.interfaceName===b.interfaceName&&a.address===b.address&&a.port===b.port&&
  (a.pairingVersion??1)===(b.pairingVersion??1)&&a.renewalFixture===b.renewalFixture;}
function listen(server,address,port){
  return new Promise((resolve,reject)=>{
    const failed=()=>{server.removeListener('listening',ready);reject(new Fault(409,'remote_listen_failed','Selected remote address or port is unavailable'));};
    const ready=()=>{server.removeListener('error',failed);resolve();};
    server.once('error',failed);server.once('listening',ready);
    try{server.listen({host:address,port,exclusive:true});}catch{server.removeListener('error',failed);server.removeListener('listening',ready);reject(new Fault(409,'remote_listen_failed','Selected remote address or port is unavailable'));}
  });
}

export function createRemoteListenerManager({store,certificateProvider,networkInterfaces=os.networkInterfaces,allowTestLoopback=false,checkIntervalMs=1000,certificateTimeoutMs=3000,enableEnrollmentV2=false,backupBeforeV2Migration,enableRenewalFixture=false,credentialOnlyFixture=false,backupBeforeRenewalMigration,renewalRuntimeCurrent}){
  if(!store||typeof certificateProvider!=='function'||typeof networkInterfaces!=='function'||typeof allowTestLoopback!=='boolean'||!Number.isInteger(checkIntervalMs)||checkIntervalMs<25||checkIntervalMs>5000||!Number.isInteger(certificateTimeoutMs)||certificateTimeoutMs<25||certificateTimeoutMs>10000||typeof enableEnrollmentV2!=='boolean'||(enableEnrollmentV2&&typeof backupBeforeV2Migration!=='function'))throw new TypeError('Invalid remote listener configuration');
  if(typeof enableRenewalFixture!=='boolean'||(enableRenewalFixture&&(!enableEnrollmentV2||!allowTestLoopback||store.remoteCredentialRenewalFixture!==true||
    typeof backupBeforeRenewalMigration!=='function'||typeof renewalRuntimeCurrent!=='function')))throw TypeError('Invalid renewal fixture configuration');
  if(typeof credentialOnlyFixture!=='boolean'||(credentialOnlyFixture&&enableRenewalFixture!==true))throw new TypeError('Invalid credential-only fixture configuration');
  let current=null,providerFlight=null,retired=false,shutdownFailed=false,lastReason='not_started',v2PreparedSchema=null,renewalPrepared=false;
  function fixtureCurrent(){
    if(!enableRenewalFixture)return false;
    try{return renewalRuntimeCurrent()===true;}catch{return false;}
  }
  function requireFixture(){if(!fixtureCurrent()||retired||shutdownFailed)reject(403,'remote_protocol_denied','Renewal fixture unavailable');}

  const authorize=token=>{const actor=store.auth(token);store.admin(actor);return actor;};
  // Durable marker/table presence means this journal has selected v2-only
  // remote enrollment. Even a lost/partial schema must not silently reopen
  // a v1 listener after the explicit migration. Schema version 3 also blocks
  // old binaries that only understand versions 0, 1 and 2.
  function v2Schema(){return store.db.prepare("SELECT type,sql FROM sqlite_schema WHERE name='axis_remote_device_identity_v2'").get();}
  function v2Marker(){return store.db.prepare("SELECT value FROM axis_metadata WHERE key='remote_device_identity_v2_schema'").get();}
  function v2PolicyPresent(){return store.db.prepare('PRAGMA user_version').get().user_version===3||!!(v2Schema()||v2Marker());}
  function v2PolicyReady(){
    const schema=v2Schema();
    return enableEnrollmentV2&&store.db.prepare('PRAGMA user_version').get().user_version===3&&v2PreparedSchema!==null&&schema?.type==='table'&&schema.sql===v2PreparedSchema&&v2Marker()?.value==='1';
  }
  function prepareEnrollmentV2(token){
    authorize(token);if(retired||shutdownFailed)unavailable();
    if(enableRenewalFixture)requireFixture();
    if(!enableEnrollmentV2)reject(403,'remote_protocol_denied','V2 enrollment is not enabled');
    if(current||providerFlight)reject(409,'remote_listener_busy','Stop the remote listener before preparing V2');
    // Explicitly authenticated preparation only. Never migrate from start,
    // status, startup, or an unauthenticated enrollment request.
    v2PreparedSchema=null;
    migrateRemoteDeviceIdentityV2(store,{backupBeforeMigration:backupBeforeV2Migration});
    v2PreparedSchema=v2Schema().sql;
    return Object.freeze({prepared:true,pairingVersion:2});
  }
  function prepareRenewalFixture(token){
    authorize(token);requireFixture();
    if(current||providerFlight)reject(409,'remote_listener_busy','Stop the remote listener before preparing renewal');
    if(v2PreparedSchema===null)reject(409,'remote_v2_not_prepared','Prepare V2 first');
    renewalPrepared=false;
    // Only explicit preparation of a fresh isolated runtime creates the
    // profile. Once v10 exists, a missing or changed marker is never repaired.
    const before=store.db.prepare('PRAGMA user_version').get().user_version;
    if(before===REMOTE_RENEWAL_FIXTURE_VERSION)assertCredentialOnlyFixtureProfile(store.db,store.journalId,credentialOnlyFixture);
    migrateRemoteCredentialRenewalFixture(store,{backupBeforeMigration:backupBeforeRenewalMigration});
    if(credentialOnlyFixture&&before!==REMOTE_RENEWAL_FIXTURE_VERSION)prepareCredentialOnlyFixtureProfile(store);
    assertCredentialOnlyFixtureProfile(store.db,store.journalId,credentialOnlyFixture);
    renewalPrepared=true;
    return Object.freeze({prepared:true,renewalFixture:true});
  }
  function versionAllowed(binding){
    if(binding.renewalFixture===true){
      try{assertRemoteIdentitySchemaVersion(store.db);assertCredentialOnlyFixtureProfile(store.db,store.journalId,credentialOnlyFixture);return fixtureCurrent()&&renewalPrepared&&
        store.db.prepare('PRAGMA user_version').get().user_version===REMOTE_RENEWAL_FIXTURE_VERSION;}
      catch{return false;}
    }
    if(enableRenewalFixture)return false;
    if(binding.pairingVersion===2)return v2PolicyReady();
    return !v2PolicyPresent();
  }
  const observed=()=>{
    // Releasing the logical slot never proves an unsuccessful transport close.
    // Keep the uncertainty sticky even if the listener later disappears: only
    // trusted process retirement may resolve it; ordinary stop never retries.
    if(shutdownFailed)return Object.freeze({state:'unknown',reason:'remote_close_unconfirmed'});
    const slot=current;
    if(!slot)return Object.freeze({state:'closed',reason:lastReason});
    return Object.freeze({state:slot.phase,interfaceName:slot.binding.interfaceName,address:slot.binding.address,port:slot.scope?Number(new URL(slot.scope.endpoint).port):slot.binding.port,...(slot.binding.pairingVersion===2?{pairingVersion:2}:{}),...(slot.binding.renewalFixture===true?{renewalFixture:true}:{}),...(slot.phase==='active'&&slot.scope?{scope:slot.scope}:{}),...(slot.reason?{reason:slot.reason}:{})});
  };
  function unchanged(slot){
    try{return versionAllowed(slot.binding)&&findInterface(slot.binding,networkInterfaces,allowTestLoopback)===slot.interfaceFingerprint&&
      (!slot.scope||(slot.scope.runtimeId===store.runtimeId&&slot.scope.journalId===store.journalId&&Date.now()>=slot.validFrom&&Date.now()<slot.validUntil));}
    catch{return false;}
  }
  async function release(slot){
    if(slot.interval){clearInterval(slot.interval);slot.interval=null;}
    if(slot.bridge)try{slot.bridge.closeEnrollment();await closeRemoteTransport(slot.bridge.server);}
    catch{shutdownFailed=true;closeUnconfirmed();}
  }
  function shutdown(slot,reason){
    if(slot.stopPromise)return slot.stopPromise;
    // Disable invitations and identity synchronously before awaiting listener
    // closure. A startup in progress may never publish an active scope after
    // this flag; its catch also closes any just-created listener.
    const wasActive=slot.phase==='active';
    slot.cancelled=true;slot.phase='stopping';slot.reason=reason;
    slot.cancelAcquire?.();
    if(slot.interval){clearInterval(slot.interval);slot.interval=null;}
    slot.bridge?.closeEnrollment();
    // For an already bound listener, initiate remote-only socket cancellation
    // immediately. A starting listener is closed by its own guarded catch, so
    // close cannot race an as-yet-unbound listen call.
    const stopping=wasActive&&slot.bridge?closeRemoteTransport(slot.bridge.server):null;
    slot.stopPromise=(async()=>{
      try{if(stopping)await stopping;else{await slot.startPromise?.catch(()=>{});await release(slot);}}
      catch{shutdownFailed=true;closeUnconfirmed();}
      finally{if(current===slot){current=null;lastReason=reason;}}
      return observed();
    })();
    return slot.stopPromise;
  }
  function getScope(slot){
    if(current!==slot||slot.cancelled||slot.phase!=='active'||!slot.scope)return null;
    if(!unchanged(slot)){void shutdown(slot,'interface_or_identity_changed').catch(()=>{});return null;}
    return slot.scope;
  }
  function status(token){authorize(token);if(current?.phase==='active')getScope(current);return observed();}
  function interfaces(token){
    authorize(token);
    if(enableRenewalFixture)requireFixture();
    let snapshot;try{snapshot=networkInterfaces();}catch{unavailable();}
    if(!snapshot||typeof snapshot!=='object'||Array.isArray(snapshot))unavailable();
    const choices=[];
    for(const [interfaceName,records] of Object.entries(snapshot)){
      if(!Array.isArray(records))continue;
      for(const record of records){
        if(!record||(record.family!=='IPv4'&&record.family!==4)||(enableRenewalFixture&&record.address!=='127.0.0.1'))continue;
        try{
          const binding=selection({interfaceName,address:record.address,port:1024},allowTestLoopback);
          findInterface(binding,()=>snapshot,allowTestLoopback);
          choices.push(Object.freeze({interfaceName,address:binding.address}));
        }catch(error){if(!(error instanceof Fault))throw error;}
      }
    }
    return Object.freeze(choices);
  }
  async function acquireCertificate(slot){
    // Explicit stop and deadline must finish even if an injected asynchronous
    // provider stalls. Keep a flight barrier until that provider really settles
    // to prevent concurrent issuance/material changes. A late result can never
    // bind a listener or revive enrollment. Actual provider is synchronous.
    const acquisition=Promise.resolve().then(()=>{
      if(slot.cancelled)unavailable();
      return certificateProvider(slot.binding);
    });
    providerFlight=acquisition;
    const settled=()=>{if(providerFlight===acquisition)providerFlight=null;};
    acquisition.then(settled,settled);
    const cancelled=new Promise(resolve=>{slot.cancelAcquire=resolve;});
    let timer;
    try{
      return await Promise.race([
        acquisition.catch(()=>reject(503,'remote_certificate_unavailable','Remote certificate material unavailable')),
        cancelled.then(()=>unavailable()),
        new Promise((_,fail)=>{timer=setTimeout(()=>fail(new Fault(503,'remote_certificate_unavailable','Remote certificate acquisition deadline exceeded')),certificateTimeoutMs);}),
      ]);
    }finally{clearTimeout(timer);slot.cancelAcquire=null;}
  }
  function start(token,input){
    authorize(token);if(retired||shutdownFailed)unavailable();
    const binding=selection(input,allowTestLoopback);
    if(enableRenewalFixture||binding.renewalFixture===true){
      requireFixture();
      if(binding.renewalFixture!==true||!versionAllowed(binding))reject(409,'remote_renewal_not_prepared','Prepare the isolated renewal listener');
    }else if(binding.pairingVersion===2){
      if(!enableEnrollmentV2)reject(403,'remote_protocol_denied','V2 enrollment is not enabled');
      if(!v2PolicyReady())reject(409,'remote_v2_not_prepared','Prepare V2 enrollment before starting the listener');
    }else if(v2PolicyPresent())reject(409,'remote_protocol_mismatch','This journal requires explicit V2 enrollment');
    if(current){
      const slot=current;
      const same=sameSelection(binding,slot.binding)||(slot.scope&&binding.interfaceName===slot.binding.interfaceName&&binding.address===slot.binding.address&&binding.port===Number(new URL(slot.scope.endpoint).port)&&(binding.pairingVersion??1)===(slot.binding.pairingVersion??1)&&binding.renewalFixture===slot.binding.renewalFixture);
      if(slot.phase==='starting'&&same)return slot.startPromise;
      if(slot.phase==='active'&&same){if(!getScope(slot))unavailable();return Promise.resolve(observed());}
      reject(409,'remote_listener_busy','Stop the current remote listener before changing its binding');
    }
    if(providerFlight)reject(409,'remote_listener_busy','Previous certificate acquisition has not settled');
    const interfaceFingerprint=findInterface(binding,networkInterfaces,allowTestLoopback);
    const slot={binding,interfaceFingerprint,phase:'starting',cancelled:false,scope:null,bridge:null,interval:null,startPromise:null,stopPromise:null};
    current=slot;
    slot.startPromise=(async()=>{
      try{
        const material=await acquireCertificate(slot);
        if(slot.cancelled||current!==slot)unavailable();
        if(!unchanged(slot))unavailable();
        const cert=certInfo(material,binding.address);
        const bridgeFactory=binding.pairingVersion===2?createRemoteStoreBridgeV2:createRemoteStoreBridge;
        slot.bridge=bridgeFactory({store,key:cert.key,certificate:cert.certificate,getScope:()=>getScope(slot),allowTestLoopback,...(binding.renewalFixture===true?{enableRenewalFixture:true,credentialOnlyFixture}:{})});
        // Recheck after private certificate provider and immediately before bind.
        if(slot.cancelled||!unchanged(slot))unavailable();
        await listen(slot.bridge.server,binding.address,binding.port);
        if(slot.cancelled||current!==slot||!unchanged(slot))unavailable();
        const actual=slot.bridge.server.address();
        if(!actual||typeof actual==='string'||actual.address!==binding.address||actual.family!=='IPv4'||(binding.port!==0&&actual.port!==binding.port))unavailable();
        slot.validFrom=cert.from;slot.validUntil=cert.until;
        slot.scope=Object.freeze({endpoint:`https://${actual.address}:${actual.port}`,tlsFingerprint:cert.fingerprint,runtimeId:store.runtimeId,journalId:store.journalId});
        slot.phase='active';
        if(!getScope(slot))unavailable();
        slot.interval=setInterval(()=>{getScope(slot);},checkIntervalMs);slot.interval.unref?.();
        slot.bridge.server.on('error',()=>{if(!slot.cancelled)void shutdown(slot,'listener_error').catch(()=>{});});
        slot.bridge.server.on('close',()=>{if(!slot.cancelled)void shutdown(slot,'listener_closed').catch(()=>{});});
        return observed();
      }catch(error){
        try{await release(slot);}finally{if(current===slot&&!slot.cancelled){current=null;lastReason='start_failed';}}
        if(error instanceof Fault)throw error;
        reject(503,'remote_start_failed','Remote listener could not be started');
      }
    })();
    return slot.startPromise;
  }
  function stop(token){authorize(token);return current?shutdown(current,'stopped'):Promise.resolve(observed());}
  function issueInvitation(token,options){
    authorize(token);const slot=current;if(!slot||!getScope(slot))unavailable();
    if(slot.binding.pairingVersion===2){
      if(!exact(options,['pairingVersion','mode','target'])||options.pairingVersion!==2)
        reject(409,'remote_protocol_mismatch','Explicit V2 invitation mode required');
      return slot.bridge.issueInvitation(token,{mode:options.mode,target:options.target});
    }
    if(options!==undefined)reject(409,'remote_protocol_mismatch','Remote listener enrollment version does not match');
    return slot.bridge.issueInvitation(token);
  }
  function startRenewalFixture(token,binding){
    authorize(token);requireFixture();
    if(!exact(binding,['interfaceName','address','port']))invalid();
    return start(token,{...binding,pairingVersion:2,renewalFixture:true});
  }
  function renewalAction(method,token,expectedScope,data){
    authorize(token);requireFixture();
    const slot=current,scope=slot&&getScope(slot),fields=['endpoint','tlsFingerprint','runtimeId','journalId'];
    if(slot?.binding.renewalFixture!==true||!scope||!exact(expectedScope,fields)||fields.some(k=>expectedScope[k]!==scope[k]))
      reject(409,'scope_unavailable','Exact current renewal scope required');
    return slot.bridge[method](token,data);
  }
  function revoke(token,deviceId){
    const actor=authorize(token);
    if(typeof deviceId!=='string'||!/^remote-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(deviceId)||deviceId.length!==43)reject(400,'invalid_remote_device','Expected remote device identity');
    return store.revoke(actor,deviceId);
  }
  async function close(){
    retired=true;
    const result=await (current?shutdown(current,'host_closing'):Promise.resolve(observed()));
    // An aborted start can leave the underlying certificate provider still
    // working, even though the socket is closed. Ordinary stop remains
    // bounded; host retirement cannot claim all owned work has settled.
    if(shutdownFailed||providerFlight||result.state!=='closed')closeUnconfirmed();
    return result;
  }
  return Object.freeze({start,stop,status,interfaces,issueInvitation,revoke,close,prepareEnrollmentV2,prepareRenewalFixture,startRenewalFixture,
    grantRenewal:(...args)=>renewalAction('grantRenewal',...args),disableRenewal:(...args)=>renewalAction('disableRenewal',...args),readRenewalGrant:(...args)=>renewalAction('readRenewalGrant',...args),readRenewalDevices:(...args)=>renewalAction('readRenewalDevices',...args)});
}
