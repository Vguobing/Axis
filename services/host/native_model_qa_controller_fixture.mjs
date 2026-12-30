// Explicit disposable controller composition only. No default managed host,
// production migration, actual native app launch or real model execution.
// Private sidecar SQLite is a fixture journal, never the actual host DB;
// exact scope is independently checked against the real open managed host.
import {DatabaseSync} from 'node:sqlite';
import {mkdtempSync,chmodSync,rmSync,lstatSync,realpathSync,readdirSync} from 'node:fs';
import {join,basename,dirname} from 'node:path';
import {tmpdir} from 'node:os';
import {createHash} from 'node:crypto';
import {types} from 'node:util';
import {Fault} from './store.mjs';
import {nativeModelQAContextCurrent} from './native_model_qa_admin.mjs';
import {createNativeModelLaunchManifest} from './native_model_launch_manifest.mjs';
import {createNativeModelSupervisor} from './native_model_supervisor.mjs';
import {MODEL_LIGHT,MODEL_BYTES} from '../../scripts/native-local-model-qa-protocol.mjs';
const source='disposable_native_qa_controller',fixedInput=createHash('sha256').update('Return only the integer: 17 + 25 = ?').digest('hex');
const deny=()=>{throw new Fault(403,'native_model_qa_denied','Verified exact approved native QA fixture required');};
const exact=(v,ks)=>v&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&Reflect.ownKeys(v).length===ks.length&&ks.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(v,k)??{},'value'));
function syncTrue(fn,...args){try{const r=fn(...args);if(types.isPromise(r))Promise.prototype.then.call(r,undefined,()=>{});return r===true;}catch{return false;}}
function binding(identity,p){return Object.freeze({journalId:identity.journalId,runtimeId:identity.runtimeId,instanceId:identity.instanceId,
  actorId:p.actorId,projectId:p.projectId,sessionId:p.sessionId,requestId:p.requestId,approvalId:p.approvalId,
  engineId:'llama-cpp-local',modelId:'qwen2.5-coder:0.5b-instruct-q4_k_m',modelDigest:MODEL_LIGHT,modelBytes:MODEL_BYTES,inputDigest:fixedInput,manifestDigest:p.manifestDigest});}
function out(r){return Object.freeze({source,technical:r?.state??'not_recorded',quality:r?.quality??'not_evaluated',reason:r?.reason??null,
  generated:r?.generated??null,eog:r?.eog==null?null:!!r.eog,utf8:r?.utf8==null?null:!!r.utf8,answerClass:r?.answer_class??null,published:false});}
export function createDisposableNativeModelQAController(options){
  if(!exact(options,['fixtureOnly','installation','approved','runtimeDir'])||options.fixtureOnly!==true||typeof options.approved!=='function')deny();
  // A reviewed fixture controller cannot be pointed at a real runtime even
  // by accidental in-process injection. Bind a freshly created empty private
  // temp directory before managed startup, never accept a path over HTTP.
  let runtimeRoot,runtimeStat;
  try{
    runtimeRoot=realpathSync.native(options.runtimeDir);runtimeStat=lstatSync(runtimeRoot);
    if(!/^axis-native-qa-http-fixture-[A-Za-z0-9]{6}$/.test(basename(runtimeRoot))||
       dirname(runtimeRoot)!==realpathSync.native(tmpdir())||!runtimeStat.isDirectory()||
       runtimeStat.uid!==process.getuid()||(runtimeStat.mode&0o777)!==0o700||readdirSync(runtimeRoot).length!==0)deny();
  }catch{deny();}
  function disposableHost(store){
    try{
      const s=lstatSync(runtimeRoot),file=store.db.prepare('PRAGMA database_list').all().find(r=>r.name==='main')?.file;
      return s.isDirectory()&&s.uid===process.getuid()&&(s.mode&0o777)===0o700&&s.dev===runtimeStat.dev&&s.ino===runtimeStat.ino&&
        realpathSync.native(runtimeRoot)===runtimeRoot&&realpathSync.native(file)===join(runtimeRoot,'axis.sqlite');
    }catch{return false;}
  }
  // Capability is only advertised for an explicitly configured, verified
  // signed disposable stub/QA installation. Reverification precedes ticket.
  createNativeModelLaunchManifest(options.installation).verify();
  const dir=mkdtempSync(join(tmpdir(),'axis-native-qa-controller-fixture-'));chmodSync(dir,0o700);
  const path=join(dir,'qa.sqlite'),db=new DatabaseSync(path);chmodSync(path,0o600);
  let closed=false,closePromise=null,active=null,hostScope=null;
  db.exec(`PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON;
    CREATE TABLE requests(request_id TEXT PRIMARY KEY,approval_id TEXT UNIQUE NOT NULL,binding TEXT NOT NULL,nonce TEXT UNIQUE,
      state TEXT NOT NULL CHECK(state IN('prepared','starting','dispatch_committed','not_dispatched','unknown','completed')),
      ticket_used INTEGER NOT NULL DEFAULT 0 CHECK(ticket_used IN(0,1)),quality TEXT NOT NULL DEFAULT 'not_evaluated', reason TEXT,
      generated INTEGER,eog INTEGER,utf8 INTEGER,answer_class TEXT);
    CREATE TABLE audit(seq INTEGER PRIMARY KEY AUTOINCREMENT,request_id TEXT NOT NULL REFERENCES requests(request_id),event TEXT NOT NULL);`);
  function tx(fn){db.exec('BEGIN IMMEDIATE');try{const v=fn();db.exec('COMMIT');return v;}catch(e){try{db.exec('ROLLBACK');}catch{}throw e;}}
  function row(b){
    const r=db.prepare('SELECT * FROM requests WHERE request_id=?').get(b.requestId);
    if(r&&r.binding!==JSON.stringify(b))deny();return r;
  }
  function event(b,e){db.prepare('INSERT INTO audit(request_id,event) VALUES(?,?)').run(b.requestId,e);}
  function transition(b,from,to,reason){
    if(db.prepare('UPDATE requests SET state=?,reason=? WHERE request_id=? AND state=?').run(to,reason,b.requestId,from).changes!==1)deny();
    event(b,reason);return out(row(b));
  }
  // Supervisor re-normalizes exact binding into its own frozen object.
  function sameContext(c,b){return c&&JSON.stringify(c.b)===JSON.stringify(b)&&!closed&&c.live()&&syncTrue(options.approved,b);}
  const journal={
    authorize(c,b){return sameContext(c,b)&&row(b)?.state==='starting';},
    commitClaim(c,b,nonce,manifest){
      if(!sameContext(c,b)||manifest!==b.manifestDigest)deny();
      return tx(()=>{
        if(row(b)?.state!=='starting')deny();
        if(db.prepare("UPDATE requests SET state='dispatch_committed',nonce=?,reason='claimed' WHERE request_id=? AND state='starting'").run(nonce,b.requestId).changes!==1)deny();
        event(b,'claimed');return Object.freeze({requestId:b.requestId,nonce});
      });
    },
    isCurrent(c,claim,b){const r=row(b);return sameContext(c,b)&&claim.requestId===b.requestId&&claim.nonce===r?.nonce&&r.state==='dispatch_committed';},
    settle(c,claim,b,e){
      if(!sameContext(c,b))return false;
      return tx(()=>{
        const r=row(b);if(r?.state!=='dispatch_committed'||r.nonce!==claim.nonce||!r.ticket_used||claim.requestId!==b.requestId)return false;
        if(e.technical!=='completed'||!['pass','fail'].includes(e.quality)||e.published!==false)return false;
        db.prepare("UPDATE requests SET state='completed',quality=?,reason=?,generated=?,eog=?,utf8=?,answer_class=? WHERE request_id=? AND state='dispatch_committed'")
          .run(e.quality,e.quality==='pass'?'exact_answer':'quality_failed',e.generated,+e.eog,+e.utf8,e.answerClass,b.requestId);
        event(b,'completed');return true;
      });
    },
    abort(c,claim,b,reason){
      return tx(()=>{const r=row(b);if(!r||r.nonce!==claim.nonce||claim.requestId!==b.requestId)return false;
        if(r.state==='unknown')return true;
        if(r.state!=='dispatch_committed')return false;
        transition(b,'dispatch_committed','unknown',reason);return true;});
    }
  };
  let supervisor;
  try{supervisor=createNativeModelSupervisor({enabled:true,installation:options.installation,journal});}
  catch(e){db.close();rmSync(dir,{recursive:true,force:true});throw e;}
  function live(c){return !closed&&c.isHostCurrent()&&disposableHost(c.store)&&nativeModelQAContextCurrent(c.token,c.identity,c.store,c.params);}
  function context(c,b){return Object.freeze({b,live:()=>live(c)});}
  async function cancelActive(b,reason){
    const r=row(b);
    if(r?.state==='prepared'||r?.state==='starting'){
      tx(()=>transition(b,r.state,'not_dispatched',reason));
      if(active?.b.requestId===b.requestId)await supervisor.close(); // no retry after in-flight setup interruption
    }else if(r?.state==='dispatch_committed'&&active?.b.requestId===b.requestId){
      await active.handle?.cancel();
      if(row(b)?.state==='dispatch_committed')tx(()=>transition(b,'dispatch_committed','unknown',reason));
    }
    return out(row(b));
  }
  async function dispatch(c){
    if(!live(c)||!c.isRequestCurrent())deny();const b=binding(c.identity,c.params);
    if(b.manifestDigest!==options.installation.manifestDigest)deny();
    const host=[b.runtimeId,b.instanceId,b.journalId].join(':');
    if(hostScope!==null&&hostScope!==host)deny();
    const wrap=(receipt,ticket)=>Object.freeze({version:1,scope:Object.freeze({runtimeId:b.runtimeId,instanceId:b.instanceId,port:c.identity.port,journalId:b.journalId}),receipt,...(ticket?{ticket}:{})});
    if(c.action==='status')return wrap(out(row(b)));
    if(c.action==='prepare'){
      if(!syncTrue(options.approved,b))deny();
      const receipt=tx(()=>{
        if(row(b)||db.prepare('SELECT 1 FROM requests WHERE approval_id=?').get(b.approvalId))deny();
        db.prepare("INSERT INTO requests(request_id,approval_id,binding,state,reason) VALUES(?,?,?,'prepared','approved_fixture')").run(b.requestId,b.approvalId,JSON.stringify(b));
        event(b,'prepared');return out(row(b));
      });hostScope=host;return wrap(receipt);
    }
    if(hostScope!==host||!row(b))deny();
    if(c.action==='cancel')return wrap(await cancelActive(b,'cancel_requested'));
    if(!syncTrue(options.approved,b))deny();
    if(c.action==='start'){
      if(active||row(b)?.state!=='prepared')deny();
      tx(()=>transition(b,'prepared','starting','start_requested'));
      let done;const a={b,handle:null,done:new Promise(r=>{done=r;})};active=a;
      try{
        a.handle=await supervisor.start(context(c,b),b);
        if(!live(c)||!c.isRequestCurrent()||active!==a){await a.handle.cancel();deny();}
        a.handle.result.finally(()=>{if(active===a)active=null;});
        return wrap(out(row(b)));
      }catch{
        if(row(b)?.state==='starting')tx(()=>transition(b,'starting','not_dispatched','start_unconfirmed_before_claim'));
        else if(row(b)?.state==='dispatch_committed')tx(()=>transition(b,'dispatch_committed','unknown','start_unconfirmed'));
        if(active===a)active=null;
        throw new Fault(409,'native_model_qa_start_unknown','Native QA start not confirmed; inspect the original request');
      }finally{done();}
    }
    if(c.action==='ticket'){
      const r=row(b),a=active;if(!a?.handle||a.b.requestId!==b.requestId||r?.state!=='dispatch_committed'||r.ticket_used)deny();
      // Consume durable ticket bit before returning a one-use native ticket.
      tx(()=>{if(db.prepare('UPDATE requests SET ticket_used=1 WHERE request_id=? AND ticket_used=0 AND state=\'dispatch_committed\'').run(b.requestId).changes!==1)deny();event(b,'ticket_consumed');});
      try{return wrap(out(row(b)),a.handle.takeTicket());}
      catch{await a.handle.cancel();throw new Fault(409,'native_model_qa_ticket_unknown','Native launch ticket unavailable; inspect original request');}
    }
    deny();
  }
  function interrupt(c){
    if(closed||!['prepare','start','ticket'].includes(c.action))return;
    try{const b=binding(c.identity,c.params);if(row(b))void cancelActive(b,'response_interrupted').catch(()=>{});}catch{}
  }
  function close(){
    if(closePromise)return closePromise;closed=true;
    const pending=active?.done;
    closePromise=(async()=>{
      try{await supervisor.close();if(pending)await pending;tx(()=>{
        for(const r of db.prepare("SELECT * FROM requests WHERE state IN('prepared','starting','dispatch_committed')").all()){
          const b=JSON.parse(r.binding);transition(b,r.state,r.state==='dispatch_committed'?'unknown':'not_dispatched','host_closed');
        }
      });}finally{db.close();rmSync(dir,{recursive:true,force:true});}
    })();return closePromise;
  }
  return Object.freeze({get supportsStatus(){return !closed;},supportsHost:store=>!closed&&disposableHost(store),dispatch,interrupt,close});
}
