// M4 synthetic host registry policy. No filesystem, database, authentication,
// network, real engine or public route. Trusted setup supplies immutable
// registered IDs and explicit session membership. Labels, #tags and directory
// strings are intentionally never consulted. Construct per registry lifetime;
// real integration must bind to a verified runtime/journal and authenticated
// principal, with durable revocation and transactional registry changes.
const ID=/^[A-Za-z0-9_-]{1,128}$/;
const MAX_TTL=300000;
function fields(value,required){
  if(value===null||typeof value!=='object'||
    ![Object.prototype,null].includes(Object.getPrototypeOf(value)))return null;
  const data=Object.getOwnPropertyDescriptors(value);
  const keys=Reflect.ownKeys(data);
  if(keys.length!==required.length||required.some(k=>!Object.hasOwn(data,k)||!Object.hasOwn(data[k],'value')))return null;
  return Object.fromEntries(required.map(k=>[k,data[k].value]));
}
const validId=id=>typeof id==='string'&&ID.exec(id)?.[0]===id;
function parseScope(value){
  const s=fields(value,['engineId','projectId','sessionId']);
  return s&&s.engineId==='synthetic-engine'&&validId(s.projectId)&&validId(s.sessionId)?Object.freeze(s):null;
}
const keyOf=({actorId,scope})=>JSON.stringify([actorId,scope.engineId,scope.projectId,scope.sessionId]);
const validTime=t=>Number.isSafeInteger(t)&&t>=0;
function invalidRegistry(){throw new TypeError('Invalid synthetic project registry');}
export function createSyntheticProjectAccessPolicy({projects,sessions,permissions,now=Date.now}={}){
  if(!Array.isArray(projects)||!Array.isArray(sessions)||!Array.isArray(permissions)||typeof now!=='function')invalidRegistry();
  const projectIds=new Set(),sessionProjects=new Map(),membership=new Map();
  for(const p of projects){
    if(!validId(p)||projectIds.has(p))invalidRegistry();
    projectIds.add(p);
  }
  for(const entry of sessions){
    const s=fields(entry,['projectId','sessionId']);
    if(!s||!validId(s.sessionId)||!projectIds.has(s.projectId)||sessionProjects.has(s.sessionId))invalidRegistry();
    sessionProjects.set(s.sessionId,s.projectId);
  }
  for(const entry of permissions){
    const p=fields(entry,['actorId','scope','expiresAt']);
    const scope=p&&parseScope(p.scope);
    if(!scope||!validId(p.actorId)||sessionProjects.get(scope.sessionId)!==scope.projectId||!validTime(p.expiresAt))invalidRegistry();
    const binding=Object.freeze({actorId:p.actorId,scope,expiresAt:p.expiresAt});
    const key=keyOf(binding);
    if(membership.has(key))invalidRegistry();
    membership.set(key,binding);
  }
  let lastTime=-1,clockFault=false;
  function time(){
    let current;
    if(clockFault)return null;
    try{current=now();}catch{clockFault=true;return null;}
    if(current instanceof Promise){
      Promise.prototype.then.call(current,undefined,()=>{});
      clockFault=true;return null;
    }
    if(!validTime(current)||current<lastTime){clockFault=true;return null;}
    lastTime=current;return current;
  }
  function lookup(data,at){
    const scope=parseScope(data.scope);
    if(at===null||!scope||!validId(data.actorId)||sessionProjects.get(scope.sessionId)!==scope.projectId)return null;
    const found=membership.get(keyOf({actorId:data.actorId,scope}));
    return found&&at<found.expiresAt?found:null;
  }
  // These two callbacks plug directly into engine_read_gate. Neither grants
  // authentication, nor treats a routing hint or possession of a scope as proof.
  function approveGrant(candidate){
    const data=fields(candidate,['actorId','scope']);
    if(!data)return null;
    const at=time(),found=lookup(data,at);
    return found?Object.freeze({...found,expiresAt:Math.min(found.expiresAt,at+MAX_TTL)}):null;
  }
  function isGrantAllowed(binding){
    const data=fields(binding,['actorId','scope','expiresAt']);
    if(!data||!validTime(data.expiresAt))return false;
    const at=time(),found=lookup(data,at);
    return found!==null&&at<data.expiresAt&&data.expiresAt<=found.expiresAt;
  }
  // Trusted host policy administration only. Removal is permanent in this
  // fixture. There is no operation to revive a grant by re-adding an ID.
  function revokeAccess(candidate){
    const data=fields(candidate,['actorId','scope']);
    const scope=data&&parseScope(data.scope);
    return Boolean(scope&&validId(data.actorId)&&membership.delete(keyOf({actorId:data.actorId,scope})));
  }
  return Object.freeze({approveGrant,isGrantAllowed,revokeAccess});
}
