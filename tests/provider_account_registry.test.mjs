import test from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {mkdtempSync,rmSync,renameSync,writeFileSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {randomUUID} from 'node:crypto';
import {createProviderAccountRegistry} from '../services/host/provider_account_registry.mjs';
import {createDeepSeekBalanceContract} from '../services/host/deepseek_balance_contract.mjs';

const runtimeId='a'.repeat(64),journalId='b'.repeat(64),at=1800000000000;
const denied=code=>e=>e.code===code&&e.message===code;
function fixture(t){
  const dir=mkdtempSync(join(tmpdir(),'axis-account-registry-')),path=join(dir,'synthetic.sqlite');
  const a={},b={},remote={},auth=new Map([[a,{actorId:'admin-a',role:'local-admin',runtimeId,journalId}],
    [b,{actorId:'admin-b',role:'local-admin',runtimeId,journalId}],
    [remote,{actorId:'remote',role:'approver',runtimeId,journalId}]]);
  const approvals=new Map(),nativeBindings=new Map();
  let now=at,db,reg,nativeReads=0,changeOwnerOnNative=false;
  const options=()=>({runtimeId,journalId,authenticateLocalAdmin:context=>auth.get(context),
    approveIntent:(context,intent)=>{
      const approved=approvals.get(intent.intentId);
      return approved?.context===context&&JSON.stringify(approved.intent)===JSON.stringify(intent);
    },verifyNativeBinding:expected=>{
      nativeReads++;
      if(changeOwnerOnNative)auth.delete(a);
      const proof=nativeBindings.get(expected.credentialRef);
      if(!proof)return null;
      return proof;
    },clock:()=>now});
  function open(mode){db=new DatabaseSync(path);reg=createProviderAccountRegistry({db,mode,...options()});}
  open('create');t.after(()=>{try{db.close();}catch{}rmSync(dir,{recursive:true,force:true});});
  function approve(context,operation,input){
    const intentId=randomUUID();
    const request={...input,intentId};
    approvals.set(intentId,{context,intent:{operation,ownerId:auth.get(context)?.actorId,runtimeId,journalId,...request}});
    return request;
  }
  function begin(context,provider='deepseek'){return reg.beginAdd(context,approve(context,'add_begin',{provider}));}
  function grant(context,attempt,{credentialRef='nativecred-'+randomUUID(),expiresAt=now+600000,override={}}={}){
    nativeBindings.set(credentialRef,{attemptId:attempt.attemptId,accountRef:attempt.accountRef,ownerId:auth.get(context)?.actorId,
      provider:attempt.provider,runtimeId,journalId,credentialEpoch:attempt.credentialEpoch,credentialRef,expiresAt,...override});
    return credentialRef;
  }
  function complete(context,attempt,credentialRef=grant(context,attempt)){
    return reg.complete(context,approve(context,'binding_complete',{attemptId:attempt.attemptId,credentialRef,authorizationExpiresAt:nativeBindings.get(credentialRef)?.expiresAt??now+600000}));
  }
  return {a,b,remote,auth,approvals,nativeBindings,options,approve,begin,grant,complete,
    get reg(){return reg;},get db(){return db;},get nativeReads(){return nativeReads;},
    advance:n=>now+=n,changeOwnerOnNative:()=>changeOwnerOnNative=true,
    reopen(){db.close();open('open');},path};
}
const publicScope=a=>({provider:a.provider,accountRef:a.accountRef,runtimeId:a.runtimeId,credentialEpoch:a.credentialEpoch});

test('separate dedicated schema create/open, reject accidental existing DB and wrong runtime/journal',t=>{
  const f=fixture(t);
  assert.equal(f.reg.catalog.deepseek.implementation,'contract_only');
  assert.throws(()=>createProviderAccountRegistry({db:f.db,mode:'create',...f.options()}),denied('invalid_registry'));
  assert.throws(()=>createProviderAccountRegistry({db:f.db,mode:'open',...f.options(),journalId:'c'.repeat(64)}),denied('invalid_registry'));
  const other=new DatabaseSync(join(f.path,'..','other-synthetic.sqlite'));t.after(()=>other.close());other.exec('CREATE TABLE existing_user_data(id INTEGER)');
  assert.throws(()=>createProviderAccountRegistry({db:other,mode:'create',...f.options()}),denied('invalid_registry'));
  assert.equal(other.prepare("SELECT count(*) AS n FROM sqlite_schema WHERE name='existing_user_data'").get().n,1);
  assert.throws(()=>createProviderAccountRegistry({db:other,mode:'open',...f.options()}),denied('invalid_registry'));
  assert.equal(other.prepare("SELECT count(*) AS n FROM sqlite_schema WHERE name LIKE 'axis_provider_%'").get().n,0);
  f.reopen();assert.deepEqual(f.reg.list(f.a),[]);
});
test('explicit authenticated ownership, two same-provider selections, no inferred identity/private ref in public metadata',t=>{
  const f=fixture(t);
  assert.throws(()=>f.reg.list(f.remote),denied('local_admin_required'));
  assert.throws(()=>f.reg.beginAdd({actorId:'admin-a',role:'local-admin',runtimeId,journalId},{provider:'deepseek',intentId:randomUUID()}),denied('local_admin_required'));
  assert.throws(()=>f.reg.beginAdd(f.a,{provider:'deepseek',intentId:randomUUID()}),denied('consent_denied'));
  assert.throws(()=>f.reg.beginAdd(f.a,{provider:'codex',intentId:randomUUID()}),denied('unsupported_provider'));
  assert.throws(()=>f.reg.beginAdd(f.a,{provider:'deepseek',intentId:randomUUID(),apiKey:'fixture'}),denied('invalid_request'));
  const aa=f.begin(f.a),bb=f.begin(f.a),cc=f.begin(f.b);
  assert.notEqual(aa.accountRef,bb.accountRef);
  assert.deepEqual(f.reg.list(f.a),[]);assert.equal(f.nativeReads,0);
  const ra=f.grant(f.a,aa),rb=f.grant(f.a,bb),rc=f.grant(f.b,cc);
  const x=f.complete(f.a,aa,ra),y=f.complete(f.a,bb,rb),z=f.complete(f.b,cc,rc);
  assert.equal(x.authorization,'configured_not_verified');assert.equal(x.providerIdentity,'unknown');
  assert.equal(x.plan,'unknown');assert.equal(x.balance,null);assert.equal(x.tokenUsage,null);
  assert.notEqual(x.accountRef,y.accountRef);assert.equal(f.reg.list(f.a).length,2);
  assert.equal(f.reg.list(f.b).length,1);assert.equal(f.reg.get(f.a,z.accountRef),null);
  assert.equal(f.reg.authorizeBalance(f.a,z.accountRef),null);
  assert.equal(f.reg.authorizeBalance(f.a,x.accountRef).credentialRef,ra);
  assert.equal(f.reg.authorizeBalance(f.a,y.accountRef).credentialRef,rb);
  assert.doesNotMatch(JSON.stringify(f.reg.list(f.a)),/nativecred|credentialRef|apiKey/);
  assert.equal(f.nativeReads,3);
});
test('stale native callback, mismatched evidence, reference reuse, cancellation all fail closed with no account creation',t=>{
  const f=fixture(t),a=f.begin(f.a),ref=f.grant(f.a,a);
  f.reg.cancel(f.a,f.approve(f.a,'attempt_cancel',{attemptId:a.attemptId}));
  assert.throws(()=>f.complete(f.a,a,ref),denied('attempt_denied'));assert.equal(f.nativeReads,0);
  const other=f.begin(f.a),wrong=f.grant(f.a,other,{override:{runtimeId:'c'.repeat(64)}});
  assert.throws(()=>f.complete(f.a,other,wrong),denied('native_binding_denied'));
  const cross=f.grant(f.b,other);
  assert.throws(()=>f.complete(f.b,other,cross),denied('attempt_denied'));
  const good=f.grant(f.a,other);
  assert.throws(()=>f.reg.complete(f.a,f.approve(f.a,'binding_complete',{attemptId:other.attemptId,credentialRef:good,authorizationExpiresAt:at+600001})),denied('native_binding_denied'));
  const accepted=f.complete(f.a,other,good);
  const duplicate=f.begin(f.a);
  f.grant(f.a,duplicate,{credentialRef:good});
  assert.throws(()=>f.complete(f.a,duplicate,good),denied('credential_reference_used'));
  assert.equal(f.reg.list(f.a).length,1);
  assert.equal(f.reg.authorizeBalance(f.a,accepted.accountRef).credentialRef,good);
  const pending=f.begin(f.a);const expired=f.grant(f.a,pending);f.advance(300000);
  assert.throws(()=>f.complete(f.a,pending,expired),denied('attempt_denied'));
});
test('management intent replay, reauth disables old scope, cancel remains disabled, exact epoch and revoke tombstone survive restart',t=>{
  const f=fixture(t),add=f.approve(f.a,'add_begin',{provider:'deepseek'}),a=f.reg.beginAdd(f.a,add),ref=f.grant(f.a,a);
  f.reopen();assert.throws(()=>f.reg.beginAdd(f.a,add),denied('intent_consumed'));
  const x=f.complete(f.a,a,ref),scope=publicScope(f.reg.authorizeBalance(f.a,x.accountRef));
  const c=f.reg.issueBalanceConsent(f.a,f.approve(f.a,'balance_read_once',{accountRef:x.accountRef,expectedEpoch:1}));
  const attempt=f.reg.beginReauthorize(f.a,f.approve(f.a,'reauthorize_begin',{accountRef:x.accountRef,expectedEpoch:1}));
  assert.equal(f.reg.authorizeBalance(f.a,x.accountRef),null);
  assert.equal(f.reg.consumeBalanceConsent(f.a,{scope,consentId:c.consentId}),false);
  f.reopen();f.reg.cancel(f.a,f.approve(f.a,'attempt_cancel',{attemptId:attempt.attemptId}));
  assert.equal(f.reg.get(f.a,x.accountRef).state,'disabled');
  assert.equal(f.reg.authorizeBalance(f.a,x.accountRef),null);
  const second=f.reg.beginReauthorize(f.a,f.approve(f.a,'reauthorize_begin',{accountRef:x.accountRef,expectedEpoch:1}));
  const newRef=f.grant(f.a,second),renewed=f.complete(f.a,second,newRef);
  assert.equal(renewed.credentialEpoch,2);assert.equal(renewed.accountRef,x.accountRef);
  assert.equal(f.reg.authorizeBalance(f.a,x.accountRef).credentialRef,newRef);
  assert.equal(f.reg.consumeBalanceConsent(f.a,{scope,consentId:c.consentId}),false);
  assert.throws(()=>f.reg.disable(f.a,f.approve(f.a,'disable',{accountRef:x.accountRef,expectedEpoch:1})),denied('state_denied'));
  f.reg.revoke(f.a,f.approve(f.a,'revoke',{accountRef:x.accountRef,expectedEpoch:2}));
  f.reopen();assert.equal(f.reg.get(f.a,x.accountRef).state,'revoked');assert.equal(f.reg.authorizeBalance(f.a,x.accountRef),null);
  assert.throws(()=>f.reg.beginReauthorize(f.a,f.approve(f.a,'reauthorize_begin',{accountRef:x.accountRef,expectedEpoch:2})),denied('state_denied'));
  const fresh=f.begin(f.a);f.grant(f.a,fresh,{credentialRef:newRef});
  assert.throws(()=>f.complete(f.a,fresh,newRef),denied('credential_reference_used'));
});
test('durable manual read consent works with existing DeepSeek contract, exact scope, restart and no implicit queries',async t=>{
  const f=fixture(t),x=f.complete(f.a,f.begin(f.a)),y=f.complete(f.a,f.begin(f.a));
  const issue=id=>f.reg.issueBalanceConsent(f.a,f.approve(f.a,'balance_read_once',{accountRef:id,expectedEpoch:1}));
  let calls=0;
  const gate=createDeepSeekBalanceContract({authorize:(context,id)=>f.reg.authorizeBalance(context,id),
    consumeConsent:(context,intent)=>f.reg.consumeBalanceConsent(context,intent),
    privateBroker:async({binding,url,method})=>{
      calls++;assert.equal(url,'https://api.deepseek.com/user/balance');assert.equal(method,'GET');
      return {binding,status:200,body:Buffer.from('{"is_available":false,"balance_infos":[{"currency":"CNY","total_balance":"0.00","granted_balance":"0","topped_up_balance":"0"}]}')};
    },clock:()=>at});
  assert.equal(gate.snapshot(f.a,x.accountRef).status,'not_queried');assert.equal(calls,0);
  const c=issue(x.accountRef),req={accountRef:x.accountRef,consentId:c.consentId};
  await assert.rejects(gate.refresh(f.a,{...req,accountRef:y.accountRef}),e=>e.code==='consent_denied');
  f.reopen();assert.equal((await gate.refresh(f.a,req)).balances[0].totalBalance,'0.00');
  f.reopen();await assert.rejects(gate.refresh(f.a,req),e=>e.code==='consent_denied');
  assert.equal(calls,1);
  const c2=issue(y.accountRef),ys=publicScope(f.reg.authorizeBalance(f.a,y.accountRef));
  f.advance(120000);assert.equal(f.reg.consumeBalanceConsent(f.a,{scope:ys,consentId:c2.consentId}),false);
  assert.equal(f.reg.consumeBalanceConsent(f.b,{scope:ys,consentId:c2.consentId}),false);
  f.advance(480000);assert.equal(f.reg.get(f.a,y.accountRef).authorization,'expired');
  assert.equal(f.reg.authorizeBalance(f.a,y.accountRef),null);
});
test('authorization changes inside native callback roll back account mutation, persisted clock rollback permanently denies',t=>{
  const f=fixture(t),a=f.begin(f.a),ref=f.grant(f.a,a);
  f.changeOwnerOnNative();
  assert.throws(()=>f.complete(f.a,a,ref),denied('local_admin_required'));
  f.auth.set(f.a,{actorId:'admin-a',role:'local-admin',runtimeId,journalId});
  assert.deepEqual(f.reg.list(f.a),[]);
  f.advance(1000);f.reg.list(f.a);f.advance(-1);
  assert.throws(()=>f.reg.list(f.a),denied('clock_unavailable'));
  f.reopen();f.advance(2000);
  assert.throws(()=>f.reg.list(f.a),denied('clock_unavailable'));
});
test('schema tamper or metadata mismatch never creates replacements or fabricated available state',t=>{
  const f=fixture(t);
  f.db.exec('DROP TABLE axis_provider_consents');
  assert.throws(()=>f.reg.list(f.a),denied('invalid_registry'));
  assert.throws(()=>createProviderAccountRegistry({db:f.db,mode:'open',...f.options()}),denied('invalid_registry'));
  assert.equal(f.db.prepare("SELECT count(*) AS n FROM sqlite_schema WHERE name='axis_provider_consents'").get().n,0);
});
test('independent connections consume one durable read consent; disable/revoke invalidates old callback without reuse',t=>{
  const f=fixture(t),x=f.complete(f.a,f.begin(f.a)),scope=publicScope(f.reg.authorizeBalance(f.a,x.accountRef));
  const secondDb=new DatabaseSync(f.path);t.after(()=>secondDb.close());
  const second=createProviderAccountRegistry({db:secondDb,mode:'open',...f.options()});
  const c=f.reg.issueBalanceConsent(f.a,f.approve(f.a,'balance_read_once',{accountRef:x.accountRef,expectedEpoch:1}));
  assert.equal(second.consumeBalanceConsent(f.a,{scope,consentId:c.consentId}),true);
  assert.equal(f.reg.consumeBalanceConsent(f.a,{scope,consentId:c.consentId}),false);
  const pending=f.reg.issueBalanceConsent(f.a,f.approve(f.a,'balance_read_once',{accountRef:x.accountRef,expectedEpoch:1}));
  const disabled=second.disable(f.a,f.approve(f.a,'disable',{accountRef:x.accountRef,expectedEpoch:1}));
  assert.equal(disabled.state,'disabled');assert.equal(f.reg.authorizeBalance(f.a,x.accountRef),null);
  assert.equal(f.reg.consumeBalanceConsent(f.a,{scope,consentId:pending.consentId}),false);
  const replacement=f.reg.beginReauthorize(f.a,f.approve(f.a,'reauthorize_begin',{accountRef:x.accountRef,expectedEpoch:1}));
  const ref=f.grant(f.a,replacement);
  second.revoke(f.a,f.approve(f.a,'revoke',{accountRef:x.accountRef,expectedEpoch:1}));
  assert.throws(()=>f.complete(f.a,replacement,ref),denied('attempt_denied'));
  assert.equal(f.reg.get(f.a,x.accountRef).state,'revoked');
});

test('actual in-memory/temp/attached database and weak journal/synchronous/foreign-key modes refuse create without changing settings',t=>{
  const f=fixture(t),dir=join(f.path,'..');
  for(const name of [':memory:','']){
    const db=new DatabaseSync(name);
    try{
      assert.throws(()=>createProviderAccountRegistry({db,mode:'create',...f.options()}),denied('durability_denied'));
      assert.equal(db.prepare("SELECT count(*) AS n FROM sqlite_schema WHERE name LIKE 'axis_provider_%'").get().n,0);
    }finally{db.close();}
  }
  for(const [pragma,field,expected] of [
    ['PRAGMA journal_mode=OFF','journal_mode','off'],
    ['PRAGMA journal_mode=MEMORY','journal_mode','memory'],
    ['PRAGMA journal_mode=PERSIST','journal_mode','persist'],
    ['PRAGMA journal_mode=TRUNCATE','journal_mode','truncate'],
    ['PRAGMA synchronous=OFF','synchronous',0],
    ['PRAGMA synchronous=NORMAL','synchronous',1],
    ['PRAGMA foreign_keys=OFF','foreign_keys',0],
  ]){
    const db=new DatabaseSync(join(dir,randomUUID()+'.sqlite'));
    try{
      // Node's default defensive mode prevents journal OFF: deliberately
      // weaken only this disposable fixture to prove registry independently denies.
      if(pragma==='PRAGMA journal_mode=OFF')db.enableDefensive(false);
      db.exec(pragma);
      const before=db.prepare('PRAGMA '+field).get()[field];
      assert.equal(before,expected);
      assert.throws(()=>createProviderAccountRegistry({db,mode:'create',...f.options()}),denied('durability_denied'));
      assert.equal(db.prepare('PRAGMA '+field).get()[field],before);
      assert.equal(db.prepare("SELECT count(*) AS n FROM sqlite_schema WHERE name LIKE 'axis_provider_%'").get().n,0);
    }finally{db.close();}
  }
  const attached=new DatabaseSync(join(dir,'attached-main.sqlite'));
  try{
    attached.prepare('ATTACH DATABASE ? AS extra').run(join(dir,'attached-extra.sqlite'));
    assert.throws(()=>createProviderAccountRegistry({db:attached,mode:'create',...f.options()}),denied('durability_denied'));
    assert.equal(attached.prepare('PRAGMA database_list').all().length,2);
    assert.equal(attached.prepare("SELECT count(*) AS n FROM sqlite_schema WHERE name LIKE 'axis_provider_%'").get().n,0);
  }finally{attached.close();}
});
test('actual WAL/FULL and DELETE/EXTRA accept; weak separate connection cannot open or affect strong connection',t=>{
  const f=fixture(t),dir=join(f.path,'..');
  for(const [mode,sync] of [['WAL','FULL'],['DELETE','EXTRA']]){
    const path=join(dir,mode.toLowerCase()+'.sqlite'),primary=new DatabaseSync(path);
    primary.exec('PRAGMA journal_mode='+mode+'; PRAGMA synchronous='+sync);
    const one=createProviderAccountRegistry({db:primary,mode:'create',...f.options()});
    assert.deepEqual(one.list(f.a),[]);
    const second=new DatabaseSync(path);
    try{
      second.exec('PRAGMA synchronous=NORMAL');
      assert.throws(()=>createProviderAccountRegistry({db:second,mode:'open',...f.options()}),denied('durability_denied'));
      assert.equal(second.prepare('PRAGMA synchronous').get().synchronous,1);
      assert.equal(primary.prepare('PRAGMA synchronous').get().synchronous,sync==='FULL'?2:3);
      second.exec('PRAGMA synchronous=FULL');
      const opened=createProviderAccountRegistry({db:second,mode:'open',...f.options()});
      assert.deepEqual(opened.list(f.a),[]);
      const request=f.approve(f.a,'add_begin',{provider:'deepseek'});
      one.beginAdd(f.a,request);
      assert.throws(()=>opened.beginAdd(f.a,request),denied('intent_consumed'));
      second.exec('PRAGMA foreign_keys=OFF');
      assert.throws(()=>opened.list(f.a),denied('durability_denied'));
      assert.equal(second.prepare('PRAGMA foreign_keys').get().foreign_keys,0);
      second.exec('PRAGMA foreign_keys=ON');
      assert.throws(()=>opened.list(f.a),denied('registry_unavailable'));
      assert.deepEqual(one.list(f.a),[]);
      assert.equal(primary.prepare('PRAGMA foreign_keys').get().foreign_keys,1);
    }finally{second.close();primary.close();}
  }
});
test('after create/open changed durability settings or replaced database path deny before a transaction, never repair automatically',t=>{
  const f=fixture(t),dir=join(f.path,'..');
  for(const pragma of ['PRAGMA synchronous=OFF','PRAGMA journal_mode=OFF','PRAGMA journal_mode=MEMORY']){
    const db=new DatabaseSync(join(dir,randomUUID()+'.sqlite'));
    try{
      const reg=createProviderAccountRegistry({db,mode:'create',...f.options()});
      if(pragma==='PRAGMA journal_mode=OFF')db.enableDefensive(false);
      db.exec(pragma);
      assert.throws(()=>reg.beginAdd(f.a,f.approve(f.a,'add_begin',{provider:'deepseek'})),denied('durability_denied'));
      assert.equal(db.prepare('SELECT count(*) AS n FROM axis_provider_attempts').get().n,0);
      assert.throws(()=>reg.list(f.a),denied('registry_unavailable'));
    }finally{db.close();}
  }
  const path=join(dir,'replace-synthetic.sqlite'),db=new DatabaseSync(path);
  try{
    const reg=createProviderAccountRegistry({db,mode:'create',...f.options()});
    renameSync(path,path+'.retained');writeFileSync(path,Buffer.alloc(0),{mode:0o600});
    assert.throws(()=>reg.list(f.a),denied('durability_denied'));
  }finally{db.close();}
});
