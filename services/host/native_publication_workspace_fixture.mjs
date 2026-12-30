// Native-publication-v1, exclusively a disposable private fixture. No new
// production store/start route, model runner, device token or generated text.
import {DatabaseSync} from 'node:sqlite';
import {mkdtempSync,realpathSync,lstatSync,chmodSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomBytes,createHash} from 'node:crypto';
import {AxisStore} from './store.mjs';
import {WorkbenchStore} from './workbench.mjs';
import {makeHostIdentity} from './lifecycle.mjs';
import {MODEL_LIGHT,MODEL_BYTES} from '../../scripts/native-local-model-qa-protocol.mjs';
const source='synthetic_native_publication_fixture',actorId='fixture-native-owner';
const id=()=>randomBytes(32).toString('hex'),hash=x=>createHash('sha256').update(x).digest('hex');
const deny=code=>{throw Object.assign(Error(code),{code});};
const hex=x=>typeof x==='string'&&/^[a-f0-9]{64}$/.exec(x)?.[0]===x;
const exact=(v,ks)=>{try{return v&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&Reflect.ownKeys(v).length===ks.length&&ks.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(v,k)??{},'value'));}catch{return false;}};
function validTerminal(t){return exact(t,['technical','quality','generated','eog','utf8','answerClass','evidence','published'])&&t.technical==='completed'&&
  t.evidence==='native_qa_receiver_observation_unpublished'&&t.published===false&&Number.isSafeInteger(t.generated)&&t.generated>=1&&t.generated<=32&&
  typeof t.eog==='boolean'&&typeof t.utf8==='boolean'&&(t.eog?t.generated<32:t.generated===32)&&
  ['exact42','other_integer','contains42','other','empty','invalid_utf8'].includes(t.answerClass)&&t.utf8===(t.answerClass!=='invalid_utf8')&&
  (t.quality==='pass'?t.eog&&t.utf8&&t.answerClass==='exact42':t.quality==='fail'&&!(t.eog&&t.answerClass==='exact42'));}
const messageFor=(state,quality)=>state==='completed'?(quality==='pass'?'合成 QA：固定答案 42 验收通过；不是实际 AI 回复。':'合成 QA：技术执行完成，但固定答案验收未通过；未公布生成文本。'):
  state==='unknown'?'合成 QA：执行结果未确认；不会自动重试。':'合成 QA：未派发；未执行真实模型。';
export function createNativePublicationWorkspaceFixture(options){
  if(!exact(options,['fixtureOnly'])||options.fixtureOnly!==true)deny('fixture_only');
  const root=mkdtempSync(join(realpathSync.native(tmpdir()),'axis-native-publication-workspace-fixture-'));chmodSync(root,0o700);
  const path=join(root,'axis.sqlite'),rootStat=lstatSync(root),token=randomBytes(32).toString('base64url');
  const owner=Object.freeze(Object.create(null)),desktop=Object.freeze(Object.create(null)),phone=Object.freeze(Object.create(null));
  let seed=null,db=null,workbench=null,fileStat,scope,instanceId=id(),closed=false,epoch=0;
  function rootCurrent(){try{const s=lstatSync(root);return realpathSync.native(root)===root&&s.isDirectory()&&s.uid===process.getuid()&&(s.mode&0o777)===0o700&&s.ino===rootStat.ino&&s.dev===rootStat.dev;}catch{return false;}}
  function fileCurrent(){try{const s=lstatSync(path);return rootCurrent()&&realpathSync.native(path)===path&&s.isFile()&&s.uid===process.getuid()&&(s.mode&0o777)===0o600&&s.nlink===1&&s.ino===fileStat.ino&&s.dev===fileStat.dev;}catch{return false;}}
  function current(){try{return !closed&&fileCurrent()&&db.prepare('PRAGMA user_version').get().user_version===5&&
    db.prepare("SELECT value FROM axis_metadata WHERE key='native_publication_fixture_v1'").get()?.value===scope.journalId&&
    db.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get()?.value===scope.journalId&&
    db.prepare('SELECT project_id FROM workspace_sessions WHERE session_id=?').get(scope.sessionId)?.project_id===scope.projectId;}catch{return false;}}
  function ownerOnly(c){if(c!==owner||!current())deny('fixture_authority');}
  function tx(fn){if(!current())deny('fixture_journal');db.exec('BEGIN IMMEDIATE');try{if(!current())deny('fixture_journal');const r=fn();db.exec('COMMIT');return r;}catch(e){db.exec('ROLLBACK');throw e;}}
  function event(kind,actor,actionId,detail){db.prepare('INSERT INTO events(kind,action_id,actor,at,detail) VALUES(?,?,?,?,?)').run(kind,actionId,actor,Date.now(),detail);}
  function open(){
    if(!fileCurrent())deny('fixture_file');db=new DatabaseSync(path);
    try{db.exec('PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA busy_timeout=2000;');if(!current())deny('fixture_journal');
      for(const n of ['axis_native_publication_requests','axis_native_publication_links'])if(db.prepare('SELECT type FROM sqlite_schema WHERE name=?').get(n)?.type!=='table')deny('fixture_schema');
      // Reuse actual WorkbenchStore algorithms with an isolated minimal core;
      // ordinary AxisStore deliberately cannot authorize or open version 5.
      workbench=new WorkbenchStore({db,clock:Date.now,event,transaction:tx},path,5);
    }catch(e){db.close();db=null;throw e;}
  }
  try{
    seed=new AxisStore(path,token);chmodSync(path,0o600);fileStat=lstatSync(path);
    const admin=seed.auth(token),projectId=seed.workbench.createProject(admin,{requestId:id(),name:'Synthetic native publication project'}).projectId;
    const sessionId=seed.workbench.createSession(admin,projectId,{requestId:id(),title:'Synthetic native publication session'}).sessionId;
    scope=Object.freeze({journalId:seed.journalId,runtimeId:seed.runtimeId,actorId,projectId,sessionId,engineId:'llama-cpp-local',modelId:'qwen2.5-coder:0.5b-instruct-q4_k_m',modelDigest:MODEL_LIGHT,modelBytes:MODEL_BYTES,inputDigest:hash('Return only the integer: 17 + 25 = ?'),manifestDigest:id()});
    seed.transaction(()=>{
      if(seed.db.prepare('PRAGMA user_version').get().user_version!==2)deny('fixture_version');
      seed.db.exec(`CREATE TABLE axis_native_publication_requests(
        request_id TEXT PRIMARY KEY,approval_id TEXT UNIQUE NOT NULL,binding TEXT NOT NULL,
        decision TEXT NOT NULL CHECK(decision IN('approve','reject')),nonce TEXT UNIQUE,ticket_used INTEGER NOT NULL DEFAULT 0 CHECK(ticket_used IN(0,1)),
        technical TEXT NOT NULL CHECK(technical IN('prepared','dispatch_committed','completed','unknown','not_dispatched')),
        quality TEXT NOT NULL CHECK(quality IN('pass','fail','not_evaluated')),reason TEXT NOT NULL,
        generated INTEGER,eog INTEGER,utf8 INTEGER,answer_class TEXT,
        CHECK((technical='completed' AND quality IN('pass','fail') AND generated BETWEEN 1 AND 32 AND eog IN(0,1) AND utf8 IN(0,1) AND answer_class IS NOT NULL) OR
          (technical!='completed' AND quality='not_evaluated' AND generated IS NULL AND eog IS NULL AND utf8 IS NULL AND answer_class IS NULL)));
      CREATE TABLE axis_native_publication_links(request_id TEXT PRIMARY KEY REFERENCES axis_native_publication_requests(request_id),
        approval_id TEXT UNIQUE NOT NULL REFERENCES axis_native_publication_requests(approval_id),message_id TEXT UNIQUE NOT NULL REFERENCES workspace_messages(id),
        message_seq INTEGER UNIQUE NOT NULL REFERENCES workspace_messages(seq),event_seq INTEGER UNIQUE NOT NULL REFERENCES events(seq));`);
      seed.db.prepare("INSERT INTO axis_metadata(key,value) VALUES('native_publication_fixture_v1',?)").run(scope.journalId);seed.db.exec('PRAGMA user_version=5');
    });seed.close();seed=null;open();
  }catch(e){try{seed?.close();db?.close();}finally{if(rootCurrent())rmSync(root,{recursive:true,force:true});}throw e;}
  function binding(c){ownerOnly(c);return Object.freeze({...scope,instanceId,requestId:id(),approvalId:id()});}
  function check(b){if(!exact(b,[...Object.keys(scope),'instanceId','requestId','approvalId'])||!Object.keys(scope).every(k=>b[k]===scope[k])||![b.instanceId,b.requestId,b.approvalId].every(hex))deny('fixture_scope');return Object.freeze({...scope,instanceId:b.instanceId,requestId:b.requestId,approvalId:b.approvalId});}
  function row(b){const r=db.prepare('SELECT * FROM axis_native_publication_requests WHERE request_id=?').get(b.requestId);if(r&&r.binding!==JSON.stringify(b))deny('fixture_scope');return r;}
  function detail(b,r){return JSON.stringify([source,b.requestId,b.approvalId,r.technical,r.quality]);}
  function out(b){
    const r=row(b);if(!r)return Object.freeze({source,technical:'not_recorded',quality:'not_evaluated',publication:null});
    const link=db.prepare('SELECT * FROM axis_native_publication_links WHERE request_id=?').get(b.requestId);
    if(['completed','unknown','not_dispatched'].includes(r.technical)!==!!link)deny('fixture_publication_invalid');
    if(link){const m=db.prepare('SELECT * FROM workspace_messages WHERE id=?').get(link.message_id),e=db.prepare('SELECT * FROM events WHERE seq=?').get(link.event_seq);
      if(link.approval_id!==b.approvalId||m?.seq!==link.message_seq||m?.session_id!==scope.sessionId||m?.role!=='system'||m?.body!==messageFor(r.technical,r.quality)||m?.action_id!==null||
        e?.actor!==actorId||e?.action_id!==null||e?.kind!=='native_publication_fixture_terminal_v1'||e?.detail!==detail(b,r))deny('fixture_publication_invalid');}
    return Object.freeze({source,technical:r.technical,quality:r.quality,reason:r.reason,generated:r.generated,eog:r.eog===null?null:!!r.eog,utf8:r.utf8===null?null:!!r.utf8,answerClass:r.answer_class,
      publication:link?Object.freeze({messageId:link.message_id,messageSeq:link.message_seq,eventSeq:link.event_seq}):null});
  }
  // Reserve room for every pending fixture intent, before recording any new
  // one. This prevents a terminal or reopen-unknown from deadlocking at 500.
  function reserve(){const pending=db.prepare("SELECT count(*) AS n FROM axis_native_publication_requests WHERE technical IN('prepared','dispatch_committed')").get().n;workbench.reserveMessageCapacity(scope.sessionId,pending+1);}
  function publish(b){const r=row(b);workbench.reserveMessageCapacity(scope.sessionId,1);
    const messageId=workbench.message(scope.sessionId,'system',messageFor(r.technical,r.quality),Date.now());
    const seq=db.prepare('SELECT seq FROM workspace_messages WHERE id=?').get(messageId).seq;event('native_publication_fixture_terminal_v1',actorId,null,detail(b,r));
    const eventSeq=db.prepare('SELECT last_insert_rowid() AS seq').get().seq;db.prepare('INSERT INTO axis_native_publication_links VALUES(?,?,?,?,?)').run(b.requestId,b.approvalId,messageId,seq,eventSeq);return out(b);}
  function terminal(b,from,to,reason,t=null){if(db.prepare('UPDATE axis_native_publication_requests SET technical=?,quality=?,reason=?,generated=?,eog=?,utf8=?,answer_class=? WHERE request_id=? AND technical=?')
      .run(to,t?.quality??'not_evaluated',reason,t?.generated??null,t?+t.eog:null,t?+t.utf8:null,t?.answerClass??null,b.requestId,from).changes!==1)deny('fixture_state');return publish(b);}
  function decide(c,raw,choice){ownerOnly(c);const b=check(raw);if(b.instanceId!==instanceId||!['approve','reject'].includes(choice))deny('fixture_scope');return tx(()=>{
    if(row(b)||db.prepare('SELECT 1 FROM axis_native_publication_requests WHERE approval_id=?').get(b.approvalId))deny('fixture_duplicate');reserve();
    db.prepare("INSERT INTO axis_native_publication_requests(request_id,approval_id,binding,decision,technical,quality,reason) VALUES(?,?,?,?,'prepared','not_evaluated','fixture_decision')").run(b.requestId,b.approvalId,JSON.stringify(b),choice);
    return choice==='reject'?terminal(b,'prepared','not_dispatched','fixture_rejected'):out(b);});}
  function claim(c,raw){ownerOnly(c);const b=check(raw),atEpoch=epoch,nonce=id();if(b.instanceId!==instanceId)deny('fixture_scope');
    tx(()=>{const r=row(b);if(r?.technical!=='prepared'||r.decision!=='approve')deny('fixture_state');
      if(db.prepare("UPDATE axis_native_publication_requests SET technical='dispatch_committed',nonce=?,reason='claimed' WHERE request_id=? AND technical='prepared'").run(nonce,b.requestId).changes!==1)deny('fixture_state');});
    let ticketTaken=false,burned=false;
    function live(){if(!current()||epoch!==atEpoch||b.instanceId!==instanceId||row(b)?.nonce!==nonce||row(b)?.technical!=='dispatch_committed')deny('fixture_stale');}
    function takeTicket(){live();if(ticketTaken||burned)deny('fixture_duplicate');ticketTaken=true;tx(()=>{if(db.prepare("UPDATE axis_native_publication_requests SET ticket_used=1 WHERE request_id=? AND ticket_used=0 AND technical='dispatch_committed'").run(b.requestId).changes!==1)deny('fixture_duplicate');});
      return Object.freeze({settle(t){live();if(burned||!ticketTaken)deny('fixture_duplicate');burned=true;
        try{return tx(()=>{live();if(!row(b).ticket_used||!validTerminal(t))deny('fixture_receipt');return terminal(b,'dispatch_committed','completed',t.quality==='pass'?'exact_answer':'quality_failed',t);});}
        catch{try{return tx(()=>{live();return terminal(b,'dispatch_committed','unknown','receipt_unconfirmed');});}catch{return Object.freeze({source,technical:'unknown',quality:'not_evaluated',receiptConfirmed:false,publication:null});}}}});
    }return Object.freeze({takeTicket});}
  function cancel(c,raw){ownerOnly(c);const b=check(raw);return tx(()=>{const r=row(b);if(!r)deny('fixture_state');if(r.technical==='dispatch_committed')return terminal(b,r.technical,'unknown','cancel_requested');if(r.technical==='prepared')return terminal(b,r.technical,'not_dispatched','cancel_requested');return out(b);});}
  function recover(c,raw){ownerOnly(c);const b=check(raw);return tx(()=>out(b));}
  const readScope=Object.freeze({journalId:scope.journalId,projectId:scope.projectId,sessionId:scope.sessionId});
  function readOnly(c,requested){if(![desktop,phone].includes(c)||!current()||!exact(requested,Object.keys(readScope))||!Object.keys(readScope).every(k=>requested[k]===readScope[k]))deny('fixture_read_scope');}
  function history(c,requested,beforeSeq=Number.MAX_SAFE_INTEGER,limit=50){readOnly(c,requested);
    return tx(()=>Object.freeze({source,journalId:scope.journalId,...workbench.history(scope.sessionId,beforeSeq,limit),eventSequence:db.prepare('SELECT coalesce(max(seq),0) AS seq FROM events').get().seq}));}
  // The wire adapter receives only an explicitly owner-authorized synthetic
  // credential. No token file or production credential is read or retained.
  function gateway(c){ownerOnly(c);return Object.freeze({token,runtimeId:scope.runtimeId,proof(port,nonce){ownerOnly(c);return makeHostIdentity(token,port,instanceId,scope.journalId).proof(nonce);}});}
  function snapshot(c,requested,device){readOnly(c,requested);
    if(!exact(device,['id','name','role'])||typeof device.id!=='string'||typeof device.name!=='string'||device.name.length>64||
      (c===desktop?(device.id!=='host-admin'||device.role!=='admin'):(!/^remote-[a-f0-9-]{36}$/.test(device.id)||device.role!=='approver')))deny('fixture_read_scope');
    return tx(()=>{
      const workspace=workbench.snapshot(scope.sessionId,()=>deny('fixture_action'));
      const project=workspace.projects.filter(x=>x.id===scope.projectId),sessions=workspace.sessions.filter(x=>x.id===scope.sessionId&&x.projectId===scope.projectId);
      if(project.length!==1||sessions.length!==1||workspace.selectedSessionId!==scope.sessionId||workspace.actions.length!==0)deny('fixture_read_scope');
      const sequence=db.prepare('SELECT coalesce(max(seq),0) AS seq FROM events').get().seq;
      const events=db.prepare("SELECT e.seq,e.kind,e.action_id AS actionId,e.actor,e.at,e.detail FROM events e JOIN axis_native_publication_links l ON l.event_seq=e.seq ORDER BY e.seq DESC LIMIT 200").all().reverse();
      return Object.freeze({device:{...device},sessions:[],actions:[],events,sequence,serverTime:Date.now(),workbench:{...workspace,projects:project,sessions}});
    });
  }
  function reopen(c){ownerOnly(c);epoch++;instanceId=id();db.close();db=null;open();return tx(()=>{for(const r of db.prepare("SELECT * FROM axis_native_publication_requests WHERE technical IN('prepared','dispatch_committed')").all())terminal(check(JSON.parse(r.binding)),r.technical,r.technical==='prepared'?'not_dispatched':'unknown','host_reopened');return readScope;});}
  function failPublication(c){ownerOnly(c);db.exec("CREATE TEMP TRIGGER native_publication_fail BEFORE INSERT ON axis_native_publication_links BEGIN SELECT RAISE(ABORT,'synthetic failure'); END");}
  function ordinaryRefuses(c){ownerOnly(c);try{const s=new AxisStore(path,token);s.close();return false;}catch(e){return e.message==='Unsupported database version';}}
  function close(){if(closed)return;closed=true;epoch++;try{db?.close();}finally{if(rootCurrent())rmSync(root,{recursive:true,force:true});}}
  return Object.freeze({owner,desktop,phone,readScope,binding,decide,claim,cancel,recover,history,snapshot,gateway,reopen,failPublication,ordinaryRefuses,close});
}
