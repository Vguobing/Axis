// Disposable native receipt adapter contract. Not a launcher, model runner,
// production ledger, or workspace publisher. Only fixed synthetic evidence
// supplied by this fixture's in-process owner/opaque dispatch capability.
import {DatabaseSync} from 'node:sqlite';
import {createHash,randomBytes} from 'node:crypto';
import {mkdtempSync,chmodSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {createContainerModelProtocol} from '../../scripts/native-offline-container-receipt.mjs';
import {MODEL_LIGHT,MODEL_BYTES} from '../../scripts/native-local-model-qa-protocol.mjs';

const source='synthetic_native_receipt_fixture',actorId='fixture-native-owner',
  engineId='llama-cpp-local',modelId='qwen2.5-coder:0.5b-instruct-q4_k_m';
const inputDigest=createHash('sha256').update('Return only the integer: 17 + 25 = ?','utf8').digest('hex');
const id=()=>randomBytes(32).toString('hex');
const hex=x=>typeof x==='string'&&/^[0-9a-f]{64}$/.test(x);
const deny=code=>{throw Object.assign(Error(code),{code});};
const keys=(o,names)=>!!o&&[Object.prototype,null].includes(Object.getPrototypeOf(o))&&
  Reflect.ownKeys(o).length===names.length&&names.every(n=>Object.hasOwn(Object.getOwnPropertyDescriptor(o,n)??{},'value'));
const zeroExtra=counts=>Array.isArray(counts)&&counts.length===5&&counts.every(x=>x===1);
const unknown=(reason='adapter_unknown')=>Object.freeze({source,technical:'unknown',quality:'not_evaluated',reason,published:false});
function same(a,b){
  return keys(b,['journalId','actorId','projectId','sessionId','engineId','modelId','modelDigest','modelBytes','inputDigest','requestId','approvalId'])&&
    Object.keys(a).every(k=>a[k]===b[k]);
}
function out(r){
  if(!r)return Object.freeze({source,technical:'not_recorded',quality:'not_evaluated',published:false});
  return Object.freeze({source,technical:r.technical,quality:r.quality,reason:r.reason,
    generated:r.generated,eog:r.eog===null?null:!!r.eog,utf8:r.utf8===null?null:!!r.utf8,answerClass:r.answer_class,published:false});
}

export function createNativeInferenceReceiptFixture(options){
  if(!keys(options,['fixtureOnly'])||options.fixtureOnly!==true)deny('fixture_only');
  const dir=mkdtempSync(join(tmpdir(),'axis-native-inference-receipt-fixture-'));
  chmodSync(dir,0o700);
  const path=join(dir,'receipt.sqlite'),journalId=id(),projectId=id(),sessionId=id();
  const owner=Object.freeze(Object.create(null));
  const scope=Object.freeze({journalId,actorId,projectId,sessionId,engineId,modelId,modelDigest:MODEL_LIGHT,modelBytes:MODEL_BYTES,inputDigest});
  let db=null,closed=false,epoch=0;
  function open(){
    db=new DatabaseSync(path);
    db.exec('PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON; PRAGMA busy_timeout=2000;');
  }
  function tx(fn){
    db.exec('BEGIN IMMEDIATE');
    try{
      if(db.prepare('PRAGMA user_version').get().user_version!==5||
        db.prepare('SELECT journal_id FROM fixture_meta WHERE singleton=1').get()?.journal_id!==journalId)deny('fixture_journal');
      const x=fn();db.exec('COMMIT');return x;
    }catch(e){try{db.exec('ROLLBACK');}catch{}throw e;}
  }
  try{
    open();chmodSync(path,0o600);
    db.exec(`BEGIN IMMEDIATE; CREATE TABLE fixture_meta(singleton INTEGER PRIMARY KEY CHECK(singleton=1),journal_id TEXT NOT NULL);
      CREATE TABLE fixture_receipts(
        request_id TEXT PRIMARY KEY, approval_id TEXT NOT NULL UNIQUE, binding TEXT NOT NULL,
        decision TEXT NOT NULL CHECK(decision IN('approve','reject')), revoked INTEGER NOT NULL DEFAULT 0 CHECK(revoked IN(0,1)),
        nonce TEXT UNIQUE, technical TEXT NOT NULL CHECK(technical IN('prepared','dispatch_committed','completed','not_dispatched','unknown')),
        quality TEXT NOT NULL CHECK(quality IN('not_evaluated','pass','fail')), reason TEXT NOT NULL,
        generated INTEGER, eog INTEGER, utf8 INTEGER, answer_class TEXT,
        CHECK((technical='completed' AND quality IN('pass','fail') AND generated BETWEEN 1 AND 32 AND eog IN(0,1) AND utf8 IN(0,1) AND answer_class IS NOT NULL)
          OR (technical!='completed' AND quality='not_evaluated' AND generated IS NULL AND eog IS NULL AND utf8 IS NULL AND answer_class IS NULL))
      );
      CREATE TABLE fixture_events(seq INTEGER PRIMARY KEY AUTOINCREMENT,request_id TEXT NOT NULL REFERENCES fixture_receipts(request_id),event TEXT NOT NULL);
      PRAGMA user_version=5;`);
    db.prepare('INSERT INTO fixture_meta VALUES(1,?)').run(journalId);db.exec('COMMIT');
  }catch(e){try{db?.close();}finally{rmSync(dir,{recursive:true,force:true});}throw e;}
  const ownerOnly=c=>{if(c!==owner||closed)deny('fixture_authority');};
  function binding(){return Object.freeze({...scope,requestId:id(),approvalId:id()});}
  function exact(b){
    if(!keys(b,[...Object.keys(scope),'requestId','approvalId']))deny('fixture_scope');
    const requestId=Object.getOwnPropertyDescriptor(b,'requestId').value,approvalId=Object.getOwnPropertyDescriptor(b,'approvalId').value;
    if(!hex(requestId)||!hex(approvalId)||!same({...scope,requestId,approvalId},b))deny('fixture_scope');
    return {...scope,requestId,approvalId};
  }
  function row(b){
    const r=db.prepare('SELECT * FROM fixture_receipts WHERE request_id=?').get(b.requestId);
    if(r&&r.binding!==JSON.stringify(exact(b)))deny('fixture_scope');
    return r;
  }
  function event(b,name){db.prepare('INSERT INTO fixture_events(request_id,event) VALUES(?,?)').run(b.requestId,name);}
  function decide(c,raw,choice){
    ownerOnly(c);const b=exact(raw);
    if(!['approve','reject'].includes(choice))deny('fixture_choice');
    return tx(()=>{
      if(row(b)||db.prepare('SELECT 1 FROM fixture_receipts WHERE approval_id=?').get(b.approvalId))deny('fixture_duplicate');
      const state=choice==='approve'?'prepared':'not_dispatched';
      db.prepare('INSERT INTO fixture_receipts VALUES(?,?,?,?,0,NULL,?,?,?,NULL,NULL,NULL,NULL)')
        .run(b.requestId,b.approvalId,JSON.stringify(b),choice,state,'not_evaluated',choice==='approve'?'approved':'rejected');
      event(b,choice);return out(row(b));
    });
  }
  function inspect(c,raw){ownerOnly(c);const b=exact(raw);return tx(()=>out(row(b)));}
  function transition(b,from,to,reason){
    if(db.prepare('UPDATE fixture_receipts SET technical=?,reason=? WHERE request_id=? AND technical=?').run(to,reason,b.requestId,from).changes!==1)deny('fixture_state');
    event(b,reason);return out(row(b));
  }
  function cancel(c,raw){
    ownerOnly(c);const b=exact(raw);
    return tx(()=>{
      const r=row(b);if(!r)deny('fixture_missing');
      if(r.technical==='prepared')return transition(b,'prepared','not_dispatched','cancelled_before_claim');
      if(r.technical==='dispatch_committed')return transition(b,'dispatch_committed','unknown','cancel_requested');
      return out(r);
    });
  }
  function revoke(c,raw){
    ownerOnly(c);const b=exact(raw);
    return tx(()=>{
      const r=row(b);if(!r||r.decision!=='approve')deny('fixture_missing');
      db.prepare('UPDATE fixture_receipts SET revoked=1 WHERE request_id=?').run(b.requestId);
      if(r.technical==='prepared')return transition(b,'prepared','not_dispatched','revoked_before_claim');
      if(r.technical==='dispatch_committed')return transition(b,'dispatch_committed','unknown','revoked_after_claim');
      return out(r);
    });
  }
  function claim(c,raw){
    ownerOnly(c);const b=exact(raw),nonce=id(),issuedEpoch=epoch;
    tx(()=>{
      const r=row(b);
      if(!r||r.decision!=='approve'||r.revoked||r.technical!=='prepared')deny('fixture_claim_denied');
      if(db.prepare("UPDATE fixture_receipts SET technical='dispatch_committed',reason='claimed',nonce=? WHERE request_id=? AND technical='prepared'").run(nonce,b.requestId).changes!==1)deny('fixture_state');
      event(b,'claimed');
    });
    // Only after successful durable commit. Never reconstruct a handle.
    const protocol=createContainerModelProtocol(nonce,MODEL_LIGHT);
    let burned=false;
    function current(){
      if(closed||issuedEpoch!==epoch||burned)deny('fixture_stale');
      return tx(()=>{
        const r=row(b);if(!r||r.nonce!==nonce||r.revoked||r.technical!=='dispatch_committed')deny('fixture_stale');return true;
      });
    }
    function accept(line,counts){
      current();
      // Caller is the trusted in-process synthetic receiver, not an HTTP API.
      // A malformed/ambiguous observation permanently burns the capability.
      try{
        if(!zeroExtra(counts))deny('fixture_traffic');
        const a=protocol.accept(line);
        if(a.kind==='probe')return protocol.grant(counts);
        if(a.kind==='selected')return protocol.ready(counts);
        if(a.kind==='run')return protocol.runGrant(counts);
        if(a.kind==='fail')throw Error('fixture_helper_failed');
        if(!['result','diagnostic'].includes(a.kind))deny('fixture_unsupported');
        // No caller-provided output text; even success is solely the fixed
        // public test answer. Do not synthesize a workspace assistant message.
        burned=true;
        const pass=a.kind==='result'&&a.exact===true;
        if(pass&&a.generated>=32)deny('fixture_impossible_eog');
        const metadata=pass?{generated:a.generated,eog:true,utf8:true,answerClass:'exact42'}:a;
        const receipt=tx(()=>{
          const r=row(b);if(!r||r.nonce!==nonce||r.revoked||r.technical!=='dispatch_committed')deny('fixture_stale');
          if(db.prepare("UPDATE fixture_receipts SET technical='completed',quality=?,reason=?,generated=?,eog=?,utf8=?,answer_class=? WHERE request_id=? AND technical='dispatch_committed'")
            .run(pass?'pass':'fail',pass?'exact_answer':'quality_failed',metadata.generated,+metadata.eog,+metadata.utf8,metadata.answerClass,b.requestId).changes!==1)deny('fixture_state');
          event(b,'completed');return out(row(b));
        });
        return receipt;
      }catch{
        burned=true;
        try{return tx(()=>{
          const r=row(b);
          if(r?.technical==='unknown')return out(r);
          if(r?.technical==='dispatch_committed')return transition(b,'dispatch_committed','unknown','adapter_unknown');
          deny('fixture_stale');
        });}catch{return Object.freeze({...unknown('receipt_unconfirmed'),receiptConfirmed:false});}
      }
    }
    return Object.freeze({nonce,accept});
  }
  function reopen(c){
    ownerOnly(c);epoch++;db.close();open();
    tx(()=>{
      for(const r of db.prepare("SELECT * FROM fixture_receipts WHERE technical IN('prepared','dispatch_committed')").all()){
        const b=exact(JSON.parse(r.binding));
        transition(b,r.technical,r.technical==='prepared'?'not_dispatched':'unknown',
          r.technical==='prepared'?'reopened_before_claim':'reopened_after_claim');
      }
    });
  }
  function events(c,raw){
    ownerOnly(c);const b=exact(raw);return tx(()=>{
      if(!row(b))deny('fixture_missing');
      return db.prepare('SELECT event FROM fixture_events WHERE request_id=? ORDER BY seq').all(b.requestId).map(r=>r.event);
    });
  }
  function failFinalEvent(c){
    ownerOnly(c);
    // Fixed test-only failure after metadata UPDATE but before COMMIT.
    db.exec("CREATE TEMP TRIGGER fail_fixture_completion BEFORE INSERT ON fixture_events WHEN new.event='completed' BEGIN SELECT RAISE(ABORT,'synthetic'); END");
  }
  function close(){if(closed)return;closed=true;try{db.close();}finally{rmSync(dir,{recursive:true,force:true});}}
  return Object.freeze({owner,scope,source,binding,decide,inspect,claim,cancel,revoke,reopen,events,failFinalEvent,close});
}
