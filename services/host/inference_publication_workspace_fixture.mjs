// Disposable real AxisStore/workbench journal integration only. No existing
// path parameter, host route, runtime/session migration, model or device.
// Creates its own private v2 journal and one synthetic project/session; only
// that journal receives the opt-in v4 downgrade barrier. Ordinary and older
// hosts reject v4. No demo marker/actor can authorize inference. A separate
// in-fixture explicit decision binds one request+approval+scope+digests.
// The fake protocol adapter still only dials a literal high-port loopback
// fixture. Workspace assistant body, event, link and ledger completion share
// a single SQLite transaction. The source is synthetic_fixture, not AI.
import {mkdtempSync,rmSync,chmodSync,writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomBytes,createHash} from 'node:crypto';
import {AxisStore} from './store.mjs';
import {createInferenceFixtureRunner,digestFixtureInferenceInput} from './inference_fixture_runner.mjs';

const ENGINE='ollama-local', MODEL='qwen2.5-coder:7b', ACTOR='fixture-inference-owner';
const HEX=/^[a-f0-9]{64}$/, ID=/^[A-Za-z0-9_-]{1,128}$/;
const valid=(v,re)=>typeof v==='string'&&re.exec(v)?.[0]===v;
const validTime=v=>Number.isSafeInteger(v)&&v>0;
const hash=v=>createHash('sha256').update(v,'utf8').digest('hex');
const rand=()=>randomBytes(32).toString('hex');
const fail=code=>{throw Object.assign(new Error(code),{code});};
function fields(v,keys){
  try{
    if(!v||typeof v!=='object'||![Object.prototype,null].includes(Object.getPrototypeOf(v)))return null;
    const d=Object.getOwnPropertyDescriptors(v);
    if(Reflect.ownKeys(d).length!==keys.length||keys.some(k=>!Object.hasOwn(d,k)||!Object.hasOwn(d[k],'value')))return null;
    return Object.fromEntries(keys.map(k=>[k,d[k].value]));
  }catch{return null;}
}
function same(row,b){
  return row?.approval_id===b.approvalId&&row.request_id===b.requestId&&row.actor_id===b.scope.actorId&&
    row.project_id===b.scope.projectId&&row.session_id===b.scope.sessionId&&row.engine_id===b.scope.engineId&&
    row.model_id===b.model.id&&row.model_digest===b.model.digest&&row.input_digest===b.inputDigest;
}

export function createInferencePublicationWorkspaceFixture(options){
  const o=fields(options,['fixtureOnly','origin','modelDigest','timeoutMs','clockMode'])??
    fields(options,['fixtureOnly','origin','modelDigest','timeoutMs']);
  if(!o||o.fixtureOnly!==true||!valid(o.modelDigest,HEX)||
      typeof o.origin!=='string'||!/^http:\/\/127\.0\.0\.1:[1-9][0-9]{4}$/.test(o.origin)||
      Number(o.origin.split(':').at(-1))<32768||Number(o.origin.split(':').at(-1))>65535||
      !Number.isSafeInteger(o.timeoutMs)||o.timeoutMs<100||o.timeoutMs>5000||
      (Object.hasOwn(o,'clockMode')&&o.clockMode!=='stepping'))fail('invalid_fixture_configuration');
  const dir=mkdtempSync(join(tmpdir(),'axis-publication-workspace-fixture-'));
  const path=join(dir,'axis.sqlite'), adminToken=randomBytes(32).toString('base64url');
  const owner=Object.freeze(Object.create(null));
  let store=null,runner=null,projectId,sessionId,journalId,closed=false,lastDiagnostic=null;
  let syntheticMs=Date.now();
  const clockOptions=o.clockMode==='stepping'?{clock:()=>++syntheticMs}:{};
  function ownerOnly(context){if(context!==owner||closed)fail('fixture_authority_required');}
  function exact(raw){
    const b=fields(raw,['requestId','approvalId','scope','model','inputDigest']);
    const scope=b&&fields(b.scope,['actorId','projectId','sessionId','engineId']);
    const model=b&&fields(b.model,['id','digest']);
    if(!b||!scope||!model||!valid(b.requestId,ID)||!valid(b.approvalId,ID)||!valid(b.inputDigest,HEX)||
      scope.actorId!==ACTOR||scope.projectId!==projectId||scope.sessionId!==sessionId||scope.engineId!==ENGINE||
      model.id!==MODEL||model.digest!==o.modelDigest)fail('fixture_scope_denied');
    return Object.freeze({...b,scope:Object.freeze(scope),model:Object.freeze(model)});
  }
  function rebuild(){
    const actual=store;const {db}=actual;
    function approval(binding){
      const row=db.prepare('SELECT * FROM axis_fixture_inference_approvals WHERE approval_id=?').get(binding.approvalId);
      return same(row,binding)?row:null;
    }
    function scopeCurrent(binding){
      try{
        const b=exact(binding);
        return actual.journalId===journalId&&
          db.prepare('SELECT project_id FROM workspace_sessions WHERE session_id=?').get(b.scope.sessionId)?.project_id===b.scope.projectId;
      }catch{return false;}
    }
    function authorize(context,intent){
      if(context!==owner||closed||store!==actual||intent.journalId!==journalId||!scopeCurrent(intent.binding))return false;
      const row=approval(intent.binding);
      // Inspect exact rejected intent as not_recorded, but never dispatch it.
      return !!row&&(intent.operation==='inspect-inference'||row.choice==='approve');
    }
    function isCurrent(context,intent){
      if(!authorize(context,intent))return false;
      return approval(intent.binding)?.revoked===0;
    }
    function detail(binding,messageId,outputDigest){
      return JSON.stringify([binding.requestId,binding.approvalId,messageId,outputDigest]);
    }
    const publication={
      commit(binding,{receipt,content}){
        lastDiagnostic={phase:'commit_precondition'};
        try{
          if(!db.isTransaction||store!==actual||closed||!scopeCurrent(binding)||
            approval(binding)?.choice!=='approve'||approval(binding)?.revoked!==0||hash(content)!==receipt.outputDigest)return false;
          // Reuses the real WorkbenchStore message/touch/capacity and AxisStore
          // event methods inside the ledger-owned BEGIN IMMEDIATE (no nesting).
          lastDiagnostic={phase:'capacity'};
          actual.workbench.reserveMessageCapacity(binding.scope.sessionId,1);
          const at=actual.clock();
          lastDiagnostic={phase:'message'};
          const messageId=actual.workbench.message(binding.scope.sessionId,'assistant',content,at);
          const messageSeq=db.prepare('SELECT seq FROM workspace_messages WHERE id=?').get(messageId)?.seq;
          lastDiagnostic={phase:'event'};
          actual.event('fixture_inference_completed',binding.scope.actorId,null,detail(binding,messageId,receipt.outputDigest));
          const eventSeq=db.prepare('SELECT last_insert_rowid() AS seq').get().seq;
          lastDiagnostic={phase:'link'};
          db.prepare('INSERT INTO axis_fixture_inference_publications(request_id,approval_id,message_id,message_seq,event_seq) VALUES(?,?,?,?,?)')
            .run(binding.requestId,binding.approvalId,messageId,messageSeq,eventSeq);
          lastDiagnostic={phase:'commit_callback_finished'};return true;
        }catch(e){
          // Redacted fixture diagnostics only: never raw SQLite error text.
          lastDiagnostic={...lastDiagnostic,code:e?.code==='ERR_SQLITE_ERROR'?'sqlite_error':'callback_error',
            ...(Number.isSafeInteger(e?.errcode)?{sqliteCode:e.errcode}:{})};
          throw e;
        }
      },
      read(binding,receipt){
        lastDiagnostic={phase:'read_precondition'};
        if(!db.isTransaction||!scopeCurrent(binding))fail('fixture_publication_invalid');
        const link=db.prepare('SELECT * FROM axis_fixture_inference_publications WHERE request_id=?').get(binding.requestId);
        if(!link){lastDiagnostic={phase:'read_no_link'};return null;}
        if(receipt.state!=='completed'||link.approval_id!==binding.approvalId||approval(binding)?.choice!=='approve')
          fail('fixture_publication_invalid');
        const message=db.prepare('SELECT * FROM workspace_messages WHERE id=?').get(link.message_id);
        const event=db.prepare('SELECT * FROM events WHERE seq=?').get(link.event_seq);
        lastDiagnostic={phase:'validate_link',message:!!message,event:!!event,seqMatches:message?.seq===link.message_seq,
          eventSequence:link.event_seq, messageSequence:link.message_seq,bodyMatches:typeof message?.body==='string'&&hash(message.body)===receipt.outputDigest,
          timeValuesValid:validTime(event?.at)&&validTime(message?.created_at),detailMatches:event?.detail===detail(binding,message?.id,receipt.outputDigest)};
        if(!message||message.role!=='assistant'||message.session_id!==binding.scope.sessionId||message.action_id!==null||
          message.seq!==link.message_seq||hash(message.body)!==receipt.outputDigest||
          !event||event.kind!=='fixture_inference_completed'||event.actor!==binding.scope.actorId||event.action_id!==null||
          event.detail!==detail(binding,message.id,receipt.outputDigest)||!validTime(event.at)||!validTime(message.created_at))
          // AxisStore.event independently samples its clock; same SQLite
          // transaction does not imply equal wall-clock milliseconds.
          fail('fixture_publication_invalid');
        lastDiagnostic={phase:'read_verified'};
        return {source:'synthetic_fixture',messageId:message.id,messageSeq:message.seq,eventSeq:event.seq,content:message.body};
      }
    };
    runner=createInferenceFixtureRunner({fixtureOnly:true,db,journalId,origin:o.origin,modelDigest:o.modelDigest,timeoutMs:o.timeoutMs,
      authorize,isCurrent,publication});
  }
  function openPublished(){
    store=new AxisStore(path,adminToken,{...clockOptions,allowInferencePublicationFixture:true});
    if(!store.inferencePublicationFixture||store.journalId!==journalId)fail('fixture_identity_changed');
    rebuild();
  }
  try{
    chmodSync(dir,0o700);
    writeFileSync(join(dir,'admin-token'),adminToken+'\n',{flag:'wx',mode:0o600});
    store=new AxisStore(path,adminToken,clockOptions);
    chmodSync(path,0o600);
    journalId=store.journalId;
    const admin=store.auth(adminToken);
    projectId=store.workbench.createProject(admin,{requestId:rand(),name:'Synthetic inference fixture project'}).projectId;
    sessionId=store.workbench.createSession(admin,projectId,{requestId:rand(),title:'Synthetic inference fixture conversation'}).sessionId;
    store.transaction(()=>{
      if(store.db.prepare('PRAGMA user_version').get().user_version!==2)fail('invalid_fixture_schema');
      store.db.exec(`CREATE TABLE axis_fixture_inference_approvals(
        approval_id TEXT PRIMARY KEY NOT NULL,request_id TEXT UNIQUE NOT NULL,
        actor_id TEXT NOT NULL,project_id TEXT NOT NULL REFERENCES workspace_projects(id),
        session_id TEXT NOT NULL REFERENCES workspace_sessions(session_id),engine_id TEXT NOT NULL,
        model_id TEXT NOT NULL,model_digest TEXT NOT NULL,input_digest TEXT NOT NULL,
        choice TEXT NOT NULL CHECK(choice IN ('approve','reject')),
        revoked INTEGER NOT NULL DEFAULT 0 CHECK(revoked IN (0,1))
      );
      CREATE TABLE axis_fixture_inference_publications(
        request_id TEXT PRIMARY KEY NOT NULL REFERENCES axis_inference_executions(request_id),approval_id TEXT UNIQUE NOT NULL REFERENCES axis_fixture_inference_approvals(approval_id),
        message_id TEXT UNIQUE NOT NULL REFERENCES workspace_messages(id),message_seq INTEGER UNIQUE NOT NULL REFERENCES workspace_messages(seq),
        event_seq INTEGER UNIQUE NOT NULL REFERENCES events(seq)
      );`);
      store.db.prepare("INSERT INTO axis_metadata(key,value) VALUES('inference_publication_fixture_v1',?)").run(journalId);
      store.db.exec('PRAGMA user_version=4');
    });
    store.close();store=null;openPublished();
  }catch(error){try{store?.close();}finally{rmSync(dir,{recursive:true,force:true});}throw error;}
  function binding(text,{requestId=rand(),approvalId=rand()}={}){
    return exact({requestId,approvalId,scope:{actorId:ACTOR,projectId,sessionId,engineId:ENGINE},
      model:{id:MODEL,digest:o.modelDigest},inputDigest:digestFixtureInferenceInput(text)});
  }
  function decide(context,raw,choice){
    ownerOnly(context);const b=exact(raw);
    if(!['approve','reject'].includes(choice))fail('invalid_fixture_decision');
    return store.transaction(()=>{
      const db=store.db;
      if(db.prepare('SELECT 1 FROM axis_fixture_inference_approvals WHERE approval_id=? OR request_id=?').get(b.approvalId,b.requestId))
        fail('fixture_decision_already_recorded');
      db.prepare('INSERT INTO axis_fixture_inference_approvals VALUES(?,?,?,?,?,?,?,?,?,?,0)')
        .run(b.approvalId,b.requestId,b.scope.actorId,b.scope.projectId,b.scope.sessionId,b.scope.engineId,
          b.model.id,b.model.digest,b.inputDigest,choice);
      return Object.freeze({decision:choice,requestId:b.requestId,approvalId:b.approvalId,source:'synthetic_fixture'});
    });
  }
  function revoke(context,raw){
    ownerOnly(context);const b=exact(raw);
    return store.transaction(()=>{
      const row=store.db.prepare('SELECT * FROM axis_fixture_inference_approvals WHERE approval_id=?').get(b.approvalId);
      if(!same(row,b)||row.choice!=='approve')fail('fixture_decision_unavailable');
      store.db.prepare('UPDATE axis_fixture_inference_approvals SET revoked=1 WHERE approval_id=?').run(b.approvalId);
      return Object.freeze({revoked:true});
    });
  }
  function start(context,raw,text){
    ownerOnly(context);return runner.start(context,{binding:exact(raw),text});
  }
  function recover(context,raw){
    ownerOnly(context);return runner.inspect(context,exact(raw));
  }
  function history(context,beforeSeq=Number.MAX_SAFE_INTEGER,limit=50){
    ownerOnly(context);
    return store.transaction(()=>Object.freeze({source:'synthetic_fixture',journalId,
      eventSequence:store.db.prepare('SELECT coalesce(max(seq),0) AS n FROM events').get().n,
      latestEventAt:store.db.prepare('SELECT at FROM events ORDER BY seq DESC LIMIT 1').get()?.at??null,
      ...store.workbench.history(sessionId,beforeSeq,limit)}));
  }
  function reopen(context){
    ownerOnly(context);store.close();store=null;runner=null;openPublished();
    return Object.freeze({journalId,projectId,sessionId,source:'synthetic_fixture'});
  }
  // Fixed failure injection at the *last* insert, after message + event,
  // demonstrating transaction rollback; no caller-supplied SQL or path.
  function failPublicationWrite(context){
    ownerOnly(context);
    store.db.exec("CREATE TEMP TRIGGER fixture_publication_write_failure BEFORE INSERT ON axis_fixture_inference_publications BEGIN SELECT RAISE(ABORT,'synthetic fixture write failure'); END");
  }
  function ordinaryHostRefuses(context){
    ownerOnly(context);
    try{const legacy=new AxisStore(path,adminToken);legacy.close();return false;}
    catch(e){return e?.message==='Unsupported database version';}
  }
  // Explicit test-only production-start probe, against this factory's own
  // disposable directory and a random loopback port. No existing runtime
  // path is accepted; actual default start() must reject the version before
  // emitting ready, then drain and release its own runtime lock.
  async function ordinaryHostStartupProbe(context){
    ownerOnly(context);
    const {start:defaultStart}=await import('./server.mjs');
    return new Promise((resolve,reject)=>{
      const {server}=defaultStart({runtimeDir:dir,port:0});
      let ready=false,error=null;
      const timer=setTimeout(()=>{server.close();reject(Error('fixture_startup_probe_deadline'));},3000);
      server.on('error',e=>{error=e?.message==='Unsupported database version'?'unsupported_database_version':'other_error';});
      server.once('axis-ready',()=>{ready=true;server.close();});
      server.once('axis-closed',()=>{clearTimeout(timer);resolve(Object.freeze({ready,error,closed:true}));});
    });
  }
  function ordinaryDemoAccessRefuses(context){
    ownerOnly(context);
    let authDenied=false,snapshotDenied=false;
    try{store.auth(adminToken);}catch(e){authDenied=e?.code==='fixture_only';}
    try{store.snapshot({id:'host-admin',role:'admin'});}catch(e){snapshotDenied=e?.code==='fixture_only';}
    return authDenied&&snapshotDenied;
  }
  function close(){
    if(closed)return;
    closed=true;
    try{store?.close();}finally{rmSync(dir,{recursive:true,force:true});}
  }
  return Object.freeze({owner,scope:Object.freeze({journalId,projectId,sessionId,actorId:ACTOR}),binding,decide,revoke,
    start,recover,history,reopen,failPublicationWrite,ordinaryHostRefuses,ordinaryDemoAccessRefuses,ordinaryHostStartupProbe,diagnostic:context=>{ownerOnly(context);return lastDiagnostic?Object.freeze({...lastDiagnostic}):null;},close});
}
