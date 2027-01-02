// Isolated, opt-in v2-only HTTPS bridge. No listener binding, startup wiring,
// admin route, schema migration or v1 fallback here. Caller must have completed
// explicit backup/migration on its trusted AxisStore and supply the same
// frozen scope object for the lifetime of this certificate/listener.
import { Fault } from './store.mjs';
import { createDurableRemoteDeviceIdentityRegistry, createRemoteCredentialRenewalFixture, assertRemoteIdentitySchemaVersion, REMOTE_RENEWAL_FIXTURE_VERSION, remoteWorkspaceGuardSchemaPresent } from './remote_device_identity_registry.mjs';
import { createRemoteTransport, certificateFingerprint, remoteRoute, parseRemoteHistoryPath } from './remote_transport.mjs';

const FIELDS=['endpoint','tlsFingerprint','runtimeId','journalId'];
const secureFaults=Object.freeze({
  invalid_invitation:[400,'Invalid remote enrollment request'],
  invalid_pair:[400,'Invalid remote enrollment request'],
  invitation_denied:[401,'Invitation expired, used or invalid'],
  identity_exists:[409,'Installation already paired; request explicit recovery'],
  target_denied:[403,'Enrollment target denied'],
  target_changed:[409,'Enrollment target changed; request a fresh invitation'],
  scope_denied:[403,'Remote enrollment scope denied'],
  clock_unavailable:[503,'Remote enrollment temporarily unavailable'],
  renewal_denied:[401,'Remote renewal denied'],
  renewal_capacity:[429,'Remote renewal temporarily unavailable'],
});
function knownFault(error){
  // Only fixed registry errors are permitted through the transport's Fault
  // response. Unexpected storage/transaction errors propagate to its generic
  // unknown-outcome handler, never echo SQLite text, values, keys or tokens.
  if(error instanceof Fault)throw error;
  const code=error instanceof Error?error.message:'';
  if(Object.hasOwn(secureFaults,code)){
    const [status,message]=secureFaults[code];throw new Fault(status,code,message);
  }
  throw error;
}
const CREDENTIAL_ONLY_MARKER='remote_credential_only_fixture_v1';
const CREDENTIAL_ONLY_TABLE='axis_remote_credential_only_fixture_v1';
const CREDENTIAL_ONLY_SQL=`CREATE TABLE ${CREDENTIAL_ONLY_TABLE}(
  singleton INTEGER PRIMARY KEY CHECK(singleton=1),
  journal_id TEXT NOT NULL CHECK(length(journal_id)=64)
) STRICT`;
// This durable marker only narrows an explicitly disposable v10 fixture.
// It confers no production, LAN, migration or workbench authority. A fresh
// fixture has the one built-in assistant seed and zero prior business work.
function credentialOnlyProfile(store,requested,{initializing=false}={}){
  const db=store.db;
  const marker=()=>db.prepare('SELECT value FROM axis_metadata WHERE key=?').get(CREDENTIAL_ONLY_MARKER);
  const schema=()=>db.prepare('SELECT type,sql FROM sqlite_schema WHERE name=?').get(CREDENTIAL_ONLY_TABLE);
  const noBusiness=()=>['pair_codes','decisions','effects','actions','workspace_requests'].every(name=>
    db.prepare('SELECT count(*) AS n FROM '+name).get().n===0) &&
    db.prepare('SELECT count(*) AS n FROM workspace_projects').get().n===1 &&
    db.prepare("SELECT count(*) AS n FROM workspace_projects WHERE id='axis-demo'").get().n===1 &&
    db.prepare('SELECT count(*) AS n FROM workspace_sessions').get().n===1 &&
    db.prepare('SELECT count(*) AS n FROM sessions').get().n===1 &&
    db.prepare('SELECT count(*) AS n FROM workspace_messages').get().n===1 &&
    db.prepare("SELECT count(*) AS n FROM workspace_messages WHERE role='assistant' AND action_id IS NULL").get().n===1;
  const noLegacy=()=>!db.prepare('SELECT 1 FROM devices d LEFT JOIN axis_remote_device_identity_v2 i ON i.actor_id=d.id WHERE i.actor_id IS NULL LIMIT 1').get();
  if(!requested){if(marker()||schema())throw Error('credential_only_fixture_required');return;}
  if(store.remoteCredentialRenewalFixture!==true||db.prepare('PRAGMA user_version').get().user_version!==REMOTE_RENEWAL_FIXTURE_VERSION)
    throw Error('credential_only_fixture_required');
  if(initializing&&marker()===undefined&&schema()===undefined){
    store.transaction(()=>{
      if(marker()||schema()||!noBusiness()||db.prepare('SELECT count(*) AS n FROM devices').get().n!==0)
        throw Error('credential_only_fixture_not_fresh');
      db.exec(CREDENTIAL_ONLY_SQL);
      db.prepare(`INSERT INTO ${CREDENTIAL_ONLY_TABLE}(singleton,journal_id) VALUES(1,?)`).run(store.journalId);
      db.prepare('INSERT INTO axis_metadata(key,value) VALUES(?,?)').run(CREDENTIAL_ONLY_MARKER,store.journalId);
    });
  }
  const definition=schema();
  if(marker()?.value!==store.journalId||definition?.type!=='table'||definition.sql!==CREDENTIAL_ONLY_SQL||
    db.prepare(`SELECT journal_id FROM ${CREDENTIAL_ONLY_TABLE} WHERE singleton=1`).get()?.journal_id!==store.journalId||
    !noBusiness()||!noLegacy())throw Error('credential_only_fixture_required');
}

// Managed disposable fixture admission shares the exact durable profile
// validation with the HTTPS bridge. The read-only variant cannot regenerate
// missing indicators; the initialization variant still requires a fresh v10
// fixture and the original transaction guard.
export function assertCredentialOnlyFixtureProfile(db,journalId,requested){
  if(typeof requested!=='boolean')throw Error('credential_only_fixture_required');
  credentialOnlyProfile({db,journalId,remoteCredentialRenewalFixture:true},requested);
}
export function prepareCredentialOnlyFixtureProfile(store){
  credentialOnlyProfile(store,true,{initializing:true});
}

export function createRemoteStoreBridgeV2({store,key,certificate,getScope,allowTestLoopback=false,enableRenewalFixture=false,credentialOnlyFixture=false}){
  if(typeof credentialOnlyFixture!=='boolean'||(credentialOnlyFixture&&enableRenewalFixture!==true))throw Error('credential_only_fixture_required');
  if(typeof enableRenewalFixture!=='boolean'||(enableRenewalFixture&&allowTestLoopback!==true)||
     (store.db.prepare('PRAGMA user_version').get().user_version===REMOTE_RENEWAL_FIXTURE_VERSION)!==enableRenewalFixture)throw Error('renewal_fixture_only');
  // A guarded internal journal must not be reachable through the legacy
  // broad V2 business routes. No alternate listener or implicit downgrade.
  if(enableRenewalFixture&&remoteWorkspaceGuardSchemaPresent(store.db))throw Error('workspace_guard_internal_only');
  const registry=createDurableRemoteDeviceIdentityRegistry(store,{allowTestLoopback});
  const renewal=enableRenewalFixture?createRemoteCredentialRenewalFixture(store,{allowTestLoopback}):null;
  credentialOnlyProfile(store,credentialOnlyFixture,{initializing:true});
  const fingerprint=certificateFingerprint(certificate);
  const bound=actorId=>!!store.db.prepare('SELECT 1 AS yes FROM axis_remote_device_identity_v2 WHERE actor_id=?').get(actorId);
  let scope=null,closed=false;
  function currentScope(){
    if(closed)return null;
    try{
      assertRemoteIdentitySchemaVersion(store.db);
      credentialOnlyProfile(store,credentialOnlyFixture);
      if((store.db.prepare('PRAGMA user_version').get().user_version===REMOTE_RENEWAL_FIXTURE_VERSION)!==enableRenewalFixture||
        (enableRenewalFixture&&remoteWorkspaceGuardSchemaPresent(store.db)))throw Error();
    }catch{closeEnrollment();return null;}
    const candidate=getScope();
    if(!candidate||!Object.isFrozen(candidate)||Reflect.ownKeys(candidate).length!==FIELDS.length||
       FIELDS.some(k=>!Object.hasOwn(Object.getOwnPropertyDescriptor(candidate,k)??{},'value'))||
       candidate.runtimeId!==store.runtimeId||candidate.journalId!==store.journalId||
       candidate.tlsFingerprint!==fingerprint||(enableRenewalFixture&&!/^https:\/\/127\.0\.0\.1:[0-9]+$/.test(candidate.endpoint))||(scope!==null&&candidate!==scope)){
      if(scope!==null)closeEnrollment();
      return null;
    }
    if(scope===null)scope=candidate;
    return scope;
  }
  function requireScope(){
    const actual=currentScope();
    if(!actual)throw new Fault(503,'scope_unavailable','Remote enrollment scope unavailable');
    return actual;
  }
  function issueInvitation(adminBearer,options){
    store.admin(store.auth(adminBearer));
    if(credentialOnlyFixture&&options?.mode==='bind-legacy')throw new Fault(403,'route_denied','Remote route denied');
    try{return registry.issue(adminBearer,requireScope(),options);}
    catch(error){knownFault(error);}
  }
  function onPairRequest(data){
    const actual=requireScope();
    if(!data||data.invitation?.v!==2||!['enroll','rotate'].includes(data.invitation.mode))
      throw new Fault(400,'invalid_pair','Invalid remote enrollment request');
    try{return registry.consume(data,actual);}
    catch(error){knownFault(error);}
  }
  function onLegacyBindRequest(data,legacyBearer){
    const actual=requireScope();
    if(!data||data.invitation?.v!==2||data.invitation.mode!=='bind-legacy')
      throw new Fault(400,'invalid_pair','Invalid remote enrollment request');
    // This handler is reachable ONLY through the distinct v2 bind route.
    // Authenticate a current v1 bearer over the exact TLS scope before any
    // invitation can be consumed. Do not permit admin tokens, target aliases,
    // or existing v2 bound actors. Durable registry rechecks inside tx.
    const actor=store.auth(legacyBearer,{remoteScope:actual});
    if(actor.role!=='approver'||!actor.id.startsWith('remote-')||
       actor.id!==data.invitation.target||bound(actor.id))
      throw new Fault(401,'unauthorized','Legacy enrollment authorization denied');
    try{return registry.consume(data,actual,{legacyBearer});}
    catch(error){knownFault(error);}
  }
  function authorize(token){
    const actual=requireScope();
    try{renewal?.checkClock();}catch(error){knownFault(error);}
    const actor=store.auth(token,{remoteScope:actual});
    if(actor.role!=='approver'||!actor.id.startsWith('remote-')||!bound(actor.id))
      throw new Fault(401,'unauthorized','V2 device authorization required');
    return actor;
  }
  function onApproverRequest({actor,method,path,data}){
    if(!currentScope()||actor.role!=='approver'||!actor.id.startsWith('remote-')||!bound(actor.id)||
       remoteRoute(method,path,{historyEnabled:true,pairingVersion:2})!=='approver')
      throw new Fault(403,'route_denied','Remote actor or scope denied');
    // Same exact existing local journal business paths; still only demo
    // operation scope. This bridge does not add real engine/project authority.
    if(method==='GET'){
      const history=parseRemoteHistoryPath(path);
      if(history)return {status:200,body:store.workbench.history(history.sessionId,history.beforeSeq,history.limit)};
      return {status:200,body:store.snapshot(actor,new URL(path,'https://127.0.0.1').searchParams.get('sessionId'))};
    }
    if(path==='/api/recovery/lookup')return {status:200,body:store.recovery(actor,data)};
    const message=/^\/api\/sessions\/([a-zA-Z0-9-]+)\/messages$/.exec(path);
    if(message)return {status:201,body:store.workbench.send(actor,message[1],data)};
    const decision=/^\/api\/actions\/([a-zA-Z0-9-]+)\/decisions$/.exec(path);
    if(decision)return {status:200,body:store.decide(actor,decision[1],data)};
    throw new Fault(403,'route_denied','Remote route denied');
  }
  function renew(method,...args){
    if(!renewal)throw new Fault(403,'route_denied','Remote renewal unavailable');
    try{
      const scope=requireScope();
      return ['grant','disable','readGrant'].includes(method)?renewal[method](args[0],scope,args[1]):renewal[method](args[0],scope);
    }catch(error){knownFault(error);}
  }
  const server=createRemoteTransport({key,certificate,getScope:currentScope,authorize,onPairRequest,
    ...(credentialOnlyFixture?{}:{onLegacyBindRequest,onApproverRequest}),allowTestLoopback,historyEnabled:!credentialOnlyFixture,
    pairingVersion:2,renewalEnabled:enableRenewalFixture,credentialOnly:credentialOnlyFixture,
    ...(renewal?{onRenewalStart:data=>renew('start',data),onRenewalComplete:data=>renew('complete',data),onCredentialStatus:token=>renew('status',token)}:{})});
  function closeEnrollment(){closed=true;registry.close();renewal?.close();}
  server.on('close',closeEnrollment);
  return Object.freeze({server,issueInvitation,closeEnrollment,...(renewal?{grantRenewal:(token,data)=>renew('grant',token,data),disableRenewal:(token,data)=>renew('disable',token,data),readRenewalGrant:(token,data)=>renew('readGrant',token,data),readRenewalDevices:token=>renew('readDevices',token)}:{})});
}
