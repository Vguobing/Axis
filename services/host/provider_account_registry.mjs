// Isolated metadata-only provider account registry, deliberately not imported
// by AxisHost, routes, Flutter or user DB migration. Trusted caller supplies
// a dedicated private SQLite connection, authenticated local identity and exact
// management intent; no credential storage/read, provider calls or discovery.
// DeepSeek only has an implemented balance *contract*, not a verified account,
// provider-scoped key, model capability or live meter. New providers require
// separately reviewed official adapters; labels/aliases are never identities.
import {randomUUID} from 'node:crypto';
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
const schemas={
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
export function createProviderAccountRegistry({db,mode,runtimeId,journalId,authenticateLocalAdmin,approveIntent,verifyNativeBinding,clock=Date.now}={}){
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
    if(rows.length!==1||m.singleton!==1||m.version!==1||m.runtime_id!==runtimeId||m.journal_id!==journalId||
       !time(m.last_seen)||![0,1].includes(m.clock_fault))fail('invalid_registry');
    return m;
  }
  function txn(fn){
    if(poisoned)fail('registry_unavailable');
    let began=false;
    try{
      requireDurability();
      db.exec('BEGIN IMMEDIATE');began=true;requireDurability();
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
      db.prepare('INSERT INTO axis_provider_meta VALUES(1,1,?,?,?,0)').run(runtimeId,journalId,t);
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
  function authorize(context,ownerId,operation,input){
    if(!match(input.intentId,KEY))fail('invalid_request');
    const proposal=Object.freeze({operation,ownerId,runtimeId,journalId,...input});
    if(sync(approveIntent,context,proposal)!==true||owner(context)!==ownerId)fail('consent_denied');
    if(db.prepare('SELECT 1 FROM axis_provider_intents WHERE intent_id=?').get(input.intentId))fail('intent_consumed');
    if(count('axis_provider_intents')>=MAX_INTENTS)fail('capacity');
  }
  // Savepoint isolates mutation rollback from persisted monotonic clock.
  function mutate(context,operation,input,fn){
    const ownerId=owner(context);
    return transact(at=>{
      authorize(context,ownerId,operation,input);
      db.exec('SAVEPOINT provider_operation');
      try{
        const value=fn(ownerId,at);
        if(owner(context)!==ownerId)fail('local_admin_required');
        db.prepare('INSERT INTO axis_provider_intents VALUES(?,?,?,?)').run(input.intentId,ownerId,operation,at);
        db.exec('RELEASE provider_operation');return value;
      }catch(error){
        db.exec('ROLLBACK TO provider_operation');db.exec('RELEASE provider_operation');throw error;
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
  function beginAdd(context,value){
    const i=exactInput(value,['provider','intentId']);if(!provider(i.provider))fail('unsupported_provider');
    return mutate(context,'add_begin',i,(ownerId,at)=>{
      const pending=db.prepare("SELECT count(*) AS n FROM axis_provider_attempts WHERE mode='add' AND state='pending'").get().n;
      if(count('axis_provider_accounts')+pending>=MAX_ACCOUNTS)fail('capacity');
      return newAttempt(ownerId,'account-'+randomUUID(),i.provider,'add',1,at);
    });
  }
  function beginReauthorize(context,value){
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
    });
  }
  function complete(context,value){
    const i=exactInput(value,['attemptId','credentialRef','authorizationExpiresAt','intentId']);
    if(!match(i.attemptId,KEY)||!match(i.credentialRef,REF)||!time(i.authorizationExpiresAt))fail('invalid_request');
    return mutate(context,'binding_complete',i,(ownerId,at)=>{
      const a=attempt(i.attemptId);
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
    });
  }
  function cancel(context,value){
    const i=exactInput(value,['attemptId','intentId']);if(!match(i.attemptId,KEY))fail('invalid_request');
    return mutate(context,'attempt_cancel',i,(ownerId,at)=>{
      const a=attempt(i.attemptId);if(!a||a.owner_id!==ownerId||a.state!=='pending')fail('attempt_denied');
      if(a.mode==='reauthorize'){
        const r=row(a.account_ref);
        if(!r||r.state!=='reauthorizing'||r.epoch+1!==a.expected_epoch)fail('state_denied');
        db.prepare("UPDATE axis_provider_accounts SET state='disabled',updated_at=? WHERE account_ref=?").run(at,a.account_ref);
      }
      db.prepare("UPDATE axis_provider_attempts SET state='cancelled' WHERE attempt_id=?").run(a.attempt_id);
      return publicAttempt(attempt(a.attempt_id));
    });
  }
  function alter(context,value,target){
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
    });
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
  return Object.freeze({catalog,beginAdd,beginReauthorize,complete,cancel,
    disable:(context,value)=>alter(context,value,'disabled'),revoke:(context,value)=>alter(context,value,'revoked'),
    list,get,authorizeBalance,issueBalanceConsent,consumeBalanceConsent});
}
