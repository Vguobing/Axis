// Default-off provider account local-admin gate. Pure proof validation only;
// no route, HTTP request, runtime, native credential, database schema or
// controller construction on import. Capability does not mean provider access.
import {createHmac,randomBytes,timingSafeEqual} from 'node:crypto';
import {runtimeIdentity} from './lifecycle.mjs';
import {Fault} from './store.mjs';
const UUID='[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}';
const account=new RegExp('^account-'+UUID+'$'),uuid=new RegExp('^'+UUID+'$'),hex=/^[0-9a-f]{64}$/;
const match=(x,re)=>typeof x==='string'&&re.exec(x)?.[0]===x;
const tokenOK=x=>match(x,/^[A-Za-z0-9_-]{43}$/)&&Buffer.from(x,'base64url').toString('base64url')===x;
const epoch=x=>Number.isSafeInteger(x)&&x>0;
const safeTime=x=>Number.isSafeInteger(x)&&x>0&&x<=8640000000000000-35000;
const port=x=>Number.isSafeInteger(x)&&x>=1024&&x<=65535;
const base=['actorId'],intent=['intentId','confirm'],selected=['accountRef','credentialEpoch'];
const fields=Object.freeze({
  status:base,
  begin:[...base,'provider',...intent],
  add:[...base,...selected,'attemptId','authorizationExpiresAt',...intent],
  cancel:[...base,...selected,'attemptId',...intent],
  reauthorize:[...base,...selected,...intent],
  disable:[...base,...selected,...intent],
  revoke:[...base,...selected,...intent],
  refresh:[...base,...selected,...intent],
});
const envelope=['runtimeId','instanceId','port','journalId','nonce','issuedAt','action','params','proof'];
function exact(v,ks){try{return !!v&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&Reflect.ownKeys(v).length===ks.length&&ks.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(v,k)??{},'value'));}catch{return false;}}
const denied=()=>{throw new Fault(403,'provider_account_denied','Verified exact local account authorization required');};
const identityOK=i=>i&&match(i.runtimeId,hex)&&match(i.instanceId,hex)&&match(i.journalId,hex)&&port(i.port);
function paramsFor(action,p){
  if(!Object.hasOwn(fields,action)||!exact(p,fields[action])||p.actorId!=='host-admin'||
     (action!=='status'&&(!match(p.intentId,uuid)||p.confirm!==true))||
     (action==='begin'&&p.provider!=='deepseek')||
     (!['status','begin'].includes(action)&&(!match(p.accountRef,account)||!epoch(p.credentialEpoch)))||
     (['add','cancel'].includes(action)&&!match(p.attemptId,uuid))||
     (action==='add'&&!safeTime(p.authorizationExpiresAt)))denied();
  return Object.freeze(Object.fromEntries(fields[action].map(k=>[k,p[k]])));
}
function mac(token,e,p){
  return createHmac('sha256',token).update(JSON.stringify(['axis/provider-account-control/v1',e.runtimeId,e.instanceId,e.port,e.journalId,e.nonce,e.issuedAt,e.action,
    fields[e.action].map(k=>p[k])]),'utf8').digest('hex');
}
export function makeProviderAccountProof(token,identity,action,params,{nonce=randomBytes(32).toString('hex'),now=Date.now()}={}){
  const p=paramsFor(action,params);
  if(!tokenOK(token)||!identityOK(identity)||runtimeIdentity(token)!==identity.runtimeId||!match(nonce,hex)||!safeTime(now))denied();
  const d={runtimeId:identity.runtimeId,instanceId:identity.instanceId,port:identity.port,journalId:identity.journalId,nonce,issuedAt:now,action,params:p};
  return {...d,proof:mac(token,d,p)};
}
export function providerAccountContextCurrent(token,identity,store){
  try{
    if(!tokenOK(token)||!identityOK(identity)||runtimeIdentity(token)!==identity.runtimeId||
       store.runtimeId!==identity.runtimeId||store.journalId!==identity.journalId||
       store.db.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get()?.value!==identity.journalId)return false;
    const actor=store.auth(token);store.admin(actor);return actor.id==='host-admin';
  }catch{return false;}
}
export function createProviderAccountAdminGate({clock=Date.now}={}){
  if(typeof clock!=='function')denied();
  let last=0,faulted=false,instance=null;const seen=new Map();
  return Object.freeze({authorize({token,identity,store,action,data}){
    if(faulted||!Object.hasOwn(fields,action)||!identityOK(identity)||!exact(data,envelope)||
       data.runtimeId!==identity.runtimeId||data.instanceId!==identity.instanceId||data.port!==identity.port||
       data.journalId!==identity.journalId||data.action!==action||!match(data.nonce,hex)||!match(data.proof,hex)||
       !safeTime(data.issuedAt))denied();
    const p=paramsFor(action,data.params);
    if(!providerAccountContextCurrent(token,identity,store)||!timingSafeEqual(Buffer.from(data.proof,'hex'),Buffer.from(mac(token,data,p),'hex')))denied();
    let now;try{now=clock();}catch{faulted=true;denied();}
    if(!safeTime(now)||now<last){faulted=true;denied();}last=now;
    if(data.issuedAt>now+5000||data.issuedAt+30000<=now)denied();
    if(instance!==null&&instance!==identity.instanceId)denied();
    instance=identity.instanceId;
    for(const [nonce,end] of seen)if(end<=now)seen.delete(nonce);
    if(seen.has(data.nonce)||seen.size>=1024)denied();
    seen.set(data.nonce,data.issuedAt+30000);
    return p;
  }});
}
