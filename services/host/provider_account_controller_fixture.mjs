// Disposable PRIVATE fixture composition only. Never imported by server or
// packaged helper. No real account/key, keychain, provider or network call.
// Runtime path is supplied by trusted test harness before managed startup;
// only a named empty private temp directory can advertise this controller.
import {DatabaseSync} from 'node:sqlite';
import {mkdtempSync,chmodSync,rmSync,lstatSync,realpathSync,readdirSync} from 'node:fs';
import {join,basename,dirname} from 'node:path';
import {tmpdir} from 'node:os';
import {Fault} from './store.mjs';
import {providerAccountContextCurrent} from './provider_account_admin.mjs';
import {createProviderAccountRegistry,ProviderAccountRegistryError} from './provider_account_registry.mjs';
import {createDeepSeekBalanceContract,DeepSeekBalanceError} from './deepseek_balance_contract.mjs';
const source='disposable_provider_account_fixture',fixedBody=Buffer.from('{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"12.34","granted_balance":"2.00","topped_up_balance":"10.34"}]}');
const ref=/^nativecred-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const evidenceKeys=['attemptId','accountRef','ownerId','provider','runtimeId','journalId','credentialEpoch','credentialRef','expiresAt'];
const denied=()=>{throw new Fault(403,'provider_account_denied','Verified exact approved account fixture required');};
const exact=(v,ks)=>{try{return !!v&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&Reflect.ownKeys(v).length===ks.length&&ks.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(v,k)??{},'value'));}catch{return false;}};
const match=(v,re)=>typeof v==='string'&&re.exec(v)?.[0]===v;
const same=(a,b,keys)=>!!a&&!!b&&keys.every(k=>a[k]===b[k]);
function syncTrue(fn,...args){try{const r=fn(...args);if(r instanceof Promise)Promise.prototype.then.call(r,undefined,()=>{});return r===true;}catch{return false;}}
function abortable(signal,work){
  if(signal.aborted)return Promise.reject(new Fault(403,'provider_account_denied','Account fixture interrupted'));
  return new Promise((resolve,reject)=>{
    const aborted=()=>{signal.removeEventListener('abort',aborted);reject(new Fault(403,'provider_account_denied','Account fixture interrupted'));};
    signal.addEventListener('abort',aborted,{once:true});
    Promise.resolve().then(()=>{if(signal.aborted)denied();return work()}).then(
      value=>{signal.removeEventListener('abort',aborted);if(signal.aborted)aborted();else resolve(value);},
      error=>{signal.removeEventListener('abort',aborted);reject(error);});
  });
}
const publicScope=i=>Object.freeze({runtimeId:i.runtimeId,instanceId:i.instanceId,port:i.port,journalId:i.journalId});
function operationFor(action){
  return ({begin:'add_begin',add:'binding_complete',cancel:'attempt_cancel',reauthorize:'reauthorize_begin',
    disable:'disable',revoke:'revoke',refresh:'balance_read_once'})[action];
}
export function createDisposableProviderAccountController(options){
  if(!exact(options,['fixtureOnly','runtimeDir','approved','completeNativeBinding','onBalanceRead'])||options.fixtureOnly!==true||
     [options.approved,options.completeNativeBinding,options.onBalanceRead].some(f=>typeof f!=='function'))denied();
  let runtimeRoot,runtimeStat;
  try{
    runtimeRoot=realpathSync.native(options.runtimeDir);runtimeStat=lstatSync(runtimeRoot);
    if(!/^axis-provider-account-http-fixture-[A-Za-z0-9]{6}$/.test(basename(runtimeRoot))||
       dirname(runtimeRoot)!==realpathSync.native(tmpdir())||!runtimeStat.isDirectory()||
       runtimeStat.uid!==process.getuid()||(runtimeStat.mode&0o777)!==0o700||readdirSync(runtimeRoot).length!==0)denied();
  }catch{denied();}
  let validatedStart=false;
  function validateStartRuntime(candidate){
    try{
      const real=realpathSync.native(candidate),s=lstatSync(real);
      if(closed||validatedStart||real!==runtimeRoot||!s.isDirectory()||s.uid!==process.getuid()||
         (s.mode&0o777)!==0o700||s.dev!==runtimeStat.dev||s.ino!==runtimeStat.ino||readdirSync(real).length!==0)denied();
      validatedStart=true;return true;
    }catch{return false;}
  }
  function supportsHost(store){
    if(closed||!validatedStart)return false;
    try{
      const s=lstatSync(runtimeRoot),rows=store.db.prepare('PRAGMA database_list').all(),file=rows[0]?.file;
      return rows.length===1&&rows[0].name==='main'&&s.isDirectory()&&s.uid===process.getuid()&&(s.mode&0o777)===0o700&&
        s.dev===runtimeStat.dev&&s.ino===runtimeStat.ino&&realpathSync.native(runtimeRoot)===runtimeRoot&&
        realpathSync.native(file)===join(runtimeRoot,'axis.sqlite')&&lstatSync(join(runtimeRoot,'axis.sqlite')).isFile()&&
        store.db.prepare('PRAGMA user_version').get().user_version===2;
    }catch{return false;}
  }
  let closed=false,closePromise=null,hostIdentity=null,hostStore=null,dir=null,db=null,registry=null,gate=null,nativeEvidence=null;
  const attempts=new Map(),operations=new Map(),activeNative=new Map(),activeReads=new Map();
  function live(c){
    return !closed&&!!c&&c.isHostCurrent()&&c.isRequestCurrent()&&supportsHost(c.store)&&
      providerAccountContextCurrent(c.token,c.identity,c.store)&&c.params.actorId==='host-admin'&&
      (!hostIdentity||hostIdentity===c.identity&&hostStore===c.store);
  }
  function approval(c){
    const intent=Object.freeze({scope:publicScope(c.identity),action:c.action,params:c.params});
    return live(c)&&syncTrue(options.approved,intent);
  }
  function ensure(c){
    if(registry)return;
    if(!live(c))denied();
    hostIdentity=c.identity;hostStore=c.store;
    try{
      dir=mkdtempSync(join(tmpdir(),'axis-provider-account-controller-fixture-'));chmodSync(dir,0o700);
      const path=join(dir,'provider.sqlite');db=new DatabaseSync(path);chmodSync(path,0o600);
      db.exec('PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON');
      registry=createProviderAccountRegistry({db,mode:'create',runtimeId:c.identity.runtimeId,journalId:c.identity.journalId,
        authenticateLocalAdmin:ctx=>live(ctx)&&(ctx.action!=='refresh'||approval(ctx))?{actorId:'host-admin',role:'local-admin',runtimeId:hostIdentity.runtimeId,journalId:hostIdentity.journalId}:null,
        approveIntent:(ctx,proposal)=>{
          if(!ctx.registryIntent||!approval(ctx))return false;
          const expected={operation:operationFor(ctx.action),ownerId:'host-admin',runtimeId:hostIdentity.runtimeId,journalId:hostIdentity.journalId,...ctx.registryIntent};
          return exact(proposal,Object.keys(expected))&&same(proposal,expected,Object.keys(expected));
        },
        verifyNativeBinding:binding=>nativeEvidence&&same(nativeEvidence,binding,evidenceKeys)?nativeEvidence:null});
      gate=createDeepSeekBalanceContract({authorize:(ctx,id)=>registry.authorizeBalance(ctx,id),
        consumeConsent:(ctx,i)=>registry.consumeBalanceConsent(ctx,i),
        privateBroker:async({binding,method,url,signal})=>{
          const op=activeReads.get(binding.accountRef);
          if(!op||!approval(op.c)||op.c.params.credentialEpoch!==binding.credentialEpoch||method!=='GET'||url!=='https://api.deepseek.com/user/balance')denied();
          const combined=AbortSignal.any([signal,op.controller.signal]);
          // Only a test observation/barrier. It cannot choose URL, credentials
          // or response content, and no provider network client is imported.
          await abortable(combined,()=>options.onBalanceRead(Object.freeze({accountRef:binding.accountRef,credentialEpoch:binding.credentialEpoch,signal:combined})));
          if(combined.aborted||!approval(op.c))denied();
          return {binding,status:200,body:Buffer.from(fixedBody)};
        }});
    }catch{try{db?.close();}catch{}if(dir)rmSync(dir,{recursive:true,force:true});db=null;dir=null;registry=null;gate=null;closed=true;denied();}
  }
  function ctx(c,registryIntent){return Object.freeze({...c,registryIntent:Object.freeze(registryIntent)});}
  function selected(p){return {accountRef:p.accountRef,expectedEpoch:p.credentialEpoch,intentId:p.intentId};}
  function pending(p){
    const a=attempts.get(p.attemptId);
    return a&&a.state==='pending'&&a.accountRef===p.accountRef&&a.credentialEpoch===p.credentialEpoch?a:null;
  }
  function wrap(c,value){return Object.freeze({version:1,source,synthetic:true,scope:publicScope(c.identity),value});}
  function markAttempt(a){attempts.set(a.attemptId,Object.freeze(a));return a;}
  function cancelRead(accountRef,epoch){
    gate?.revoke(accountRef,epoch);
    const active=activeReads.get(accountRef);if(active?.c.params.credentialEpoch===epoch)active.controller.abort();
  }
  function cancelAttemptOperations(accountRef){
    for(const [id,a] of attempts)if(a.accountRef===accountRef&&a.state==='pending'){
      attempts.set(id,Object.freeze({...a,state:'cancelled'}));activeNative.get(id)?.controller.abort();
    }
  }
  async function perform(c,op){
    if(!live(c))denied();
    const p=c.params;
    switch(c.action){
      case 'status':{
        const accounts=registry.list(c).map(account=>{const snapshot=gate.snapshot(c,account.accountRef);return Object.freeze({...account,balanceSnapshot:snapshot?Object.freeze({...snapshot,synthetic:true}):null});});
        return wrap(c,Object.freeze({accounts:Object.freeze(accounts),attempts:Object.freeze([...attempts.values()].map(a=>a.state==='pending'&&a.expiresAt<=Date.now()?Object.freeze({...a,state:'expired'}):a))}));
      }
      case 'begin':{
        const i={provider:p.provider,intentId:p.intentId},a=registry.beginAdd(ctx(c,i),i);
        return wrap(c,markAttempt(a));
      }
      case 'reauthorize':{
        const i=selected(p),a=registry.beginReauthorize(ctx(c,i),i);
        cancelRead(p.accountRef,p.credentialEpoch);
        return wrap(c,markAttempt(a));
      }
      case 'cancel':{
        const a=pending(p);if(!a)denied();
        const i={attemptId:a.attemptId,intentId:p.intentId},next=registry.cancel(ctx(c,i),i);
        activeNative.get(a.attemptId)?.controller.abort();
        return wrap(c,markAttempt(next));
      }
      case 'disable':case 'revoke':{
        const i=selected(p),result=registry[c.action](ctx(c,i),i);
        cancelAttemptOperations(p.accountRef);cancelRead(p.accountRef,p.credentialEpoch);
        return wrap(c,result);
      }
      case 'add':{
        const a=pending(p);if(!a||a.expiresAt<=Date.now()||p.authorizationExpiresAt<=Date.now()||activeNative.has(a.attemptId)||!approval(c))denied();
        const expected=Object.freeze({attemptId:a.attemptId,accountRef:a.accountRef,ownerId:'host-admin',provider:a.provider,
          runtimeId:c.identity.runtimeId,journalId:c.identity.journalId,credentialEpoch:a.credentialEpoch,expiresAt:p.authorizationExpiresAt});
        activeNative.set(a.attemptId,op);
        try{
          // Additional context is derived exclusively from the authenticated host
          // and pending registry attempt. Old fixture callbacks may ignore it.
          const nativeContext=Object.freeze({fixtureOnly:true,scope:publicScope(c.identity),intentId:p.intentId,
            attemptExpiresAt:a.expiresAt,isCurrent:()=>live(c)&&approval(c)&&pending(p)===a&&activeNative.get(a.attemptId)===op&&!op.controller.signal.aborted});
          const e=await abortable(op.controller.signal,()=>options.completeNativeBinding(expected,op.controller.signal,nativeContext));
          if(!live(c)||!approval(c)||pending(p)!==a||activeNative.get(a.attemptId)!==op||op.controller.signal.aborted||
             !exact(e,evidenceKeys)||!same(e,expected,evidenceKeys.filter(k=>k!=='credentialRef'))||!match(e.credentialRef,ref))denied();
          nativeEvidence=Object.freeze(Object.fromEntries(evidenceKeys.map(k=>[k,e[k]])));
          const i={attemptId:a.attemptId,credentialRef:nativeEvidence.credentialRef,authorizationExpiresAt:p.authorizationExpiresAt,intentId:p.intentId};
          const result=registry.complete(ctx(c,i),i);
          attempts.set(a.attemptId,Object.freeze({...a,state:'completed'}));return wrap(c,result);
        }finally{nativeEvidence=null;if(activeNative.get(a.attemptId)===op)activeNative.delete(a.attemptId);}
      }
      case 'refresh':{
        if(activeReads.has(p.accountRef))denied();
        const i=selected(p),context=ctx(c,i),consent=registry.issueBalanceConsent(context,i);
        activeReads.set(p.accountRef,op);
        try{
          const value=await gate.refresh(context,{accountRef:consent.accountRef,consentId:consent.consentId});
          if(!approval(c)||op.controller.signal.aborted)denied();return wrap(c,Object.freeze({...value,synthetic:true}));
        }finally{if(activeReads.get(p.accountRef)===op)activeReads.delete(p.accountRef);}
      }
      default:denied();
    }
  }
  async function dispatch(c){
    if(!live(c)||c.action!=='status'&&!approval(c))denied();
    ensure(c);
    const controller=new AbortController();let settle;
    const op={c,controller,done:new Promise(r=>{settle=r})};operations.set(c,op);
    try{return await perform(c,op);}
    catch(error){
      if(error instanceof Fault)throw error;
      if(error instanceof ProviderAccountRegistryError||error instanceof DeepSeekBalanceError){
        // Only fixed fault code, never provider/native exception text.
        if(['invalid_registry','registry_unavailable','durability_denied','clock_unavailable'].includes(error.code))
          throw new Fault(503,'provider_account_unavailable','Account fixture state unavailable');
        denied();
      }
      throw new Fault(409,'provider_account_unconfirmed','Account fixture operation not confirmed; inspect status');
    }finally{operations.delete(c);settle();}
  }
  function interrupt(c){operations.get(c)?.controller.abort();}
  function close(){
    if(closePromise)return closePromise;closed=true;
    for(const op of operations.values())op.controller.abort();
    for(const [accountRef,op] of activeReads)try{gate?.revoke(accountRef,op.c.params.credentialEpoch);}catch{}
    const pending=[...operations.values()].map(op=>op.done);
    closePromise=(async()=>{await Promise.allSettled(pending);try{db?.close();}finally{if(dir)rmSync(dir,{recursive:true,force:true});}})();
    return closePromise;
  }
  return Object.freeze({get supportsStatus(){return !closed&&validatedStart;},validateStartRuntime,supportsHost,dispatch,interrupt,close});
}
