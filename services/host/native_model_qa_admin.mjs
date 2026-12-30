// Side-effect-free HMAC gate for explicitly injected local native QA control.
// No launcher, fixture, model, sockets or DB schema on import.
import {createHmac,randomBytes,timingSafeEqual} from 'node:crypto';
import {runtimeIdentity} from './lifecycle.mjs';
import {Fault} from './store.mjs';
const actions=new Set(['status','prepare','start','ticket','cancel']);
const envelope=['runtimeId','instanceId','port','journalId','nonce','issuedAt','action','params','proof'];
const fields=['actorId','projectId','sessionId','requestId','approvalId','manifestDigest'];
const hex=x=>typeof x==='string'&&/^[0-9a-f]{64}$/.exec(x)?.[0]===x;
const uuid=x=>typeof x==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.exec(x)?.[0]===x;
const tokenOK=x=>typeof x==='string'&&x.length===43&&/^[A-Za-z0-9_-]{43}$/.exec(x)?.[0]===x&&Buffer.from(x,'base64url').toString('base64url')===x;
const time=x=>Number.isSafeInteger(x)&&x>0&&x<=Number.MAX_SAFE_INTEGER-35000;
const port=x=>Number.isSafeInteger(x)&&x>=1024&&x<=65535;
const exact=(v,ks)=>{try{return v&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&Reflect.ownKeys(v).length===ks.length&&ks.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(v,k)??{},'value'));}catch{return false;}};
const deny=()=>{throw new Fault(403,'native_model_qa_denied','Verified current local native QA scope required');};
const identityOK=i=>i&&hex(i.runtimeId)&&hex(i.instanceId)&&hex(i.journalId)&&port(i.port);
function paramsFor(action,p){
  if(!actions.has(action)||!exact(p,action==='status'?fields:[...fields,'confirm'])||p.actorId!=='host-admin'||
    !uuid(p.projectId)||!uuid(p.sessionId)||![p.requestId,p.approvalId,p.manifestDigest].every(hex)||
    (action!=='status'&&p.confirm!==true))deny();
  return Object.freeze({...Object.fromEntries(fields.map(k=>[k,p[k]])),...(action==='status'?{}:{confirm:true})});
}
const mac=(token,d,p)=>createHmac('sha256',token).update(JSON.stringify(['axis/native-model-qa-control/v1',d.runtimeId,d.instanceId,d.port,d.journalId,d.nonce,d.issuedAt,d.action,fields.map(k=>p[k]),d.action==='status'?false:true]),'utf8').digest('hex');
export function makeNativeModelQAProof(token,identity,action,params,{nonce=randomBytes(32).toString('hex'),now=Date.now()}={}){
  const p=paramsFor(action,params);
  if(!tokenOK(token)||!identityOK(identity)||runtimeIdentity(token)!==identity.runtimeId||!hex(nonce)||!time(now))deny();
  const d={runtimeId:identity.runtimeId,instanceId:identity.instanceId,port:identity.port,journalId:identity.journalId,nonce,issuedAt:now,action,params:p};
  return {...d,proof:mac(token,d,p)};
}
export function nativeModelQAContextCurrent(token,identity,store,p){
  try{
    if(!tokenOK(token)||!identityOK(identity)||runtimeIdentity(token)!==identity.runtimeId||
      store.runtimeId!==identity.runtimeId||store.journalId!==identity.journalId||
      store.db.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get()?.value!==identity.journalId)return false;
    const actor=store.auth(token);store.admin(actor);
    return actor.id==='host-admin'&&p.actorId===actor.id&&uuid(p.projectId)&&uuid(p.sessionId)&&
      store.db.prepare('SELECT project_id FROM workspace_sessions WHERE session_id=?').get(p.sessionId)?.project_id===p.projectId&&
      !!store.db.prepare('SELECT id FROM workspace_projects WHERE id=?').get(p.projectId);
  }catch{return false;}
}
export function createNativeModelQAAdminGate({clock=Date.now}={}){
  if(typeof clock!=='function')deny();
  let last=0,instance=null;const seen=new Map();
  return Object.freeze({authorize({token,identity,store,action,data}){
    if(!actions.has(action)||!identityOK(identity)||!exact(data,envelope)||data.runtimeId!==identity.runtimeId||data.instanceId!==identity.instanceId||
      data.port!==identity.port||data.journalId!==identity.journalId||data.action!==action||!hex(data.nonce)||!hex(data.proof)||!time(data.issuedAt))deny();
    const p=paramsFor(action,data.params);
    if(!nativeModelQAContextCurrent(token,identity,store,p)||!timingSafeEqual(Buffer.from(data.proof,'hex'),Buffer.from(mac(token,data,p),'hex')))deny();
    const at=clock();if(!time(at)||at<last||data.issuedAt>at+5000||data.issuedAt+30000<=at)deny();last=at;
    if(instance!==identity.instanceId){instance=identity.instanceId;seen.clear();}
    for(const [n,end] of seen)if(end<=at)seen.delete(n);
    if(seen.has(data.nonce)||seen.size>=1024)deny();seen.set(data.nonce,data.issuedAt+30000);
    return p;
  }});
}
