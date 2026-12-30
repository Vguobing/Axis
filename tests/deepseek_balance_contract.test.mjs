import test from 'node:test';
import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';
import {createDeepSeekBalanceContract,parseDeepSeekBalance} from '../services/host/deepseek_balance_contract.mjs';
const account='account-00000000-0000-4000-8000-000000000001',other='account-00000000-0000-4000-8000-000000000002';
const ref='nativecred-00000000-0000-4000-8000-000000000003',otherRef='nativecred-00000000-0000-4000-8000-000000000004';
const runtimeId='a'.repeat(64);
const at=1800000000000;
const fixtureBody={is_available:true,balance_infos:[{currency:'CNY',total_balance:'9007199254740993.123456789012345678',granted_balance:'0.0001',topped_up_balance:'9007199254740993.123356789012345678'},{currency:'USD',total_balance:'0.00',granted_balance:'0',topped_up_balance:'0.00'}]};
const bytes=value=>Buffer.from(JSON.stringify(value));
const err=code=>e=>e.code===code&&e.message===code;
const authorization=(accountRef=account,credentialRef=ref,credentialEpoch=1)=>({provider:'deepseek',accountRef,runtimeId,credentialEpoch,credentialRef,expiresAt:at+600000});
function fixture(timeoutMs=100){
  const admin={},stranger={},grants=new Map([[account,authorization()],[other,authorization(other,otherRef)]]);
  const consents=new Map(),requests=[],consumed=[];
  let current=at,readImpl=async ({binding})=>({binding,status:200,body:bytes(fixtureBody)});
  const gate=createDeepSeekBalanceContract({authorize:(context,id)=>context===admin?grants.get(id):null,
    consumeConsent:(context,{scope,consentId})=>{
      if(context!==admin||consents.get(consentId)!==scope.accountRef)return false;
      consents.delete(consentId);consumed.push(consentId);return true;
    },privateBroker:async req=>{requests.push(req);return readImpl(req);},clock:()=>current,timeoutMs});
  function consent(id=account){const consentId=randomUUID();consents.set(consentId,id);return {accountRef:id,consentId};}
  return {gate,admin,stranger,grants,requests,consumed,consent,advance:n=>current+=n,read:fn=>readImpl=fn};
}
test('exact decimal string amounts, separate currencies, zero/empty distinct, not a token meter',()=>{
  const b=parseDeepSeekBalance(bytes(fixtureBody));
  assert.equal(b.balances[0].totalBalance,'9007199254740993.123456789012345678');
  assert.equal(b.balances[1].totalBalance,'0.00');
  assert.equal(b.apiAvailable,true);
  assert.ok(Object.isFrozen(b.balances)&&Object.isFrozen(b.balances[0]));
  assert.deepEqual(parseDeepSeekBalance(bytes({is_available:false,balance_infos:[]})),{apiAvailable:false,balances:[]});
});
test('reject malformed, duplicate/escaped decoded keys, unknown currency, numeric amount, excessive response',()=>{
  const row=fixtureBody.balance_infos[0];
  for(const bad of [
    bytes({...fixtureBody,identity:'surprise'}),
    bytes({...fixtureBody,is_available:1}),
    bytes({...fixtureBody,balance_infos:[row,row]}),
    bytes({...fixtureBody,balance_infos:[{...row,currency:'EUR'}]}),
    ...[1,'1e2','+1','1.','01','Infinity',' 1','1\n','1.1234567890123456789'].map(total_balance=>bytes({...fixtureBody,balance_infos:[{...row,total_balance}]})),
    Buffer.from('{"is_available":false,"\\u0069s_available":true,"balance_infos":[]}'),
    Buffer.from('{"is_available":true,"balance_infos":[{"currency":"CNY","currency":"USD","total_balance":"1","granted_balance":"0","topped_up_balance":"1"}]}'),
    Buffer.alloc(16385,32),Buffer.from([0xff]),Buffer.from('{"is_available":true,"balance_infos":[]}x'),
  ])assert.throws(()=>parseDeepSeekBalance(bad),err('invalid_response'));
});
test('no startup/hover/query I/O, exact account consent once, fixed URL and opaque native ref, no secret in response',async()=>{
  const f=fixture();assert.equal(f.requests.length,0);
  assert.equal(f.gate.snapshot(f.stranger,account),null);
  assert.equal(f.gate.snapshot(f.admin,account).status,'not_queried');
  assert.equal(f.gate.snapshot(f.admin,account).balances,null);
  assert.equal(f.requests.length,0);
  const grant=f.consent(other);
  await assert.rejects(f.gate.refresh(f.admin,{...grant,accountRef:account}),err('consent_denied'));
  await assert.rejects(f.gate.refresh(f.stranger,grant),err('authorization_denied'));
  const value=await f.gate.refresh(f.admin,grant);
  assert.equal(f.requests.length,1);assert.equal(f.requests[0].method,'GET');
  assert.equal(f.requests[0].url,'https://api.deepseek.com/user/balance');
  assert.equal(f.requests[0].binding.credentialRef,otherRef);
  assert.equal(value.accountRef,other);assert.equal(value.tokenUsage,'unknown');assert.equal(value.plan,'unknown');
  assert.equal(value.accountIdentity,'not_returned');assert.equal(value.meter,'api_prepaid_balance');
  assert.equal(value.observedAt,at);assert.equal(value.status,'observed');
  assert.doesNotMatch(JSON.stringify(value),/credentialRef|nativecred-|apiKey|tokenLimit/);
  assert.equal(f.gate.snapshot(f.admin,account).status,'not_queried');
  await assert.rejects(f.gate.refresh(f.admin,grant),err('consent_denied'));
  f.advance(300001);assert.equal(f.gate.snapshot(f.admin,other).status,'stale');assert.equal(f.gate.snapshot(f.admin,other).balances,null);
  assert.equal(f.requests.length,1);
});
test('errors never invent zero, expose provider text, or replay; empty response separate',async()=>{
  const f=fixture();
  for(const [status,expected] of [[401,'authentication_denied'],[403,'scope_denied'],[402,'provider_payment_required'],[429,'rate_limited'],[302,'redirect_denied'],[503,'provider_unavailable']]){
    f.read(async({binding})=>({binding,status,body:bytes({error:'sensitive fixture text'})}));
    const result=await f.gate.refresh(f.admin,f.consent());
    assert.equal(result.status,expected);assert.equal(result.balances,null);assert.equal(result.apiAvailable,null);
    assert.doesNotMatch(JSON.stringify(result),/sensitive/);
  }
  f.read(async({binding})=>({binding,status:200,body:bytes({is_available:false,balance_infos:[]})}));
  assert.equal((await f.gate.refresh(f.admin,f.consent())).status,'no_balance_data');
  f.read(async()=>{throw Error('sensitive fixture key');});
  assert.equal((await f.gate.refresh(f.admin,f.consent())).status,'transport_unavailable');
  f.read(async({binding})=>({binding:{...binding,credentialRef:otherRef},status:200,body:bytes(fixtureBody)}));
  assert.equal((await f.gate.refresh(f.admin,f.consent())).status,'invalid_response');
  assert.equal(f.requests.length,9);
});
test('reauthorization/revoke/expiry drops in-flight old evidence and no implicit re-query',async()=>{
  const f=fixture();let finish,entered;
  const ready=new Promise(r=>entered=r);
  f.read(async({binding})=>{entered();return new Promise(r=>{finish=()=>r({binding,status:200,body:bytes(fixtureBody)});});});
  const p=f.gate.refresh(f.admin,f.consent());await ready;
  await assert.rejects(f.gate.refresh(f.admin,f.consent()),err('busy'));
  f.grants.set(account,authorization(account,otherRef,2));finish();
  await assert.rejects(p,err('authorization_denied'));
  assert.equal(f.gate.snapshot(f.admin,account).status,'not_queried');
  f.read(async({binding})=>({binding,status:200,body:bytes(fixtureBody)}));
  assert.equal((await f.gate.refresh(f.admin,f.consent())).credentialEpoch,2);
  f.gate.revoke(account,2);assert.equal(f.gate.snapshot(f.admin,account),null);
  await assert.rejects(f.gate.refresh(f.admin,f.consent()),err('authorization_denied'));
  f.grants.set(account,authorization(account,ref,3));
  assert.equal(f.gate.snapshot(f.admin,account).status,'not_queried');
  f.advance(600000);assert.equal(f.gate.snapshot(f.admin,account),null);
});
test('inflight revoke aborts and timeout never retries or publishes late response',async()=>{
  const f=fixture(20);let signal,release,started;
  const ready=new Promise(r=>started=r);
  f.read(async req=>{signal=req.signal;started();return new Promise(r=>{release=()=>r({binding:req.binding,status:200,body:bytes(fixtureBody)});});});
  const p=f.gate.refresh(f.admin,f.consent());await ready;f.gate.revoke(account,1);
  await assert.rejects(p,err('authorization_denied'));assert.equal(signal.aborted,true);release();
  assert.equal(f.gate.snapshot(f.admin,account),null);
  f.grants.set(account,authorization(account,otherRef,2));
  f.read(async req=>{signal=req.signal;return new Promise(r=>{release=()=>r({binding:req.binding,status:200,body:bytes(fixtureBody)});});});
  const timed=await f.gate.refresh(f.admin,f.consent());
  assert.equal(timed.status,'timeout');assert.equal(signal.aborted,true);release();
  await new Promise(r=>setImmediate(r));assert.equal(f.gate.snapshot(f.admin,account).status,'timeout');
  assert.equal(f.requests.length,2);
});
