// Isolated metadata-only provider account registry, deliberately not imported
// by AxisHost, routes, Flutter or user DB migration. Trusted caller supplies
// a dedicated private SQLite connection, authenticated local identity and exact
// management intent; no credential storage/read, provider calls or discovery.
// DeepSeek only has an implemented balance *contract*, not a verified account,
// provider-scoped key, model capability or live meter. New providers require
// separately reviewed official adapters; labels/aliases are never identities.
import {randomUUID,createHash} from 'node:crypto';
import {DatabaseSync} from 'node:sqlite';
import {lstatSync} from 'node:fs';
import {isAbsolute} from 'node:path';
const UUID='[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}';
const ACCOUNT=new RegExp('^account-'+UUID+'$'),REF=new RegExp('^nativecred-'+UUID+'$'),KEY=new RegExp('^'+UUID+'$');
const HEX=/^[a-f0-9]{64}$/,ACTOR=/^[A-Za-z0-9_-]{1,128}$/;
const MAX_TIME=8640000000000000,ATTEMPT_TTL=300000,CONSENT_TTL=120000;
const MAX_ACCOUNTS=128,MAX_ATTEMPTS=512,MAX_INTENTS=2048,MAX_CONSENTS=2048;
const catalog=Object.freeze({deepseek:Object.freeze({authorization:'explicit_api_key',meter:'api_prepaid_balance',implementation:'contract_only'})});
const match=(v,re)=>typeof v==='string'&&re.exec(v)?.[0]===v;
const time=v=>Number.isSafeInteger(v)&&v>=0&&v<=MAX_TIME;
const version=v=>Number.isSafeInteger(v)&&v>=0;
const provider=v=>typeof v==='string'&&Object.hasOwn(catalog,v);
const sameFields=(a,b,keys)=>!!a&&!!b&&keys.every(k=>a[k]===b[k]);
export class ProviderAccountRegistryError extends Error{
  constructor(code){super(code);this.name='ProviderAccountRegistryError';this.code=code;}
}
const fail=code=>{throw new ProviderAccountRegistryError(code);};
function object(v,keys){
  try{
    if(!v||typeof v!=='object'||![Object.prototype,null].includes(Object.getPrototypeOf(v)))return null;
    const d=Object.getOwnPropertyDescriptors(v),k=Reflect.ownKeys(d);
    if(k.length!==keys.length||keys.some(key=>!Object.hasOwn(d,key)||!Object.hasOwn(d[key],'value')))return null;
    return Object.fromEntries(keys.map(key=>[key,d[key].value]));
  }catch{return null;}
}
function sync(fn,...args){
  try{const v=fn(...args);if(v instanceof Promise){Promise.prototype.then.call(v,undefined,()=>{});return null;}return v;}catch{return null;}
}
const v1Schemas={
  axis_provider_meta:`CREATE TABLE axis_provider_meta(
    singleton INTEGER PRIMARY KEY CHECK(singleton=1), version INTEGER NOT NULL CHECK(version=1),
    runtime_id TEXT NOT NULL,journal_id TEXT NOT NULL,last_seen INTEGER NOT NULL,
    clock_fault INTEGER NOT NULL CHECK(clock_fault IN(0,1))) STRICT`,
  axis_provider_accounts:`CREATE TABLE axis_provider_accounts(
    account_ref TEXT PRIMARY KEY,owner_id TEXT NOT NULL,provider TEXT NOT NULL,
    state TEXT NOT NULL CHECK(state IN('enabled','disabled','reauthorizing','revoked')),
    epoch INTEGER NOT NULL CHECK(epoch>0),created_at INTEGER NOT NULL,updated_at INTEGER NOT NULL) STRICT`,
  axis_provider_attempts:`CREATE TABLE axis_provider_attempts(
    attempt_id TEXT PRIMARY KEY,account_ref TEXT NOT NULL,owner_id TEXT NOT NULL,provider TEXT NOT NULL,
    mode TEXT NOT NULL CHECK(mode IN('add','reauthorize')),expected_epoch INTEGER NOT NULL CHECK(expected_epoch>0),
    state TEXT NOT NULL CHECK(state IN('pending','completed','cancelled')),
    created_at INTEGER NOT NULL,expires_at INTEGER NOT NULL) STRICT`,
  axis_provider_bindings:`CREATE TABLE axis_provider_bindings(
    credential_ref TEXT PRIMARY KEY,account_ref TEXT NOT NULL REFERENCES axis_provider_accounts(account_ref),
    epoch INTEGER NOT NULL CHECK(epoch>0),expires_at INTEGER NOT NULL,UNIQUE(account_ref,epoch)) STRICT`,
  axis_provider_intents:`CREATE TABLE axis_provider_intents(
    intent_id TEXT PRIMARY KEY,owner_id TEXT NOT NULL,operation TEXT NOT NULL,committed_at INTEGER NOT NULL) STRICT`,
  axis_provider_consents:`CREATE TABLE axis_provider_consents(
    consent_id TEXT PRIMARY KEY,account_ref TEXT NOT NULL REFERENCES axis_provider_accounts(account_ref),
    owner_id TEXT NOT NULL,epoch INTEGER NOT NULL CHECK(epoch>0),expires_at INTEGER NOT NULL,
    used INTEGER NOT NULL CHECK(used IN(0,1))) STRICT`,
};
// Explicit fixture v2 only. No migration of legacy schema or live data.
const v2Schemas={...v1Schemas,
  axis_provider_meta:v1Schemas.axis_provider_meta.replace('CHECK(version=1)','CHECK(version=2)'),
  axis_provider_recovery:`CREATE TABLE axis_provider_recovery(
    intent_id TEXT PRIMARY KEY,owner_id TEXT NOT NULL,operation TEXT NOT NULL,
    binding_json TEXT NOT NULL,binding_digest TEXT NOT NULL,
    state TEXT NOT NULL CHECK(state IN('claimed','committed','rejected')),
    claimed_at INTEGER NOT NULL,terminal_at INTEGER,receipt_json TEXT) STRICT`,
  axis_provider_native_claims:`CREATE TABLE axis_provider_native_claims(
    attempt_id TEXT PRIMARY KEY REFERENCES axis_provider_attempts(attempt_id),
    intent_id TEXT NOT NULL UNIQUE REFERENCES axis_provider_recovery(intent_id),
    account_ref TEXT NOT NULL,epoch INTEGER NOT NULL CHECK(epoch>0)) STRICT`
};
const recoveryFields=Object.freeze({
  add_begin:['provider','intentId'],
  reauthorize_begin:['accountRef','expectedEpoch','intentId'],
  binding_complete:['accountRef','expectedEpoch','attemptId','authorizationExpiresAt','intentId'],
  attempt_cancel:['accountRef','expectedEpoch','attemptId','intentId'],
  disable:['accountRef','expectedEpoch','intentId'],
  revoke:['accountRef','expectedEpoch','intentId'],
});
function recoveryBinding(operation,value){
  if(!Object.hasOwn(recoveryFields,operation))fail('invalid_request');
  const p=object(value,recoveryFields[operation]);
  if(!p||!match(p.intentId,KEY)||
     (operation==='add_begin'?!provider(p.provider):!match(p.accountRef,ACCOUNT)||!version(p.expectedEpoch)||p.expectedEpoch<1)||
     (['binding_complete','attempt_cancel'].includes(operation)&&!match(p.attemptId,KEY))||
     (operation==='binding_complete'&&!time(p.authorizationExpiresAt)))fail('invalid_request');
  return Object.freeze(p);
}
function recoveryDigest(ownerId,runtimeId,journalId,operation,input){
  return createHash('sha256').update(JSON.stringify(['axis/provider-account-recovery/v2',ownerId,runtimeId,journalId,operation,recoveryFields[operation].map(k=>input[k])]),'utf8').digest('hex');
}
function receiptFor(operation,input,value){
  if(['add_begin','reauthorize_begin','attempt_cancel'].includes(operation)){
    const r=Object.freeze({kind:'attempt',attemptId:value.attemptId,accountRef:value.accountRef,credentialEpoch:value.credentialEpoch,
      mode:value.mode,state:value.state,createdAt:value.createdAt,expiresAt:value.expiresAt});
    return validateRecoveryReceipt(operation,input,r);
  }
  const r=Object.freeze({kind:'account',accountRef:value.accountRef,credentialEpoch:value.credentialEpoch,
    state:value.state,createdAt:value.createdAt,updatedAt:value.updatedAt});
  return validateRecoveryReceipt(operation,input,r);
}
function validateRecoveryReceipt(operation,input,value){
  const attempt=['add_begin','reauthorize_begin','attempt_cancel'].includes(operation);
  const keys=attempt?['kind','attemptId','accountRef','credentialEpoch','mode','state','createdAt','expiresAt']:
    ['kind','accountRef','credentialEpoch','state','createdAt','updatedAt'];
  const r=object(value,keys);
  if(!r||r.kind!==(attempt?'attempt':'account')||!match(r.accountRef,ACCOUNT)||!version(r.credentialEpoch)||r.credentialEpoch<1||
     !time(r.createdAt)||(input.accountRef!==undefined&&r.accountRef!==input.accountRef))fail('invalid_registry');
  if(attempt){
    if(!match(r.attemptId,KEY)||!['add','reauthorize'].includes(r.mode)||!time(r.expiresAt)||r.expiresAt-r.createdAt!==ATTEMPT_TTL||
       (operation==='add_begin'&&(r.mode!=='add'||r.state!=='pending'||r.credentialEpoch!==1))||
       (operation==='reauthorize_begin'&&(r.mode!=='reauthorize'||r.state!=='pending'||r.credentialEpoch!==input.expectedEpoch+1))||
       (operation==='attempt_cancel'&&(r.state!=='cancelled'||r.attemptId!==input.attemptId||r.credentialEpoch!==input.expectedEpoch)))fail('invalid_registry');
  }else{
    const state=operation==='binding_complete'?'enabled':operation==='disable'?'disabled':'revoked';
    if(r.state!==state||r.credentialEpoch!==input.expectedEpoch||!time(r.updatedAt)||r.updatedAt<r.createdAt)fail('invalid_registry');
  }
  return Object.freeze(r);
}
const normalizeSQL=s=>s.trim().replace(/;$/,'');
const metaKeys=['actorId','role','runtimeId','journalId'];
const scopeKeys=['provider','accountRef','runtimeId','credentialEpoch'];
const evidenceKeys=['attemptId','accountRef','ownerId','provider','runtimeId','journalId','credentialEpoch','credentialRef','expiresAt'];
function exactInput(v,keys){
  const parsed=object(v,keys);if(!parsed)fail('invalid_request');return parsed;
}
function publicAttempt(a){
  return Object.freeze({attemptId:a.attempt_id,accountRef:a.account_ref,provider:a.provider,mode:a.mode,
    credentialEpoch:a.expected_epoch,state:a.state,createdAt:a.created_at,expiresAt:a.expires_at});
}

/** Dedicated DB only. mode=create requires an empty schema; open requires exact
 * expected schema and runtime/journal marker. No migration, path or opening a
 * user DB. Caller owns OS permissions, backups, native credential provisioning,
 * binding verification and authenticated local context. This registry does
 * not provide physical DB anti-rollback; backed-up/cloned DB policy must be
 * resolved separately before production integration. */
export function createProviderAccountRegistry(options={}){
  return createRegistry(options,1);
}
// Only explicitly imported by isolated recovery-v2 fixtures. No legacy open.
export function createProviderAccountRegistryRecoveryV2(options={}){
  return createRegistry(options,2);
}
function createRegistry({db,mode,runtimeId,journalId,authenticateLocalAdmin,approveIntent,verifyNativeBinding,clock=Date.now}={},schemaVersion){
  const recovery=schemaVersion===2,schemas=recovery?v2Schemas:v1Schemas;
  const claimTickets=new WeakMap(),nativeDispatchAttempted=new WeakSet(),nativeAuthorized=new WeakSet();

  if(!(db instanceof DatabaseSync)||!['create','open'].includes(mode)||
     !match(runtimeId,HEX)||!match(journalId,HEX)||[authenticateLocalAdmin,approveIntent,verifyNativeBinding,clock].some(f=>typeof f!=='function'))
    fail('invalid_registry');
  let poisoned=false,fileIdentity=null;
  // Only observe the supplied connection; never set its safety PRAGMAs.
  // FULL/EXTRA synchronization with DELETE or WAL is required, not inferred
  // from a path string or from another connection's settings. Recheck before
  // and within each transaction. A local path's current identity is an extra
  // replacement check, not proof of the underlying FS/power-loss guarantees.
  function requireDurability(){
    try{
      const databases=db.prepare('PRAGMA database_list').all();
      if(databases.length!==1||databases[0].seq!==0||databases[0].name!=='main'||
         typeof databases[0].file!=='string'||!isAbsolute(databases[0].file))fail('durability_denied');
      const file=databases[0].file,stat=lstatSync(file,{bigint:true});
      if(!stat.isFile()||stat.isSymbolicLink())fail('durability_denied');
      const fingerprint={file,dev:stat.dev,ino:stat.ino};
      const journal=db.prepare('PRAGMA main.journal_mode').get()?.journal_mode;
      const synchronous=db.prepare('PRAGMA main.synchronous').get()?.synchronous;
      const fk=db.prepare('PRAGMA foreign_keys').get()?.foreign_keys;
      if(!['wal','delete'].includes(journal)||![2,3].includes(synchronous)||fk!==1||
         fileIdentity&&!sameFields(fileIdentity,fingerprint,['file','dev','ino']))fail('durability_denied');
      fileIdentity??=Object.freeze(fingerprint);
    }catch{fail('durability_denied');}
  }
  const schemaRows=()=>db.prepare("SELECT name,type,sql FROM sqlite_schema WHERE name NOT LIKE 'sqlite_%' ORDER BY name").all();
  function requireSchema(){
    const rows=schemaRows();
    if(rows.length!==Object.keys(schemas).length||rows.some(r=>r.type!=='table'||!Object.hasOwn(schemas,r.name)||
       typeof r.sql!=='string'||normalizeSQL(r.sql)!==normalizeSQL(schemas[r.name])))fail('invalid_registry');
  }
  function meta(){
    const rows=db.prepare('SELECT * FROM axis_provider_meta').all(),m=rows[0];
    if(rows.length!==1||m.singleton!==1||m.version!==schemaVersion||m.runtime_id!==runtimeId||m.journal_id!==journalId||
       !time(m.last_seen)||![0,1].includes(m.clock_fault))fail('invalid_registry');
    return m;
  }
  function txn(fn,readOnly=false){
    if(poisoned)fail('registry_unavailable');
    let began=false;
    try{
      requireDurability();
      db.exec(readOnly?'BEGIN':'BEGIN IMMEDIATE');began=true;requireDurability();
      const value=fn();requireDurability();db.exec('COMMIT');began=false;return value;
    }catch(error){
      if(began){try{db.exec('ROLLBACK');}catch{poisoned=true;}}
      if(error instanceof ProviderAccountRegistryError&&!poisoned){
        if(error.code==='durability_denied')poisoned=true;
        throw error;
      }
      poisoned=true;fail('registry_unavailable');
    }
  }
  txn(()=>{
    if(mode==='create'){
      if(schemaRows().length!==0)fail('invalid_registry');
      const t=sync(clock);if(!time(t))fail('clock_unavailable');
      for(const sql of Object.values(schemas))db.exec(sql);
      db.prepare('INSERT INTO axis_provider_meta VALUES(1,?,?,?,?,0)').run(schemaVersion,runtimeId,journalId,t);
    }
    requireSchema();meta();
  });
  const CLOCK_FAULT=Symbol('clock_fault');
  function transact(fn){
    let result;
    try{result=txn(()=>{
      requireSchema();const m=meta(),t=sync(clock);
      if(m.clock_fault||!time(t)||t<m.last_seen){
        db.prepare('UPDATE axis_provider_meta SET clock_fault=1 WHERE singleton=1').run();
        return CLOCK_FAULT;
      }
      // Persisted high-water marks across reopening. Even a denied operation
      // must not silently resurrect expired authorization after clock rollback.
      db.prepare('UPDATE axis_provider_meta SET last_seen=? WHERE singleton=1').run(t);
      try{return {value:fn(t)};}
      catch(error){if(error instanceof ProviderAccountRegistryError)return {error};throw error;}
    });}catch(error){if(error instanceof ProviderAccountRegistryError&&error.code==='invalid_registry')poisoned=true;throw error;}
    if(result===CLOCK_FAULT)fail('clock_unavailable');
    if(result.error){if(result.error.code==='invalid_registry')poisoned=true;throw result.error;}
    return result.value;
  }
  function owner(context){
    const p=object(sync(authenticateLocalAdmin,context),metaKeys);
    if(!p||p.role!=='local-admin'||p.runtimeId!==runtimeId||p.journalId!==journalId||!match(p.actorId,ACTOR))
      fail('local_admin_required');
    return p.actorId;
  }
  function proposalFor(ownerId,operation,input){return Object.freeze({operation,ownerId,runtimeId,journalId,...input});}
  function recoveryApproved(context,ownerId,operation,input){
    return sync(approveIntent,context,proposalFor(ownerId,operation,input))===true&&owner(context)===ownerId;
  }
  function recoveryRow(intentId){
    const r=db.prepare('SELECT * FROM axis_provider_recovery WHERE intent_id=?').get(intentId);
    if(!r)return null;
    try{
      if(!match(r.intent_id,KEY)||!match(r.owner_id,ACTOR)||!Object.hasOwn(recoveryFields,r.operation)||
         typeof r.binding_json!=='string'||r.binding_json.length>1024||!match(r.binding_digest,HEX)||!time(r.claimed_at)||
         !['claimed','committed','rejected'].includes(r.state))fail('invalid_registry');
      const binding=recoveryBinding(r.operation,JSON.parse(r.binding_json));
      if(binding.intentId!==r.intent_id||JSON.stringify(binding)!==r.binding_json||
         recoveryDigest(r.owner_id,runtimeId,journalId,r.operation,binding)!==r.binding_digest)fail('invalid_registry');
      const applied=db.prepare('SELECT * FROM axis_provider_intents WHERE intent_id=?').get(r.intent_id);
      let receipt=null;
      if(r.state==='committed'){
        if(!time(r.terminal_at)||r.terminal_at<r.claimed_at||!applied||applied.owner_id!==r.owner_id||
           applied.operation!==r.operation||applied.committed_at!==r.terminal_at||typeof r.receipt_json!=='string'||r.receipt_json.length>1024)
          fail('invalid_registry');
        receipt=validateRecoveryReceipt(r.operation,binding,JSON.parse(r.receipt_json));
        if(JSON.stringify(receipt)!==r.receipt_json)fail('invalid_registry');
        // Historical receipt is authoritative only with the applied intent.
        // Cross-check immutable domain anchors/chronology as corruption
        // guards; never infer an old outcome from today's mutable account.
        if(receipt.kind==='attempt'){
          const a=attempt(receipt.attemptId);
          if(!a||a.owner_id!==r.owner_id||a.account_ref!==receipt.accountRef||a.expected_epoch!==receipt.credentialEpoch||
             a.mode!==receipt.mode||a.created_at!==receipt.createdAt||a.expires_at!==receipt.expiresAt||
             (r.operation==='attempt_cancel'?(a.state!=='cancelled'||receipt.createdAt>r.terminal_at):receipt.createdAt!==r.terminal_at))
            fail('invalid_registry');
        }else{
          // No credential_ref selected during recovery lookup.
          const a=db.prepare('SELECT owner_id,epoch,created_at,updated_at FROM axis_provider_accounts WHERE account_ref=?').get(receipt.accountRef);
          if(!a||a.owner_id!==r.owner_id||!version(a.epoch)||a.epoch<receipt.credentialEpoch||
             a.created_at!==receipt.createdAt||!time(a.updated_at)||a.updated_at<receipt.updatedAt||receipt.updatedAt!==r.terminal_at)
            fail('invalid_registry');
          if(r.operation==='binding_complete'){
            const b=attempt(binding.attemptId);
            if(!b||b.owner_id!==r.owner_id||b.account_ref!==receipt.accountRef||b.expected_epoch!==receipt.credentialEpoch||b.state!=='completed'||
               !db.prepare('SELECT 1 FROM axis_provider_bindings WHERE account_ref=? AND epoch=?').get(receipt.accountRef,receipt.credentialEpoch))
              fail('invalid_registry');
          }
        }
      }else if(r.state==='rejected'){
        if(r.operation==='binding_complete'||!time(r.terminal_at)||r.terminal_at<r.claimed_at||r.receipt_json!==null||applied)fail('invalid_registry');
      }else if(r.terminal_at!==null||r.receipt_json!==null||applied)fail('invalid_registry');
      const burn=db.prepare('SELECT * FROM axis_provider_native_claims WHERE intent_id=?').get(r.intent_id);
      if(r.operation==='binding_complete'){
        if(!burn||burn.attempt_id!==binding.attemptId||burn.account_ref!==binding.accountRef||burn.epoch!==binding.expectedEpoch)fail('invalid_registry');
      }else if(burn)fail('invalid_registry');
      return {r,binding,receipt};
    }catch{fail('invalid_registry');}
  }
  function claim(context,operation,value){
    if(!recovery)fail('invalid_request');
    const input=recoveryBinding(operation,value),ownerId=owner(context);
    const bound=transact(at=>{
      if(!recoveryApproved(context,ownerId,operation,input))fail('consent_denied');
      if(recoveryRow(input.intentId)||db.prepare('SELECT 1 FROM axis_provider_intents WHERE intent_id=?').get(input.intentId))fail('intent_consumed');
      if(count('axis_provider_recovery')>=MAX_INTENTS)fail('capacity');
      if(operation==='binding_complete'){
        const a=attempt(input.attemptId);
        if(!a||a.owner_id!==ownerId||a.account_ref!==input.accountRef||a.expected_epoch!==input.expectedEpoch||
           a.state!=='pending'||a.expires_at<=at||input.authorizationExpiresAt<=at)fail('attempt_denied');
        if(db.prepare('SELECT 1 FROM axis_provider_native_claims WHERE attempt_id=?').get(input.attemptId))fail('attempt_consumed');
      }
      // Both durable claim and attempt burn are atomic. A failure cannot leave
      // a partial public claim or permit another native launch.
      db.exec('SAVEPOINT provider_claim');
      try{
        db.prepare("INSERT INTO axis_provider_recovery VALUES(?,?,?,?,?,'claimed',?,NULL,NULL)")
          .run(input.intentId,ownerId,operation,JSON.stringify(input),recoveryDigest(ownerId,runtimeId,journalId,operation,input),at);
        if(operation==='binding_complete')db.prepare('INSERT INTO axis_provider_native_claims VALUES(?,?,?,?)')
          .run(input.attemptId,input.intentId,input.accountRef,input.expectedEpoch);
        if(owner(context)!==ownerId)fail('local_admin_required');
        db.exec('RELEASE provider_claim');return true;
      }catch(error){db.exec('ROLLBACK TO provider_claim');db.exec('RELEASE provider_claim');throw error;}
    });
    if(!bound)fail('registry_unavailable');
    // Mint only AFTER actual COMMIT. Identity-only permission lives in this
    // process/registry object. Serialization, reopen or another connection
    // cannot reconstitute an execution ticket from a durable claim.
    const ticket=Object.freeze({operation,binding:input});
    claimTickets.set(ticket,Object.freeze({ownerId,operation,input}));
    return ticket;
  }
  function lookup(context,operation,value){
    if(!recovery)fail('invalid_request');
    const input=recoveryBinding(operation,value),ownerId=owner(context);
    // Strict read transaction only: no claim, mutation, stale clock write,
    // native receipt verification, provider read, rejection or auto resolution.
    return txn(()=>{
      requireSchema();const m=meta(),t=sync(clock);
      if(m.clock_fault||!time(t)||t<m.last_seen)fail('clock_unavailable');
      if(owner(context)!==ownerId)fail('local_admin_required');
      const found=recoveryRow(input.intentId);
      if(!found||found.r.owner_id!==ownerId||found.r.operation!==operation||
         found.r.binding_digest!==recoveryDigest(ownerId,runtimeId,journalId,operation,input)||
         !sameFields(found.binding,input,recoveryFields[operation]))return Object.freeze({disposition:'unknown'});
      if(owner(context)!==ownerId)fail('local_admin_required');
      if(found.r.state==='committed')return Object.freeze({disposition:'confirmed',historical:true,committedAt:found.r.terminal_at,receipt:found.receipt});
      if(found.r.state==='rejected')return Object.freeze({disposition:'rejected',historical:true,rejectedAt:found.r.terminal_at,reason:'local_no_effect'});
      return Object.freeze({disposition:'unknown'});
    },true);
  }
  function authorize(context,ownerId,operation,input){
    if(!match(input.intentId,KEY))fail('invalid_request');
    const proposal=proposalFor(ownerId,operation,input);
    if(sync(approveIntent,context,proposal)!==true||owner(context)!==ownerId)fail('consent_denied');
    if(db.prepare('SELECT 1 FROM axis_provider_intents WHERE intent_id=?').get(input.intentId))fail('intent_consumed');
    if(count('axis_provider_intents')>=MAX_INTENTS)fail('capacity');
  }
  // Savepoint isolates mutation rollback from persisted monotonic clock.
  function mutate(context,operation,input,fn,claimed=null){
    const ownerId=owner(context);
    return transact(at=>{
      if(recovery){
        if(!claimed||claimed.ownerId!==ownerId||claimed.operation!==operation||claimed.input.intentId!==input.intentId||
           !recoveryApproved(context,ownerId,operation,claimed.input))fail('consent_denied');
        const found=recoveryRow(input.intentId);
        if(!found||found.r.state!=='claimed'||found.r.owner_id!==ownerId||found.r.operation!==operation||
           !sameFields(found.binding,claimed.input,recoveryFields[operation]))fail('intent_consumed');
      }else authorize(context,ownerId,operation,input);
      db.exec('SAVEPOINT provider_operation');
      try{
        const value=fn(ownerId,at);
        if(owner(context)!==ownerId)fail('local_admin_required');
        db.prepare('INSERT INTO axis_provider_intents VALUES(?,?,?,?)').run(input.intentId,ownerId,operation,at);
        if(recovery){
          if(!recoveryApproved(context,ownerId,operation,claimed.input))fail('consent_denied');
          const receipt=receiptFor(operation,claimed.input,value);
          if(db.prepare("UPDATE axis_provider_recovery SET state='committed',terminal_at=?,receipt_json=? WHERE intent_id=? AND state='claimed'")
            .run(at,JSON.stringify(receipt),input.intentId).changes!==1)fail('invalid_registry');
        }
        db.exec('RELEASE provider_operation');return value;
      }catch(error){
        db.exec('ROLLBACK TO provider_operation');db.exec('RELEASE provider_operation');
        // Only known local domain denials AFTER complete rollback and exact
        // ongoing approval can become definite durable rejection. Native-
        // completion claims are never marked rejected on failed evidence.
        if(recovery&&operation!=='binding_complete'&&error instanceof ProviderAccountRegistryError&&
           ['state_denied','attempt_denied','capacity'].includes(error.code)&&recoveryApproved(context,ownerId,operation,claimed.input)){
          if(db.prepare("UPDATE axis_provider_recovery SET state='rejected',terminal_at=? WHERE intent_id=? AND state='claimed'")
            .run(at,input.intentId).changes!==1)fail('invalid_registry');
        }
        throw error;
      }
    });
  }
  function count(table){return db.prepare('SELECT count(*) AS n FROM '+table).get().n;}
  function row(accountRef){
    const r=db.prepare('SELECT * FROM axis_provider_accounts WHERE account_ref=?').get(accountRef);
    if(!r)return null;
    if(!match(r.account_ref,ACCOUNT)||!match(r.owner_id,ACTOR)||!provider(r.provider)||
       !['enabled','disabled','reauthorizing','revoked'].includes(r.state)||!version(r.epoch)||r.epoch<1||
       !time(r.created_at)||!time(r.updated_at)||r.created_at>r.updated_at)fail('invalid_registry');
    const b=db.prepare('SELECT * FROM axis_provider_bindings WHERE account_ref=? AND epoch=?').get(r.account_ref,r.epoch);
    if(!b||!match(b.credential_ref,REF)||!time(b.expires_at)||b.account_ref!==r.account_ref||b.epoch!==r.epoch)fail('invalid_registry');
    return {...r,binding:b};
  }
  function attempt(id){
    const a=db.prepare('SELECT * FROM axis_provider_attempts WHERE attempt_id=?').get(id);
    if(!a)return null;
    if(!match(a.attempt_id,KEY)||!match(a.account_ref,ACCOUNT)||!match(a.owner_id,ACTOR)||!provider(a.provider)||
       !['add','reauthorize'].includes(a.mode)||!['pending','completed','cancelled'].includes(a.state)||
       !version(a.expected_epoch)||a.expected_epoch<1||!time(a.created_at)||!time(a.expires_at)||a.expires_at-a.created_at!==ATTEMPT_TTL)
      fail('invalid_registry');
    return a;
  }
  function current(ownerId,accountRef,at){
    if(!match(accountRef,ACCOUNT))return null;
    const r=row(accountRef);
    if(!r||r.owner_id!==ownerId||r.state!=='enabled'||r.binding.expires_at<=at)return null;
    return Object.freeze({provider:r.provider,accountRef:r.account_ref,runtimeId,credentialEpoch:r.epoch,
      credentialRef:r.binding.credential_ref,expiresAt:r.binding.expires_at});
  }
  function publicAccount(r,at){
    return Object.freeze({accountRef:r.account_ref,provider:r.provider,state:r.state,
      credentialEpoch:r.epoch,createdAt:r.created_at,updatedAt:r.updated_at,
      authorization:r.state!=='enabled'?'not_authorized':r.binding.expires_at<=at?'expired':'configured_not_verified',
      providerIdentity:'unknown',plan:'unknown',meterStatus:'unknown',balance:null,tokenUsage:null});
  }
  function newAttempt(ownerId,accountRef,p,attemptMode,expectedEpoch,at){
    if(count('axis_provider_attempts')>=MAX_ATTEMPTS||at>MAX_TIME-ATTEMPT_TTL)fail('capacity');
    const id=randomUUID();
    db.prepare('INSERT INTO axis_provider_attempts VALUES(?,?,?,?,?,?,\'pending\',?,?)')
      .run(id,accountRef,ownerId,p,attemptMode,expectedEpoch,at,at+ATTEMPT_TTL);
    return publicAttempt(attempt(id));
  }
  function beginAdd(context,value,claimed=null){
    const i=exactInput(value,['provider','intentId']);if(!provider(i.provider))fail('unsupported_provider');
    return mutate(context,'add_begin',i,(ownerId,at)=>{
      const pending=db.prepare("SELECT count(*) AS n FROM axis_provider_attempts WHERE mode='add' AND state='pending'").get().n;
      if(count('axis_provider_accounts')+pending>=MAX_ACCOUNTS)fail('capacity');
      return newAttempt(ownerId,'account-'+randomUUID(),i.provider,'add',1,at);
    },claimed);
  }
  function beginReauthorize(context,value,claimed=null){
    const i=exactInput(value,['accountRef','expectedEpoch','intentId']);
    if(!match(i.accountRef,ACCOUNT)||!version(i.expectedEpoch))fail('invalid_request');
    return mutate(context,'reauthorize_begin',i,(ownerId,at)=>{
      const r=row(i.accountRef);
      if(!r||r.owner_id!==ownerId||r.epoch!==i.expectedEpoch||!['enabled','disabled'].includes(r.state)||r.epoch===Number.MAX_SAFE_INTEGER)
        fail('state_denied');
      // Pending replacement invalidates old reads immediately; cancellation
      // leaves disabled, never silently resurrects prior credentials.
      db.prepare("UPDATE axis_provider_accounts SET state='reauthorizing',updated_at=? WHERE account_ref=?").run(at,r.account_ref);
      return newAttempt(ownerId,r.account_ref,r.provider,'reauthorize',r.epoch+1,at);
    },claimed);
  }
  function complete(context,value,claimed=null){
    const i=exactInput(value,['attemptId','credentialRef','authorizationExpiresAt','intentId']);
    if(!match(i.attemptId,KEY)||!match(i.credentialRef,REF)||!time(i.authorizationExpiresAt))fail('invalid_request');
    return mutate(context,'binding_complete',i,(ownerId,at)=>{
      const a=attempt(i.attemptId);
      if(recovery&&(!a||!claimed||a.account_ref!==claimed.input.accountRef||a.expected_epoch!==claimed.input.expectedEpoch))fail('attempt_denied');
      if(!a||a.owner_id!==ownerId||a.state!=='pending'||a.expires_at<=at)fail('attempt_denied');
      const binding=Object.freeze({attemptId:a.attempt_id,accountRef:a.account_ref,ownerId,
        provider:a.provider,runtimeId,journalId,credentialEpoch:a.expected_epoch,credentialRef:i.credentialRef,expiresAt:i.authorizationExpiresAt});
      // Native callback is responsible for exact trusted provisioning evidence,
      // never return a key or assert provider login from a selected reference.
      const e=object(sync(verifyNativeBinding,binding),evidenceKeys);
      if(!e||!sameFields(e,binding,evidenceKeys)||!time(e.expiresAt)||e.expiresAt<=at)
        fail('native_binding_denied');
      if(db.prepare('SELECT 1 FROM axis_provider_bindings WHERE credential_ref=?').get(i.credentialRef))fail('credential_reference_used');
      if(a.mode==='add'){
        if(row(a.account_ref)||count('axis_provider_accounts')>=MAX_ACCOUNTS)fail('state_denied');
        db.prepare("INSERT INTO axis_provider_accounts VALUES(?,?,?,'enabled',1,?,?)").run(a.account_ref,ownerId,a.provider,at,at);
      }else{
        const r=row(a.account_ref);
        if(!r||r.owner_id!==ownerId||r.provider!==a.provider||r.state!=='reauthorizing'||r.epoch+1!==a.expected_epoch)
          fail('state_denied');
        db.prepare("UPDATE axis_provider_accounts SET state='enabled',epoch=?,updated_at=? WHERE account_ref=?")
          .run(a.expected_epoch,at,a.account_ref);
      }
      db.prepare('INSERT INTO axis_provider_bindings VALUES(?,?,?,?)').run(i.credentialRef,a.account_ref,a.expected_epoch,e.expiresAt);
      db.prepare("UPDATE axis_provider_attempts SET state='completed' WHERE attempt_id=?").run(a.attempt_id);
      return publicAccount(row(a.account_ref),at);
    },claimed);
  }
  function cancel(context,value,claimed=null){
    const i=exactInput(value,['attemptId','intentId']);if(!match(i.attemptId,KEY))fail('invalid_request');
    return mutate(context,'attempt_cancel',i,(ownerId,at)=>{
      const a=attempt(i.attemptId);
      if(recovery&&(!a||!claimed||a.account_ref!==claimed.input.accountRef||a.expected_epoch!==claimed.input.expectedEpoch))fail('attempt_denied');if(!a||a.owner_id!==ownerId||a.state!=='pending')fail('attempt_denied');
      if(a.mode==='reauthorize'){
        const r=row(a.account_ref);
        if(!r||r.state!=='reauthorizing'||r.epoch+1!==a.expected_epoch)fail('state_denied');
        db.prepare("UPDATE axis_provider_accounts SET state='disabled',updated_at=? WHERE account_ref=?").run(at,a.account_ref);
      }
      db.prepare("UPDATE axis_provider_attempts SET state='cancelled' WHERE attempt_id=?").run(a.attempt_id);
      return publicAttempt(attempt(a.attempt_id));
    },claimed);
  }
  function alter(context,value,target,claimed=null){
    const i=exactInput(value,['accountRef','expectedEpoch','intentId']);
    if(!match(i.accountRef,ACCOUNT)||!version(i.expectedEpoch))fail('invalid_request');
    return mutate(context,target==='revoked'?'revoke':'disable',i,(ownerId,at)=>{
      const r=row(i.accountRef);
      if(!r||r.owner_id!==ownerId||r.epoch!==i.expectedEpoch||r.state==='revoked')fail('state_denied');
      if(target==='disabled'&&r.state==='disabled')fail('state_denied');
      db.prepare("UPDATE axis_provider_attempts SET state='cancelled' WHERE account_ref=? AND state='pending'").run(r.account_ref);
      db.prepare('UPDATE axis_provider_accounts SET state=?,updated_at=? WHERE account_ref=?').run(target,at,r.account_ref);
      // Local permission removal only. No deletion, outside-provider logout,
      // key revoke or native storage access. Ref tombstone remains unique.
      return publicAccount(row(r.account_ref),at);
    },claimed);
  }
  function list(context){
    const id=owner(context);return transact(at=>{
      if(owner(context)!==id)fail('local_admin_required');
      return Object.freeze(db.prepare('SELECT account_ref FROM axis_provider_accounts WHERE owner_id=? ORDER BY created_at,account_ref').all(id)
        .map(r=>publicAccount(row(r.account_ref),at)));
    });
  }
  function get(context,id){
    if(!match(id,ACCOUNT))fail('invalid_request');const ownerId=owner(context);
    return transact(at=>{if(owner(context)!==ownerId)fail('local_admin_required');const r=row(id);return r?.owner_id===ownerId?publicAccount(r,at):null;});
  }
  // Internal host adapter only. Never serialize this result to Flutter or
  // ordinary remote approver devices. Compatible with DeepSeek gate input.
  function authorizeBalance(context,id){
    const ownerId=owner(context);
    return transact(at=>{if(owner(context)!==ownerId)fail('local_admin_required');return current(ownerId,id,at);});
  }
  function issueBalanceConsent(context,value){
    const i=exactInput(value,['accountRef','expectedEpoch','intentId']);
    if(!match(i.accountRef,ACCOUNT)||!version(i.expectedEpoch))fail('invalid_request');
    return mutate(context,'balance_read_once',i,(ownerId,at)=>{
      const a=current(ownerId,i.accountRef,at);
      if(!a||a.credentialEpoch!==i.expectedEpoch)fail('authorization_denied');
      if(count('axis_provider_consents')>=MAX_CONSENTS||at>MAX_TIME-CONSENT_TTL)fail('capacity');
      const consentId=randomUUID(),expiresAt=Math.min(a.expiresAt,at+CONSENT_TTL);
      db.prepare('INSERT INTO axis_provider_consents VALUES(?,?,?,?,?,0)').run(consentId,a.accountRef,ownerId,a.credentialEpoch,expiresAt);
      return Object.freeze({accountRef:a.accountRef,consentId,expiresAt});
    });
  }
  function consumeBalanceConsent(context,value){
    const i=object(value,['scope','consentId']),s=i&&object(i.scope,scopeKeys);
    if(!s||!match(i.consentId,KEY)||!match(s.accountRef,ACCOUNT)||s.runtimeId!==runtimeId||!provider(s.provider)||!version(s.credentialEpoch))return false;
    const ownerId=owner(context);
    return transact(at=>{
      if(owner(context)!==ownerId)fail('local_admin_required');
      const a=current(ownerId,s.accountRef,at);
      if(!a||!sameFields(a,s,scopeKeys))return false;
      return db.prepare('UPDATE axis_provider_consents SET used=1 WHERE consent_id=? AND account_ref=? AND owner_id=? AND epoch=? AND used=0 AND expires_at>?')
        .run(i.consentId,s.accountRef,ownerId,s.credentialEpoch,at).changes===1;
    });
  }
  function authorizeNativeDispatch(context,ticket){
    if(!recovery||!ticket||typeof ticket!=='object')fail('invalid_request');
    const claimed=claimTickets.get(ticket);
    if(!claimed||claimed.operation!=='binding_complete'||nativeDispatchAttempted.has(ticket))fail('intent_consumed');
    // Consume before any authorization, even a declined or stale dispatch.
    nativeDispatchAttempted.add(ticket);
    const ownerId=owner(context),p=claimed.input;
    if(ownerId!==claimed.ownerId)fail('local_admin_required');
    const scope=transact(at=>{
      if(!recoveryApproved(context,ownerId,claimed.operation,p))fail('consent_denied');
      const found=recoveryRow(p.intentId),a=attempt(p.attemptId);
      if(!found||found.r.state!=='claimed'||found.r.owner_id!==ownerId||found.r.operation!==claimed.operation||
         !sameFields(found.binding,p,recoveryFields[claimed.operation]))fail('intent_consumed');
      if(!a||a.owner_id!==ownerId||a.account_ref!==p.accountRef||a.expected_epoch!==p.expectedEpoch||
         a.state!=='pending'||a.expires_at<=at||p.authorizationExpiresAt<=at)fail('attempt_denied');
      if(!recoveryApproved(context,ownerId,claimed.operation,p))fail('consent_denied');
      return Object.freeze({provider:a.provider,ownerId,runtimeId,journalId,accountRef:a.account_ref,attemptId:a.attempt_id,
        credentialEpoch:a.expected_epoch,attemptExpiresAt:a.expires_at,authorizationExpiresAt:p.authorizationExpiresAt,intentId:p.intentId});
    });
    // Only after the high-water transaction commits. The future private IPC
    // adapter must independently maintain current lifecycle policy; this is
    // the one-shot local registry authorization, not an IPC signing authority.
    nativeAuthorized.add(ticket);return scope;
  }
  function execute(context,ticket,privateEvidence){
    if(!recovery||!ticket||(typeof ticket!=='object'))fail('invalid_request');
    const claimed=claimTickets.get(ticket);
    // Burn in-memory execution identity before anything else. A wrong caller,
    // unexpected failure, or restart cannot replay the durable claim.
    if(!claimed)fail('intent_consumed');
    claimTickets.delete(ticket);
    if(owner(context)!==claimed.ownerId)fail('local_admin_required');
    const p=claimed.input;
    if(claimed.operation==='binding_complete'){
      if(!nativeAuthorized.has(ticket))fail('native_binding_denied');
      nativeAuthorized.delete(ticket);
      const e=object(privateEvidence,['credentialRef']);
      if(!e||!match(e.credentialRef,REF))fail('native_binding_denied');
      return complete(context,{attemptId:p.attemptId,credentialRef:e.credentialRef,authorizationExpiresAt:p.authorizationExpiresAt,intentId:p.intentId},claimed);
    }
    if(privateEvidence!==undefined)fail('invalid_request');
    switch(claimed.operation){
      case 'add_begin':return beginAdd(context,p,claimed);
      case 'reauthorize_begin':return beginReauthorize(context,p,claimed);
      case 'attempt_cancel':return cancel(context,{attemptId:p.attemptId,intentId:p.intentId},claimed);
      case 'disable':return alter(context,p,'disabled',claimed);
      case 'revoke':return alter(context,p,'revoked',claimed);
      default:fail('invalid_request');
    }
  }
  // Recovery v2 exposes only management claims/execution and recovery reads.
  // No balance consent/privileged private-ref read or legacy mutation bypass.
  if(recovery)return Object.freeze({catalog,claim,authorizeNativeDispatch,execute,lookup,list,get});
  return Object.freeze({catalog,beginAdd,beginReauthorize,complete,cancel,
    disable:(context,value)=>alter(context,value,'disabled'),revoke:(context,value)=>alter(context,value,'revoked'),
    list,get,authorizeBalance,issueBalanceConsent,consumeBalanceConsent});
}
