import test from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {mkdtempSync,rmSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {randomUUID} from 'node:crypto';
import {spawnSync} from 'node:child_process';
import {createProviderAccountRegistry} from '../services/host/provider_account_registry.mjs';
import {createProviderAccountRegistryRecoveryV2} from '../services/host/provider_account_registry_recovery_v2.mjs';
const runtimeId='a'.repeat(64),journalId='b'.repeat(64),at=1800000000000;
const denied=code=>e=>e.code===code&&e.message===code;
const unknown={disposition:'unknown'};
const hidden=value=>assert.doesNotMatch(JSON.stringify(value),/nativecred-|credentialRef|apiKey|balance|tokenUsage|persistentRef/);
function fixture(t){
 const dir=mkdtempSync(join(tmpdir(),'axis-provider-recovery-v2-')),path=join(dir,'synthetic.sqlite');
 const a={},b={},remote={},auth=new Map([[a,{actorId:'owner-a',role:'local-admin',runtimeId,journalId}],
   [b,{actorId:'owner-b',role:'local-admin',runtimeId,journalId}],[remote,{actorId:'remote',role:'approver',runtimeId,journalId}]]);
 let db,reg,now=at,reads=0,dropOnNative=false,loseApprovalOnNative=false;
 const approved=new Map(),native=new Map(),connections=[];
 const options=()=>({runtimeId,journalId,authenticateLocalAdmin:ctx=>auth.get(ctx),
   approveIntent:(ctx,p)=>approved.get(p.intentId)?.ctx===ctx&&JSON.stringify(approved.get(p.intentId)?.proposal)===JSON.stringify(p),
   verifyNativeBinding:e=>{reads++;if(dropOnNative)auth.delete(a);if(loseApprovalOnNative)approved.clear();return native.get(e.credentialRef);},
   clock:()=>now});
 function open(mode){
   db=new DatabaseSync(path);db.exec('PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON');connections.push(db);
   reg=createProviderAccountRegistryRecoveryV2({db,mode,...options()});
 }
 open('create');t.after(()=>{for(const d of connections)try{d.close()}catch{}rmSync(dir,{recursive:true,force:true});});
 function approve(ctx,operation,body,intentId=randomUUID()){
   const input={...body,intentId};
   // Canonical field order follows exact operation declaration.
   approved.set(intentId,{ctx,proposal:{operation,ownerId:auth.get(ctx)?.actorId,runtimeId,journalId,...input}});
   return input;
 }
 function begin(ctx=a){
   const p=approve(ctx,'add_begin',{provider:'deepseek'}),ticket=reg.claim(ctx,'add_begin',p);
   return {p,ticket,result:reg.execute(ctx,ticket)};
 }
 function bindInput(ctx,attempt){
   return approve(ctx,'binding_complete',{accountRef:attempt.accountRef,expectedEpoch:attempt.credentialEpoch,
     attemptId:attempt.attemptId,authorizationExpiresAt:now+600000});
 }
 function evidence(ctx,attempt,p,override={}){
   const credentialRef='nativecred-'+randomUUID();
   native.set(credentialRef,{accountRef:attempt.accountRef,attemptId:attempt.attemptId,ownerId:auth.get(ctx)?.actorId,provider:'deepseek',
     runtimeId,journalId,credentialEpoch:attempt.credentialEpoch,credentialRef,expiresAt:p.authorizationExpiresAt,...override});
   return {credentialRef};
 }
 function bind(ctx,attempt){
   const p=bindInput(ctx,attempt),ticket=reg.claim(ctx,'binding_complete',p);
   reg.authorizeNativeDispatch(ctx,ticket);
   const ev=evidence(ctx,attempt,p);return {p,ticket,result:reg.execute(ctx,ticket,ev),ev};
 }
 function action(ctx,op,input){
   const p=approve(ctx,op,input),ticket=reg.claim(ctx,op,p);return {p,ticket,result:reg.execute(ctx,ticket)};
 }
 function another(){
   const d=new DatabaseSync(path);d.exec('PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON');connections.push(d);
   return createProviderAccountRegistryRecoveryV2({db:d,mode:'open',...options()});
 }
 return {a,b,remote,auth,approved,native,approve,begin,bindInput,evidence,bind,action,options,another,path,dir,
   get db(){return db},get reg(){return reg},get reads(){return reads},get now(){return now},
   advance:n=>now+=n,dropOwner:()=>dropOnNative=true,dropApproval:()=>loseApprovalOnNative=true,
   reopen(){db.close();open('open');}};
}
const selected=a=>({accountRef:a.accountRef,expectedEpoch:a.credentialEpoch});
const selectedAttempt=a=>({...selected(a),attemptId:a.attemptId});
test('explicit v2 schema, default v1 and legacy DB untouched, strict scope/durability, no mutation bypass or balance API',t=>{
 const f=fixture(t);
 assert.equal(f.db.prepare('SELECT version FROM axis_provider_meta').get().version,2);
 for(const prop of ['beginAdd','complete','revoke','issueBalanceConsent','authorizeBalance'])assert.equal(f.reg[prop],undefined);
 assert.throws(()=>createProviderAccountRegistry({db:f.db,mode:'open',...f.options()}),denied('invalid_registry'));
 assert.throws(()=>createProviderAccountRegistryRecoveryV2({db:f.db,mode:'create',...f.options()}),denied('invalid_registry'));
 assert.throws(()=>createProviderAccountRegistryRecoveryV2({db:f.db,mode:'open',...f.options(),journalId:'c'.repeat(64)}),denied('invalid_registry'));
 const legacy=new DatabaseSync(join(f.dir,'legacy.sqlite'));t.after(()=>legacy.close());
 const v1=createProviderAccountRegistry({db:legacy,mode:'create',...f.options()});
 assert.equal(legacy.prepare('SELECT version FROM axis_provider_meta').get().version,1);
 assert.equal(v1.claim,undefined);assert.equal(v1.lookup,undefined);
 const schema=legacy.prepare('SELECT name,sql FROM sqlite_schema').all();
 assert.throws(()=>createProviderAccountRegistryRecoveryV2({db:legacy,mode:'open',...f.options()}),denied('invalid_registry'));
 assert.deepEqual(legacy.prepare('SELECT name,sql FROM sqlite_schema').all(),schema);
 const weak=new DatabaseSync(join(f.dir,'weak.sqlite'));t.after(()=>weak.close());weak.exec('PRAGMA synchronous=OFF');
 assert.throws(()=>createProviderAccountRegistryRecoveryV2({db:weak,mode:'create',...f.options()}),denied('durability_denied'));
 assert.equal(weak.prepare("SELECT count(*) AS n FROM sqlite_schema WHERE name LIKE 'axis_provider_%'").get().n,0);
 const p={provider:'deepseek',intentId:randomUUID()};
 assert.throws(()=>f.reg.claim(f.remote,'add_begin',p),denied('local_admin_required'));
 assert.throws(()=>f.reg.claim(f.a,'add_begin',p),denied('consent_denied'));
 assert.throws(()=>f.reg.lookup(f.a,'add_begin',{...p,credentialRef:'fake'}),denied('invalid_request'));
 assert.throws(()=>f.reg.lookup(f.a,'balance_read_once',p),denied('invalid_request'));
 assert.equal(f.reads,0);
});
test('claim before domain, read-only historical lookup across new connection and authenticated new context; no inference by absence',t=>{
 const f=fixture(t),p=f.approve(f.a,'add_begin',{provider:'deepseek'});
 assert.deepEqual(f.reg.lookup(f.a,'add_begin',p),unknown);
 const ticket=f.reg.claim(f.a,'add_begin',p),another=f.another();
 assert.equal(f.db.prepare('SELECT count(*) AS n FROM axis_provider_attempts').get().n,0);
 assert.equal(f.db.prepare('SELECT state FROM axis_provider_recovery').get().state,'claimed');
 const before=f.db.prepare('SELECT * FROM axis_provider_meta').get();
 f.advance(1000);
 assert.deepEqual(another.lookup(f.a,'add_begin',p),unknown);
 assert.deepEqual(f.db.prepare('SELECT * FROM axis_provider_meta').get(),before);
 assert.throws(()=>another.claim(f.a,'add_begin',p),denied('intent_consumed'));
 assert.throws(()=>another.execute(f.a,ticket),denied('intent_consumed'));
 assert.throws(()=>f.reg.execute(f.a,JSON.parse(JSON.stringify(ticket))),denied('intent_consumed'));
 const attempt=f.reg.execute(f.a,ticket);
 assert.equal(f.db.prepare('SELECT count(*) AS n FROM axis_provider_intents').get().n,1);
 assert.throws(()=>f.reg.execute(f.a,ticket),denied('intent_consumed'));
 const result=another.lookup(f.a,'add_begin',p);hidden(result);
 assert.equal(result.disposition,'confirmed');assert.equal(result.historical,true);assert.equal(result.committedAt,at+1000);
 assert.deepEqual(result.receipt,{kind:'attempt',attemptId:attempt.attemptId,accountRef:attempt.accountRef,credentialEpoch:1,mode:'add',state:'pending',createdAt:at+1000,expiresAt:at+301000});
 assert.deepEqual(another.lookup(f.b,'add_begin',p),unknown);
 assert.throws(()=>another.lookup(f.remote,'add_begin',p),denied('local_admin_required'));
 f.reopen();const newCtx={};f.auth.set(newCtx,{actorId:'owner-a',role:'local-admin',runtimeId,journalId});
 assert.deepEqual(f.reg.lookup(newCtx,'add_begin',p),result);
 f.auth.delete(f.a);assert.throws(()=>f.reg.lookup(f.a,'add_begin',p),denied('local_admin_required'));
 assert.equal(f.reads,0);
});
test('durable native attempt burn before evidence, process loss cannot mint another ticket or use a new intent, unknown stays unknown after explicit cancellation',t=>{
 const f=fixture(t),a=f.begin().result,p=f.bindInput(f.a,a),ticket=f.reg.claim(f.a,'binding_complete',p);
 assert.equal(f.reads,0);assert.equal(f.db.prepare('SELECT count(*) AS n FROM axis_provider_bindings').get().n,0);
 assert.equal(f.db.prepare('SELECT intent_id FROM axis_provider_native_claims WHERE attempt_id=?').get(a.attemptId).intent_id,p.intentId);
 const dispatch=f.reg.authorizeNativeDispatch(f.a,ticket);hidden(dispatch);assert.equal(dispatch.attemptId,a.attemptId);
 assert.throws(()=>f.reg.authorizeNativeDispatch(f.a,ticket),denied('intent_consumed'));
 const other=f.another();assert.deepEqual(other.lookup(f.a,'binding_complete',p),unknown);
 assert.throws(()=>other.claim(f.a,'binding_complete',f.bindInput(f.a,a)),denied('attempt_consumed'));
 f.reopen();assert.throws(()=>f.reg.execute(f.a,ticket),denied('intent_consumed'));
 assert.throws(()=>f.reg.claim(f.a,'binding_complete',p),denied('intent_consumed'));
 assert.throws(()=>f.reg.claim(f.a,'binding_complete',f.bindInput(f.a,a)),denied('attempt_consumed'));
 assert.deepEqual(f.reg.lookup(f.a,'binding_complete',p),unknown);
 const cancel=f.action(f.a,'attempt_cancel',selectedAttempt(a));
 assert.equal(cancel.result.state,'cancelled');
 assert.equal(f.reg.lookup(f.a,'attempt_cancel',cancel.p).disposition,'confirmed');
 assert.deepEqual(f.reg.lookup(f.a,'binding_complete',p),unknown);
 assert.throws(()=>f.reg.claim(f.a,'binding_complete',f.bindInput(f.a,a)),denied('attempt_denied'));
 assert.deepEqual(f.reg.list(f.a),[]);assert.equal(f.reads,0);
 hidden(f.db.prepare('SELECT * FROM axis_provider_recovery').all());
});
test('actual native evidence only one execution; exact account/epoch/attempt historical receipt unaffected by later revoke',t=>{
 const f=fixture(t),a=f.begin().result,b=f.begin().result;
 const x=f.bind(f.a,a),y=f.bind(f.a,b);
 assert.notEqual(x.result.accountRef,y.result.accountRef);assert.equal(f.reads,2);
 const initial=f.reg.lookup(f.a,'binding_complete',x.p);hidden(initial);
 assert.equal(initial.disposition,'confirmed');assert.deepEqual(initial.receipt,{kind:'account',accountRef:a.accountRef,credentialEpoch:1,state:'enabled',createdAt:at,updatedAt:at});
 for(const bad of [{...x.p,accountRef:b.accountRef},{...x.p,expectedEpoch:2},{...x.p,attemptId:b.attemptId},{...x.p,authorizationExpiresAt:x.p.authorizationExpiresAt+1}])
   assert.deepEqual(f.reg.lookup(f.a,'binding_complete',bad),unknown);
 assert.deepEqual(f.reg.lookup(f.b,'binding_complete',x.p),unknown);
 const re=f.action(f.a,'reauthorize_begin',selected(x.result));assert.equal(re.result.credentialEpoch,2);
 const next=f.bind(f.a,re.result);
 assert.equal(next.result.credentialEpoch,2);
 const revoke=f.action(f.a,'revoke',selected(next.result));
 assert.equal(revoke.result.state,'revoked');
 f.reopen();assert.deepEqual(f.reg.lookup(f.a,'binding_complete',x.p),initial);
 assert.equal(f.reg.lookup(f.a,'binding_complete',next.p).receipt.state,'enabled');
 assert.equal(f.reg.lookup(f.a,'revoke',revoke.p).receipt.state,'revoked');
 assert.equal(f.reg.get(f.a,a.accountRef).state,'revoked');
 hidden(f.db.prepare('SELECT * FROM axis_provider_recovery').all());hidden(f.db.prepare('SELECT * FROM axis_provider_native_claims').all());
 assert.equal(f.reads,3); // Recovery reads do not touch fake native validation.
});
test('durable rejection is narrow rollback-proven local; failed native storage/validation or revoked owner remain unknown',t=>{
 const f=fixture(t),a=f.begin().result,x=f.bind(f.a,a),r=f.action(f.a,'revoke',selected(x.result));
 const stale=f.approve(f.a,'disable',selected(x.result)),ticket=f.reg.claim(f.a,'disable',stale);
 assert.throws(()=>f.reg.execute(f.a,ticket),denied('state_denied'));
 const rejected=f.reg.lookup(f.a,'disable',stale);
 assert.deepEqual(rejected,{disposition:'rejected',historical:true,rejectedAt:at,reason:'local_no_effect'});
 f.reopen();assert.deepEqual(f.reg.lookup(f.a,'disable',stale),rejected);assert.equal(f.reg.get(f.a,x.result.accountRef).state,'revoked');
 assert.equal(f.reg.lookup(f.a,'revoke',r.p).disposition,'confirmed');
 const b=f.begin().result,p=f.bindInput(f.a,b),claim=f.reg.claim(f.a,'binding_complete',p);
 f.reg.authorizeNativeDispatch(f.a,claim);
 assert.throws(()=>f.reg.execute(f.a,claim,f.evidence(f.a,b,p,{runtimeId:'c'.repeat(64)})),denied('native_binding_denied'));
 assert.deepEqual(f.reg.lookup(f.a,'binding_complete',p),unknown);
 assert.throws(()=>f.reg.claim(f.a,'binding_complete',f.bindInput(f.a,b)),denied('attempt_consumed'));
 const c=f.begin().result,q=f.bindInput(f.a,c),ct=f.reg.claim(f.a,'binding_complete',q),ev=f.evidence(f.a,c,q);
 f.reg.authorizeNativeDispatch(f.a,ct);
 f.dropOwner();assert.throws(()=>f.reg.execute(f.a,ct,ev),denied('local_admin_required'));
 f.auth.set(f.a,{actorId:'owner-a',role:'local-admin',runtimeId,journalId});
 assert.deepEqual(f.reg.lookup(f.a,'binding_complete',q),unknown);
 assert.equal(f.reg.get(f.a,c.accountRef),null);
});
test('native late completion after cancel/expiry or permission loss does not commit and never converts unknown to rejection',t=>{
 const f=fixture(t),a=f.begin().result,p=f.bindInput(f.a,a),ticket=f.reg.claim(f.a,'binding_complete',p),e=f.evidence(f.a,a,p);
 f.reg.authorizeNativeDispatch(f.a,ticket);
 const other=f.another(),cancel=f.approve(f.a,'attempt_cancel',selectedAttempt(a)),ct=other.claim(f.a,'attempt_cancel',cancel);
 other.execute(f.a,ct);
 assert.throws(()=>f.reg.execute(f.a,ticket,e),denied('attempt_denied'));
 assert.deepEqual(f.reg.lookup(f.a,'binding_complete',p),unknown);assert.equal(f.reads,0);
 const b=f.begin().result,q=f.bindInput(f.a,b),bt=f.reg.claim(f.a,'binding_complete',q),be=f.evidence(f.a,b,q);
 f.reg.authorizeNativeDispatch(f.a,bt);
 f.advance(300000);assert.throws(()=>f.reg.execute(f.a,bt,be),denied('attempt_denied'));assert.deepEqual(f.reg.lookup(f.a,'binding_complete',q),unknown);
 const c=f.begin().result,cp=f.bindInput(f.a,c),cTicket=f.reg.claim(f.a,'binding_complete',cp),ce=f.evidence(f.a,c,cp);
 f.reg.authorizeNativeDispatch(f.a,cTicket);
 f.dropApproval();assert.throws(()=>f.reg.execute(f.a,cTicket,ce),denied('consent_denied'));
 assert.deepEqual(f.reg.lookup(f.a,'binding_complete',cp),unknown);
 assert.deepEqual(f.reg.list(f.a),[]);
});
test('native dispatch is separate one-shot current authorization; no evidence without dispatch, late denial burns',t=>{
 const f=fixture(t),a=f.begin().result,p=f.bindInput(f.a,a),ticket=f.reg.claim(f.a,'binding_complete',p);
 assert.throws(()=>f.reg.execute(f.a,ticket,f.evidence(f.a,a,p)),denied('native_binding_denied'));
 assert.equal(f.reads,0);assert.deepEqual(f.reg.lookup(f.a,'binding_complete',p),unknown);
 assert.throws(()=>f.reg.authorizeNativeDispatch(f.a,ticket),denied('intent_consumed'));
 const b=f.begin().result,q=f.bindInput(f.a,b),bt=f.reg.claim(f.a,'binding_complete',q);
 f.action(f.a,'attempt_cancel',selectedAttempt(b));
 assert.throws(()=>f.reg.authorizeNativeDispatch(f.a,bt),denied('attempt_denied'));
 assert.throws(()=>f.reg.authorizeNativeDispatch(f.a,bt),denied('intent_consumed'));
 assert.deepEqual(f.reg.lookup(f.a,'binding_complete',q),unknown);
 assert.equal(f.reads,0);
});
test('actual child process commits pre-domain claim then exits; new process/connection cannot replay; exact historical receipt survives normal restart',t=>{
 const f=fixture(t),p=f.approve(f.a,'add_begin',{provider:'deepseek'});
 function childClaim(operation,input){const child=spawnSync(process.execPath,['--input-type=module','-e',`
import {DatabaseSync} from 'node:sqlite';
import {createProviderAccountRegistryRecoveryV2} from './services/host/provider_account_registry_recovery_v2.mjs';
const [path,operation,raw]=process.argv.slice(1),p=JSON.parse(raw),db=new DatabaseSync(path);
db.exec('PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON');
const r=createProviderAccountRegistryRecoveryV2({db,mode:'open',runtimeId:'a'.repeat(64),journalId:'b'.repeat(64),
 authenticateLocalAdmin:()=>({actorId:'owner-a',role:'local-admin',runtimeId:'a'.repeat(64),journalId:'b'.repeat(64)}),
 approveIntent:()=>true,verifyNativeBinding:()=>{throw Error('unexpected');},clock:()=>1800000000000});
r.claim({},operation,p);process.exit(0);
`,f.path,operation,JSON.stringify(input)],{stdio:'pipe',timeout:10000});
 assert.equal(child.status,0,child.stderr.toString());}
 childClaim('add_begin',p);
 f.reopen();assert.deepEqual(f.reg.lookup(f.a,'add_begin',p),unknown);
 assert.throws(()=>f.reg.claim(f.a,'add_begin',p),denied('intent_consumed'));
 assert.throws(()=>f.reg.execute(f.a,{operation:'add_begin',binding:p}),denied('intent_consumed'));
 assert.equal(f.db.prepare('SELECT count(*) AS n FROM axis_provider_attempts').get().n,0);
 const fresh=f.begin(),result=f.reg.lookup(f.a,'add_begin',fresh.p);
 const native=f.bindInput(f.a,fresh.result);childClaim('binding_complete',native);
 f.reopen();assert.deepEqual(f.reg.lookup(f.a,'add_begin',fresh.p),result);
 assert.deepEqual(f.reg.lookup(f.a,'binding_complete',native),unknown);
 assert.throws(()=>f.reg.claim(f.a,'binding_complete',f.bindInput(f.a,fresh.result)),denied('attempt_consumed'));
 assert.equal(f.reads,0);
});
test('clock rollback and corrupt durable metadata fail closed; no fake receipt from current state or legacy intent row',t=>{
 const f=fixture(t),a=f.begin(),previous=f.reg.lookup(f.a,'add_begin',a.p);
 const before=f.db.prepare('SELECT * FROM axis_provider_meta').get();
 f.advance(-1);assert.throws(()=>f.reg.lookup(f.a,'add_begin',a.p),denied('clock_unavailable'));
 assert.deepEqual(f.db.prepare('SELECT * FROM axis_provider_meta').get(),before);
 f.advance(1);assert.deepEqual(f.reg.lookup(f.a,'add_begin',a.p),previous);
 // Corrupt only disposable receipt row. Existing account/attempt status does
 // not make a mismatched receipt confirm.
 f.db.prepare("UPDATE axis_provider_recovery SET receipt_json=? WHERE intent_id=?").run(JSON.stringify({...previous.receipt,credentialRef:'fake'}),a.p.intentId);
 assert.throws(()=>f.reg.lookup(f.a,'add_begin',a.p),denied('invalid_registry'));
});
