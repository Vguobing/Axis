import { createHash, randomUUID } from 'node:crypto';
import { chmodSync } from 'node:fs';
import { Fault } from './store.mjs';
import { REMOTE_RENEWAL_FIXTURE_VERSION, REMOTE_WORKSPACE_GUARD_SCHEMA } from './remote_device_identity_registry.mjs';
const fail=(status,code,message)=>{throw new Fault(status,code,message);};
const digest=s=>createHash('sha256').update(s).digest('hex');
const text=(v,name,max=120,lines=false)=>{
  if(typeof v!=='string'||!v.trim()||v.length>max||/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/.test(v)||(!lines&&/[\r\n\t]/.test(v)))
    fail(400,'invalid_field',name+' invalid');
  return v.trim();
};
const key=v=>{if(typeof v!=='string'||!/^[a-zA-Z0-9_-]{16,128}$/.test(v))fail(400,'invalid_request_id','A stable requestId is required');return v;};
export const WORKBENCH_SCRIPTED_REPLY='本地演练回执：已将你的消息保存到主机。此回复由固定程序生成，没有调用 AI。你可以通过「创建演练审批」体验下一步，或切换到另一个设备观察同一会话。';
export class WorkbenchStore {
  constructor(core,path,oldVersion){
    this.core=core;this.db=core.db;
    if(oldVersion===1&&path!==':memory:'){
      // Consistent SQLite backup before changing a user's existing schema, including WAL contents.
      const backup=path+'.v1-backup-'+randomUUID()+'.sqlite';
      this.db.prepare('VACUUM INTO ?').run(backup);
      if(process.platform!=='win32')chmodSync(backup,0o600);
    }
    if(oldVersion<2)this.core.transaction(()=>{
      this.db.exec(`CREATE TABLE IF NOT EXISTS workspace_projects(
        id TEXT PRIMARY KEY,name TEXT NOT NULL,created_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS workspace_sessions(
        session_id TEXT PRIMARY KEY REFERENCES sessions(id),
        project_id TEXT NOT NULL REFERENCES workspace_projects(id),updated_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS workspace_messages(
        seq INTEGER PRIMARY KEY AUTOINCREMENT,id TEXT UNIQUE NOT NULL,
        session_id TEXT NOT NULL REFERENCES workspace_sessions(session_id),
        role TEXT NOT NULL CHECK(role IN ('user','assistant','system')),
        body TEXT NOT NULL,created_at INTEGER NOT NULL,action_id TEXT REFERENCES actions(id)
      );
      CREATE INDEX IF NOT EXISTS workspace_messages_session ON workspace_messages(session_id,seq);
      CREATE TABLE IF NOT EXISTS workspace_requests(
        id TEXT PRIMARY KEY,actor TEXT NOT NULL,kind TEXT NOT NULL,target TEXT NOT NULL,
        digest TEXT NOT NULL,result TEXT NOT NULL,created_at INTEGER NOT NULL
      );`);
      const at=this.core.clock(),pid='axis-demo',sid=randomUUID();
      this.db.prepare('INSERT INTO workspace_projects(id,name,created_at) VALUES(?,?,?)').run(pid,'Axis · 本地演练',at);
      this.db.prepare('INSERT INTO sessions(id,title,created_at) VALUES(?,?,?)').run(sid,'第一条演练会话',at);
      this.db.prepare('INSERT INTO workspace_sessions(session_id,project_id,updated_at) VALUES(?,?,?)').run(sid,pid,at);
      this.message(sid,'assistant','你好！这是本地演练助手。你输入文字后，主机将保存消息并返回固定的演练回执。没有接入任何真实模型，也不会运行命令。',at);
      this.core.event('workspace_initialized','system',null,'demo_only');
      this.db.exec('PRAGMA user_version=2');
    });
  }
  exists(sid){
    const row=this.db.prepare('SELECT * FROM workspace_sessions WHERE session_id=?').get(sid);
    if(!row)fail(404,'session_not_found','Demo session not found');
    return row;
  }
  touch(sid,at){this.db.prepare('UPDATE workspace_sessions SET updated_at=? WHERE session_id=?').run(at,sid);}
  message(sid,role,body,at,actionId=null){
    const id=randomUUID();
    this.db.prepare('INSERT INTO workspace_messages(id,session_id,role,body,created_at,action_id) VALUES(?,?,?,?,?,?)').run(id,sid,role,body,at,actionId);
    this.touch(sid,at);return id;
  }
  once(actor,requestId,kind,target,payload,fn){
    key(requestId);const h=digest(JSON.stringify(payload));
    return this.core.transaction(()=>{
      const prior=this.db.prepare('SELECT * FROM workspace_requests WHERE id=?').get(requestId);
      if(prior){
        if(prior.actor!==actor.id||prior.kind!==kind||prior.target!==target||prior.digest!==h)
          fail(409,'idempotency_conflict','Request ID belongs to another intent');
        return {...JSON.parse(prior.result),replayed:true};
      }
      const result=fn();
      this.#storeRequest(actor,requestId,kind,target,h,result,this.core.clock());
      return {...result,replayed:false};
    });
  }
  #storeRequest(actor,requestId,kind,target,h,result,at){
    this.db.prepare('INSERT INTO workspace_requests(id,actor,kind,target,digest,result,created_at) VALUES(?,?,?,?,?,?,?)')
      .run(requestId,actor.id,kind,target,h,JSON.stringify(result),at);
  }
  recovery(actor,{requestId,kind,target,digest:payloadDigest}){
    if(typeof requestId!=='string'||!/^[a-zA-Z0-9_-]{16,128}$/.test(requestId)||
      !['project','session','message','demo_approval'].includes(kind)||
      typeof target!=='string'||(kind==='project'?target!=='':!/^[a-zA-Z0-9-]{1,128}$/.test(target))||
      typeof payloadDigest!=='string'||!/^[0-9a-f]{64}$/.test(payloadDigest))
      fail(400,'invalid_recovery','Invalid workspace recovery binding');
    const prior=this.db.prepare('SELECT * FROM workspace_requests WHERE id=? AND actor=?').get(requestId,actor.id);
    // An absent or foreign key says only that this actor has no commit visible
    // at lookup time, never that an in-flight original POST cannot still arrive.
    if(!prior)return {state:'not_recorded'};
    if(prior.kind!==kind||prior.target!==target||prior.digest!==payloadDigest)return {state:'conflict'};
    return {state:'committed',result:{...JSON.parse(prior.result),replayed:true}};
  }
  createProject(actor,{requestId,name}){
    this.core.admin(actor);name=text(name,'name',80);
    return this.once(actor,requestId,'project','',name,()=>{
      if(this.db.prepare('SELECT count(*) AS n FROM workspace_projects').get().n>=50)fail(409,'capacity','Demo project limit 50');
      const id=randomUUID(),at=this.core.clock();
      this.db.prepare('INSERT INTO workspace_projects(id,name,created_at) VALUES(?,?,?)').run(id,name,at);
      this.core.event('workspace_project_created',actor.id,null,id);
      return {projectId:id};
    });
  }
  createSession(actor,pid,{requestId,title}){
    this.core.admin(actor);title=text(title,'title',100);
    return this.once(actor,requestId,'session',pid,title,()=>{
      if(!this.db.prepare('SELECT id FROM workspace_projects WHERE id=?').get(pid))fail(404,'project_not_found','Demo project not found');
      if(this.db.prepare('SELECT count(*) AS n FROM workspace_sessions').get().n>=100)fail(409,'capacity','Demo session limit 100');
      const id=randomUUID(),at=this.core.clock();
      this.db.prepare('INSERT INTO sessions(id,title,created_at) VALUES(?,?,?)').run(id,title,at);
      this.db.prepare('INSERT INTO workspace_sessions(session_id,project_id,updated_at) VALUES(?,?,?)').run(id,pid,at);
      this.message(id,'assistant','新的演练会话已建立。你可以输入文字体验双端同步；这里不会调用模型或运行命令。',at);
      this.core.event('workspace_session_created',actor.id,null,id);
      return {sessionId:id};
    });
  }
  // Reserve the future audit message for every already-pending approval.
  // Existing over-capacity journals must still be able to resolve approvals;
  // only new work is rejected, never a terminal decision or exact replay.
  reserveMessageCapacity(sid,additional){
    const count=this.db.prepare('SELECT count(*) AS n FROM workspace_messages WHERE session_id=?').get(sid).n;
    const pending=this.db.prepare("SELECT count(*) AS n FROM actions WHERE session_id=? AND status='pending'").get(sid).n;
    if(count+pending+additional>500)fail(409,'capacity','Demo conversation message limit 500');
  }
  send(actor,sid,{requestId,body}){
    body=text(body,'body',2000,true);
    return this.once(actor,requestId,'message',sid,body,()=>this.#recordMessage(actor,sid,body));
  }
  #recordMessage(actor,sid,body,fixedAt){
    this.exists(sid);
    this.reserveMessageCapacity(sid,2);
    const at=fixedAt??this.core.clock(),messageId=this.message(sid,'user',body,at);
    const replyId=this.message(sid,'assistant',WORKBENCH_SCRIPTED_REPLY,at);
    this.core.event('workspace_message_recorded',actor.id,null,sid,fixedAt);
    return {sessionId:sid,messageId,replyId};
  }
  // Internal guarded V2 caller owns the encompassing BEGIN IMMEDIATE and
  // has already checked current token, scope, generation and session grant.
  // Existing V1 send/once/recovery semantics are unchanged. Never replay
  // this mutation; exact recovery is a distinct observation operation.
  sendGuardedV2InTransaction(actor,sid,{requestId,body,digest:expectedDigest,at,scopeDigest,grantId,generation,projectId}){
    if(!this.db.isTransaction||this.db.prepare('PRAGMA user_version').get().user_version!==REMOTE_RENEWAL_FIXTURE_VERSION||
      this.core.remoteCredentialRenewalFixture!==true||!Number.isSafeInteger(at)||at<0||
      actor?.role!=='approver')throw Error('guarded_message_denied');
    key(requestId);body=text(body,'body',2000,true);
    const h=digest(JSON.stringify(body));
    const {burn,grant}=REMOTE_WORKSPACE_GUARD_SCHEMA;
    const fenced=this.db.prepare(`SELECT 1 AS present FROM ${burn} b JOIN ${grant} g ON g.singleton=1
      WHERE b.request_id=? AND b.actor_id=? AND b.session_id=? AND b.project_id=? AND b.origin_generation=? AND
      b.origin_grant_id=? AND b.scope_digest=? AND b.digest=? AND b.created_at<=? AND
      g.actor_id=b.actor_id AND g.session_id=b.session_id AND g.project_id=b.project_id AND g.generation=b.origin_generation AND
      g.grant_id=b.origin_grant_id AND g.scope_digest=b.scope_digest AND g.revoked_at IS NULL AND g.expires_at>?`)
      .get(requestId,actor.id,sid,projectId,generation,grantId,scopeDigest,h,at,at)?.present===1;
    if(h!==expectedDigest||!fenced||this.db.prepare('SELECT 1 AS present FROM workspace_requests WHERE id=?').get(requestId))
      throw Error('guarded_message_denied');
    const result=this.#recordMessage(actor,sid,body,at);
    this.#storeRequest(actor,requestId,'message',sid,h,result,at);
    return result;
  }
  requestApproval(actor,sid,{requestId}){
    this.core.admin(actor);
    return this.once(actor,requestId,'demo_approval',sid,'demo_marker',()=>{
      this.exists(sid);
      if(this.db.prepare('SELECT count(*) AS n FROM actions WHERE session_id=?').get(sid).n>=50)fail(409,'capacity','Demo session action limit 50');
      this.reserveMessageCapacity(sid,2);
      const at=this.core.clock(),id=randomUUID(),kind='demo_marker',title='保存演练标记',description='Record exactly one harmless SQLite marker. No files, shell commands, external action or AI call.',revision=1;
      const hash=digest(JSON.stringify([id,sid,kind,title,description,revision]));
      this.db.prepare('INSERT INTO actions(id,session_id,kind,title,description,revision,digest,status,created_at) VALUES(?,?,?,?,?,?,?,?,?)')
        .run(id,sid,kind,title,description,revision,hash,'pending',at);
      this.message(sid,'system','主机提出一项演练审批：保存无害数据库标记。需要你明确批准或拒绝；不会操作任何真实文件。',at,id);
      this.core.event('approval_requested',actor.id,id,'workspace_demo_marker');
      return {sessionId:sid,actionId:id};
    });
  }
  onDecision(action,choice,at){
    // Caller is already inside the exact approval transaction. No extra write on replay.
    if(!this.db.prepare('SELECT 1 FROM workspace_sessions WHERE session_id=?').get(action.session_id))return;
    this.message(action.session_id,'system',choice==='approve'?'演练审批已批准：主机保存了一条无害数据库标记（1 次）。':'演练审批已拒绝：未保存标记（0 次）。',at,action.id);
  }
  history(sid,beforeSeq,limit){
    // Keyset pagination reads strictly older rows in the requested session.
    // Global seq may have gaps (other sessions), so never subtract a page size
    // from a cursor. The extra row tells us if older history remains.
    if(typeof sid!=='string'||!/^[a-zA-Z0-9-]{1,128}$/.test(sid)||
       !Number.isSafeInteger(beforeSeq)||beforeSeq<1||
       !Number.isSafeInteger(limit)||limit<1||limit>50)
      fail(400,'invalid_history','Expected exact session, positive beforeSeq and limit 1–50');
    this.exists(sid); // Unlike snapshot(), never choose a fallback session.
    const rows=this.db.prepare('SELECT seq,id,session_id AS sessionId,role,body,created_at AS createdAt,action_id AS actionId FROM workspace_messages WHERE session_id=? AND seq<? ORDER BY seq DESC LIMIT ?').all(sid,beforeSeq,limit+1);
    const hasMore=rows.length>limit;
    const messages=rows.slice(0,limit).reverse();
    return {sessionId:sid,messages,hasMore,nextBeforeSeq:hasMore?messages[0].seq:null};
  }
  snapshot(selectedId,actionOut){
    const projects=this.db.prepare('SELECT id,name,created_at AS createdAt FROM workspace_projects ORDER BY created_at,id').all();
    const sessions=this.db.prepare(`SELECT s.id,s.title,w.project_id AS projectId,w.updated_at AS updatedAt,
      (SELECT count(*) FROM workspace_messages m WHERE m.session_id=s.id) AS messageCount,
      (SELECT count(*) FROM actions a WHERE a.session_id=s.id AND a.status='pending') AS pendingCount
      FROM workspace_sessions w JOIN sessions s ON s.id=w.session_id ORDER BY w.updated_at DESC,s.id`).all();
    const chosen=sessions.find(s=>s.id===selectedId)?.id??sessions[0]?.id??null;
    const messages=chosen?this.db.prepare('SELECT seq,id,session_id AS sessionId,role,body,created_at AS createdAt,action_id AS actionId FROM workspace_messages WHERE session_id=? ORDER BY seq DESC LIMIT 100').all(chosen).reverse():[];
    const actions=chosen?this.db.prepare('SELECT a.*, (SELECT count(*) FROM effects e WHERE e.action_id=a.id) AS effect_count FROM actions a WHERE session_id=? ORDER BY created_at DESC,id LIMIT 50').all(chosen).map(a=>({...actionOut(a),effectCount:a.effect_count})):[];
    return {mode:'scripted-demo',modelCalls:0,projects,sessions,selectedSessionId:chosen,messages,actions};
  }
}
