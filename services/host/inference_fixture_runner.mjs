// FIXTURE-ONLY composition of durable metadata ledger and disposable Ollama
// protocol fixture. The only mapping is ollama-local -> ollama-local-fixture.
// No real provider, model files, project data, production route, default
// endpoint, credential, or automatic replay. Callers must supply a private
// disposable SQLite journal and trusted synchronous exact-scope authority.
// Ordinary fixture result text is ephemeral; explicit isolated v4 publication
// can instead commit its exact body and receipt atomically and recover it. Unknown is not proof of provider stop or non-execution.
import {createHash} from 'node:crypto';
import {createInferenceExecutionLedger} from './inference_execution_ledger.mjs';
import {createOllamaLocalFixtureAdapter} from './ollama_local_fixture_adapter.mjs';

const MODEL='qwen2.5-coder:7b';
const ENGINE='ollama-local';
const FIXTURE_ENGINE='ollama-local-fixture';
const HEX=/^[a-f0-9]{64}$/;
const ID=/^[A-Za-z0-9_-]{1,128}$/;
const valid=(v,re)=>typeof v==='string'&&re.exec(v)?.[0]===v;
export class InferenceFixtureRunnerError extends Error {
  constructor(code){super(code);this.name='InferenceFixtureRunnerError';this.code=code;}
}
const fail=code=>{throw new InferenceFixtureRunnerError(code);};
function fields(v,keys){
  try{
    if(!v||typeof v!=='object'||![Object.prototype,null].includes(Object.getPrototypeOf(v)))return null;
    const d=Object.getOwnPropertyDescriptors(v);
    if(Reflect.ownKeys(d).length!==keys.length||keys.some(k=>!Object.hasOwn(d,k)||!Object.hasOwn(d[k],'value')))return null;
    return Object.fromEntries(keys.map(k=>[k,d[k].value]));
  }catch{return null;}
}
function validText(v,max){
  return typeof v==='string'&&v.length<=max&&Buffer.byteLength(v,'utf8')<=max&&
    Buffer.from(v,'utf8').toString('utf8')===v&&v.trim().length>0&&
    !/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]/.test(v);
}
const hash=v=>createHash('sha256').update(v,'utf8').digest('hex');
// Exact UTF-8 bytes, no trimming or normalization. Also used by trusted
// approval UI fixture to bind the text before handing it to this runner.
export function digestFixtureInferenceInput(text){
  if(!validText(text,1024))fail('invalid_fixture_text');
  return hash(text);
}
function normalize(raw,digest){
  const root=fields(raw,['binding','text']);
  const b=root&&fields(root.binding,['requestId','approvalId','scope','model','inputDigest']);
  const scope=b&&fields(b.scope,['actorId','projectId','sessionId','engineId']);
  const model=b&&fields(b.model,['id','digest']);
  if(!root||!b||!scope||!model||!valid(b.requestId,ID)||!valid(b.approvalId,ID)||
      ![scope.actorId,scope.projectId,scope.sessionId].every(x=>valid(x,ID))||
      scope.engineId!==ENGINE||model.id!==MODEL||model.digest!==digest||
      b.inputDigest!==digestFixtureInferenceInput(root.text))fail('invalid_fixture_binding');
  return Object.freeze({binding:Object.freeze({...b,scope:Object.freeze(scope),model:Object.freeze(model)}),text:root.text});
}
function scopeMatches(a,b) {
  return a?.engineId===FIXTURE_ENGINE&&a.actorId===b.actorId&&a.projectId===b.projectId&&a.sessionId===b.sessionId;
}
const unknown=Object.freeze({state:'unknown',reason:'adapter_unknown',outputDigest:null});
const unpublished=()=>Object.freeze({state:'unknown',reason:'receipt_unconfirmed',outputDigest:null,receiptConfirmed:false});

export function createInferenceFixtureRunner(options){
  const o=fields(options,['fixtureOnly','db','journalId','origin','modelDigest','timeoutMs','authorize','isCurrent','publication'])??
    fields(options,['fixtureOnly','db','journalId','origin','modelDigest','timeoutMs','authorize','isCurrent']);
  if(!o||o.fixtureOnly!==true||!valid(o.modelDigest,HEX)||!valid(o.journalId,HEX)||
      typeof o.authorize!=='function'||typeof o.isCurrent!=='function')fail('invalid_fixture_configuration');
  let active=null;
  const adapter=createOllamaLocalFixtureAdapter({
    fixtureOnly:true,origin:o.origin,model:{id:MODEL,digest:o.modelDigest},timeoutMs:o.timeoutMs,
    authorizeOnce(token,intent){
      const a=active;
      if(!a||token!==a.token||!matches(a,intent))return false;
      if(intent.operation==='dispatch-ollama-fixture-once'&&!a.adapterStarted){
        a.adapterStarted=true;return true;
      }
      return intent.operation==='cancel-ollama-fixture'&&a.cancelCommitted===true;
    },
    isCurrent(token,intent){
      const a=active;
      if(!a||token!==a.token||!matches(a,intent))return false;
      try{
        return ledger.inspect(a.context,a.binding).state==='dispatch_committed';
      }catch{return false;}
    },
  });
  const ledger=createInferenceExecutionLedger({
    db:o.db,journalId:o.journalId,authorize:o.authorize,isCurrent:o.isCurrent,
    target:{engineId:ENGINE,modelId:MODEL,modelDigest:o.modelDigest},
    ...(Object.hasOwn(o,'publication')?{publication:o.publication}:{}),
  });
  function matches(a,intent){
    const r=intent.request, b=a.binding;
    return intent.approved.origin===o.origin&&intent.approved.modelId===MODEL&&
      intent.approved.digest===o.modelDigest&&r.requestId===b.requestId&&scopeMatches(r.scope,b.scope)&&
      r.input.modelId===MODEL&&r.input.digest===o.modelDigest&&
      validText(r.input.text,1024)&&hash(r.input.text)===b.inputDigest;
  }
  function completeEvidence(a,r) {
    return r?.phase==='terminal'&&r.status==='completed'&&r.dispatched===true&&
      r.requestId===a.binding.requestId&&scopeMatches(r.scope,a.binding.scope)&&
      r.modelId===MODEL&&r.observedDigest===o.modelDigest&&r.catalogueEvidence==='before-and-after-only'&&
      typeof r.truncated==='boolean'&&validText(r.content,8192);
  }
  function settle(a,r){
    const completed=completeEvidence(a,r);
    const expected=completed?Object.freeze({state:'completed',reason:r.truncated?'length':'stop',outputDigest:hash(r.content)}):unknown;
    try{
      const receipt=ledger.settle(a.context,a.permit,expected,completed&&Object.hasOwn(o,'publication')?r.content:undefined);
      if(completed&&receipt.state==='completed'&&receipt.reason===expected.reason&&
         receipt.outputDigest===expected.outputDigest){
        return Object.freeze({...receipt,receiptConfirmed:true,content:r.content,truncated:r.truncated});
      }
      // Cancellation, revocation, timeout, no POST / preflight denial after
      // durable dispatch claim, and all other ambiguity withhold output.
      if(receipt.state==='unknown')return Object.freeze({...receipt,receiptConfirmed:true});
      return unpublished();
    }catch{return unpublished();}
  }
  function start(context,raw){
    if(active)fail('fixture_busy');
    const {binding,text}=normalize(raw,o.modelDigest);
    ledger.prepare(context,binding);
    const permit=ledger.claim(context,binding);
    const token=Object.freeze(Object.create(null));
    const a={context,binding,permit,token,adapterStarted:false,cancelCommitted:false,handle:null};
    // Freeze exact mapped content before consuming claim. No asynchronous gap
    // between irreversible once-only consumption and synchronous start.
    const mapped=Object.freeze({requestId:binding.requestId,
      scope:Object.freeze({...binding.scope,engineId:FIXTURE_ENGINE}),
      input:Object.freeze({modelId:MODEL,digest:o.modelDigest,text})});
    ledger.consumeDispatchPermit(context,permit);
    active=a;
    let result;
    try{
      a.handle=adapter.start(token,mapped);
      result=a.handle.result.then(r=>settle(a,r),()=>settle(a,null));
    }catch{
      result=Promise.resolve(settle(a,null));
    }
    result=result.finally(()=>{if(active===a)active=null;});
    function cancel(cancelContext){
      const receipt=ledger.cancel(cancelContext,binding);
      if(receipt.state==='unknown'&&receipt.reason==='cancel_requested'&&active===a){
        a.cancelCommitted=true;
        // Abort is best effort. Durable unknown precedes even the attempt.
        try{a.handle?.cancel(token);}catch{}
      }
      return receipt;
    }
    return Object.freeze({requestId:binding.requestId,result,cancel});
  }
  function inspect(context,binding){return ledger.inspect(context,binding);}
  return Object.freeze({start,inspect});
}
