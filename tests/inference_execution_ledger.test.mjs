import test from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {mkdtempSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {spawnSync} from 'node:child_process';
import {createInferenceExecutionLedger,InferenceLedgerError} from '../services/host/inference_execution_ledger.mjs';

const journalId='a'.repeat(64);
const ctx=Object.freeze({});
const binding=(id='r1',approvalId='a1')=>({
  requestId:id,approvalId,scope:{actorId:'actor',projectId:'p',sessionId:'s',engineId:'ollama-local'},
  model:{id:'qwen2.5-coder:7b',digest:'b'.repeat(64)},inputDigest:'c'.repeat(64),
});
const complete={state:'completed',reason:'stop',outputDigest:'d'.repeat(64)};
const unknown={state:'unknown',reason:'adapter_unknown',outputDigest:null};
const errorIs=code=>e=>e instanceof InferenceLedgerError&&e.code===code;
function fixture(t,{version=2}={}) {
  const dir=mkdtempSync(join(tmpdir(),'axis-inference-ledger-'));
  const path=join(dir,'ledger.sqlite');
  let db,ledger,allowed=()=>true,current=true;
  const seen=[];
  function open() {
    db=new DatabaseSync(path);
    db.exec('PRAGMA synchronous=FULL; PRAGMA journal_mode=WAL; PRAGMA busy_timeout=1000;');
    return db;
  }
  function build(target=db,options={}) {
    return createInferenceExecutionLedger({db:target,journalId,
      authorize:(context,intent)=>{seen.push(intent);return context===ctx&&allowed(intent)===true;},
      isCurrent:()=>current,...options});
  }
  open();
  db.exec(`PRAGMA user_version=${version}; CREATE TABLE axis_metadata(key TEXT PRIMARY KEY,value TEXT NOT NULL)`);
  db.prepare('INSERT INTO axis_metadata VALUES(?,?)').run('journal_id',journalId);
  ledger=build();
  t.after(()=>{try {db.close();}finally {rmSync(dir,{recursive:true,force:true});}});
  return {path,seen,build,
    get db(){return db;},get ledger(){return ledger;},
    reopen(){db.close();open();ledger=build();return ledger;},
    allow(fn){allowed=fn;},setCurrent(value){current=value;}
  };
}

test('complete receipt durable; no repeat claims, no prompt/output storage or migration',t=>{
  const f=fixture(t,{version:3}),b=binding();
  assert.deepEqual(f.ledger.inspect(ctx,b),{state:'not_recorded'});
  assert.equal(f.ledger.prepare(ctx,b).state,'prepared');
  const permit=f.ledger.claim(ctx,b);
  assert.equal(f.ledger.inspect(ctx,b).state,'dispatch_committed');
  assert.deepEqual(Object.keys(permit),[]);
  assert.throws(()=>f.ledger.settle(ctx,permit,complete),errorIs('invalid_permit'));
  assert.deepEqual(f.ledger.consumeDispatchPermit(ctx,permit),b);
  assert.throws(()=>f.ledger.consumeDispatchPermit(ctx,permit),errorIs('invalid_permit'));
  assert.throws(()=>f.ledger.claim(ctx,b),errorIs('binding_unavailable'));
  assert.throws(()=>f.ledger.prepare(ctx,binding('r2','a1')),errorIs('binding_unavailable'));
  assert.deepEqual(f.ledger.settle(ctx,permit,complete),complete);
  assert.throws(()=>f.ledger.settle(ctx,permit,complete),errorIs('invalid_permit'));
  f.reopen();
  assert.deepEqual(f.ledger.inspect(ctx,b),complete);
  assert.throws(()=>f.ledger.claim(ctx,b),errorIs('binding_unavailable'));
  assert.equal(f.db.prepare('PRAGMA user_version').get().user_version,3);
  const row=f.db.prepare('SELECT * FROM axis_inference_executions').get();
  assert.equal(row.input_digest,b.inputDigest);
  assert.equal(row.output_digest,complete.outputDigest);
  assert.deepEqual(Object.keys(row).sort(),['actor_id','approval_id','engine_id','input_digest','model_digest','model_id','output_digest','project_id','reason','request_id','session_id','state'].sort());
  assert.ok(f.seen.every(i=>i.journalId===journalId&&Object.isFrozen(i.binding.scope)));
});

test('prepared but unclaimed restart burns request and approval without replay',t=>{
  const f=fixture(t),b=binding();
  f.ledger.prepare(ctx,b);
  f.reopen();
  assert.deepEqual(f.ledger.inspect(ctx,b),{state:'not_dispatched',reason:'reopened_before_claim',outputDigest:null});
  assert.throws(()=>f.ledger.claim(ctx,b),errorIs('binding_unavailable'));
  assert.throws(()=>f.ledger.prepare(ctx,binding('r2','a1')),errorIs('binding_unavailable'));
  assert.equal(f.ledger.prepare(ctx,binding('r2','a2')).state,'prepared');
});

test('cross-process abrupt exit immediately after durable claim recovers unknown; no dispatch code',t=>{
  const f=fixture(t),b=binding();
  const moduleUrl=new URL('../services/host/inference_execution_ledger.mjs',import.meta.url).href;
  const script=`import {DatabaseSync} from 'node:sqlite';import {createInferenceExecutionLedger} from ${JSON.stringify(moduleUrl)};
    const db=new DatabaseSync(process.argv[1]);db.exec('PRAGMA synchronous=FULL; PRAGMA journal_mode=WAL;');
    const l=createInferenceExecutionLedger({db,journalId:${JSON.stringify(journalId)},authorize:()=>true,isCurrent:()=>true});
    const b=${JSON.stringify(b)};l.prepare({},b);l.claim({},b);
    process.kill(process.pid,'SIGKILL');`;
  const result=spawnSync(process.execPath,['--input-type=module','-e',script,f.path],{timeout:10000,env:{}});
  assert.equal(result.signal,'SIGKILL',String(result.stderr));
  assert.throws(()=>f.ledger.inspect(ctx,b),errorIs('stale_ledger'));
  f.reopen();
  assert.deepEqual(f.ledger.inspect(ctx,b),{state:'unknown',reason:'reopened_after_claim',outputDigest:null});
  assert.throws(()=>f.ledger.claim(ctx,b),errorIs('binding_unavailable'));
  assert.throws(()=>f.ledger.prepare(ctx,binding('r2','a1')),errorIs('binding_unavailable'));
});

test('separate connection reopening fences former ledger and invalidates stale permits',t=>{
  const f=fixture(t),b=binding();
  f.ledger.prepare(ctx,b);
  const permit=f.ledger.claim(ctx,b);
  f.ledger.consumeDispatchPermit(ctx,permit);
  const second=new DatabaseSync(f.path);
  t.after(()=>second.close());
  second.exec('PRAGMA synchronous=FULL;');
  const other=f.build(second);
  assert.equal(other.inspect(ctx,b).state,'unknown');
  assert.throws(()=>other.settle(ctx,permit,complete),errorIs('invalid_permit'));
  assert.throws(()=>f.ledger.settle(ctx,permit,complete),errorIs('stale_ledger'));
  assert.throws(()=>f.ledger.prepare(ctx,binding('r2','a2')),errorIs('unavailable'));
});

test('cancel before claim definitely not dispatched; after claim unknown and late success cannot resurrect',t=>{
  const f=fixture(t),b=binding(),b2=binding('r2','a2');
  f.ledger.prepare(ctx,b);
  assert.equal(f.ledger.cancel(ctx,b).reason,'cancelled_before_claim');
  assert.throws(()=>f.ledger.claim(ctx,b),errorIs('binding_unavailable'));
  f.ledger.prepare(ctx,b2);
  const p=f.ledger.claim(ctx,b2);
  f.ledger.consumeDispatchPermit(ctx,p);
  const cancelled=f.ledger.cancel(ctx,b2);
  assert.deepEqual(cancelled,{state:'unknown',reason:'cancel_requested',outputDigest:null});
  assert.deepEqual(f.ledger.settle(ctx,p,complete),cancelled);
  assert.deepEqual(f.ledger.cancel(ctx,b2),cancelled);
  assert.deepEqual(f.reopen().inspect(ctx,b2),cancelled);
});

test('revocation at claim denies dispatch; revocation after dispatch withholds result',t=>{
  const f=fixture(t),b=binding();
  f.ledger.prepare(ctx,b);
  f.setCurrent(false);
  assert.throws(()=>f.ledger.claim(ctx,b),errorIs('denied'));
  f.setCurrent(true);
  const p=f.ledger.claim(ctx,b);
  f.ledger.consumeDispatchPermit(ctx,p);
  f.setCurrent(false);
  assert.deepEqual(f.ledger.settle(ctx,p,complete),unknown);
  assert.throws(()=>f.ledger.inspect(ctx,b),errorIs('denied'));
  f.setCurrent(true);
  assert.deepEqual(f.ledger.inspect(ctx,b),unknown);
});

test('strict op authorization, scoped binding mismatch, invalid object shape and approval replay',t=>{
  const f=fixture(t),b=binding();
  assert.throws(()=>f.ledger.prepare({},b),errorIs('denied'));
  assert.throws(()=>f.ledger.prepare(ctx,{...b,prompt:'no'}),errorIs('invalid_binding'));
  assert.throws(()=>f.ledger.prepare(ctx,{...b,model:{...b.model,id:'qwen2.5-coder:7b-cloud'}}),errorIs('invalid_binding'));
  assert.throws(()=>f.ledger.prepare(ctx,{...b,scope:{...b.scope,role:'admin'}}),errorIs('invalid_binding'));
  assert.throws(()=>f.ledger.prepare(ctx,{...b,get inputDigest(){throw Error('getter');}}),errorIs('invalid_binding'));
  f.ledger.prepare(ctx,b);
  for (const variant of [{...b,inputDigest:'f'.repeat(64)},{...b,model:{...b.model,digest:'f'.repeat(64)}},
      {...b,scope:{...b.scope,actorId:'other'}},{...b,scope:{...b.scope,projectId:'other'}},
      {...b,scope:{...b.scope,sessionId:'other'}},{...b,approvalId:'other'}]) {
    assert.throws(()=>f.ledger.inspect(ctx,variant),errorIs('binding_unavailable'));
    assert.throws(()=>f.ledger.claim(ctx,variant),errorIs('binding_unavailable'));
  }
  f.allow(i=>i.operation==='inspect-inference');
  assert.equal(f.ledger.inspect(ctx,b).state,'prepared');
  assert.throws(()=>f.ledger.cancel(ctx,b),errorIs('denied'));
  assert.throws(()=>f.ledger.claim(ctx,b),errorIs('denied'));
});

test('unknown adapter outcomes terminal and malformed settle evidence rejected',t=>{
  const f=fixture(t),b=binding();
  f.ledger.prepare(ctx,b);
  const p=f.ledger.claim(ctx,b);
  f.ledger.consumeDispatchPermit(ctx,p);
  assert.throws(()=>f.ledger.settle(ctx,{},complete),errorIs('invalid_permit'));
  assert.throws(()=>f.ledger.settle(ctx,p,{...complete,text:'no'}),errorIs('invalid_result'));
  assert.throws(()=>f.ledger.settle(ctx,p,{...complete,outputDigest:null}),errorIs('invalid_result'));
  assert.deepEqual(f.ledger.settle(ctx,p,unknown),unknown);
  assert.deepEqual(f.reopen().inspect(ctx,b),unknown);
});

test('reject journal mismatch, weaker durability, incomplete schema and lost tables',t=>{
  const f=fixture(t);
  assert.throws(()=>f.build(f.db,{journalId:'f'.repeat(64)}),errorIs('invalid_journal'));
  f.db.exec('PRAGMA synchronous=NORMAL');
  assert.throws(()=>f.build(),errorIs('invalid_journal'));
  f.db.exec('PRAGMA synchronous=FULL; DROP TABLE axis_inference_executions;');
  assert.throws(()=>f.build(),errorIs('invalid_schema'));
  f.db.exec('DROP TABLE axis_inference_ledger_meta;');
  assert.throws(()=>f.build(),errorIs('invalid_schema'));
});

test('claim alone cannot dispatch, cancellation and revocation before consumption burn permit',t=>{
  const f=fixture(t),b=binding(),b2=binding('r2','a2');
  f.ledger.prepare(ctx,b);
  const p=f.ledger.claim(ctx,b);
  f.ledger.cancel(ctx,b);
  assert.throws(()=>f.ledger.consumeDispatchPermit(ctx,p),errorIs('binding_unavailable'));
  assert.throws(()=>f.ledger.consumeDispatchPermit(ctx,p),errorIs('invalid_permit'));
  f.ledger.prepare(ctx,b2);
  const p2=f.ledger.claim(ctx,b2);
  f.setCurrent(false);
  assert.throws(()=>f.ledger.consumeDispatchPermit(ctx,p2),errorIs('denied'));
  f.setCurrent(true);
  assert.throws(()=>f.ledger.consumeDispatchPermit(ctx,p2),errorIs('invalid_permit'));
  assert.throws(()=>f.ledger.settle(ctx,p2,complete),errorIs('invalid_permit'));
  assert.equal(f.reopen().inspect(ctx,b2).state,'unknown');
});

test('async or thenable authorization is never accepted and rejected native promises are observed',async t=>{
  const f=fixture(t);
  let policy=()=>true;
  let currentPolicy=()=>true;
  const ledger=f.build(f.db,{
    authorize:(c,i)=>c===ctx&&policy(i),
    isCurrent:(c,i)=>currentPolicy(i),
  });
  const b=binding();
  let thenProbed=false;
  const thenable={get then(){thenProbed=true;throw Error('do not invoke');}};
  policy=()=>thenable;
  assert.throws(()=>ledger.prepare(ctx,b),errorIs('denied'));
  assert.equal(thenProbed,false);
  policy=async()=>true;
  assert.throws(()=>ledger.prepare(ctx,b),errorIs('denied'));
  policy=async()=>{throw Error('synthetic rejection');};
  assert.throws(()=>ledger.prepare(ctx,b),errorIs('denied'));
  policy=()=>true;
  currentPolicy=()=>Promise.reject(Error('synthetic current rejection'));
  assert.throws(()=>ledger.prepare(ctx,b),errorIs('denied'));
  currentPolicy=()=>Promise.resolve(true);
  assert.throws(()=>ledger.prepare(ctx,b),errorIs('denied'));
  currentPolicy=()=>thenable;
  assert.throws(()=>ledger.prepare(ctx,b),errorIs('denied'));
  assert.equal(thenProbed,false);
  currentPolicy=()=>true;
  assert.equal(ledger.prepare(ctx,b).state,'prepared');
  const p=ledger.claim(ctx,b);
  ledger.consumeDispatchPermit(ctx,p);
  policy=()=>Promise.reject(Error('settlement authorization rejection'));
  assert.throws(()=>ledger.settle(ctx,p,complete),errorIs('denied'));
  policy=()=>true;
  currentPolicy=()=>Promise.reject(Error('settlement scope rejection'));
  assert.deepEqual(ledger.settle(ctx,p,complete),unknown);
  await new Promise(resolve=>setImmediate(resolve)); // allow rejection reporting turn
  currentPolicy=()=>true;
  assert.deepEqual(ledger.inspect(ctx,b),unknown);
});

test('trusted exact llama.cpp target supports metadata lifecycle while preserving historical dedup across reconfiguration',t=>{
  const f=fixture(t),old=binding();
  f.ledger.prepare(ctx,old);
  const oldPermit=f.ledger.claim(ctx,old);
  f.ledger.consumeDispatchPermit(ctx,oldPermit);
  f.ledger.settle(ctx,oldPermit,complete);
  const target={engineId:'llama-cpp-local',modelId:'qwen2.5-coder:7b',modelDigest:'e'.repeat(64)};
  const ledger=f.build(f.db,{target});
  const request=(r,a)=>({...binding(r,a),scope:{...binding().scope,engineId:'llama-cpp-local'},
    model:{id:target.modelId,digest:'e'.repeat(64)}});
  const newer=request('r2','a2');
  target.modelDigest='f'.repeat(64); // config is copied, not live user-controlled
  assert.deepEqual(ledger.inspect(ctx,old),complete); // historical receipt, not grant
  assert.throws(()=>ledger.prepare(ctx,binding('r3','a3')),errorIs('invalid_binding'));
  assert.throws(()=>ledger.prepare(ctx,request('r3','a1')),errorIs('binding_unavailable'));
  assert.throws(()=>ledger.prepare(ctx,{...newer,model:{...newer.model,digest:'f'.repeat(64)}}),errorIs('invalid_binding'));
  assert.throws(()=>ledger.prepare(ctx,{...newer,scope:{...newer.scope,engineId:'arbitrary'}}),errorIs('invalid_binding'));
  assert.equal(ledger.prepare(ctx,newer).state,'prepared');
  const p=ledger.claim(ctx,newer);
  assert.deepEqual(ledger.consumeDispatchPermit(ctx,p),newer);
  assert.deepEqual(ledger.settle(ctx,p,complete),complete);
  const legacy=f.reopen(); // back to old fixed fixture target
  assert.deepEqual(legacy.inspect(ctx,newer),complete);
  assert.throws(()=>legacy.prepare(ctx,request('r4','a4')),errorIs('invalid_binding'));
  assert.throws(()=>legacy.prepare(ctx,binding('r4','a2')),errorIs('binding_unavailable'));
});

test('explicit target configuration rejects unknown pairs, digest-less targets and excess properties',t=>{
  const f=fixture(t);
  const target={engineId:'llama-cpp-local',modelId:'qwen2.5-coder:7b',modelDigest:'e'.repeat(64)};
  for(const invalid of [undefined,null,{...target,engineId:'arbitrary'},
      {...target,modelId:'qwen2.5-coder:7b-cloud'},{...target,modelDigest:null},
      {...target,modelDigest:'A'.repeat(64)},{...target,endpoint:'http://localhost'},
      {engineId:target.engineId,modelId:target.modelId}]) {
    assert.throws(()=>f.build(f.db,{target:invalid}),errorIs('invalid_configuration'));
  }
  // An explicit Ollama configuration is equally pinned; only legacy fixture
  // constructor retains its earlier per-approval digest behavior.
  const ledger=f.build(f.db,{target:{...target,engineId:'ollama-local'}});
  assert.throws(()=>ledger.prepare(ctx,binding()),errorIs('invalid_binding'));
  const b={...binding(),model:{...binding().model,digest:'e'.repeat(64)}};
  assert.equal(ledger.prepare(ctx,b).state,'prepared');
});
