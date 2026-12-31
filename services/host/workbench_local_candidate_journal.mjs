// Candidate-only real local Workbench journal. Fresh private directory only;
// no installed user's DB, no migration, no demo or remote authorization.
// The actual factory owns a branded local candidate runtime and is the sole
// dispatch/publication authority. Synthetic test factory never claims real AI.
import {createHash,createHmac,randomBytes} from 'node:crypto';
import {mkdtempSync,chmodSync,lstatSync,realpathSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {DatabaseSync} from 'node:sqlite';
import {AxisStore} from './store.mjs';
import {WorkbenchStore} from './workbench.mjs';
import {isLocalOllamaCandidateRuntime,isLocalOllamaCandidateResult,snapshotCandidateMessages} from './local_ollama_candidate_runtime.mjs';
import {validOwnedQaText} from './local_ollama_owned_qa_protocol.mjs';

const model='axis-qa-qwen:0.5b', weight='1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32';
const mode='real-local-candidate', mark='axis_workbench_local_candidate_v1', maxTurns=8;
const actor=Object.freeze({id:'host-admin',name:'Host admin',role:'admin'});
const hex=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.exec(v)?.[0]===v;
const id=v=>typeof v==='string'&&/^[a-zA-Z0-9_-]{16,128}$/.exec(v)?.[0]===v;
const hash=s=>createHash('sha256').update(s,'utf8').digest('hex');
const digest=v=>hash(JSON.stringify(v));
const random=()=>randomBytes(32).toString('hex');
const claimedRuntimes=new WeakSet();
const fail=(status,code)=>{throw Object.assign(Error(code),{status,code});};
const assert=(yes,code)=>{if(!yes)throw Error(code);};
function fields(v,keys){
  if(!v||typeof v!=='object'||Object.getPrototypeOf(v)!==Object.prototype)return false;
  const own=Object.getOwnPropertyDescriptors(v);
  return Reflect.ownKeys(own).length===keys.length&&keys.every(k=>Object.hasOwn(own[k]??{},'value'));
}
const scopeKeys=['actorId','projectId','sessionId','modelId','modelDigest','journalId'];

function openJournal({runtime=null,synthetic=false}={}){
  const root=realpathSync(mkdtempSync(join(tmpdir(),'axis-workbench-local-candidate-')));
  chmodSync(root,0o700);
  const original=lstatSync(root), path=join(root,'axis.sqlite'),token=randomBytes(32).toString('base64url');
  const sign=s=>createHmac('sha256',token).update(s,'utf8').digest('hex');
  const runtimeId=sign('axis/runtime-identity/v1');
  let db,core,workbench,sessionId,projectId,journalId,file,scope,closed=false,closing=false,active=null,closingPromise,runtimeUnavailable=false;
  let epoch=random(), plans=new WeakMap();
  function rootOK(){
    try{const r=lstatSync(root);return r.isDirectory()&&!r.isSymbolicLink()&&r.dev===original.dev&&r.ino===original.ino&&
      (r.mode&0o777)===0o700&&r.uid===process.getuid();}catch{return false;}
  }
  function fileOK(){
    try{const f=lstatSync(path);return rootOK()&&f.isFile()&&!f.isSymbolicLink()&&f.dev===file.dev&&f.ino===file.ino&&
      f.nlink===1&&(f.mode&0o777)===0o600&&f.uid===process.getuid();}catch{return false;}
  }
  function current(){
    return !closed&&fileOK()&&db.prepare('PRAGMA user_version').get().user_version===9&&
      db.prepare('SELECT value FROM axis_metadata WHERE key=?').get(mark)?.value===journalId&&
      db.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get()?.value===journalId;
  }
  function tx(fn){
    assert(current(),'candidate_journal_unavailable');db.exec('BEGIN IMMEDIATE');
    try{assert(current(),'candidate_journal_changed');const r=fn();db.exec('COMMIT');return r;}
    catch(e){try{db.exec('ROLLBACK');}catch{}throw e;}
  }
  function authorize(s){
    if(closed||closing||!fields(s,scopeKeys)||!scopeKeys.every(k=>s[k]===scope[k]))fail(403,'candidate_scope_denied');
  }
  function seed(){
    const st=new AxisStore(path,token);
    try{
      chmodSync(path,0o600);file=lstatSync(path);db=st.db;journalId=st.journalId;
      const w=st.workbench.snapshot(null,()=>{}), demoSession=w.selectedSessionId,demoProject=w.sessions[0].projectId;
      projectId=st.workbench.createProject(actor,{requestId:random(),name:'Axis · 本地模型候选'}).projectId;
      sessionId=st.workbench.createSession(actor,projectId,{requestId:random(),title:'本地模型对话'}).sessionId;
      scope=Object.freeze({actorId:actor.id,projectId,sessionId,modelId:model,modelDigest:weight,journalId});
      st.transaction(()=>{
        assert(db.prepare('PRAGMA user_version').get().user_version===2,'candidate_seed_version');
        db.exec(`CREATE TABLE axis_local_candidate_scope(
          singleton INTEGER PRIMARY KEY CHECK(singleton=1), journal_id TEXT NOT NULL,runtime_id TEXT NOT NULL,
          actor TEXT NOT NULL,project_id TEXT NOT NULL REFERENCES workspace_projects(id),session_id TEXT NOT NULL REFERENCES workspace_sessions(session_id),
          model_id TEXT NOT NULL,weight_sha TEXT NOT NULL,source TEXT NOT NULL);
          CREATE TABLE axis_local_candidate_requests(
          seq INTEGER PRIMARY KEY AUTOINCREMENT,request_id TEXT UNIQUE NOT NULL,actor TEXT NOT NULL,
          project_id TEXT NOT NULL REFERENCES workspace_projects(id),session_id TEXT NOT NULL REFERENCES workspace_sessions(session_id),
          model_id TEXT NOT NULL,weight_sha TEXT NOT NULL,input_digest TEXT NOT NULL,context_digest TEXT NOT NULL,
          context_count INTEGER NOT NULL CHECK(context_count IN(1,3,5,7)),epoch TEXT NOT NULL,
          state TEXT NOT NULL CHECK(state IN('burned','completed','unknown')),reason TEXT NOT NULL,
          user_id TEXT UNIQUE NOT NULL REFERENCES workspace_messages(id),assistant_id TEXT UNIQUE REFERENCES workspace_messages(id),
          output_digest TEXT,generated_tokens INTEGER,done_reason TEXT,
          CHECK((state='completed' AND assistant_id IS NOT NULL AND output_digest IS NOT NULL AND generated_tokens BETWEEN 1 AND 128 AND done_reason IN('stop','length')) OR
            (state!='completed' AND assistant_id IS NULL AND output_digest IS NULL AND generated_tokens IS NULL AND done_reason IS NULL)));
          CREATE UNIQUE INDEX axis_candidate_one_active ON axis_local_candidate_requests(state) WHERE state='burned';
          CREATE TRIGGER axis_candidate_terminal_immutable BEFORE UPDATE ON axis_local_candidate_requests WHEN OLD.state!='burned' BEGIN SELECT RAISE(ABORT,'candidate terminal immutable'); END;
          CREATE TRIGGER axis_candidate_binding_immutable BEFORE UPDATE ON axis_local_candidate_requests WHEN
            OLD.request_id!=NEW.request_id OR OLD.seq!=NEW.seq OR OLD.actor!=NEW.actor OR OLD.project_id!=NEW.project_id OR OLD.session_id!=NEW.session_id OR OLD.model_id!=NEW.model_id OR OLD.weight_sha!=NEW.weight_sha OR OLD.input_digest!=NEW.input_digest OR OLD.context_digest!=NEW.context_digest OR OLD.context_count!=NEW.context_count OR OLD.epoch!=NEW.epoch OR OLD.user_id!=NEW.user_id BEGIN SELECT RAISE(ABORT,'candidate binding immutable'); END;
          CREATE TRIGGER axis_candidate_no_delete BEFORE DELETE ON axis_local_candidate_requests BEGIN SELECT RAISE(ABORT,'candidate intent immutable'); END;`);
        // Never repurpose the generated demo identity. Fresh ordinary project/
        // session UUIDs are created, then all seeded demo identities, scripted
        // welcomes, and setup receipts/events are removed before the marker.
        db.prepare('DELETE FROM workspace_messages WHERE session_id IN (?,?)').run(sessionId,demoSession);
        db.prepare('DELETE FROM workspace_sessions WHERE session_id=?').run(demoSession);
        db.prepare('DELETE FROM sessions WHERE id=?').run(demoSession);
        db.prepare('DELETE FROM workspace_projects WHERE id=?').run(demoProject);
        db.exec('DELETE FROM workspace_requests; DELETE FROM events');
        db.prepare('UPDATE workspace_projects SET name=? WHERE id=?').run('Axis · 本地模型候选',projectId);
        db.prepare('UPDATE sessions SET title=? WHERE id=?').run('本地模型对话',sessionId);
        db.prepare('INSERT INTO axis_local_candidate_scope VALUES(1,?,?,?,?,?,?,?,?)').run(journalId,runtimeId,actor.id,projectId,sessionId,model,weight,synthetic?'synthetic_test':'local_ollama');
        db.prepare('INSERT INTO axis_metadata(key,value) VALUES(?,?)').run(mark,journalId);
        db.exec('PRAGMA user_version=9');
      });
    }finally{st.close();}
  }
  function open(){
    assert(fileOK(),'candidate_journal_file');db=new DatabaseSync(path);
    db.exec('PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA busy_timeout=2000;');
    assert(current(),'candidate_journal_marker');
    const r=db.prepare('SELECT * FROM axis_local_candidate_scope WHERE singleton=1').get();
    assert(r?.journal_id===journalId&&r.runtime_id===runtimeId&&r.actor===actor.id&&r.project_id===projectId&&r.session_id===sessionId&&
      r.model_id===model&&r.weight_sha===weight&&r.source===(synthetic?'synthetic_test':'local_ollama'),'candidate_scope');
    assert(db.prepare('SELECT project_id FROM workspace_sessions WHERE session_id=?').get(sessionId)?.project_id===projectId,'candidate_session_scope');
    core={db,clock:Date.now,transaction:tx,event(kind,a,actionId,detail){db.prepare('INSERT INTO events(kind,actor,action_id,at,detail) VALUES(?,?,?,?,?)').run(kind,a,actionId,Date.now(),detail);}};
    workbench=new WorkbenchStore(core,path,9);
    tx(()=>{
      for(const r of db.prepare("SELECT request_id FROM axis_local_candidate_requests WHERE state='burned'").all())markUnknown(r.request_id,'journal_reopened');
      allRows();
    });
  }
  try{seed();open();}catch(e){try{db?.close();}catch{}if(rootOK())rmSync(root,{recursive:true,force:true});throw e;}
  function row(key){return db.prepare('SELECT * FROM axis_local_candidate_requests WHERE request_id=?').get(key);}
  function rows(){return db.prepare('SELECT * FROM axis_local_candidate_requests ORDER BY seq').all();}
  function message(mid){return db.prepare('SELECT * FROM workspace_messages WHERE id=?').get(mid);}
  function eventCount(kind,detail){return db.prepare('SELECT count(*) AS n FROM events WHERE kind=? AND actor=? AND action_id IS NULL AND detail=?').get(kind,actor.id,detail)?.n;}
  function claimDetail(r){return JSON.stringify([r.request_id,r.user_id,r.input_digest,r.context_digest,r.context_count]);}
  function completeDetail(r){return JSON.stringify([r.request_id,r.assistant_id,r.output_digest]);}
  function resultShape(r){return {sessionId,messageId:r.user_id,requestId:r.request_id,replyId:r.assistant_id};}
  function verifyRow(r){
    assert(r.actor===actor.id&&r.project_id===projectId&&r.session_id===sessionId&&r.model_id===model&&r.weight_sha===weight&&
      id(r.request_id)&&hex(r.input_digest)&&hex(r.context_digest)&&hex(r.epoch)&&[1,3,5,7].includes(r.context_count),'candidate_receipt_scope');
    const u=message(r.user_id);
    assert(u?.session_id===sessionId&&u.role==='user'&&u.action_id===null&&digest(u.body)===r.input_digest&&validOwnedQaText(u.body,2048,512),'candidate_user_integrity');
    assert(eventCount('candidate_dispatch_committed',claimDetail(r))===1,'candidate_burn_event_integrity');
    const wr=db.prepare('SELECT * FROM workspace_requests WHERE id=?').get(r.request_id);
    if(r.state==='completed'){
      const a=message(r.assistant_id);
      assert(a?.session_id===sessionId&&a.role==='assistant'&&a.action_id===null&&a.seq>u.seq&&hash(a.body)===r.output_digest&&validOwnedQaText(a.body,8192,2000)&&
       eventCount('candidate_local_reply_completed',completeDetail(r))===1,'candidate_completion_integrity');
      assert(wr?.actor===actor.id&&wr.kind==='message'&&wr.target===sessionId&&wr.digest===r.input_digest&&wr.result===JSON.stringify(resultShape(r)),'candidate_workspace_receipt_integrity');
    }else{
      assert(!wr&&!r.assistant_id&&r.output_digest===null,'candidate_false_completion');
      if(r.state==='unknown')assert(eventCount('candidate_unknown',JSON.stringify([r.request_id,r.reason]))===1,'candidate_unknown_integrity');
      else assert(r.state==='burned','candidate_state');
    }
    return r;
  }
  function contextFrom(previous,body){
    let selected=[{role:'user',content:body}];
    // Keep only the most recent contiguous *complete* pairs. No truncation,
    // invented summaries, skipped recent pair, or unpaired failed turn.
    for(let i=previous.length-1;i>=0&&selected.length<7;i--){
      const r=previous[i];
      if(r.state!=='completed')break;
      const pair=[{role:'user',content:message(r.user_id).body},{role:'assistant',content:message(r.assistant_id).body}];
      const next=[...pair,...selected];
      try{snapshotCandidateMessages(next);selected=next;}catch{break;}
    }
    return snapshotCandidateMessages(selected);
  }
  function allRows(){
    const result=rows();assert(result.length<=maxTurns,'candidate_capacity');
    const actual=db.prepare('SELECT id FROM workspace_messages WHERE session_id=? ORDER BY seq').all(sessionId).map(r=>r.id);
    const expected=[];
    for(let i=0;i<result.length;i++){
      const r=verifyRow(result[i]);assert(i===0||result[i-1].state==='completed','candidate_unpaired_history');
      const context=contextFrom(result.slice(0,i),message(r.user_id).body);
      assert(context.length===r.context_count&&digest(context)===r.context_digest,'candidate_context_integrity');
      expected.push(r.user_id);if(r.state==='completed')expected.push(r.assistant_id);
    }
    assert(JSON.stringify(actual)===JSON.stringify(expected),'candidate_history_integrity');
    return result;
  }
  function receipt(r){
    if(!r)return {state:'not_recorded'};
    const basic={sessionId,messageId:r.user_id,requestId:r.request_id};
    return r.state==='completed'?{state:'committed',result:{...resultShape(r),replayed:true}}:{...basic,state:r.state==='burned'?'pending':'unknown'};
  }
  function stateOf(all){
    const last=all.at(-1);
    if(last?.state==='burned')return {state:'pending',canSend:false,activeRequestId:last.request_id};
    if(last?.state==='unknown'||runtimeUnavailable)return {state:'unknown',canSend:false,activeRequestId:last?.state==='unknown'?last.request_id:null};
    if(all.length>=maxTurns)return {state:'exhausted',canSend:false,activeRequestId:null};
    return {state:last?'completed':'ready',canSend:!closing,activeRequestId:null};
  }
  function checkIntent(params){
    if(!fields(params,['requestId','body'])||!id(params.requestId)||!validOwnedQaText(params.body,2048,512))fail(400,'candidate_invalid_prompt');
  }
  function lookup(s,params){
    authorize(s);if(!fields(params,['requestId','inputDigest'])||!id(params.requestId)||!hex(params.inputDigest))fail(400,'candidate_invalid_recovery');
    return tx(()=>{allRows();const r=row(params.requestId);return r&&r.input_digest!==params.inputDigest?{state:'conflict'}:receipt(r);});
  }
  function prepare(s,params){
    authorize(s);checkIntent(params);
    return tx(()=>{
      const all=allRows(),inputDigest=digest(params.body),prior=row(params.requestId);
      if(prior&&prior.input_digest!==inputDigest)fail(409,'candidate_conflict');
      if(!prior&&!stateOf(all).canSend)fail(409,'candidate_busy_or_unavailable');
      const messages=prior?null:contextFrom(all,params.body);
      const plan=Object.freeze({fresh:!prior,receipt:prior?receipt(prior):null,messages,inputDigest});
      plans.set(plan,{epoch,requestId:params.requestId,body:params.body,contextDigest:messages?digest(messages):null});
      return plan;
    });
  }
  function markUnknown(key,reason){
    const r=row(key);if(!r||r.state!=='burned')return receipt(r);
    assert(db.prepare("UPDATE axis_local_candidate_requests SET state='unknown',reason=? WHERE request_id=? AND state='burned'").run(reason,key).changes===1,'candidate_unknown_update');
    core.event('candidate_unknown',actor.id,null,JSON.stringify([key,reason]));
    return receipt(row(key));
  }
  function finish(key,inputDigest,result,expectedEpoch){
    assert(fields(result,['reply','generatedTokens','doneReason'])&&validOwnedQaText(result.reply,8192,2000)&&
      Number.isSafeInteger(result.generatedTokens)&&result.generatedTokens>=1&&result.generatedTokens<=128&&['stop','length'].includes(result.doneReason),'candidate_unverified_reply');
    return tx(()=>{
      allRows();const r=row(key);assert(r?.state==='burned'&&r.input_digest===inputDigest&&r.epoch===expectedEpoch&&expectedEpoch===epoch,'candidate_terminal_scope');
      workbench.reserveMessageCapacity(sessionId,1);
      const assistantId=workbench.message(sessionId,'assistant',result.reply,Date.now()),outputDigest=hash(result.reply);
      assert(db.prepare("UPDATE axis_local_candidate_requests SET state='completed',reason='verified_reply',assistant_id=?,output_digest=?,generated_tokens=?,done_reason=? WHERE request_id=? AND state='burned'").run(assistantId,outputDigest,result.generatedTokens,result.doneReason,key).changes===1,'candidate_completion_update');
      const completed=row(key);
      core.event('candidate_local_reply_completed',actor.id,null,completeDetail(completed));
      db.prepare('INSERT INTO workspace_requests(id,actor,kind,target,digest,result,created_at) VALUES(?,?,?,?,?,?,?)').run(key,actor.id,'message',sessionId,inputDigest,JSON.stringify(resultShape(completed)),Date.now());
      allRows();return receipt(completed);
    });
  }
  function begin(s,plan){
    authorize(s);const p=plans.get(plan);
    if(!p)fail(403,'candidate_plan_denied');
    let ticket,started;
    try{started=tx(()=>{
      const all=allRows(),prior=row(p.requestId);
      if(prior){
        if(prior.input_digest!==plan.inputDigest)fail(409,'candidate_conflict');
        return {fresh:false,receipt:receipt(prior),messages:null,inputDigest:plan.inputDigest};
      }
      if(p.epoch!==epoch||!plan.fresh||!stateOf(all).canSend)fail(409,'candidate_stale_plan');
      const messages=contextFrom(all,p.body);
      if(digest(messages)!==p.contextDigest||digest(p.body)!==plan.inputDigest)fail(409,'candidate_stale_context');
      // Actual runtime's one opaque ticket is issued before claim. No external
      // call takes place here; on transaction failure the capability is fenced.
      if(runtime){try{ticket=runtime.prepare(messages);}catch{runtimeUnavailable=true;fail(409,'candidate_runtime_unavailable');}}
      workbench.reserveMessageCapacity(sessionId,2);
      const uid=workbench.message(sessionId,'user',p.body,Date.now());
      db.prepare("INSERT INTO axis_local_candidate_requests(request_id,actor,project_id,session_id,model_id,weight_sha,input_digest,context_digest,context_count,epoch,state,reason,user_id) VALUES(?,?,?,?,?,?,?,?,?,?,'burned','dispatch_committed',?)")
        .run(p.requestId,actor.id,projectId,sessionId,model,weight,plan.inputDigest,p.contextDigest,messages.length,epoch,uid);
      core.event('candidate_dispatch_committed',actor.id,null,claimDetail(row(p.requestId)));
      allRows();return {fresh:true,receipt:receipt(row(p.requestId)),messages,inputDigest:plan.inputDigest};
    });}catch(e){if(ticket)runtimeUnavailable=true;throw e;}
    if(!started.fresh||!runtime)return started;
    const dispatchEpoch=epoch;
    // No await or scheduling gap between committed burn and invoking exact
    // branded runtime ticket. Controller cannot submit or settle separately.
    active=(async()=>{
      try{const result=await runtime.runOnce(ticket);if(!isLocalOllamaCandidateResult(runtime,result,started.messages))throw Error('candidate_result_authority');if(!closing&&!closed&&epoch===dispatchEpoch)finish(p.requestId,plan.inputDigest,result,dispatchEpoch);}
      catch{runtimeUnavailable=true;if(!closing&&!closed&&epoch===dispatchEpoch)try{tx(()=>markUnknown(p.requestId,'result_unconfirmed'));}catch{}}
      finally{active=null;}
    })();
    return started;
  }
  function provenance(all){return all.filter(r=>r.state==='completed').map(r=>({messageId:r.assistant_id,requestId:r.request_id,modelId:model,modelDigest:weight,outputDigest:r.output_digest,generatedTokens:r.generated_tokens,doneReason:r.done_reason,source:synthetic?'synthetic_test':'local_ollama'}));}
  function snapshot(s){
    authorize(s);return tx(()=>{
      const all=allRows(),w=workbench.snapshot(sessionId,()=>{throw Error('candidate_actions_unavailable');});
      const events=db.prepare('SELECT seq,kind,action_id AS actionId,actor,at,detail FROM events ORDER BY seq').all();
      return {device:actor,sessions:[{id:sessionId,title:w.sessions[0].title,createdAt:db.prepare('SELECT created_at FROM sessions WHERE id=?').get(sessionId).created_at}],
        actions:[],events,sequence:events.at(-1)?.seq??0,serverTime:Date.now(),
        workbench:{...w,mode:synthetic?'synthetic-test':mode,modelCalls:all.some(r=>r.state!=='completed')?null:all.length,
          localCandidate:{...stateOf(all),modelId:model,modelDigest:weight,projectId,sessionId,provenance:provenance(all)}}};
    });
  }
  function ready(s){return snapshot(s).workbench.localCandidate;}
  function history(s,params){
    authorize(s);if(!fields(params,['beforeSeq','limit'])||!Number.isSafeInteger(params.beforeSeq)||params.beforeSeq<1||!Number.isSafeInteger(params.limit)||params.limit<1||params.limit>50)fail(400,'candidate_invalid_history');
    return tx(()=>{allRows();return workbench.history(sessionId,params.beforeSeq,params.limit);});
  }
  function reopen(){
    if(closed||closing)fail(409,'candidate_closed');
    epoch=random();plans=new WeakMap();
    db.close();open();
    return snapshot(scope);
  }
  async function whenIdle(){if(active)await active;}
  function close(){
    if(closingPromise)return closingPromise;
    closing=true;epoch=random();plans=new WeakMap();
    closingPromise=(async()=>{
      try{
        try{tx(()=>{for(const r of rows())if(r.state==='burned')markUnknown(r.request_id,'candidate_closed');});}
        finally{try{if(runtime)await runtime.close();}finally{if(active)await active;}}
      }finally{closed=true;db.close();}
    })();
    return closingPromise;
  }
  async function cleanup(){await close();if(rootOK())rmSync(root,{recursive:true,force:true});}
  const common={scope,modelId:model,modelDigest:weight,token,sign,journalId,runtimeId,projectId,sessionId,databasePath:path,ready,prepare,begin,lookup,snapshot,history,reopen,whenIdle,close,cleanup};
  if(synthetic)return Object.freeze({...common,finish(s,params){authorize(s);if(!fields(params,['requestId','inputDigest','reply','generatedTokens','doneReason']))fail(400,'candidate_synthetic_input');
      const {requestId,inputDigest,...result}=params;return finish(requestId,inputDigest,result,epoch);},
    unknown(s,params){authorize(s);if(!fields(params,['requestId','inputDigest'])||!id(params.requestId)||!hex(params.inputDigest))fail(400,'candidate_synthetic_input');
      return tx(()=>{const r=row(params.requestId);if(!r||r.input_digest!==params.inputDigest)fail(409,'candidate_conflict');return markUnknown(params.requestId,'synthetic_unknown');});}});
  return Object.freeze(common);
}
export function createWorkbenchLocalCandidateJournal({runtime}={}){
  if(!isLocalOllamaCandidateRuntime(runtime)||claimedRuntimes.has(runtime))fail(403,'candidate_runtime_authority');
  const proof=runtime.inspect();
  if(proof.mode!=='local-workbench-candidate'||proof.model!==model||proof.weightSha256!==weight||proof.productionAllowed!==false||
    proof.localOnlyFlagObserved!==true||proof.ownedLoopbackObserved!==true||proof.importedBlobVerified!==true||
    proof.maxTurns!==maxTurns||proof.maxMessages!==7||proof.maxContextUnits!==2048||proof.maxContextBytes!==4096)fail(403,'candidate_runtime_identity');
  const journal=openJournal({runtime});claimedRuntimes.add(runtime);return journal;
}
export function createSyntheticWorkbenchLocalCandidateJournalForTest(){return openJournal({synthetic:true});}
