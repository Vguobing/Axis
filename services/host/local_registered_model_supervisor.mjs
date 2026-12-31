// Owner-only registered local candidate lifecycle. No HTTP/native UI route,
// automatic start, remote, account or production authority. The registered
// launcher retains the fixed verified weight/engine and full rehash boundary.
import {isLocalModelArtifactRegistry} from './local_model_artifact_registry.mjs';
import {openRegisteredLocalWorkbenchCandidateHost} from './local_workbench_candidate_host.mjs';
const actualSupervisors=new WeakSet();
const LEASE_MS=15*60*1000, MAX_INTENTS=128;
const hex=x=>typeof x==='string'&&/^[a-f0-9]{64}$/.exec(x)?.[0]===x;
const intent=x=>typeof x==='string'&&/^[A-Za-z0-9_-]{16,128}$/.exec(x)?.[0]===x;
const check=(v,m)=>{if(!v)throw Error(m);};
function exact(obj,keys){
  check(obj&&Object.getPrototypeOf(obj)===Object.prototype,'invalid supervisor input');
  const d=Object.getOwnPropertyDescriptors(obj);
  check(Reflect.ownKeys(d).length===keys.length&&keys.every(k=>Object.hasOwn(d,k)&&d[k].enumerable&&Object.hasOwn(d[k],'value')),'invalid supervisor fields');
  return Object.fromEntries(keys.map(k=>[k,d[k].value]));
}
function privateProfile(value){
  const p=exact(value,['directory','profileId']);
  check(typeof p.directory==='string'&&p.directory.startsWith('/')&&hex(p.profileId),'invalid candidate journal profile ref');
  return Object.freeze(p);
}
function safeConnection(host){
  check(host&&typeof host.close==='function'&&typeof host.snapshotForQa==='function','candidate launcher unavailable');
  const {origin,token,journalId,instanceId,projectId,sessionId}=host;
  const m=typeof origin==='string'&&/^http:\/\/127\.0\.0\.1:([1-9][0-9]{3,4})$/.exec(origin);
  check(m&&m[0]===origin&&Number(m[1])>=1024&&Number(m[1])<=65535&&![11434,8788].includes(Number(m[1]))&&
    typeof token==='string'&&/^[A-Za-z0-9_-]{43}$/.exec(token)?.[0]===token&&Buffer.from(token,'base64url').toString('base64url')===token&&
    hex(journalId)&&hex(instanceId)&&typeof projectId==='string'&&projectId.length>0&&projectId.length<=128&&
    typeof sessionId==='string'&&sessionId.length>0&&sessionId.length<=128,'candidate connection identity unavailable');
  return Object.freeze({origin,token,journalId,instanceId,projectId,sessionId});
}
function observed(host){
  try{
    const s=host.snapshotForQa()?.workbench?.localCandidate;
    if(!s||typeof s.canSend!=='boolean')return {state:'unknown',reason:'snapshot_unconfirmed'};
    if(s.state==='pending'&&!s.canSend)return {state:'generating',reason:'request_pending'};
    if(s.state==='unknown'&&!s.canSend){
      // An immutable persisted unknown request has its exact request ID.
      // Runtime-unavailable without a terminal journal record is not a
      // confirmed readback scope and cannot expose a fresh connection.
      return {state:'unknown',reason:intent(s.activeRequestId)?'journal_unknown':'runtime_unconfirmed'};
    }
    if(s.state==='exhausted'&&!s.canSend)return {state:'exhausted',reason:'candidate_turn_limit'};
    if(['ready','completed'].includes(s.state)&&s.canSend)return {state:'ready',reason:null};
    return {state:'unknown',reason:'snapshot_unconfirmed'};
  }catch{return {state:'unknown',reason:'snapshot_unconfirmed'};}
}
export function isLocalRegisteredModelSupervisor(value){return value!==null&&typeof value==='object'&&actualSupervisors.has(value);}

function supervisor({profileId,descriptorDigest,profile,launch,registryCurrent,clock,synthetic}){
  check(hex(profileId)&&hex(descriptorDigest),'invalid prepared profile scope');
  let ref=profile===undefined?null:privateProfile(profile);
  let phase='configured',host=null,connectionValue=null,leaseStarted=null,operation=null,closing=false,closePromise=null;
  let unknownReason=null,terminalClosed=false;
  const intents=new Map();
  const mode=synthetic?'synthetic-test':'local-registered-model-candidate';
  const scope=()=>({profileId,descriptorDigest});
  const exactScope=value=>{const s=exact(value,['profileId','descriptorDigest']);check(s.profileId===profileId&&s.descriptorDigest===descriptorDigest,'candidate profile scope mismatch');};
  function view(){
    if(phase==='starting'||phase==='stopping')return {state:phase,reason:null};
    if(phase==='unknown')return {state:'unknown',reason:unknownReason??'lifecycle_unconfirmed'};
    if(!host)return {state:phase,reason:terminalClosed?'supervisor_closed':null};
    const current=observed(host);
    let at;try{at=clock();}catch{return {state:'unknown',reason:'lease_clock_unknown'};}
    if(!Number.isFinite(at)||!Number.isFinite(leaseStarted)||at<leaseStarted)return {state:'unknown',reason:'lease_clock_unknown'};
    if(at-leaseStarted>=LEASE_MS){
      return current.state==='generating'||current.state==='unknown'?{state:'unknown',reason:'candidate_lease_elapsed_pending'}:
        {state:'exhausted',reason:'candidate_lease_elapsed'};
    }
    return current;
  }
  function status(){
    const v=view();
    return Object.freeze({mode,...scope(),state:v.state,reason:v.reason,
      canStart:!terminalClosed&&!closing&&!operation&&!host&&['configured','stopped'].includes(phase)&&registryCurrent(),
      canStop:!terminalClosed&&!closing&&!operation&&!!host&&['ready','exhausted'].includes(v.state),
      canConnect:!terminalClosed&&!closing&&!!host&&!!connectionValue&&( ['ready','generating','exhausted'].includes(v.state)||(phase==='running'&&v.state==='unknown'&&v.reason==='journal_unknown') )&&v.reason!=='candidate_lease_elapsed',
      productionAllowed:false,synthetic,account:Object.freeze({status:'unknown'}),usage:Object.freeze({status:'unknown',remaining:null,limit:null})});
  }
  const receipt=(id,action,outcome,reason)=>Object.freeze({intentId:id,action,outcome,state:view().state,reason});
  function once(options,action,begin){
    const {intentId}=exact(options,['intentId']);check(intent(intentId),'invalid lifecycle intent id');
    const old=intents.get(intentId);
    if(old){check(old.action===action,'lifecycle intent conflict');return old.promise;}
    if(intents.size>=MAX_INTENTS)return Promise.resolve(receipt(intentId,action,'rejected','intent_limit'));
    // Install the receipt before invoking any asynchronous launcher. Distinct
    // concurrent intent cannot join or replace this action.
    let settle;
    const promise=new Promise(resolve=>{settle=resolve;});
    intents.set(intentId,{action,promise});
    try{Promise.resolve(begin(intentId)).then(settle,()=>settle(receipt(intentId,action,'unknown','lifecycle_unconfirmed')));}
    catch{settle(receipt(intentId,action,'unknown','lifecycle_unconfirmed'));}
    return promise;
  }
  function start(options){
    return once(options,'start',id=>{
      if(terminalClosed||closing||operation||host||!['configured','stopped'].includes(phase)||!registryCurrent())
        return receipt(id,'start','rejected','start_unavailable');
      try{leaseStarted=clock();}catch{return receipt(id,'start','rejected','lease_clock_unknown');}
      if(!Number.isFinite(leaseStarted))return receipt(id,'start','rejected','lease_clock_unknown');
      phase='starting';
      const work=(async()=>{
        try{
          const candidate=await launch(ref);
          host=candidate;
          // Keep private journal reference before exposing a connection.
          // A malformed launch result is unknown and requires explicit close.
          const candidateRef=privateProfile(candidate.profile);
          if(ref)check(ref.profileId===candidateRef.profileId&&ref.directory===candidateRef.directory,'candidate journal profile changed');
          ref=candidateRef;
          connectionValue=safeConnection(candidate);
          if(closing){phase='unknown';unknownReason='start_crossed_close';return receipt(id,'start','unknown',unknownReason);}
          phase='running';
          const current=view();
          if(current.state==='unknown'&&current.reason!=='journal_unknown'){phase='unknown';unknownReason=current.reason;return receipt(id,'start','unknown',unknownReason);}
          // The exact host and bound profile opened successfully; a terminal
          // unknown journal is historical data, not an unknown launch. Its
          // backend canSend=false denies fresh requests and retries.
          return receipt(id,'start','confirmed',current.reason==='journal_unknown'?'journal_unknown_read_only':null);
        }catch{
          phase='unknown';unknownReason='start_unconfirmed';connectionValue=null;
          return receipt(id,'start','unknown',unknownReason);
        }
      })();
      operation=work;
      return work.finally(()=>{if(operation===work)operation=null;});
    });
  }
  function stop(options){
    return once(options,'stop',id=>{
      if(terminalClosed||closing||operation||!host||!['ready','exhausted'].includes(view().state))
        return receipt(id,'stop','rejected',host&&view().state==='generating'?'request_pending':'stop_unavailable');
      // No await between the idle observation and host.close invocation; the
      // host sets its own closing fence synchronously before awaiting cleanup.
      phase='stopping';connectionValue=null;
      const work=(async()=>{
        try{
          await host.close();
          host=null;phase='stopped';leaseStarted=null;
          return receipt(id,'stop','confirmed',null);
        }catch{phase='unknown';unknownReason='stop_unconfirmed';return receipt(id,'stop','unknown',unknownReason);}
      })();
      operation=work;
      return work.finally(()=>{if(operation===work)operation=null;});
    });
  }
  function connection(value){
    exactScope(value);check(status().canConnect,'candidate connection unavailable');
    const current=view();
    return Object.freeze({...connectionValue,mode,readOnly:current.state==='unknown'||current.state==='exhausted'});
  }
  function profileReference(value){
    exactScope(value);
    return ref;
  }
  function close(){
    if(closePromise)return closePromise;
    closing=true;terminalClosed=true;connectionValue=null;
    closePromise=(async()=>{
      if(operation)await operation.catch(()=>{});
      const before=host?observed(host):null;
      if(!host){
        if(phase==='unknown')return Object.freeze({outcome:'unknown',state:'unknown',reason:unknownReason});
        phase='stopped';return Object.freeze({outcome:'confirmed',state:'stopped',reason:null});
      }
      phase='stopping';
      try{
        await host.close();host=null;leaseStarted=null;
        if(before?.state==='generating'||before?.state==='unknown'){
          phase='unknown';unknownReason='journal_unknown_after_close';
          return Object.freeze({outcome:'unknown',state:'unknown',reason:unknownReason,ownedCloseConfirmed:true});
        }
        phase='stopped';return Object.freeze({outcome:'confirmed',state:'stopped',reason:null});
      }catch{phase='unknown';unknownReason='close_unconfirmed';return Object.freeze({outcome:'unknown',state:'unknown',reason:unknownReason});}
    })();
    return closePromise;
  }
  return Object.freeze({status,start,stop,connection,profileReference,close});
}
export function createLocalRegisteredModelSupervisor(options){
  const allowed=['registry','profileId','descriptorDigest'];
  const hasProfile=Object.hasOwn(options??{},'profile');
  const o=exact(options,hasProfile?[...allowed,'profile']:allowed);
  check(isLocalModelArtifactRegistry(o.registry),'branded local artifact registry required');
  const value=supervisor({...o,launch:ref=>openRegisteredLocalWorkbenchCandidateHost({registry:o.registry,profileId:o.profileId,descriptorDigest:o.descriptorDigest,...(ref?{profile:ref}:{})}),
    registryCurrent:()=>isLocalModelArtifactRegistry(o.registry),clock:()=>performance.now(),synthetic:false});
  actualSupervisors.add(value);return value;
}
// Explicit offline fixture constructor. Not branded, mode is always synthetic,
// and never accepted by the production/actual constructor or runtime.
export function createSyntheticLocalRegisteredModelSupervisor(options){
  const allowed=['profileId','descriptorDigest','fakeFactory','clock'];
  const hasProfile=Object.hasOwn(options??{},'profile');
  const o=exact(options,hasProfile?[...allowed,'profile']:allowed);
  check(typeof o.fakeFactory==='function'&&typeof o.clock==='function','explicit synthetic supervisor fixture required');
  return supervisor({...o,launch:ref=>o.fakeFactory(ref),registryCurrent:()=>true,clock:o.clock,synthetic:true});
}
