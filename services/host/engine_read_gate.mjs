// M4 internal synthetic authorization gate; no HTTP, persistence, provider
// credentials, or engine execution. The injected callbacks are trusted host
// code, never request data. A scope, cursor, or grant ID is not a bearer token.
import { randomUUID } from 'node:crypto';
import { createSyntheticEngineReadAdapter } from './engine_read_contract.mjs';

const SCOPE_KEYS=['engineId','projectId','sessionId'];
const ID=/^[A-Za-z0-9_-]{1,128}$/;
const GRANT_ID=/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const CAPACITY=128;
const MAX_TTL=5*60*1000;
function deny(){throw new Error('Engine read denied');}
function synchronous(value){
  if(value instanceof Promise){
    // Trusted callback is misconfigured; suppress a possible rejection and
    // discard its result. It cannot become a grant after this call returns.
    Promise.prototype.then.call(value,undefined,()=>{});
    deny();
  }
  return value;
}
function fields(value, required, optional=[]){
  if(value===null||typeof value!=='object'||
    ![Object.prototype,null].includes(Object.getPrototypeOf(value)))deny();
  const descriptors=Object.getOwnPropertyDescriptors(value);
  const keys=Reflect.ownKeys(descriptors);
  if(required.some(key=>!Object.hasOwn(descriptors,key))||
    keys.some(key=>![...required,...optional].includes(key)||!Object.hasOwn(descriptors[key],'value')))deny();
  return Object.fromEntries(keys.map(key=>[key,descriptors[key].value]));
}
function canonicalId(value){
  if(typeof value!=='string'||ID.exec(value)?.[0]!==value)deny();
  return value;
}
function scopeOf(value){
  const scope=fields(value,SCOPE_KEYS);
  for(const key of SCOPE_KEYS)canonicalId(scope[key]);
  if(scope.engineId!=='synthetic-engine')deny();
  return Object.freeze(scope);
}
function sameScope(a,b){return SCOPE_KEYS.every(key=>a[key]===b[key]);}
function grantKey(value){if(typeof value!=='string'||GRANT_ID.exec(value)?.[0]!==value)deny();return value;}

// resolveActor(context) must use the host's actual authenticated principal,
// not a claimed actor ID from a request. approveGrant(candidate) must derive
// the permission from a trusted policy and return exact approved binding +
// expiry. isGrantAllowed(binding) rechecks the current policy without
// creating/extending grants. No callback may be async in this fixture.
export function createSyntheticEngineReadGate({resolveActor,approveGrant,isGrantAllowed,now=Date.now}={}){
  if(typeof resolveActor!=='function'||typeof approveGrant!=='function'||
    typeof isGrantAllowed!=='function'||typeof now!=='function')deny();
  const grants=new Map();
  let lastTime=-1,clockFault=false;
  function time(){
    let current;
    try{current=synchronous(now());}catch{clockFault=true;grants.clear();deny();}
    if(clockFault||!Number.isSafeInteger(current)||current<0||current<lastTime){
      // Do not resurrect grants after a clock rollback/invalid source.
      clockFault=true;grants.clear();deny();
    }
    lastTime=current;
    for(const [id,grant] of grants){if(current>=grant.binding.expiresAt)grants.delete(id);}
    return current;
  }
  function actor(context){
    // Normalize every time, so revoked authentication no longer resolves.
    try{return canonicalId(synchronous(resolveActor(context)));}catch{deny();}
  }
  function checkPolicy(context,binding){
    try{
      if(synchronous(isGrantAllowed(binding))!==true||
        actor(context)!==binding.actorId)deny();
    }catch{deny();}
    if(time()>=binding.expiresAt)deny();
  }
  function issueGrant(context,requestedScope){
    const actorId=actor(context),scope=scopeOf(requestedScope);
    time();
    let approved;
    try{approved=fields(synchronous(approveGrant(Object.freeze({actorId,scope}))),['actorId','scope','expiresAt']);}catch{deny();}
    const grantedScope=scopeOf(approved.scope),issuedAt=time();
    if(approved.actorId!==actorId||!sameScope(grantedScope,scope)||
      !Number.isSafeInteger(approved.expiresAt)||approved.expiresAt<=issuedAt||approved.expiresAt-issuedAt>MAX_TTL||
      actor(context)!==actorId||grants.size>=CAPACITY)deny();
    const grantId=randomUUID(),expiresAt=approved.expiresAt;
    const binding=Object.freeze({actorId,scope:grantedScope,expiresAt});
    checkPolicy(context,binding);
    if(grants.size>=CAPACITY)deny();
    const adapter=createSyntheticEngineReadAdapter(grantedScope);
    grants.set(grantId,Object.freeze({binding,adapter}));
    // This response is metadata only. Keep adapter and policy internal.
    return Object.freeze({grantId,scope:grantedScope,expiresAt});
  }
  function requireGrant(context,id,requestedScope){
    const actorId=actor(context),scope=scopeOf(requestedScope);
    time();
    const grant=grants.get(grantKey(id));
    if(!grant||grant.binding.actorId!==actorId||!sameScope(grant.binding.scope,scope))deny();
    try{
      checkPolicy(context,grant.binding);
      if(grants.get(id)!==grant)deny();
    }catch{
      // Once current policy denies this matching grant, restoring policy
      // cannot reactivate it. A fresh explicit issuance is required.
      grants.delete(id);deny();
    }
    return grant;
  }
  function readSession(context,request){
    const {grantId,scope}=fields(request,['grantId','scope']);
    const grant=requireGrant(context,grantId,scope);
    // Synchronous fixture: no outstanding external work/result.
    return grant.adapter.readSession(grant.binding.scope);
  }
  function readEvents(context,request){
    const data=fields(request,['grantId','scope'],['cursor','limit']);
    const grant=requireGrant(context,data.grantId,data.scope);
    try{
      const page={scope:grant.binding.scope};
      if(Object.hasOwn(data,'cursor'))page.cursor=data.cursor;
      if(Object.hasOwn(data,'limit'))page.limit=data.limit;
      return grant.adapter.readEvents(page);
    }catch{deny();}
  }
  function revokeGrant(context,request){
    const {grantId,scope}=fields(request,['grantId','scope']);
    requireGrant(context,grantId,scope);
    grants.delete(grantId);
  }
  return Object.freeze({issueGrant,revokeGrant,readSession,readEvents});
}
