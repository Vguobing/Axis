// Internal managed-host V2 workspace message slice. NOT installed into any
// listener, server, UI, or production startup. Version 10 is still deliberately
// isolated renewal schema; this module does not promote that schema. All
// authorization, durable origin binding and existing workbench writes share
// the exact SQLite transaction. The only requested operation is plain text
// storage + the existing fixed non-model workbench receipt.
import { createHash, randomBytes, timingSafeEqual } from 'node:crypto';
import { AxisStore, Fault } from './store.mjs';
import { WORKBENCH_SCRIPTED_REPLY } from './workbench.mjs';
import { assertRemoteIdentitySchemaVersion, createRemoteWorkspaceCredentialFenceV2,
  REMOTE_RENEWAL_FIXTURE_VERSION, REMOTE_WORKSPACE_GUARD_SCHEMA } from './remote_device_identity_registry.mjs';

const {grant:GRANT,burn:BURN,receipt:RECEIPT,marker:MARKER}=REMOTE_WORKSPACE_GUARD_SCHEMA;
const GRANT_SQL=`CREATE TABLE ${GRANT}(
  singleton INTEGER PRIMARY KEY CHECK(singleton=1),
  grant_id TEXT NOT NULL UNIQUE,
  actor_id TEXT NOT NULL REFERENCES axis_remote_device_identity_v2(actor_id),
  key_fingerprint TEXT NOT NULL,
  scope_digest TEXT NOT NULL,
  project_id TEXT NOT NULL REFERENCES workspace_projects(id),
  session_id TEXT NOT NULL REFERENCES workspace_sessions(session_id),
  generation INTEGER NOT NULL CHECK(generation>=1),
  expires_at INTEGER NOT NULL,
  revoked_at INTEGER
) STRICT`;
// A durable one-use dispatch fence survives a rollback/crash after the host
// accepted an intent. No prompt, credential, retry or executable instruction.
const BURN_SQL=`CREATE TABLE ${BURN}(
  request_id TEXT PRIMARY KEY NOT NULL,
  origin_grant_id TEXT NOT NULL,
  actor_id TEXT NOT NULL REFERENCES axis_remote_device_identity_v2(actor_id),
  scope_digest TEXT NOT NULL,
  project_id TEXT NOT NULL REFERENCES workspace_projects(id),
  session_id TEXT NOT NULL REFERENCES workspace_sessions(session_id),
  origin_generation INTEGER NOT NULL CHECK(origin_generation>=1),
  digest TEXT NOT NULL,
  created_at INTEGER NOT NULL
) STRICT`;
const RECEIPT_SQL=`CREATE TABLE ${RECEIPT}(
  request_id TEXT PRIMARY KEY NOT NULL REFERENCES workspace_requests(id) REFERENCES ${BURN}(request_id),
  origin_grant_id TEXT NOT NULL,
  actor_id TEXT NOT NULL REFERENCES axis_remote_device_identity_v2(actor_id),
  scope_digest TEXT NOT NULL,
  project_id TEXT NOT NULL REFERENCES workspace_projects(id),
  session_id TEXT NOT NULL REFERENCES workspace_sessions(session_id),
  origin_generation INTEGER NOT NULL CHECK(origin_generation>=1),
  digest TEXT NOT NULL,
  message_id TEXT NOT NULL UNIQUE REFERENCES workspace_messages(id),
  reply_id TEXT NOT NULL UNIQUE REFERENCES workspace_messages(id),
  event_seq INTEGER NOT NULL UNIQUE REFERENCES events(seq),
  created_at INTEGER NOT NULL
) STRICT`;
const hash=s=>createHash('sha256').update(s).digest('hex');
const exact=(v,keys)=>v!==null&&typeof v==='object'&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&
  Reflect.ownKeys(v).length===keys.length&&keys.every(k=>{const d=Object.getOwnPropertyDescriptor(v,k);return d?.enumerable&&Object.hasOwn(d,'value');});
const hex=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.exec(v)?.[0]===v;
const requestID=v=>typeof v==='string'&&/^[0-9a-f]{48}$/.exec(v)?.[0]===v;
const id=v=>typeof v==='string'&&/^[A-Za-z0-9-]{1,128}$/.exec(v)?.[0]===v;
const generation=v=>Number.isSafeInteger(v)&&v>=1;
const time=v=>Number.isSafeInteger(v)&&v>=0;
const equal=(a,b)=>hex(a)&&hex(b)&&timingSafeEqual(Buffer.from(a,'hex'),Buffer.from(b,'hex'));
const markerFor=store=>hash(JSON.stringify([MARKER,store.journalId]));
const logical=Symbol('workspace logical denial');
class Denied extends Fault {constructor(){super(403,'workspace_message_denied','Workspace message authorization denied');this[logical]=true;}}
const deny=()=>{throw new Denied();};
const unavailable=()=>{throw new Fault(503,'workspace_message_unavailable','Workspace message outcome unavailable');};
function checkStore(store){
  if(!(store instanceof AxisStore)||store.remoteCredentialRenewalFixture!==true||
    store.db.prepare('PRAGMA user_version').get().user_version!==REMOTE_RENEWAL_FIXTURE_VERSION||
    store.db.prepare('PRAGMA foreign_keys').get().foreign_keys!==1)deny();
  assertRemoteIdentitySchemaVersion(store.db);
}
function schemaState(store){
  checkStore(store);const db=store.db;
  const defs=[GRANT,BURN,RECEIPT].map(name=>db.prepare('SELECT type,sql FROM sqlite_schema WHERE name=?').get(name));
  const marker=db.prepare('SELECT value FROM axis_metadata WHERE key=?').get(MARKER);
  if(!marker&&!defs.some(Boolean))return false;
  if(marker?.value!==markerFor(store)||defs.some((d,i)=>d?.type!=='table'||d.sql!==[GRANT_SQL,BURN_SQL,RECEIPT_SQL][i]))unavailable();
  return true;
}
function requireSchema(store){if(!schemaState(store))deny();}
function owner(store,bearer){try{store.admin(store.auth(bearer));}catch{deny();}}

// Explicit local admin preparation only, on the already-owned v10 store.
// No creation on read/send, no arbitrary filesystem path or listener.
export function prepareRemoteWorkspaceMessageV2(store,ownerBearer,{backupBeforeMigration}={}){
  owner(store,ownerBearer);
  if(schemaState(store))return;
  if(typeof backupBeforeMigration!=='function'||backupBeforeMigration(store)!==true)deny();
  store.transaction(()=>{
    if(schemaState(store))deny();
    store.db.exec(GRANT_SQL);store.db.exec(BURN_SQL);store.db.exec(RECEIPT_SQL);
    store.db.prepare('INSERT INTO axis_metadata(key,value) VALUES(?,?)').run(MARKER,markerFor(store));
    requireSchema(store);
  });
}
function bodyDigest(body){
  if(typeof body!=='string'||!body.isWellFormed()||!body.trim()||body.length>2000||
    /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/.test(body))deny();
  return hash(JSON.stringify(body.trim()));
}
const START_KEYS=['v','grantId','projectId','sessionId','expectedGeneration','requestId','digest','body'];
const LOOKUP_KEYS=['v','grantId','projectId','sessionId','expectedGeneration','originGrantId','originGeneration','requestId','digest'];
function fields(v,keys){
  if(!exact(v,keys)||v.v!==2||!requestID(v.grantId)||!id(v.projectId)||!id(v.sessionId)||
    !generation(v.expectedGeneration)||!requestID(v.requestId)||!hex(v.digest))deny();
}
const grantOut=g=>({grantId:g.grant_id,actor:g.actor_id,projectId:g.project_id,sessionId:g.session_id,
  generation:g.generation,expiresAt:g.expires_at});
const receiptOut=(r)=>({sessionId:r.session_id,messageId:r.message_id,replyId:r.reply_id,
  originGeneration:r.origin_generation,originGrantId:r.origin_grant_id,requestId:r.request_id,digest:r.digest});
export function createRemoteWorkspaceMessageV2({store,scope,getScope}){
  requireSchema(store);
  if(typeof getScope!=='function'||getScope()!==scope)deny();
  const db=store.db,fence=createRemoteWorkspaceCredentialFenceV2(store,scope),scopeHash=fence.scopeDigest;
  let closed=false,faulted=false;
  function current(){
    if(closed||faulted)deny();
    try{if(getScope()!==scope){closed=true;deny();}}catch{closed=true;deny();}
    requireSchema(store);
  }
  function timed(operation){
    try{
      current();
      const outcome=store.transaction(()=>{
        current();
        const at=fence.observe();
        try{return {value:operation(at)};}
        catch(error){
          // Only explicit pre-write logical denials may commit the clock
          // observation. Every uncertain DB/logic fault rolls back all writes.
          if(error instanceof Denied&&error[logical]===true)return {denied:error};
          throw error;
        }
      });
      if(outcome.denied)throw outcome.denied;
      return outcome.value;
    }catch(error){
      if(error instanceof Denied)throw error;
      faulted=true;unavailable();
    }
  }
  const selectedGrant=()=>db.prepare(`SELECT * FROM ${GRANT} WHERE singleton=1`).get();
  function membership(project,session){
    return db.prepare('SELECT 1 AS present FROM workspace_sessions WHERE session_id=? AND project_id=?').get(session,project)?.present===1;
  }
  function authorize(token,g,expected,project,session,at){
    const active=fence.read({token},at);
    if(!active||active.generation!==expected||!g||g.revoked_at!==null||g.expires_at<=at||
      g.generation!==active.generation||g.actor_id!==active.actor||!equal(g.key_fingerprint,active.keyFingerprint)||
      !equal(g.scope_digest,scopeHash)||g.project_id!==project||g.session_id!==session||
      !membership(project,session))deny();
    return active;
  }
  // Grant and revoke remain local admin calls, never exposed by dispatch.
  // Exactly one selected project/session/actor/scope may be granted; a later
  // generation requires explicit regrant of that same binding. A renewal
  // grant is NOT a business permission and is not silently converted.
  function grant(ownerBearer,input){
    owner(store,ownerBearer);
    if(!exact(input,['actor','projectId','sessionId','expectedGeneration','expiresAt'])||
      !id(input.actor)||!id(input.projectId)||!id(input.sessionId)||!generation(input.expectedGeneration)||!time(input.expiresAt))deny();
    return timed(at=>{
      const active=fence.read({actor:input.actor},at),prior=selectedGrant();
      if(!active||active.generation!==input.expectedGeneration||input.expiresAt<=at||input.expiresAt>active.expiresAt||
        !membership(input.projectId,input.sessionId))deny();
      if(prior&&(
        prior.actor_id!==active.actor||!equal(prior.key_fingerprint,active.keyFingerprint)||!equal(prior.scope_digest,scopeHash)||
        prior.project_id!==input.projectId||prior.session_id!==input.sessionId||
        (prior.revoked_at===null&&prior.expires_at>at&&prior.generation===active.generation)))deny();
      const grantId=randomBytes(24).toString('hex');
      db.prepare(`INSERT INTO ${GRANT}(singleton,grant_id,actor_id,key_fingerprint,scope_digest,project_id,session_id,generation,expires_at,revoked_at)
        VALUES(1,?,?,?,?,?,?,?,?,NULL) ON CONFLICT(singleton) DO UPDATE SET grant_id=excluded.grant_id,generation=excluded.generation,
        expires_at=excluded.expires_at,revoked_at=NULL`).run(grantId,active.actor,active.keyFingerprint,scopeHash,input.projectId,input.sessionId,active.generation,input.expiresAt);
      return grantOut(selectedGrant());
    });
  }
  function revoke(ownerBearer,grantId){
    owner(store,ownerBearer);if(!requestID(grantId))deny();
    return timed(at=>{
      const g=selectedGrant();if(!g||g.grant_id!==grantId||g.revoked_at!==null)deny();
      if(db.prepare(`UPDATE ${GRANT} SET revoked_at=? WHERE singleton=1 AND grant_id=? AND revoked_at IS NULL`).run(at,grantId).changes!==1)throw Error();
      return {revoked:true};
    });
  }
  function status(token){
    return timed(at=>{
      const g=selectedGrant();if(!g)deny();
      const active=authorize(token,g,g.generation,g.project_id,g.session_id,at);
      return {v:2,...grantOut(g),credentialIssuedAt:active.credentialIssuedAt,credentialExpiresAt:active.expiresAt};
    });
  }
  function send(token,input){
    fields(input,START_KEYS);
    if(!equal(bodyDigest(input.body),input.digest))deny();
    // Transaction one: irrevocably reserve the exact key before any
    // business action. A crash/ambiguous storage outcome now cannot replay.
    timed(at=>{
      const g=selectedGrant(),active=authorize(token,g,input.expectedGeneration,input.projectId,input.sessionId,at);
      if(g.grant_id!==input.grantId||
        db.prepare(`SELECT 1 AS present FROM ${BURN} WHERE request_id=?`).get(input.requestId)||
        db.prepare('SELECT 1 AS present FROM workspace_requests WHERE id=?').get(input.requestId)||
        db.prepare(`SELECT count(*) AS n FROM ${BURN}`).get().n>=1000)deny();
      db.prepare(`INSERT INTO ${BURN}(request_id,origin_grant_id,actor_id,scope_digest,project_id,session_id,origin_generation,digest,created_at)
        VALUES(?,?,?,?,?,?,?,?,?)`).run(input.requestId,g.grant_id,active.actor,scopeHash,input.projectId,input.sessionId,
          active.generation,input.digest,at);
    });
    // Transaction two: current authority and exact original burn, business
    // rows, event and correlated receipt in the same BEGIN IMMEDIATE.
    try{return timed(at=>{
      const g=selectedGrant(),active=authorize(token,g,input.expectedGeneration,input.projectId,input.sessionId,at);
      const burn=db.prepare(`SELECT * FROM ${BURN} WHERE request_id=?`).get(input.requestId);
      if(g.grant_id!==input.grantId||!burn||burn.origin_grant_id!==g.grant_id||burn.actor_id!==active.actor||
        !equal(burn.scope_digest,scopeHash)||burn.project_id!==input.projectId||burn.session_id!==input.sessionId||
        burn.origin_generation!==active.generation||!equal(burn.digest,input.digest)||
        db.prepare(`SELECT 1 AS present FROM ${RECEIPT} WHERE request_id=?`).get(input.requestId))deny();
      // From here on no logical denial is caught; any failure rolls back.
      const result=store.workbench.sendGuardedV2InTransaction({id:active.actor,role:'approver'},input.sessionId,
        {requestId:input.requestId,body:input.body,digest:input.digest,at,scopeDigest:scopeHash,
          grantId:g.grant_id,generation:active.generation,projectId:input.projectId});
      const event=db.prepare('SELECT seq,kind,actor,at,detail FROM events ORDER BY seq DESC LIMIT 1').get();
      if(!event||event.kind!=='workspace_message_recorded'||event.actor!==active.actor||event.detail!==input.sessionId||event.at!==at)throw Error();
      db.prepare(`INSERT INTO ${RECEIPT}(request_id,origin_grant_id,actor_id,scope_digest,project_id,session_id,origin_generation,digest,message_id,reply_id,event_seq,created_at)
        VALUES(?,?,?,?,?,?,?,?,?,?,?,?)`).run(input.requestId,g.grant_id,active.actor,scopeHash,input.projectId,input.sessionId,
          active.generation,input.digest,result.messageId,result.replyId,event.seq,at);
      return {state:'committed',result:receiptOut(db.prepare(`SELECT * FROM ${RECEIPT} WHERE request_id=?`).get(input.requestId))};
    });}catch{unavailable();} // a burn exists; original outcome must be looked up
  }
  function lookup(token,input){
    fields(input,LOOKUP_KEYS);
    if(!requestID(input.originGrantId)||!generation(input.originGeneration)||input.originGeneration>input.expectedGeneration)deny();
    return timed(at=>{
      const g=selectedGrant(),active=authorize(token,g,input.expectedGeneration,input.projectId,input.sessionId,at);
      if(g.grant_id!==input.grantId)deny();
      const burn=db.prepare(`SELECT * FROM ${BURN} WHERE request_id=? AND actor_id=?`).get(input.requestId,active.actor);
      if(!burn){
        // An older unbound same-actor key is never interpreted as V2 proof.
        if(db.prepare('SELECT 1 AS present FROM workspace_requests WHERE id=? AND actor=?').get(input.requestId,active.actor))return {state:'conflict'};
        return {state:'not_recorded'}; // never authorization to send again
      }
      if(burn.origin_grant_id!==input.originGrantId||burn.origin_generation!==input.originGeneration||
        !equal(burn.scope_digest,scopeHash)||burn.project_id!==input.projectId||burn.session_id!==input.sessionId||!equal(burn.digest,input.digest))return {state:'conflict'};
      const r=db.prepare(`SELECT * FROM ${RECEIPT} WHERE request_id=? AND actor_id=?`).get(input.requestId,active.actor);
      if(!r)return {state:'unknown'}; // irreversible burn, no replay
      if(r.origin_grant_id!==burn.origin_grant_id||r.origin_generation!==burn.origin_generation||r.actor_id!==burn.actor_id||
        !equal(r.scope_digest,burn.scope_digest)||r.project_id!==burn.project_id||r.session_id!==burn.session_id||
        !equal(r.digest,burn.digest)||r.created_at<burn.created_at)throw Error();
      const exactReceipt=store.workbench.recovery({id:active.actor},{requestId:r.request_id,kind:'message',target:r.session_id,digest:r.digest});
      const message=db.prepare('SELECT * FROM workspace_messages WHERE id=?').get(r.message_id);
      const reply=db.prepare('SELECT * FROM workspace_messages WHERE id=?').get(r.reply_id);
      const event=db.prepare('SELECT * FROM events WHERE seq=?').get(r.event_seq);
      if(exactReceipt.state!=='committed'||!exact(exactReceipt.result,['sessionId','messageId','replyId','replayed'])||exactReceipt.result.replayed!==true||exactReceipt.result.messageId!==r.message_id||exactReceipt.result.replyId!==r.reply_id||
        exactReceipt.result.sessionId!==r.session_id||!message||message.session_id!==r.session_id||message.role!=='user'||
        hash(JSON.stringify(message.body))!==r.digest||message.created_at!==r.created_at||message.action_id!==null||!reply||reply.role!=='assistant'||reply.action_id!==null||reply.body!==WORKBENCH_SCRIPTED_REPLY||
        reply.session_id!==r.session_id||reply.created_at!==r.created_at||reply.seq<=message.seq||
        !event||event.kind!=='workspace_message_recorded'||event.action_id!==null||event.actor!==r.actor_id||event.detail!==r.session_id||event.at!==r.created_at)throw Error();
      return {state:'committed',result:receiptOut(r)};
    });
  }
  // Exact internal route grammar, NOT registered on HTTP/TLS today. The
  // future listener must pass its trusted scoped request after pin/journal
  // verification; it may advertise only after product and native gates pass.
  function dispatch(request){
    if(!exact(request,['method','path','scope','journalId','bearer','body'])||request.scope!==scope||
      request.journalId!==scope.journalId||typeof request.bearer!=='string')deny();
    if(request.method==='GET'&&request.path==='/api/remote/workspace-credential-v2'&&request.body===null)return status(request.bearer);
    if(request.method==='POST'&&request.path==='/api/remote/workspace-message-v2')return send(request.bearer,request.body);
    if(request.method==='POST'&&request.path==='/api/remote/workspace-message-lookup-v2')return lookup(request.bearer,request.body);
    deny();
  }
  return Object.freeze({grant,revoke,dispatch,close(){closed=true;}});
}
