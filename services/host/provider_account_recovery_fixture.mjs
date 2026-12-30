// Separate recovery-v2 fixture controller; no production import/registration.
// Exact trusted approvals and optional signed fake native binding callback.
import {Fault} from './store.mjs';
import {createProviderAccountRegistryRecoveryV2} from './provider_account_registry_recovery_v2.mjs';
import {providerAccountContextCurrent,providerRecoveryBinding} from './provider_account_admin.mjs';
const source='disposable_provider_account_recovery_fixture';
const evidenceKeys=['attemptId','accountRef','ownerId','provider','runtimeId','journalId','credentialEpoch','credentialRef','expiresAt'];
const ref=/^nativecred-[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/;
const deny=()=>{throw new Fault(403,'provider_recovery_denied','Verified exact recovery fixture authorization required');};
const exact=(v,ks)=>!!v&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&Reflect.ownKeys(v).length===ks.length&&ks.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(v,k)??{},'value'));
const same=(a,b,keys)=>!!a&&!!b&&keys.every(k=>a[k]===b[k]);
const syncTrue=(fn,...args)=>{try{const r=fn(...args);if(r instanceof Promise)r.catch(()=>{});return r===true;}catch{return false;}};
const publicScope=i=>Object.freeze({runtimeId:i.runtimeId,instanceId:i.instanceId,port:i.port,journalId:i.journalId});
const publicAccount=a=>Object.freeze({accountRef:a.accountRef,provider:a.provider,state:a.state,credentialEpoch:a.credentialEpoch,
  createdAt:a.createdAt,updatedAt:a.updatedAt,authorization:a.authorization,providerIdentity:a.providerIdentity,plan:a.plan});
function abortable(signal,work){
  return new Promise((resolve,reject)=>{
    const abort=()=>{signal.removeEventListener('abort',abort);reject(new Fault(409,'provider_recovery_unknown','Fixture outcome unconfirmed; inspect original intent'));};
    if(signal.aborted){abort();return;}
    signal.addEventListener('abort',abort,{once:true});
    Promise.resolve().then(()=>{if(signal.aborted)deny();return work();}).then(
      value=>{signal.removeEventListener('abort',abort);if(signal.aborted)abort();else resolve(value);},
      error=>{signal.removeEventListener('abort',abort);reject(error);});
  });
}
export function createDisposableProviderRecoveryController({fixtureOnly,db,store,identity,mode,approved,completeNativeBinding,
    onClaim=async()=>{},onCommitted=async()=>{},closeNative=async()=>{}}){
  if(fixtureOnly!==true||!store||!identity||identity.runtimeId!==store.runtimeId||identity.journalId!==store.journalId||
     [approved,completeNativeBinding,onClaim,onCommitted,closeNative].some(f=>typeof f!=='function'))deny();
  let closed=false,closePromise=null,nativeEvidence=null;
  const operations=new Map(),activeNative=new Map();
  const scope=publicScope(identity);
  function live(c){return !closed&&c?.store===store&&c.identity===identity&&c.isHostCurrent()&&c.isRequestCurrent()&&
    c.params.actorId==='host-admin'&&providerAccountContextCurrent(c.token,identity,store);}
  function approval(c){return live(c)&&syncTrue(approved,Object.freeze({scope,action:c.action,params:c.params}));}
  const registry=createProviderAccountRegistryRecoveryV2({db,mode,runtimeId:scope.runtimeId,journalId:scope.journalId,
    authenticateLocalAdmin:c=>live(c)?{actorId:'host-admin',role:'local-admin',runtimeId:scope.runtimeId,journalId:scope.journalId}:null,
    approveIntent:(c,proposal)=>{
      if(!approval(c)||['status','lookup'].includes(c.action))return false;
      const {operation,binding}=providerRecoveryBinding(c.action,c.params),
        expected={operation,ownerId:'host-admin',runtimeId:scope.runtimeId,journalId:scope.journalId,...binding};
      return exact(proposal,Object.keys(expected))&&same(proposal,expected,Object.keys(expected));
    },
    verifyNativeBinding:binding=>nativeEvidence&&same(nativeEvidence,binding,evidenceKeys)?nativeEvidence:null});
  const wrap=value=>Object.freeze({version:2,source,synthetic:true,scope,value});
  function cancelNative(accountRef,attemptId){
    for(const op of activeNative.values())if(op.accountRef===accountRef&&(!attemptId||op.attemptId===attemptId))op.controller.abort();
  }
  async function perform(c,op){
    if(!live(c))deny();
    if(c.action==='status')return wrap(Object.freeze({accounts:Object.freeze(registry.list(c).map(publicAccount))}));
    if(c.action==='lookup')return wrap(registry.lookup(c,c.params.operation,c.params.binding));
    if(!approval(c))deny();
    const {operation,binding}=providerRecoveryBinding(c.action,c.params);
    // Durable metadata claim (and unique native-attempt burn) commits before
    // any domain mutation or private native launch. Never reconstruct ticket.
    const ticket=registry.claim(c,operation,binding);
    await abortable(op.controller.signal,()=>onClaim(Object.freeze({operation,binding,signal:op.controller.signal})));
    if(!approval(c)||op.controller.signal.aborted)deny();
    let value;
    if(operation==='binding_complete'){
      const dispatched=registry.authorizeNativeDispatch(c,ticket);
      const expected=Object.freeze({attemptId:dispatched.attemptId,accountRef:dispatched.accountRef,ownerId:dispatched.ownerId,provider:dispatched.provider,
        runtimeId:dispatched.runtimeId,journalId:dispatched.journalId,credentialEpoch:dispatched.credentialEpoch,expiresAt:dispatched.authorizationExpiresAt});
      if(activeNative.has(expected.attemptId))deny();
      op.accountRef=expected.accountRef;op.attemptId=expected.attemptId;activeNative.set(op.attemptId,op);
      const nativeContext=Object.freeze({fixtureOnly:true,scope,intentId:dispatched.intentId,attemptExpiresAt:dispatched.attemptExpiresAt,
        isCurrent:()=>approval(c)&&activeNative.get(op.attemptId)===op&&!op.controller.signal.aborted});
      try{
        const ev=await abortable(op.controller.signal,()=>completeNativeBinding(expected,op.controller.signal,nativeContext));
        if(!nativeContext.isCurrent()||!exact(ev,evidenceKeys)||!same(ev,expected,evidenceKeys.filter(k=>k!=='credentialRef'))||
           typeof ev.credentialRef!=='string'||ref.exec(ev.credentialRef)?.[0]!==ev.credentialRef)deny();
        nativeEvidence=Object.freeze(Object.fromEntries(evidenceKeys.map(k=>[k,ev[k]])));
        value=registry.execute(c,ticket,{credentialRef:nativeEvidence.credentialRef});
      }finally{nativeEvidence=null;if(activeNative.get(op.attemptId)===op)activeNative.delete(op.attemptId);}
    }else{
      value=registry.execute(c,ticket);
      if(operation==='attempt_cancel')cancelNative(binding.accountRef,binding.attemptId);
      if(['disable','revoke','reauthorize_begin'].includes(operation))cancelNative(binding.accountRef);
    }
    // Test-only observation barrier after actual atomic domain+receipt commit.
    // It cannot modify receipt, and loss/close cannot undo the history.
    await abortable(op.controller.signal,()=>onCommitted(Object.freeze({operation,binding,signal:op.controller.signal})));
    if(!approval(c)||op.controller.signal.aborted)deny();
    return wrap(['binding_complete','disable','revoke'].includes(operation)?publicAccount(value):value);
  }
  async function dispatch(c){
    if(!live(c))deny();
    const controller=new AbortController();let settle;
    const op={controller,done:new Promise(r=>settle=r)};operations.set(c,op);
    try{return await perform(c,op);}
    catch(error){
      if(error instanceof Fault)throw error;
      throw new Fault(409,'provider_recovery_unknown','Fixture outcome unconfirmed; inspect original intent');
    }finally{operations.delete(c);settle();}
  }
  return Object.freeze({get supportsStatus(){return !closed;},supportsHost:s=>!closed&&s===store,
    dispatch,interrupt:c=>operations.get(c)?.controller.abort(),
    close(){
      if(closePromise)return closePromise;
      closed=true;for(const op of operations.values())op.controller.abort();
      closePromise=(async()=>{await Promise.allSettled([...operations.values()].map(op=>op.done));await closeNative();})();
      return closePromise;
    }});
}
