import { DatabaseSync } from 'node:sqlite';
import { createHash, randomBytes, randomUUID } from 'node:crypto';
import { openSync, closeSync, fsyncSync } from 'node:fs';
import { WorkbenchStore } from './workbench.mjs';
import { runtimeIdentity } from './lifecycle.mjs';
import { validateRemoteEndpoint } from './remote_pairing.mjs';
import { assertRemoteIdentitySchemaVersion, REMOTE_RENEWAL_FIXTURE_VERSION } from './remote_device_identity_registry.mjs';

export class Fault extends Error {
  constructor(status, code, message) { super(message); this.status=status; this.code=code; }
}
const fail=(status,code,message)=>{throw new Fault(status,code,message);};
const hash=s=>createHash('sha256').update(s).digest('hex');
const secret=()=>randomBytes(32).toString('base64url');
const shortCode=()=>randomBytes(18).toString('base64url');
const now=()=>Date.now();
const str=(v,name,max=128)=> {
  if(typeof v!=='string'||v.length<1||v.length>max||/[\u0000-\u001f\u007f]/.test(v))fail(400,'invalid_field',name+' invalid');
  return v;
};
const publicDevice = d=>({id:d.id,name:d.name,role:d.role,createdAt:d.created_at,expiresAt:d.expires_at,revokedAt:d.revoked_at});
const actionOut = a=>({id:a.id,sessionId:a.session_id,kind:a.kind,title:a.title,description:a.description,revision:a.revision,digest:a.digest,status:a.status,createdAt:a.created_at,decidedAt:a.decided_at,decidedBy:a.decided_by});
// A journal's persisted identity belongs to its SQLite contents, not its
// address, process or administrator credential. Keep the existing v2 schema
// version for old hosts until explicit remote V2 preparation raises it to 3.
const validJournal=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.test(v);
function preJournalBackup(db,path){
  if(path===':memory:')return;
  const file=path+'.pre-journal-backup-'+randomUUID()+'.sqlite';
  // Pre-create a unique private empty file. VACUUM INTO accepts an empty file
  // and creates a consistent SQLite snapshot, including committed WAL data.
  closeSync(openSync(file,'wx',0o600));
  db.prepare('VACUUM INTO ?').run(file);
  const fd=openSync(file,'r+');
  try{fsyncSync(fd);}finally{closeSync(fd);}
}
export class AxisStore {
  constructor(path,adminToken,{clock=now,allowInferencePublicationFixture=false,allowRemoteCredentialRenewalFixture=false}={}){
    if(typeof adminToken!=='string'||adminToken.length<32)throw Error('admin token too short');
    this.adminHash=hash(adminToken);this.clock=clock;
    Object.defineProperty(this,'runtimeId',{value:runtimeIdentity(adminToken),enumerable:true});
    this.db=new DatabaseSync(path);
    try{
    this.db.exec('PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA busy_timeout=2000;');
    const version=this.db.prepare('PRAGMA user_version').get().user_version;
    const inferenceFixture=version===4&&allowInferencePublicationFixture===true;
    const renewalFixture=allowRemoteCredentialRenewalFixture===true;
    if(typeof allowRemoteCredentialRenewalFixture!=='boolean'||(renewalFixture&&(inferenceFixture||![0,1,2,3,REMOTE_RENEWAL_FIXTURE_VERSION].includes(version))))throw Error('Invalid remote renewal fixture');
    Object.defineProperty(this,'remoteCredentialRenewalFixture',{value:renewalFixture});
    if(allowInferencePublicationFixture!==false&&!inferenceFixture)throw Error('Invalid inference publication fixture');
    if(![0,1,2,3].includes(version)&&!inferenceFixture&&!(renewalFixture&&version===REMOTE_RENEWAL_FIXTURE_VERSION))throw Error('Unsupported database version');
    if(inferenceFixture){
      // Only the isolated disposable fixture factory requests this option.
      // Ordinary host startup and older versions refuse v4; never migrate
      // an existing user journal or expose this fixture through demo routes.
      const marker=this.db.prepare("SELECT value FROM axis_metadata WHERE key='inference_publication_fixture_v1'").get();
      const journal=this.db.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get();
      if(!validJournal(journal?.value)||marker?.value!==journal.value||
        ['axis_fixture_inference_approvals','axis_fixture_inference_publications'].some(name=>
          this.db.prepare("SELECT type FROM sqlite_schema WHERE name=?").get(name)?.type!=='table')||
        this.db.prepare("SELECT 1 FROM sqlite_schema WHERE name='axis_remote_device_identity_v2'").get()||
        this.db.prepare("SELECT 1 FROM axis_metadata WHERE key='remote_device_identity_v2_schema'").get())
        throw Error('Invalid inference publication fixture');
    }else assertRemoteIdentitySchemaVersion(this.db);
    Object.defineProperty(this,'inferencePublicationFixture',{value:inferenceFixture});
    const metadata=this.db.prepare("SELECT type FROM sqlite_schema WHERE name='axis_metadata'").get();
    let journalId;
    if(metadata){
      // A damaged prior identity is not a fresh journal. Never overwrite it.
      if((![2,3].includes(version)&&!inferenceFixture&&!(renewalFixture&&version===REMOTE_RENEWAL_FIXTURE_VERSION))||metadata.type!=='table')throw Error('Invalid journal metadata');
      journalId=this.db.prepare("SELECT value FROM axis_metadata WHERE key='journal_id'").get()?.value;
      if(!validJournal(journalId))throw Error('Invalid journal identity');
    }else if(version===2){
      // Existing v2 content: take the backup before any logical schema change.
      preJournalBackup(this.db,path);
    }
    this.db.exec(`CREATE TABLE IF NOT EXISTS devices(
       id TEXT PRIMARY KEY,name TEXT NOT NULL,role TEXT NOT NULL CHECK(role='approver'),
       token_hash TEXT UNIQUE NOT NULL,created_at INTEGER NOT NULL,expires_at INTEGER NOT NULL,revoked_at INTEGER
    );
    CREATE TABLE IF NOT EXISTS pair_codes(
       code_hash TEXT PRIMARY KEY,created_at INTEGER NOT NULL,expires_at INTEGER NOT NULL,used_at INTEGER
    );
    CREATE TABLE IF NOT EXISTS sessions(
       id TEXT PRIMARY KEY,title TEXT NOT NULL,created_at INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS actions(
       id TEXT PRIMARY KEY,session_id TEXT NOT NULL REFERENCES sessions(id),kind TEXT NOT NULL CHECK(kind='demo_marker'),
       title TEXT NOT NULL,description TEXT NOT NULL,revision INTEGER NOT NULL,digest TEXT NOT NULL,
       status TEXT NOT NULL CHECK(status IN('pending','rejected','succeeded')),created_at INTEGER NOT NULL,
       decided_at INTEGER,decided_by TEXT
    );
    CREATE TABLE IF NOT EXISTS decisions(
       id TEXT PRIMARY KEY,action_id TEXT NOT NULL UNIQUE REFERENCES actions(id),device_id TEXT NOT NULL,
       revision INTEGER NOT NULL,digest TEXT NOT NULL,choice TEXT NOT NULL CHECK(choice IN('approve','reject')),
       created_at INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS effects(
       action_id TEXT PRIMARY KEY REFERENCES actions(id),kind TEXT NOT NULL,created_at INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS events(
       seq INTEGER PRIMARY KEY AUTOINCREMENT,kind TEXT NOT NULL,action_id TEXT,actor TEXT NOT NULL,
       at INTEGER NOT NULL,detail TEXT NOT NULL
    );
    `);
    this.workbench=new WorkbenchStore(this,path,version);
    if(!metadata){
      journalId=randomBytes(32).toString('hex');
      this.transaction(()=>{
        this.db.exec('CREATE TABLE axis_metadata(key TEXT PRIMARY KEY,value TEXT NOT NULL)');
        this.db.prepare("INSERT INTO axis_metadata(key,value) VALUES('journal_id',?)").run(journalId);
      });
    }
    // Bind this in-memory store to the identity of the journal actually opened.
    Object.defineProperty(this,'journalId',{value:journalId,enumerable:true});
    }catch(err){
      try{this.db.close();}catch{}
      throw err;
    }
  }
  close(){this.db.close();}
  transaction(fn){
    this.db.exec('BEGIN IMMEDIATE');
    try {const result=fn();this.db.exec('COMMIT');return result;}
    catch(err){this.db.exec('ROLLBACK');throw err;}
  }
  event(kind,actor,actionId=null,detail='',at=this.clock()){
    this.db.prepare('INSERT INTO events(kind,action_id,actor,at,detail) VALUES(?,?,?,?,?)').run(kind,actionId,actor,at,detail);
  }
  #remoteScopeDigest(scope){
    if(!scope||scope.runtimeId!==this.runtimeId||scope.journalId!==this.journalId||
      !validJournal(scope.tlsFingerprint)||validateRemoteEndpoint(scope.endpoint,{allowTestLoopback:true})===null)return null;
    return hash(JSON.stringify(['axis/remote-device-scope/v1',scope.runtimeId,scope.journalId,scope.tlsFingerprint,scope.endpoint]));
  }
  auth(token,{remoteScope=null}={}){
    if(this.inferencePublicationFixture)fail(403,'fixture_only','Inference publication fixture is not a host API');
    if(!token||typeof token!=='string'||token.length>128)fail(401,'unauthorized','Valid bearer token required');
    const h=hash(token);
    if(h===this.adminHash)return {id:'host-admin',name:'Host admin',role:'admin'};
    let d,at;
    if(remoteScope!==null&&(this.remoteCredentialRenewalFixture===true||this.db.prepare('PRAGMA user_version').get().user_version===REMOTE_RENEWAL_FIXTURE_VERSION)){
      // Standalone auth must persist observations before any expired-bearer
      // rejection too. No outer transaction may roll this fence back.
      try{
        assertRemoteIdentitySchemaVersion(this.db);
        if(this.db.prepare('PRAGMA user_version').get().user_version===REMOTE_RENEWAL_FIXTURE_VERSION){
          if(this.remoteCredentialRenewalFixture!==true||this.db.isTransaction)throw Error();
          ({d,at}=this.transaction(()=>{
            assertRemoteIdentitySchemaVersion(this.db);
            const t=this.clock(),high=Number(this.db.prepare("SELECT value FROM axis_metadata WHERE key='remote_credential_renewal_clock_v1'").get().value);
            const latest=this.db.prepare('SELECT coalesce(max(credential_issued_at),0) n FROM axis_remote_device_identity_v2').get().n;
            if(!Number.isSafeInteger(t)||t<high||t<latest||t>Number.MAX_SAFE_INTEGER-86_400_000)throw Error();
            if(this.db.prepare("UPDATE axis_metadata SET value=? WHERE key='remote_credential_renewal_clock_v1'").run(String(t)).changes!==1)throw Error();
            return {at:t,d:this.db.prepare('SELECT * FROM devices WHERE token_hash=?').get(h)};
          }));
        }
      }catch{fail(401,'unauthorized','Remote authorization unavailable');}
    }
    if(at===undefined){d=this.db.prepare('SELECT * FROM devices WHERE token_hash=?').get(h);if(d)at=this.clock();}
    if(!d||d.revoked_at!==null||d.expires_at<=at)fail(401,'unauthorized','Device expired, revoked or unknown');
    // A persisted enrollment namespace distinguishes remote devices from
    // pre-existing local-only pairings without migrating the v2 schema.
    // Admin bearer can be identified for explicit role denial by remote transport.
    if(d.id.startsWith('remote-')!==(remoteScope!==null))fail(401,'unauthorized','Device enrollment does not permit this transport');
    if(remoteScope!==null){
      const expected=this.#remoteScopeDigest(remoteScope);
      const stored=this.db.prepare('SELECT value FROM axis_metadata WHERE key=?').get('remote_scope:'+d.id)?.value;
      if(!expected||!validJournal(stored)||stored!==expected)fail(401,'unauthorized','Remote device scope does not match; enroll again');
    }
    return publicDevice(d);
  }
  admin(actor){if(actor.role!=='admin')fail(403,'forbidden','Host admin only');}
  pairCode(actor){
    this.admin(actor);
    return this.transaction(()=>{
      const code=shortCode(),created=this.clock(),expiresAt=created+5*60*1000;
      // One active invitation at a time. Existing paired devices unaffected.
      this.db.prepare('UPDATE pair_codes SET used_at=? WHERE used_at IS NULL').run(created);
      this.db.prepare('INSERT INTO pair_codes(code_hash,created_at,expires_at) VALUES(?,?,?)').run(hash(code),created,expiresAt);
      this.event('pair_invitation_created',actor.id);
      return {code,expiresAt};
    });
  }
  pair({code,name}){
    str(code,'code',64);str(name,'name',64);
    return this.transaction(()=>{
      const current=this.clock(),row=this.db.prepare('SELECT * FROM pair_codes WHERE code_hash=?').get(hash(code));
      if(!row||row.used_at!==null||row.expires_at<=current)fail(401,'invalid_pair_code','Invitation expired, used or invalid');
      const id=randomUUID(),token=secret(),expiresAt=current+24*60*60*1000;
      this.db.prepare('UPDATE pair_codes SET used_at=? WHERE code_hash=?').run(current,hash(code));
      this.db.prepare('INSERT INTO devices(id,name,role,token_hash,created_at,expires_at) VALUES(?,?,?,?,?,?)').run(id,name,'approver',hash(token),current,expiresAt);
      this.event('device_paired',id,null,name);
      return {device:{id,name,role:'approver',createdAt:current,expiresAt,revokedAt:null},token};
    });
  }
  // Internal bridge primitive only, called synchronously after a verified,
  // single-use remote invitation. Not reachable through the local HTTP server.
  issueRemoteDevice(name,scope){
    str(name,'name',64);
    const scopeDigest=this.#remoteScopeDigest(scope);
    if(!scopeDigest)fail(403,'scope_denied','Remote enrollment scope denied');
    return this.transaction(()=>{
      // Defense in depth: even a stale V1 bridge cannot create a new remote
      // actor after the durable opt-in policy. Legacy local pairing is separate.
      assertRemoteIdentitySchemaVersion(this.db);
      if(this.db.prepare('PRAGMA user_version').get().user_version!==2)
        fail(409,'remote_protocol_mismatch','This journal requires explicit V2 enrollment');
      const id='remote-'+randomUUID(),token=secret(),current=this.clock(),expiresAt=current+24*60*60*1000;
      this.db.prepare('INSERT INTO devices(id,name,role,token_hash,created_at,expires_at) VALUES(?,?,?,?,?,?)').run(id,name,'approver',hash(token),current,expiresAt);
      this.db.prepare('INSERT INTO axis_metadata(key,value) VALUES(?,?)').run('remote_scope:'+id,scopeDigest);
      this.event('device_paired',id,null,name);
      return {device:{id,name,role:'approver',createdAt:current,expiresAt,revokedAt:null},token};
    });
  }
  devices(actor){this.admin(actor);return this.db.prepare('SELECT * FROM devices ORDER BY created_at,id').all().map(publicDevice);}
  revoke(actor,id){
    this.admin(actor);str(id,'deviceId');
    return this.transaction(()=>{
      const row=this.db.prepare('SELECT * FROM devices WHERE id=?').get(id);
      if(!row)fail(404,'not_found','Device not found');
      if(row.revoked_at===null){
        this.db.prepare('UPDATE devices SET revoked_at=? WHERE id=?').run(this.clock(),id);
        this.event('device_revoked',actor.id,null,id);
      }
      return publicDevice(this.db.prepare('SELECT * FROM devices WHERE id=?').get(id));
    });
  }
  createDemo(actor){
    this.admin(actor);
    return this.transaction(()=>{
      const sessionId=randomUUID(),at=this.clock();
      this.db.prepare('INSERT INTO sessions(id,title,created_at) VALUES(?,?,?)').run(sessionId,'Approval protocol demo',at);
      const actions=['A','B'].map(letter=>{
        const id=randomUUID(),kind='demo_marker',title='Demo marker '+letter,
          description='Record one harmless SQLite marker; no shell command, no AI call, no external action.',revision=1;
        const digest=hash(JSON.stringify([id,sessionId,kind,title,description,revision]));
        this.db.prepare('INSERT INTO actions(id,session_id,kind,title,description,revision,digest,status,created_at) VALUES(?,?,?,?,?,?,?,?,?)')
          .run(id,sessionId,kind,title,description,revision,digest,'pending',at);
        this.event('approval_requested',actor.id,id,'demo_marker');
        return actionOut(this.db.prepare('SELECT * FROM actions WHERE id=?').get(id));
      });
      return {sessionId,actions};
    });
  }
  snapshot(actor,selectedId=null){
    if(this.inferencePublicationFixture)fail(403,'fixture_only','Inference publication fixture is not a demo snapshot');
    return this.transaction(()=>{
      const sessions=this.db.prepare('SELECT id,title,created_at AS createdAt FROM sessions ORDER BY created_at DESC,id LIMIT 100').all();
      const actions=this.db.prepare('SELECT a.*, (SELECT count(*) FROM effects e WHERE e.action_id=a.id) AS effect_count FROM actions a ORDER BY created_at DESC,title,id LIMIT 200').all()
        .map(a=>({...actionOut(a),effectCount:a.effect_count}));
      const eventRows=this.db.prepare('SELECT seq,kind,action_id AS actionId,actor,at,detail FROM events ORDER BY seq DESC LIMIT 200').all().reverse();
      const seq=this.db.prepare('SELECT coalesce(max(seq),0) AS seq FROM events').get().seq;
      return {device:{id:actor.id,name:actor.name,role:actor.role},sessions,actions,events:eventRows,sequence:seq,serverTime:this.clock(),workbench:this.workbench.snapshot(selectedId,actionOut)};
    });
  }
  decide(actor,id,body){
    str(id,'actionId');const decisionId=str(body.decisionId,'decisionId'),digest=str(body.digest,'digest',64),revision=body.revision,choice=body.choice;
    if(!Number.isSafeInteger(revision)||revision<1||!/^[0-9a-f]{64}$/.test(digest)||!['approve','reject'].includes(choice))
       fail(400,'invalid_decision','Exact action revision, digest and choice required');
    return this.transaction(()=>{
      const a=this.db.prepare('SELECT * FROM actions WHERE id=?').get(id);
      if(!a)fail(404,'not_found','Action not found');
      if(a.revision!==revision||a.digest!==digest)fail(409,'stale_action','Action binding does not match');
      const previous=this.db.prepare('SELECT * FROM decisions WHERE id=?').get(decisionId);
      if(previous){
        if(previous.action_id!==id||previous.device_id!==actor.id||previous.revision!==revision||previous.digest!==digest||previous.choice!==choice)
          fail(409,'idempotency_conflict','Decision identifier already used with different intent');
        return {...actionOut(a),effectCount:this.effectCount(id),replayed:true};
      }
      if(a.status!=='pending')fail(409,'already_decided','Action already decided; refresh');
      const at=this.clock(),status=choice==='approve'?'succeeded':'rejected';
      this.db.prepare('INSERT INTO decisions(id,action_id,device_id,revision,digest,choice,created_at) VALUES(?,?,?,?,?,?,?)')
        .run(decisionId,id,actor.id,revision,digest,choice,at);
      // Purely transactional, harmless local marker. Future external engines MUST use claims/unknown reconciliation, not this execution strategy.
      if(choice==='approve')this.db.prepare('INSERT INTO effects(action_id,kind,created_at) VALUES(?,?,?)').run(id,'demo_marker',at);
      this.db.prepare('UPDATE actions SET status=?,decided_at=?,decided_by=? WHERE id=? AND status=?').run(status,at,actor.id,id,'pending');
      this.event(choice==='approve'?'demo_marker_committed':'action_rejected',actor.id,id,choice);
      this.workbench.onDecision(a,choice,at);
      return {...actionOut(this.db.prepare('SELECT * FROM actions WHERE id=?').get(id)),effectCount:this.effectCount(id),replayed:false};
    });
  }
  // Recovery is an observation only. Never synthesize an outcome from the
  // current action status: another actor/key may have made that decision.
  // Validate every field before querying and do not reveal other actors' keys.
  recovery(actor,body){
    const shape=(keys)=>body && typeof body==='object' && !Array.isArray(body) &&
      Object.keys(body).length===keys.length && keys.every(k=>Object.hasOwn(body,k));
    const digestValid=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.test(v);
    const targetValid=v=>typeof v==='string'&&/^[a-zA-Z0-9-]{1,128}$/.test(v);
    if(body?.type==='workspace'){
      if(!shape(['type','requestId','kind','target','digest']))fail(400,'invalid_recovery','Invalid workspace recovery binding');
      return this.workbench.recovery(actor,body);
    }
    if(body?.type!=='decision'||!shape(['type','decisionId','actionId','revision','digest','choice']))
      fail(400,'invalid_recovery','Expected an exact recovery binding');
    const {decisionId,actionId,revision,digest,choice}=body;
    if(typeof decisionId!=='string'||decisionId.length<1||decisionId.length>128||/[\u0000-\u001f\u007f]/.test(decisionId)||
       !targetValid(actionId)||!Number.isSafeInteger(revision)||revision<1||!digestValid(digest)||!['approve','reject'].includes(choice))
      fail(400,'invalid_recovery','Invalid decision recovery binding');
    const prior=this.db.prepare('SELECT * FROM decisions WHERE id=? AND device_id=?').get(decisionId,actor.id);
    if(!prior)return {state:'not_recorded'};
    if(prior.action_id!==actionId||prior.revision!==revision||prior.digest!==digest||prior.choice!==choice)
      return {state:'conflict'};
    // In this demo the decision, final action and SQLite effect commit in the
    // same transaction; no later operation changes a decided action. If that
    // invariant is broken, fail closed instead of inventing a committed result.
    const action=this.db.prepare('SELECT * FROM actions WHERE id=?').get(actionId);
    const count=this.effectCount(actionId);
    if(!action||action.revision!==prior.revision||action.digest!==prior.digest||
       action.status!==(choice==='approve'?'succeeded':'rejected')||action.decided_by!==actor.id||
       count!==(choice==='approve'?1:0))throw Error('Inconsistent decision in recovery');
    return {state:'committed',result:{...actionOut(action),effectCount:count,replayed:true}};
  }
  effectCount(id){return this.db.prepare('SELECT count(*) AS n FROM effects WHERE action_id=?').get(id).n;}
}
