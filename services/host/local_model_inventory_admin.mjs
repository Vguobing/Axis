// Narrow local-admin proof and controller for the read-only model inventory.
// HMAC + canonical action/confirmation are equivalent to the existing trusted
// local admin control plane, not proof of a human gesture against compromised
// same-user code or stolen admin credential. The GUI must request refresh only
// after an explicit user action. No account, inference, arbitrary endpoint or
// external provider access. Construction/status do not dial the daemon.
import {createHmac,randomBytes,timingSafeEqual} from 'node:crypto';
import {types} from 'node:util';
import {runtimeIdentity} from './lifecycle.mjs';
import {Fault} from './store.mjs';
import {createLocalModelInventory,LocalModelInventoryError} from './local_model_inventory.mjs';

const ACTIONS=new Set(['status','refresh']);
const ENVELOPE=['runtimeId','instanceId','port','journalId','nonce','issuedAt','action','params','proof'];
const TTL=30000,SKEW=5000,CAP=1024;
const exact=(v,keys)=>{
  try{return v!==null&&typeof v==='object'&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&
    Reflect.ownKeys(v).length===keys.length&&keys.every(k=>{const d=Object.getOwnPropertyDescriptor(v,k);return d?.enumerable&&Object.hasOwn(d,'value');});}
  catch{return false;}
};
const hex=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.exec(v)?.[0]===v;
const tokenOK=v=>typeof v==='string'&&v.length===43&&/^[A-Za-z0-9_-]{43}$/.exec(v)?.[0]===v&&Buffer.from(v,'base64url').toString('base64url')===v;
const time=v=>Number.isSafeInteger(v)&&v>0&&v<=Number.MAX_SAFE_INTEGER-TTL-SKEW;
const port=v=>Number.isInteger(v)&&v>=1024&&v<=65535;
const deny=()=>{throw new Fault(403,'model_inventory_admin_denied','Verified local model directory authorization required');};
const identityOK=i=>i&&hex(i.runtimeId)&&hex(i.instanceId)&&hex(i.journalId)&&port(i.port);
const equal=(a,b)=>hex(a)&&hex(b)&&timingSafeEqual(Buffer.from(a,'hex'),Buffer.from(b,'hex'));
const proofText=(d,b)=>['axis/host-local-model-inventory/v1',d.runtimeId,d.instanceId,d.port,d.journalId,d.nonce,d.issuedAt,d.action,b];
const mac=(token,d,b)=>createHmac('sha256',token).update(JSON.stringify(proofText(d,b)),'utf8').digest('hex');
function binding(action,params){
  if(action==='status'&&exact(params,[]))return [];
  if(action==='refresh'&&exact(params,['confirm'])&&params.confirm===true)return [true];
  deny();
}
function hostCurrent(fn){
  try{const result=fn();if(result===true)return true;
    if(types.isPromise(result))Promise.prototype.then.call(result,undefined,()=>{});
  }catch{}
  return false;
}
function adminCurrent(token,identity,store){
  try{
    if(!tokenOK(token)||!identityOK(identity)||identity.runtimeId!==runtimeIdentity(token)||
       identity.runtimeId!==store?.runtimeId||identity.journalId!==store?.journalId||
       store.db.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get()?.value!==identity.journalId)return false;
    const actor=store.auth(token);store.admin(actor);
    return actor.id==='host-admin'&&actor.role==='admin';
  }catch{return false;}
}

export function makeLocalModelInventoryProof(token,identity,action,params,{nonce=randomBytes(32).toString('hex'),now=Date.now()}={}){
  if(!tokenOK(token)||!identityOK(identity)||identity.runtimeId!==runtimeIdentity(token)||!hex(nonce)||!time(now))deny();
  const b=binding(action,params);
  const data={runtimeId:identity.runtimeId,instanceId:identity.instanceId,port:identity.port,journalId:identity.journalId,
    nonce,issuedAt:now,action,params:{...params}};
  return {...data,proof:mac(token,data,b)};
}
export function createLocalModelInventoryGate({clock=Date.now}={}){
  if(typeof clock!=='function')throw TypeError('Invalid model inventory clock');
  let lastTime=0,instance=null;
  const seen=new Map();
  function now(){
    let at;try{at=clock();}catch{deny();}
    if(!time(at)||at<lastTime)deny();
    lastTime=at;return at;
  }
  return Object.freeze({
    authorize({token,identity,store,action,data}){
      if(!ACTIONS.has(action)||!adminCurrent(token,identity,store)||!exact(data,ENVELOPE)||
        data.runtimeId!==identity.runtimeId||data.instanceId!==identity.instanceId||data.port!==identity.port||
        data.journalId!==identity.journalId||data.action!==action||!hex(data.proof)||!hex(data.nonce)||!time(data.issuedAt))deny();
      const b=binding(action,data.params);
      if(!equal(data.proof,mac(token,data,b)))deny();
      const at=now();
      if(data.issuedAt>at+SKEW||data.issuedAt+TTL<=at)deny();
      if(instance!==identity.instanceId){instance=identity.instanceId;seen.clear();}
      for(const [nonce,end] of seen)if(end<=at)seen.delete(nonce);
      if(seen.has(data.nonce)||seen.size>=CAP)deny();
      seen.set(data.nonce,data.issuedAt+TTL);
      return Object.freeze({instanceId:identity.instanceId,expiresAt:data.issuedAt+TTL});
    },
    current(grant){
      try{return grant.instanceId===instance&&now()<grant.expiresAt;}catch{return false;}
    },
  });
}

// Only trusted in-process owner options are accepted; no request-supplied
// profile/port/URL. Fixture high-port injection is not a CLI/HTTP option.
export function createLocalModelInventoryAdmin(options={}){
  const allowed=['profile','fixtureOrigin','fixtureClock','fixtureTimeoutMs','fixtureTtlMs','gateClock'];
  if(!options||typeof options!=='object'||![Object.prototype,null].includes(Object.getPrototypeOf(options))||
    Reflect.ownKeys(options).some(k=>!allowed.includes(k)||!Object.hasOwn(Object.getOwnPropertyDescriptor(options,k)??{},'value')))
    throw TypeError('Invalid model inventory admin configuration');
  const {profile='local-ollama',fixtureOrigin,fixtureClock,fixtureTimeoutMs,fixtureTtlMs,gateClock=Date.now}=options;
  if(!['local-ollama','fixture-loopback'].includes(profile)||
    (profile==='local-ollama'&&[fixtureOrigin,fixtureClock,fixtureTimeoutMs,fixtureTtlMs].some(v=>v!==undefined)))
    throw TypeError('Invalid model inventory admin configuration');
  const gate=createLocalModelInventoryGate({clock:gateClock});
  const contexts=new Map();let closed=false;
  function current(context,intent){
    const a=contexts.get(context);
    if(!a||closed||intent.operation!==a.operation||!gate.current(a.grant))return false;
    try{return hostCurrent(a.isHostCurrent)&&adminCurrent(a.token,a.identity,a.store);}
    catch{return false;}
  }
  const inventory=createLocalModelInventory({profile,authorizeLocal:current,isCurrent:current,
    ...(profile==='fixture-loopback'?{origin:fixtureOrigin,
      ...(fixtureClock!==undefined?{clock:fixtureClock}:{}),
      ...(fixtureTimeoutMs!==undefined?{timeoutMs:fixtureTimeoutMs}:{}),
      ...(fixtureTtlMs!==undefined?{ttlMs:fixtureTtlMs}:{})}:{})});
  async function dispatch({token,identity,store,action,data,isHostCurrent}){
    if(closed||typeof isHostCurrent!=='function'||!hostCurrent(isHostCurrent))deny();
    const grant=gate.authorize({token,identity,store,action,data});
    const context=Object.freeze(Object.create(null));
    const operation=action==='status'?'read-local-model-inventory':'refresh-local-model-inventory';
    contexts.set(context,{token,identity,store,grant,isHostCurrent,operation});
    const expected=Object.freeze({operation});
    try{
      if(!current(context,expected))deny();
      const result=action==='status'?inventory.inspect(context):await inventory.refresh(context);
      // The exact grant, host instance, journal, admin and HTTP connection
      // remain current even after an asynchronous daemon response. Closing
      // invalidates all contexts synchronously; existing bounded GET may
      // finish, but its result cannot become new evidence or be published.
      if(!current(context,expected))deny();
      return Object.freeze({version:1,scope:Object.freeze({runtimeId:identity.runtimeId,instanceId:identity.instanceId,
        port:identity.port,journalId:identity.journalId}),inventory:result});
    }catch(error){
      if(error instanceof Fault)throw error;
      if(error instanceof LocalModelInventoryError){
        if(error.code==='inventory_authority_required')deny();
        if(error.code==='inventory_busy')throw new Fault(409,'model_inventory_busy','Model directory refresh already running; check status');
      }
      throw new Fault(503,'model_inventory_unavailable','Model directory observation could not be confirmed; check status');
    }finally{contexts.delete(context);}
  }
  return Object.freeze({
    get supportsStatus(){return !closed;},
    dispatch,
    close(){closed=true;contexts.clear();},
  });
}
