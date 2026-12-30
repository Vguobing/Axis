// Isolated execution ledger. Ordinary v2/v3 mode is metadata-only; only the
// explicit disposable v4 fixture supports atomic publication callbacks. No
// provider, prompt, filesystem access, or route. The caller must own the SQLite connection and
// exclusive host lifecycle; reopening fences older ledger instances but cannot
// stop external effects already started by them. SQLite commit precedes a
// claim permit becoming visible; internal consumption is once-only and caller
// must synchronously start at most one external adapter call immediately after
// consumeDispatchPermit succeeds (no await or scheduling gap). No claim can be reconstructed on recovery.
// An unknown result is not a safe retry. Cancellation is not proof of stop.
// Exact DB backup rollback/cloning and hostile DB/host writers are outside
// this boundary; production needs lifecycle fencing and anti-rollback policy.
import {randomBytes,createHash} from 'node:crypto';
import {types} from 'node:util';

const ID = /^[A-Za-z0-9_-]{1,128}$/;
const HEX = /^[a-f0-9]{64}$/;
const valid = (v,re) => typeof v==='string' && re.exec(v)?.[0]===v;
const MODEL = 'qwen2.5-coder:7b';
const LEGACY_ENGINE = 'ollama-local';
// Fixed, reviewed metadata pair allowlist, not a provider registry. The same
// logical model ID can name different independently pinned artifacts; the
// digest must match the explicit local target for a configured execution.
const allowedPair = (engineId,modelId) =>
  ['ollama-local','llama-cpp-local'].includes(engineId) && modelId===MODEL;
function synchronousTrue(callback,context,intent) {
  try {
    const value=callback(context,intent);
    if(value===true) return true;
    // Native rejected promises from an accidentally async authority must not
    // become process-level unhandled rejections. Never await or grant. Never
    // read/call arbitrary thenables (or getters), which are also denied.
    if(types.isPromise(value)) Promise.prototype.then.call(value,undefined,()=>{});
  } catch {}
  return false;
}
const LIMIT = 10000;
const STATES = ['prepared','dispatch_committed','completed','not_dispatched','unknown'];

export class InferenceLedgerError extends Error {
  constructor(code) { super(code); this.name='InferenceLedgerError'; this.code=code; }
}
const fail = code => { throw new InferenceLedgerError(code); };
function fields(value, keys) {
  if(!value || ![Object.prototype,null].includes(Object.getPrototypeOf(value))) return null;
  const d=Object.getOwnPropertyDescriptors(value);
  if(Reflect.ownKeys(d).length!==keys.length ||
      keys.some(k=>!Object.hasOwn(d,k)||!Object.hasOwn(d[k],'value'))) return null;
  return Object.fromEntries(keys.map(k=>[k,d[k].value]));
}
function normalizeBinding(raw) {
  const b=fields(raw,['requestId','approvalId','scope','model','inputDigest']);
  const s=b && fields(b.scope,['actorId','projectId','sessionId','engineId']);
  const m=b && fields(b.model,['id','digest']);
  if(!b||!s||!m||!valid(b.requestId,ID)||!valid(b.approvalId,ID)||
      ![s.actorId,s.projectId,s.sessionId].every(v=>valid(v,ID))||!allowedPair(s.engineId,m.id)||!valid(m.digest,HEX)||!valid(b.inputDigest,HEX)) fail('invalid_binding');
  return Object.freeze({...b,scope:Object.freeze(s),model:Object.freeze(m)});
}
const same = (row,b) => row.approval_id===b.approvalId &&
  row.actor_id===b.scope.actorId && row.project_id===b.scope.projectId &&
  row.session_id===b.scope.sessionId && row.engine_id===b.scope.engineId &&
  row.model_id===b.model.id && row.model_digest===b.model.digest &&
  row.input_digest===b.inputDigest;
const rowOut = row => {
  const state=row.state, reason=row.reason;
  const coherent=STATES.includes(state)&&(
    (['prepared','dispatch_committed'].includes(state)&&reason===null)||
    (state==='completed'&&['stop','length'].includes(reason))||
    (state==='not_dispatched'&&['cancelled_before_claim','reopened_before_claim'].includes(reason))||
    (state==='unknown'&&['cancel_requested','reopened_after_claim','adapter_unknown'].includes(reason))
  )&&(state==='completed'?valid(row.output_digest,HEX):row.output_digest===null);
  if(!coherent) fail('invalid_record');
  return Object.freeze({state,reason,outputDigest:row.output_digest});
};

export function createInferenceExecutionLedger(options) {
  const o=fields(options,['db','journalId','authorize','isCurrent','target','publication']) ??
    fields(options,['db','journalId','authorize','isCurrent','target']) ??
    fields(options,['db','journalId','authorize','isCurrent']);
  if(!o||!o.db||!valid(o.journalId,HEX)||typeof o.authorize!=='function'||typeof o.isCurrent!=='function')
    fail('invalid_configuration');
  const {db,journalId,authorize,isCurrent}=o;
  // Only the explicitly marked v4 disposable journal can use transactional
  // publication callbacks. Ordinary v2/v3 ledgers remain metadata-only.
  const publication=Object.hasOwn(o,'publication')?fields(o.publication,['commit','read']):null;
  if(Object.hasOwn(o,'publication')&&(!publication||typeof publication.commit!=='function'||typeof publication.read!=='function'))
    fail('invalid_configuration');
  const outputHash=text=>createHash('sha256').update(text,'utf8').digest('hex');
  const validContent=text=>typeof text==='string'&&text.length<=8192&&Buffer.byteLength(text,'utf8')<=8192&&
    Buffer.from(text,'utf8').toString('utf8')===text&&text.trim().length>0&&
    !/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]/.test(text);
  function publicationReceipt(binding,receipt){
    if(!publication)return receipt;
    const data=publication.read(binding,receipt);
    if(types.isPromise(data)){try{Promise.prototype.then.call(data,undefined,()=>{});}catch{}fail('invalid_record');}
    if(receipt.state!=='completed'){
      if(data!==null)fail('invalid_record');
      return receipt;
    }
    const r=fields(data,['messageId','messageSeq','eventSeq','content','source']);
    if(!r||!valid(r.messageId,ID)||![r.messageSeq,r.eventSeq].every(n=>Number.isSafeInteger(n)&&n>0)||
      r.source!=='synthetic_fixture'||!validContent(r.content)||outputHash(r.content)!==receipt.outputDigest)
      fail('invalid_record');
    return Object.freeze({...receipt,...r});
  }
  // Legacy fixture compatibility, never a default provider or instruction to
  // dispatch. New trusted local configurations must pin the exact digest.
  const target=Object.hasOwn(o,'target')?fields(o.target,['engineId','modelId','modelDigest']):
    {engineId:LEGACY_ENGINE,modelId:MODEL,modelDigest:null};
  if(!target||!allowedPair(target.engineId,target.modelId)||
      (Object.hasOwn(o,'target')&&!valid(target.modelDigest,HEX))) fail('invalid_configuration');
  Object.freeze(target);
  function requireTarget(binding) {
    if(binding.scope.engineId!==target.engineId||binding.model.id!==target.modelId||
      (target.modelDigest!==null&&binding.model.digest!==target.modelDigest)) fail('invalid_binding');
  }
  const epoch=randomBytes(32).toString('hex'), permits=new WeakMap();
  let poisoned=false,busy=false;

  function journalCheck() {
    const version=db.prepare('PRAGMA user_version').get()?.user_version;
    const sync=db.prepare('PRAGMA synchronous').get()?.synchronous;
    const mode=db.prepare('PRAGMA journal_mode').get()?.journal_mode;
    const file=db.prepare('PRAGMA database_list').all().find(r=>r.name==='main')?.file;
    const metadata=db.prepare("SELECT type FROM sqlite_schema WHERE name='axis_metadata'").get();
    if((publication?version!==4||db.prepare("SELECT value FROM axis_metadata WHERE key='inference_publication_fixture_v1'").get()?.value!==journalId:![2,3].includes(version))||![2,3].includes(sync)||!['wal','delete','truncate','persist'].includes(mode)||
        !file||metadata?.type!=='table'||
        db.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get()?.value!==journalId)
      fail('invalid_journal');
  }
  function transaction(fn,{initial=false}={}) {
    if(poisoned||busy) fail('unavailable');
    busy=true;
    let began=false,committing=false;
    try {
      db.exec('BEGIN IMMEDIATE'); began=true;
      journalCheck();
      if(!initial) {
        const meta=db.prepare('SELECT journal_id,epoch FROM axis_inference_ledger_meta WHERE singleton=1').get();
        const marker=db.prepare("SELECT value FROM axis_metadata WHERE key='inference_ledger_v1'").get();
        if(marker?.value!==journalId||meta?.journal_id!==journalId||meta.epoch!==epoch) fail('stale_ledger');
      }
      const value=fn();
      committing=true;
      db.exec('COMMIT'); began=false;
      return value;
    } catch(error) {
      if(began) { try { db.exec('ROLLBACK'); } catch { poisoned=true; } }
      if(committing||!(error instanceof InferenceLedgerError)||
          ['invalid_journal','stale_ledger','invalid_record','invalid_schema'].includes(error.code)) poisoned=true;
      if(error instanceof InferenceLedgerError && !committing) throw error;
      fail('unavailable');
    } finally { busy=false; }
  }
  transaction(()=>{
    const names=db.prepare("SELECT name,type FROM sqlite_schema WHERE name IN ('axis_inference_ledger_meta','axis_inference_executions')").all();
    const marker=db.prepare("SELECT value FROM axis_metadata WHERE key='inference_ledger_v1'").get();
    if(names.length===0) {
      if(marker) fail('invalid_schema');
      db.exec(`CREATE TABLE axis_inference_ledger_meta(
        singleton INTEGER PRIMARY KEY CHECK(singleton=1), journal_id TEXT NOT NULL, epoch TEXT NOT NULL
      );
      CREATE TABLE axis_inference_executions(
        request_id TEXT PRIMARY KEY NOT NULL, approval_id TEXT UNIQUE NOT NULL,
        actor_id TEXT NOT NULL, project_id TEXT NOT NULL, session_id TEXT NOT NULL,
        engine_id TEXT NOT NULL, model_id TEXT NOT NULL, model_digest TEXT NOT NULL,
        input_digest TEXT NOT NULL, state TEXT NOT NULL CHECK(state IN(
         'prepared','dispatch_committed','completed','not_dispatched','unknown')),
        reason TEXT, output_digest TEXT
      );`);
      db.prepare('INSERT INTO axis_inference_ledger_meta VALUES(1,?,?)').run(journalId,epoch);
      db.prepare("INSERT INTO axis_metadata(key,value) VALUES('inference_ledger_v1',?)").run(journalId);
    } else {
      if(marker?.value!==journalId||names.length!==2||names.some(r=>r.type!=='table')) fail('invalid_schema');
      const rows=db.prepare('SELECT * FROM axis_inference_ledger_meta').all();
      if(rows.length!==1||rows[0].singleton!==1||rows[0].journal_id!==journalId||!valid(rows[0].epoch,HEX))
        fail('invalid_schema');
      const records=db.prepare('SELECT * FROM axis_inference_executions LIMIT ?').all(LIMIT+1);
      if(records.length>LIMIT) fail('invalid_schema');
      const ids=new Set(), approvals=new Set();
      for(const r of records) {
        const binding=normalizeBinding({requestId:r.request_id,approvalId:r.approval_id,scope:{
          actorId:r.actor_id,projectId:r.project_id,sessionId:r.session_id,engineId:r.engine_id},
          model:{id:r.model_id,digest:r.model_digest},inputDigest:r.input_digest});
        if(ids.has(r.request_id)||approvals.has(r.approval_id)) fail('invalid_schema');
        ids.add(r.request_id);approvals.add(r.approval_id);publicationReceipt(binding,rowOut(r));
      }
      db.prepare("UPDATE axis_inference_executions SET state='not_dispatched', reason='reopened_before_claim' WHERE state='prepared'").run();
      db.prepare("UPDATE axis_inference_executions SET state='unknown', reason='reopened_after_claim' WHERE state='dispatch_committed'").run();
      db.prepare('UPDATE axis_inference_ledger_meta SET epoch=? WHERE singleton=1').run(epoch);
    }
  },{initial:true});

  function authorized(context, operation, binding, {current=true}={}) {
    const intent=Object.freeze({operation,journalId,binding});
    if(!synchronousTrue(authorize,context,intent)||
        (current&&!synchronousTrue(isCurrent,context,intent))) fail('denied');
  }
  function lookup(binding) {
    const row=db.prepare('SELECT * FROM axis_inference_executions WHERE request_id=?').get(binding.requestId);
    // Deliberately indistinguishable to caller: missing and foreign/mismatched.
    if(row&&!same(row,binding)) fail('binding_unavailable');
    return row;
  }
  function transition(binding,from,to,reason=null,digest=null) {
    const n=db.prepare('UPDATE axis_inference_executions SET state=?, reason=?, output_digest=? WHERE request_id=? AND state=?')
      .run(to,reason,digest,binding.requestId,from).changes;
    if(n!==1) fail('state_conflict');
    return rowOut(lookup(binding));
  }
  function prepare(context,raw) {
    const b=normalizeBinding(raw);
    requireTarget(b);
    return transaction(()=>{
      authorized(context,'prepare-inference',b);
      if(lookup(b)||db.prepare('SELECT 1 FROM axis_inference_executions WHERE approval_id=?').get(b.approvalId))
        fail('binding_unavailable');
      if(db.prepare('SELECT count(*) AS n FROM axis_inference_executions').get().n>=LIMIT) fail('capacity');
      db.prepare('INSERT INTO axis_inference_executions VALUES(?,?,?,?,?,?,?,?,?,\'prepared\',NULL,NULL)')
        .run(b.requestId,b.approvalId,b.scope.actorId,b.scope.projectId,b.scope.sessionId,b.scope.engineId,b.model.id,b.model.digest,b.inputDigest);
      return rowOut(lookup(b));
    });
  }
  function claim(context,raw) {
    const b=normalizeBinding(raw);
    requireTarget(b);
    const permit=Object.freeze(Object.create(null));
    transaction(()=>{
      authorized(context,'commit-inference-dispatch',b);
      const row=lookup(b);
      if(!row||rowOut(row).state!=='prepared') fail('binding_unavailable');
      transition(b,'prepared','dispatch_committed');
    });
    // Never issued before successful commit; never returned by inspect.
    permits.set(permit,{binding:b,consumed:false,dispatchAuthorized:false});
    return permit;
  }
  function consumeDispatchPermit(context,permit) {
    const item=permits.get(permit);
    if(!item||item.consumed) fail('invalid_permit');
    const b=item.binding;
    // Burn before checking; denial or DB failure never permits a later retry.
    item.consumed=true;
    requireTarget(b);
    transaction(()=>{
      authorized(context,'consume-inference-dispatch',b);
      const row=lookup(b);
      if(!row||rowOut(row).state!=='dispatch_committed') fail('binding_unavailable');
    });
    item.dispatchAuthorized=true;
    return b;
  }
  function inspect(context,raw) {
    const b=normalizeBinding(raw);
    return transaction(()=>{
      authorized(context,'inspect-inference',b);
      const row=lookup(b);
      return row?publicationReceipt(b,rowOut(row)):Object.freeze({state:'not_recorded'});
    });
  }
  function cancel(context,raw) {
    const b=normalizeBinding(raw);
    return transaction(()=>{
      authorized(context,'cancel-inference',b);
      const row=lookup(b);
      if(!row) fail('binding_unavailable');
      const out=rowOut(row);
      if(out.state==='prepared') return transition(b,'prepared','not_dispatched','cancelled_before_claim');
      if(out.state==='dispatch_committed') return transition(b,'dispatch_committed','unknown','cancel_requested');
      return out; // terminal states immutable; does not send a stop signal
    });
  }
  function settle(context,permit,raw,content) {
    const item=permits.get(permit);
    const b=item?.binding;
    const result=raw && fields(raw,['state','reason','outputDigest']);
    if(!b||!item.dispatchAuthorized) fail('invalid_permit');
    if(!result||!((result.state==='completed'&&['stop','length'].includes(result.reason)&&valid(result.outputDigest,HEX))||
      (result.state==='unknown'&&result.reason==='adapter_unknown'&&result.outputDigest===null))) fail('invalid_result');
    if(publication?(result.state==='completed'?(!validContent(content)||outputHash(content)!==result.outputDigest):content!==undefined):content!==undefined)
      fail('invalid_result');
    const out=transaction(()=>{
      authorized(context,'settle-inference',b,{current:false});
      const row=lookup(b);
      if(!row) fail('binding_unavailable');
      const old=rowOut(row);
      if(old.state==='unknown') return publicationReceipt(b,old); // late completion cannot resurrect
      if(old.state!=='dispatch_committed') fail('state_conflict');
      // Current scope may have been revoked after send. Don't publish result.
      const current=synchronousTrue(isCurrent,context,Object.freeze({operation:'settle-inference',journalId,binding:b}));
      const receipt=current?transition(b,'dispatch_committed',result.state,result.reason,result.outputDigest):
        transition(b,'dispatch_committed','unknown','adapter_unknown');
      if(publication&&receipt.state==='completed'){
        // Callback is trusted local fixture code using this same SQLite
        // connection; any write failure rolls back receipt and publication.
        if(!synchronousTrue(publication.commit,b,Object.freeze({receipt,content})))fail('invalid_record');
      }
      return publicationReceipt(b,receipt);
    });
    permits.delete(permit);
    return out;
  }
  return Object.freeze({prepare,claim,consumeDispatchPermit,inspect,cancel,settle});
}
