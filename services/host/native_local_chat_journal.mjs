// Explicit independent private v6 local-chat preview journal. No normal
// AxisStore/open route, remote bridge, model, external adapter, arbitrary
// filesystem or tool permission. Current receipt source is synthetic only;
// a future trusted native launcher must introduce verified real evidence.
import {DatabaseSync} from 'node:sqlite';
import {mkdtempSync,realpathSync,lstatSync,chmodSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomBytes,createHash} from 'node:crypto';
import {AxisStore} from './store.mjs';
import {WorkbenchStore} from './workbench.mjs';
const REQUEST_LIMIT=1000;
const VERSION=6,MARKER='local_chat_preview_v1',source='synthetic_local_chat_adapter',actorId='preview-local-owner',engineId='llama-cpp-local',modelId='qwen2.5-coder:0.5b-instruct-q4_k_m',
  modelDigest='1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32',modelBytes=491400064,profile='light-fixed-chat-v1';
const id=()=>randomBytes(32).toString('hex'),hash=x=>createHash('sha256').update(x,'utf8').digest('hex');
const deny=code=>{throw Object.assign(Error(code),{code});};
const hex=x=>typeof x==='string'&&/^[0-9a-f]{64}$/.exec(x)?.[0]===x;
const exact=(v,ks)=>{try{return v&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&Reflect.ownKeys(v).length===ks.length&&ks.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(v,k)??{},'value'));}catch{return false;}};
function validText(x,maxBytes,maxUnits){return typeof x==='string'&&x.length>0&&x.length<=maxUnits&&Buffer.byteLength(x,'utf8')<=maxBytes&&Buffer.from(x,'utf8').toString('utf8')===x&&x.trim().length>0&&!/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069\ufeff]/.test(x)&&!x.includes('<|')&&!x.includes('|>');}
export const localChatInputDigest=text=>{if(!validText(text,1024,512))deny('local_chat_input');return hash(text);};
function validResult(r,b,nonce){return exact(r,['source','binding','nonce','technical','end','generated','output','outputBytes','outputUtf16','outputDigest'])&&r.source===source&&r.nonce===nonce&&r.technical==='completed'&&
  exact(r.binding,Object.keys(b))&&Object.keys(b).every(k=>r.binding[k]===b[k])&&Number.isSafeInteger(r.generated)&&r.generated>=1&&r.generated<=128&&
  (r.end==='eog'?r.generated<128:r.end==='length'&&r.generated===128)&&validText(r.output,8192,2000)&&r.outputBytes===Buffer.byteLength(r.output,'utf8')&&r.outputUtf16===r.output.length&&r.outputDigest===hash(r.output);}
const terminalStates=new Set(['completed','unknown','not_dispatched']);
const messageFor=(state)=>state==='unknown'?'本次本机聊天结果未确认；不会自动重试。':'本次本机聊天未派发；没有运行模型。';
export function createNativeLocalChatPreviewJournal(options){
  if(!exact(options,['previewOnly','manifestDigest','evidenceMode'])||options.previewOnly!==true||options.evidenceMode!==source||!hex(options.manifestDigest))deny('local_chat_preview_only');
  const root=mkdtempSync(join(realpathSync.native(tmpdir()),'axis-local-chat-preview-'));chmodSync(root,0o700);
  const path=join(root,'axis.sqlite'),rootStat=lstatSync(root),token=randomBytes(32).toString('base64url');
  const owner=Object.freeze(Object.create(null)),desktop=Object.freeze(Object.create(null));
  let seed=null,db=null,workbench=null,fileStat,scope,instanceId=id(),closed=false,epoch=0;
  function rootCurrent(){try{const s=lstatSync(root);return realpathSync.native(root)===root&&s.isDirectory()&&s.uid===process.getuid()&&(s.mode&0o777)===0o700&&s.ino===rootStat.ino&&s.dev===rootStat.dev;}catch{return false;}}
  function fileCurrent(){try{const s=lstatSync(path);return rootCurrent()&&realpathSync.native(path)===path&&s.isFile()&&s.uid===process.getuid()&&(s.mode&0o777)===0o600&&s.nlink===1&&s.ino===fileStat.ino&&s.dev===fileStat.dev;}catch{return false;}}
  function current(){try{return !closed&&fileCurrent()&&db.prepare('PRAGMA user_version').get().user_version===VERSION&&
    db.prepare('SELECT value FROM axis_metadata WHERE key=?').get(MARKER)?.value===scope.journalId&&db.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get()?.value===scope.journalId&&
    db.prepare("SELECT value FROM axis_metadata WHERE key='local_chat_preview_manifest'").get()?.value===scope.manifestDigest&&
    db.prepare("SELECT value FROM axis_metadata WHERE key='local_chat_preview_runtime'").get()?.value===scope.runtimeId&&
    db.prepare('SELECT project_id FROM workspace_sessions WHERE session_id=?').get(scope.sessionId)?.project_id===scope.projectId;}catch{return false;}}
  function ownerOnly(c){if(c!==owner||!current())deny('local_chat_authority');}
  function tx(fn){if(!current())deny('local_chat_journal');db.exec('BEGIN IMMEDIATE');try{if(!current())deny('local_chat_journal');const r=fn();db.exec('COMMIT');return r;}catch(e){db.exec('ROLLBACK');throw e;}}
  function event(kind,actor,actionId,detail){db.prepare('INSERT INTO events(kind,action_id,actor,at,detail) VALUES(?,?,?,?,?)').run(kind,actionId,actor,Date.now(),detail);return db.prepare('SELECT last_insert_rowid() AS n').get().n;}
  function open(){
    if(!fileCurrent())deny('local_chat_file');db=new DatabaseSync(path);
    try{db.exec('PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA busy_timeout=2000;');if(!current())deny('local_chat_journal');
      for(const n of ['axis_local_chat_requests','axis_local_chat_links'])if(db.prepare('SELECT type FROM sqlite_schema WHERE name=?').get(n)?.type!=='table')deny('local_chat_schema');
      workbench=new WorkbenchStore({db,clock:Date.now,event,transaction:tx},path,VERSION);
    }catch(e){db.close();db=null;throw e;}
  }
  try{
    seed=new AxisStore(path,token);chmodSync(path,0o600);fileStat=lstatSync(path);
    const admin=seed.auth(token),projectId=seed.workbench.createProject(admin,{requestId:id(),name:'Local-only chat preview'}).projectId;
    const sessionId=seed.workbench.createSession(admin,projectId,{requestId:id(),title:'Local-only single turn'}).sessionId;
    scope=Object.freeze({journalId:seed.journalId,runtimeId:seed.runtimeId,actorId,projectId,sessionId,engineId,profile,modelId,modelDigest,modelBytes,manifestDigest:options.manifestDigest});
    seed.transaction(()=>{
      if(seed.db.prepare('PRAGMA user_version').get().user_version!==2)deny('local_chat_version');
      // A freshly seeded WorkbenchStore adds a demo assistant greeting.
      // Relabel only this new private session's greeting as explicit system
      // state so no simulated assistant message masquerades as model output.
      if(seed.db.prepare("UPDATE workspace_messages SET role='system',body=? WHERE session_id=? AND role='assistant'").run('本机聊天预览：尚未运行模型；当前适配器为合成测试。',scope.sessionId).changes!==1)deny('local_chat_seed');
      seed.db.exec(`CREATE TABLE axis_local_chat_requests(
        request_id TEXT PRIMARY KEY,approval_id TEXT UNIQUE NOT NULL,binding TEXT NOT NULL,
        decision TEXT NOT NULL CHECK(decision IN('approve','reject')),nonce TEXT UNIQUE,ticket_used INTEGER NOT NULL DEFAULT 0 CHECK(ticket_used IN(0,1)),
        technical TEXT NOT NULL CHECK(technical IN('prepared','dispatch_committed','completed','unknown','not_dispatched')),
        reason TEXT NOT NULL,end_reason TEXT,generated INTEGER,output_digest TEXT,
        user_message_id TEXT UNIQUE REFERENCES workspace_messages(id),user_seq INTEGER UNIQUE REFERENCES workspace_messages(seq),user_event_seq INTEGER UNIQUE REFERENCES events(seq),
        CHECK((decision='approve' AND user_message_id IS NOT NULL AND user_seq IS NOT NULL AND user_event_seq IS NOT NULL) OR (decision='reject' AND user_message_id IS NULL AND user_seq IS NULL AND user_event_seq IS NULL)),
        CHECK((technical='completed' AND end_reason IN('eog','length') AND generated BETWEEN 1 AND 128 AND output_digest IS NOT NULL) OR (technical!='completed' AND end_reason IS NULL AND generated IS NULL AND output_digest IS NULL)));
      CREATE TABLE axis_local_chat_links(request_id TEXT PRIMARY KEY REFERENCES axis_local_chat_requests(request_id),approval_id TEXT UNIQUE NOT NULL REFERENCES axis_local_chat_requests(approval_id),
        message_id TEXT UNIQUE REFERENCES workspace_messages(id),message_seq INTEGER UNIQUE REFERENCES workspace_messages(seq),event_seq INTEGER UNIQUE NOT NULL REFERENCES events(seq),
        CHECK((message_id IS NULL AND message_seq IS NULL) OR (message_id IS NOT NULL AND message_seq IS NOT NULL)));`);
      for(const [k,v] of [[MARKER,scope.journalId],['local_chat_preview_manifest',scope.manifestDigest],['local_chat_preview_runtime',scope.runtimeId]])seed.db.prepare('INSERT INTO axis_metadata(key,value) VALUES(?,?)').run(k,v);
      seed.db.exec('PRAGMA user_version='+VERSION);
    });seed.close();seed=null;open();
  }catch(e){try{seed?.close();db?.close();}finally{if(rootCurrent())rmSync(root,{recursive:true,force:true});}throw e;}
  function binding(c,prompt){ownerOnly(c);return Object.freeze({...scope,instanceId,requestId:id(),approvalId:id(),inputDigest:localChatInputDigest(prompt)});}
  function check(b){if(!exact(b,[...Object.keys(scope),'instanceId','requestId','approvalId','inputDigest'])||!Object.keys(scope).every(k=>b[k]===scope[k])||![b.instanceId,b.requestId,b.approvalId,b.inputDigest].every(hex))deny('local_chat_scope');return Object.freeze({...scope,instanceId:b.instanceId,requestId:b.requestId,approvalId:b.approvalId,inputDigest:b.inputDigest});}
  function row(b){const r=db.prepare('SELECT * FROM axis_local_chat_requests WHERE request_id=?').get(b.requestId);if(r&&r.binding!==JSON.stringify(b))deny('local_chat_scope');return r;}
  function userDetail(b){return JSON.stringify([source,b.requestId,b.approvalId,b.projectId,b.sessionId,b.inputDigest]);}
  function termDetail(b,r){return JSON.stringify([source,b.requestId,b.approvalId,b.projectId,b.sessionId,r.technical,r.reason,r.end_reason,r.generated,r.output_digest]);}
  function messageMatches(m,seq,role){return m?.seq===seq&&m?.session_id===scope.sessionId&&m?.role===role&&m?.action_id===null;}
  function eventMatches(e,kind,detail){return e?.kind===kind&&e?.actor===actorId&&e?.action_id===null&&e?.detail===detail;}
  function out(b){
    const r=row(b);if(!r)return Object.freeze({source,technical:'not_recorded',user:null,publication:null});
    let user=null,publication=null;
    if(r.decision==='approve'){
      const m=db.prepare('SELECT * FROM workspace_messages WHERE id=?').get(r.user_message_id),e=db.prepare('SELECT * FROM events WHERE seq=?').get(r.user_event_seq);
      if(!messageMatches(m,r.user_seq,'user')||!validText(m.body,1024,512)||hash(m.body)!==b.inputDigest||!eventMatches(e,'local_chat_preview_user_v1',userDetail(b)))deny('local_chat_invalid_record');
      user=Object.freeze({messageId:r.user_message_id,messageSeq:r.user_seq,eventSeq:r.user_event_seq});
    }
    const link=db.prepare('SELECT * FROM axis_local_chat_links WHERE request_id=?').get(b.requestId);
    if(terminalStates.has(r.technical)!==!!link)deny('local_chat_invalid_record');
    if(link){
      const e=db.prepare('SELECT * FROM events WHERE seq=?').get(link.event_seq);
      if(link.approval_id!==b.approvalId||!eventMatches(e,'local_chat_preview_terminal_v1',termDetail(b,r)))deny('local_chat_invalid_record');
      if(r.decision==='reject'){if(link.message_id!==null||r.technical!=='not_dispatched')deny('local_chat_invalid_record');}
      else{
        const m=db.prepare('SELECT * FROM workspace_messages WHERE id=?').get(link.message_id);
        if(r.technical==='completed'){
          if(!messageMatches(m,link.message_seq,'assistant')||!validText(m.body,8192,2000)||hash(m.body)!==r.output_digest||!Number.isSafeInteger(r.generated)||r.generated<1||r.generated>128||!(r.end_reason==='eog'?r.generated<128:r.end_reason==='length'&&r.generated===128))deny('local_chat_invalid_record');
        }else if(!messageMatches(m,link.message_seq,'system')||m.body!==messageFor(r.technical))deny('local_chat_invalid_record');
      }
      publication=Object.freeze({messageId:link.message_id,messageSeq:link.message_seq,eventSeq:link.event_seq});
    }
    return Object.freeze({source,technical:r.technical,reason:r.reason,end:r.end_reason,generated:r.generated,outputDigest:r.output_digest,user,publication});
  }
  function reserve(){const pending=db.prepare("SELECT count(*) AS n FROM axis_local_chat_requests WHERE technical IN('prepared','dispatch_committed')").get().n;workbench.reserveMessageCapacity(scope.sessionId,pending+2);}
  function publish(b,content){const r=row(b);let messageId=null,seq=null;
    if(r.decision==='approve'){workbench.reserveMessageCapacity(scope.sessionId,1);messageId=workbench.message(scope.sessionId,r.technical==='completed'?'assistant':'system',r.technical==='completed'?content:messageFor(r.technical),Date.now());seq=db.prepare('SELECT seq FROM workspace_messages WHERE id=?').get(messageId).seq;}
    const eventSeq=event('local_chat_preview_terminal_v1',actorId,null,termDetail(b,r));db.prepare('INSERT INTO axis_local_chat_links VALUES(?,?,?,?,?)').run(b.requestId,b.approvalId,messageId,seq,eventSeq);return out(b);}
  function terminal(b,from,to,reason,r=null){if(db.prepare('UPDATE axis_local_chat_requests SET technical=?,reason=?,end_reason=?,generated=?,output_digest=? WHERE request_id=? AND technical=?')
    .run(to,reason,r?.end??null,r?.generated??null,r?.outputDigest??null,b.requestId,from).changes!==1)deny('local_chat_state');return publish(b,r?.output??null);}
  function decide(c,raw,decision){ownerOnly(c);if(!exact(decision,['choice','prompt']))deny('local_chat_approval');const {choice,prompt}=decision,b=check(raw);if(b.instanceId!==instanceId||!['approve','reject'].includes(choice)||localChatInputDigest(prompt)!==b.inputDigest)deny('local_chat_approval');
    return tx(()=>{if(row(b)||db.prepare('SELECT 1 FROM axis_local_chat_requests WHERE approval_id=?').get(b.approvalId))deny('local_chat_duplicate');
      if(db.prepare('SELECT count(*) AS n FROM axis_local_chat_requests').get().n>=REQUEST_LIMIT)deny('local_chat_capacity');
      let message=null,seq=null,userEvent=null;if(choice==='approve'){reserve();message=workbench.message(scope.sessionId,'user',prompt,Date.now());seq=db.prepare('SELECT seq FROM workspace_messages WHERE id=?').get(message).seq;userEvent=event('local_chat_preview_user_v1',actorId,null,userDetail(b));}
      db.prepare("INSERT INTO axis_local_chat_requests(request_id,approval_id,binding,decision,technical,reason,user_message_id,user_seq,user_event_seq) VALUES(?,?,?,?,'prepared','explicit_preview_decision',?,?,?)").run(b.requestId,b.approvalId,JSON.stringify(b),choice,message,seq,userEvent);
      return choice==='reject'?terminal(b,'prepared','not_dispatched','rejected'):out(b);});}
  function claim(c,raw){ownerOnly(c);const b=check(raw),atEpoch=epoch,nonce=id();if(b.instanceId!==instanceId)deny('local_chat_scope');
    const prompt=tx(()=>{const r=row(b);if(r?.technical!=='prepared'||r.decision!=='approve')deny('local_chat_state');out(b);
      if(db.prepare("UPDATE axis_local_chat_requests SET technical='dispatch_committed',nonce=?,reason='claimed' WHERE request_id=? AND technical='prepared'").run(nonce,b.requestId).changes!==1)deny('local_chat_state');return db.prepare('SELECT body FROM workspace_messages WHERE id=?').get(r.user_message_id).body;});
    let ticketTaken=false,burned=false;
    function live(){if(!current()||epoch!==atEpoch||b.instanceId!==instanceId||row(b)?.nonce!==nonce||row(b)?.technical!=='dispatch_committed')deny('local_chat_stale');}
    function takeTicket(){live();if(ticketTaken||burned)deny('local_chat_duplicate');ticketTaken=true;
      tx(()=>{if(db.prepare("UPDATE axis_local_chat_requests SET ticket_used=1 WHERE request_id=? AND ticket_used=0 AND technical='dispatch_committed'").run(b.requestId).changes!==1)deny('local_chat_duplicate');});
      // Only trusted in-process synthetic adapter can receive exact frozen
      // prompt/ticket. No public/network route or actual native launch here.
      return Object.freeze({binding:b,nonce,prompt,settle(r){live();if(burned||!ticketTaken)deny('local_chat_duplicate');burned=true;
        try{return tx(()=>{live();out(b);if(!row(b).ticket_used||!validResult(r,b,nonce))deny('local_chat_receipt');return terminal(b,'dispatch_committed','completed','generated',r);});}
        catch{try{return tx(()=>{live();return terminal(b,'dispatch_committed','unknown','receipt_unconfirmed');});}catch{return Object.freeze({source,technical:'unknown',receiptConfirmed:false,publication:null});}}}});
    }return Object.freeze({takeTicket});}
  function cancel(c,raw){ownerOnly(c);const b=check(raw);return tx(()=>{const r=row(b);if(!r)deny('local_chat_state');if(r.technical==='dispatch_committed')return terminal(b,r.technical,'unknown','cancel_requested');if(r.technical==='prepared')return terminal(b,r.technical,'not_dispatched','cancel_requested');return out(b);});}
  function recover(c,raw){ownerOnly(c);const b=check(raw);return tx(()=>out(b));}
  const readScope=Object.freeze({journalId:scope.journalId,projectId:scope.projectId,sessionId:scope.sessionId});
  function history(c,requested,beforeSeq=Number.MAX_SAFE_INTEGER,limit=50){if(c!==desktop||!current()||!exact(requested,Object.keys(readScope))||!Object.keys(readScope).every(k=>requested[k]===readScope[k]))deny('local_chat_read_scope');
    return tx(()=>Object.freeze({source,journalId:scope.journalId,...workbench.history(scope.sessionId,beforeSeq,limit),eventSequence:db.prepare('SELECT coalesce(max(seq),0) AS seq FROM events').get().seq}));}
  function reopen(c){ownerOnly(c);epoch++;instanceId=id();db.close();db=null;open();return tx(()=>{for(const r of db.prepare("SELECT * FROM axis_local_chat_requests WHERE technical IN('prepared','dispatch_committed')").all())terminal(check(JSON.parse(r.binding)),r.technical,r.technical==='prepared'?'not_dispatched':'unknown','host_reopened');return readScope;});}
  function failPublication(c){ownerOnly(c);db.exec("CREATE TEMP TRIGGER local_chat_link_fail BEFORE INSERT ON axis_local_chat_links BEGIN SELECT RAISE(ABORT,'synthetic write failure'); END");}
  function failPreparation(c){ownerOnly(c);db.exec("CREATE TEMP TRIGGER local_chat_request_fail BEFORE INSERT ON axis_local_chat_requests BEGIN SELECT RAISE(ABORT,'synthetic write failure'); END");}
  function ordinaryRefuses(c){ownerOnly(c);try{const s=new AxisStore(path,token);s.close();return false;}catch(e){return e.message==='Unsupported database version';}}
  function close(){if(closed)return;closed=true;epoch++;try{db?.close();}finally{if(rootCurrent())rmSync(root,{recursive:true,force:true});}}
  return Object.freeze({owner,desktop,readScope,binding,decide,claim,cancel,recover,history,reopen,failPublication,failPreparation,ordinaryRefuses,close});
}
