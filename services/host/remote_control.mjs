// Local-only remote administration proof. No socket, interface, credentials
// file or listener is accessed by importing this module. The real manager is
// injected lazily, after explicit local authenticated action authorization.
import { createHmac, randomBytes, timingSafeEqual } from 'node:crypto';
import { runtimeIdentity } from './lifecycle.mjs';
import { validateRemoteEndpoint } from './remote_pairing.mjs';
import { Fault } from './store.mjs';

const RENEWAL_ACTIONS=new Set(['prepare-renewal-v1','start-renewal-v1','grant-renewal-v1','disable-renewal-v1','grant-status-renewal-v1','renewal-devices-v1']);
const ACTIONS = new Set(['status','interfaces','start','stop','invite','revoke','prepare-v2','devices-v2',...RENEWAL_ACTIONS]);
const ENVELOPE = ['runtimeId','instanceId','port','journalId','nonce','issuedAt','action','params','proof'];
const TTL=30_000, FUTURE_SKEW=5_000, NONCE_CAP=1024;
const exact = (v,keys) => v!==null && typeof v==='object' && !Array.isArray(v) &&
  [Object.prototype,null].includes(Object.getPrototypeOf(v)) && Reflect.ownKeys(v).length===keys.length && keys.every(k=>{
    const d=Object.getOwnPropertyDescriptor(v,k);return d && Object.hasOwn(d,'value') && d.enumerable;
  });
const hex=v=>typeof v==='string'&&v.length===64&&/^[0-9a-f]{64}$/.test(v);
const port=v=>Number.isInteger(v)&&v>=1024&&v<=65535;
const liveTime=v=>Number.isSafeInteger(v)&&v>0&&v<=Number.MAX_SAFE_INTEGER-TTL-FUTURE_SKEW;
const actor=v=>typeof v==='string'&&v.length===43&&/^remote-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(v);
const actorV2=v=>typeof v==='string'&&/^remote-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.exec(v)?.[0]===v;
const adminSecret=v=>typeof v==='string'&&v.length===43&&/^[A-Za-z0-9_-]{43}$/.test(v)&&Buffer.from(v,'base64url').toString('base64url')===v;
const deny=()=>{throw new Fault(403,'remote_control_denied','Local verified administrator confirmation required');};

function paramsBinding(action,params){
  if(!ACTIONS.has(action))deny();
  if(action==='prepare-renewal-v1'){
    if(!exact(params,['confirm'])||params.confirm!==true)deny();return [true];
  }
  if(action==='start-renewal-v1'){
    if(!exact(params,['interfaceName','address','port','confirm'])||params.confirm!==true||params.address!=='127.0.0.1'||
      (params.port!==0&&!port(params.port))||typeof params.interfaceName!=='string'||/^[A-Za-z0-9_.:-]{1,32}$/.exec(params.interfaceName)?.[0]!==params.interfaceName)deny();
    return [params.interfaceName,params.address,params.port,true];
  }
  if(action==='renewal-devices-v1'){
    if(!exact(params,['scope'])||!exact(params.scope,['endpoint','tlsFingerprint','runtimeId','journalId'])||
       !['tlsFingerprint','runtimeId','journalId'].every(k=>hex(params.scope[k]))||
       !validateRemoteEndpoint(params.scope.endpoint,{allowTestLoopback:true})||
       new URL(params.scope.endpoint).hostname!=='127.0.0.1')deny();
    return [params.scope.endpoint,params.scope.tlsFingerprint,params.scope.runtimeId,params.scope.journalId];
  }
  if(action==='grant-renewal-v1'||action==='disable-renewal-v1'||action==='grant-status-renewal-v1'){
    const mutating=action!=='grant-status-renewal-v1',extra=action==='grant-renewal-v1'?'expiresAt':action==='disable-renewal-v1'?'grantEpoch':null;
    const keys=['actor','keyFingerprint','scope',...(mutating?['confirm',extra]:[])];
    if(!exact(params,keys)||!actorV2(params.actor)||!hex(params.keyFingerprint)||(mutating&&params.confirm!==true)||
       !exact(params.scope,['endpoint','tlsFingerprint','runtimeId','journalId'])||
       !['tlsFingerprint','runtimeId','journalId'].every(k=>hex(params.scope[k]))||
       !validateRemoteEndpoint(params.scope.endpoint,{allowTestLoopback:true})||
       new URL(params.scope.endpoint).hostname!=='127.0.0.1'||
       (extra==='expiresAt'&&!liveTime(params.expiresAt))||
       (extra==='grantEpoch'&&(!Number.isSafeInteger(params.grantEpoch)||params.grantEpoch<1)))deny();
    return [params.actor,params.keyFingerprint,params.scope.endpoint,params.scope.tlsFingerprint,params.scope.runtimeId,params.scope.journalId,
      ...(mutating?[true,params[extra]]:[])];
  }
  if(action==='status'||action==='interfaces'){
    if(!exact(params,[]))deny();return [];
  }
  if(action==='devices-v2'){
    if(!exact(params,['pairingVersion'])||params.pairingVersion!==2)deny();return [2];
  }
  if(action==='prepare-v2'){
    if(!exact(params,['confirm','pairingVersion'])||params.confirm!==true||params.pairingVersion!==2)deny();
    return [true,2];
  }
  if(action==='start'){
    const v2=exact(params,['interfaceName','address','port','confirm','pairingVersion'])&&params.pairingVersion===2;
    if((!v2&&!exact(params,['interfaceName','address','port','confirm'])) || params.confirm!==true ||
      typeof params.interfaceName!=='string'||params.interfaceName.length<1||params.interfaceName.length>32||/[\x00-\x20\x7f]/.test(params.interfaceName)||!/^[A-Za-z0-9_.:-]+$/.test(params.interfaceName)||
      typeof params.address!=='string'||!port(params.port)||!validateRemoteEndpoint(`https://${params.address}:${params.port}`))deny();
    return [params.interfaceName,params.address,params.port,true,...(v2?[2]:[])];
  }
  if(action==='invite'&&exact(params,['confirm','pairingVersion','mode','target'])){
    if(params.confirm!==true||params.pairingVersion!==2||
       !(params.mode==='enroll'?params.target===null:['rotate','bind-legacy'].includes(params.mode)&&actorV2(params.target)))deny();
    return [true,2,params.mode,params.target];
  }
  if(action==='revoke'){
    if(!exact(params,['deviceId','confirm'])||params.confirm!==true||!actor(params.deviceId))deny();
    return [params.deviceId,true];
  }
  if(!exact(params,['confirm'])||params.confirm!==true)deny();return [true];
}
function fullIdentity(identity){return identity&&hex(identity.runtimeId)&&hex(identity.instanceId)&&port(identity.port)&&hex(identity.journalId);}
function proofText(data,binding){
  // Stable array encoding, independent of JSON object key order. Native and
  // future Dart clients sign the exact action, destination, journal, instance,
  // nonce and user-intent flag; a proof for one action cannot authorize another.
  return JSON.stringify(['axis/host-remote-control/v1',data.runtimeId,data.instanceId,data.port,data.journalId,data.nonce,data.issuedAt,data.action,binding]);
}
function sign(token,data,binding){return createHmac('sha256',token).update(proofText(data,binding),'utf8').digest('hex');}

export function makeRemoteControlProof(token,identity,action,params,{nonce=randomBytes(32).toString('hex'),now=Date.now()}={}){
  if(!adminSecret(token)||!fullIdentity(identity)||identity.runtimeId!==runtimeIdentity(token)||!hex(nonce)||!liveTime(now))deny();
  const binding=paramsBinding(action,params);
  const data={runtimeId:identity.runtimeId,instanceId:identity.instanceId,port:identity.port,journalId:identity.journalId,nonce,issuedAt:now,action,params:{...params}};
  return {...data,proof:sign(token,data,binding)};
}

export function createRemoteControlGate({clock=Date.now,enableEnrollmentV2=false,enableRenewalFixture=false}={}){
  if(typeof enableEnrollmentV2!=='boolean'||typeof enableRenewalFixture!=='boolean'||(enableRenewalFixture&&!enableEnrollmentV2))throw TypeError('Invalid enrollment control configuration');
  const seen=new Map();let lastTime=0,instance=null;
  return Object.freeze({authorize({token,identity,store,action,data}){
    if(!adminSecret(token)||!fullIdentity(identity)||!store||identity.journalId!==store.journalId||identity.runtimeId!==store.runtimeId||identity.runtimeId!==runtimeIdentity(token)||!exact(data,ENVELOPE)||
      data.runtimeId!==identity.runtimeId||data.instanceId!==identity.instanceId||data.port!==identity.port||data.journalId!==identity.journalId||data.action!==action||!hex(data.proof)||!hex(data.nonce)||!liveTime(data.issuedAt))deny();
    // Exact current admin, not merely a token-shaped value or remote actor.
    store.admin(store.auth(token));
    const binding=paramsBinding(action,data.params);
    if(data.params.pairingVersion===2&&!enableEnrollmentV2)deny();
    if(RENEWAL_ACTIONS.has(action)&&!enableRenewalFixture)deny();
    const expected=sign(token,data,binding);
    if(!timingSafeEqual(Buffer.from(expected,'hex'),Buffer.from(data.proof,'hex')))deny();
    const now=clock();
    if(!liveTime(now)||now<lastTime||data.issuedAt>now+FUTURE_SKEW||data.issuedAt+TTL<=now)deny();
    if(instance!==identity.instanceId){seen.clear();instance=identity.instanceId;}
    lastTime=now;
    for(const [nonce,until] of seen)if(until<=now)seen.delete(nonce);
    if(seen.has(data.nonce)||seen.size>=NONCE_CAP)deny();
    seen.set(data.nonce,data.issuedAt+TTL);
    // Session proof consumed before manager invocation. Unknown reply must be
    // reconciled with status using a fresh proof, never replayed automatically.
    return Object.freeze({...data.params});
  }});
}

export async function executeRemoteControl(manager,token,action,params){
  if(!manager)throw new Fault(404,'not_found','Remote administration unavailable');
  switch(action){
    case 'status':return {status:await manager.status(token)};
    case 'interfaces':return {interfaces:await manager.interfaces(token)};
    case 'start':return {status:await manager.start(token,{interfaceName:params.interfaceName,address:params.address,port:params.port,
      ...(params.pairingVersion===2?{pairingVersion:2}:{})})};
    case 'stop':return {status:await manager.stop(token)};
    case 'invite':return {invitation:await (params.pairingVersion===2?
      manager.issueInvitation(token,{pairingVersion:2,mode:params.mode,target:params.target}):manager.issueInvitation(token))};
    case 'prepare-v2':return {preparation:await manager.prepareEnrollmentV2(token)};
    case 'prepare-renewal-v1':return {preparation:await manager.prepareRenewalFixture(token)};
    case 'start-renewal-v1':return {status:await manager.startRenewalFixture(token,{interfaceName:params.interfaceName,address:params.address,port:params.port})};
    case 'grant-renewal-v1':return {grant:await manager.grantRenewal(token,params.scope,{actor:params.actor,keyFingerprint:params.keyFingerprint,expiresAt:params.expiresAt})};
    case 'disable-renewal-v1':return {grant:await manager.disableRenewal(token,params.scope,{actor:params.actor,keyFingerprint:params.keyFingerprint,grantEpoch:params.grantEpoch})};
    case 'renewal-devices-v1':return await manager.readRenewalDevices(token,params.scope);
    case 'grant-status-renewal-v1':return {grant:await manager.readRenewalGrant(token,params.scope,{actor:params.actor,keyFingerprint:params.keyFingerprint})};
    case 'revoke':return {device:await manager.revoke(token,params.deviceId)};
    default:deny();
  }
}
