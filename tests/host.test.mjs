import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync,rmSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { randomBytes,randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { AxisStore } from '../services/host/store.mjs';
import { createServer } from '../services/host/server.mjs';
const mkToken=()=>randomBytes(32).toString('base64url');
async function fixture(t){
  const dir=mkdtempSync(path.join(os.tmpdir(),'axis-host-test-')),db=path.join(dir,'test.sqlite'),admin=mkToken();
  let current=Date.now(),store,server,base;
  async function start(){store=new AxisStore(db,admin,{clock:()=>current});server=createServer(store);server.listen(0,'127.0.0.1');await once(server,'listening');base='http://127.0.0.1:'+server.address().port;}
  async function stop(){if(!server)return;await new Promise((resolve,reject)=>server.close(e=>e?reject(e):resolve()));server=null;store.close();}
  await start();
  t.after(async()=>{await stop();rmSync(dir,{recursive:true,force:true});});
  async function api(method,endpoint,token=admin,json,extra={}){
    const headers={...extra};if(token)headers.authorization='Bearer '+token;
    if(method==='POST')headers['content-type']='application/json';
    const r=await fetch(base+endpoint,{method,headers,body:method==='POST'?JSON.stringify(json??{}):undefined});
    return {status:r.status,body:await r.json()};
  }
  async function pair(name='Phone demo'){
    const invitation=await api('POST','/api/pair-codes');
    assert.equal(invitation.status,201);
    const paired=await api('POST','/api/pair',null,{name,code:invitation.body.code});
    assert.equal(paired.status,201);
    return {...paired.body,code:invitation.body.code};
  }
  return {api,pair,admin,advance:ms=>current+=ms,restart:async()=>{await stop();await start();},store:()=>store};
}
const decision=(action,choice,decisionId=randomUUID())=>({revision:action.revision,digest:action.digest,choice,decisionId});
const route=a=>'/api/actions/'+a.id+'/decisions';
test('health, unauthenticated requests, browser origin denied, pairing one-use, limited role',async t=>{
  const f=await fixture(t);
  const health=await f.api('GET','/api/health',null);assert.equal(health.status,200);assert.equal(health.body.mode,'local-demo-marker');
  assert.equal((await f.api('GET','/api/state',null)).status,401);
  assert.equal((await f.api('GET','/api/state',f.admin,undefined,{origin:'https://other.example'})).status,403);
  const phone=await f.pair();assert.equal((await f.api('POST','/api/pair',null,{code:phone.code,name:'replay'})).status,401);
  assert.equal((await f.api('POST','/api/demo',phone.token)).status,403);
  assert.equal((await f.api('POST','/api/pair-codes',phone.token)).status,403);
  assert.equal((await f.api('GET','/api/devices',phone.token)).status,403);
  const res=await f.api('GET','/api/state',phone.token);assert.equal(res.status,200);
  assert.equal(res.body.device.id,phone.device.id);assert.ok(!JSON.stringify(res.body).includes(phone.token));
});
test('A reject=0, B approve=1; same decision retry after restart=1; clients agree',async t=>{
  const f=await fixture(t),phone=await f.pair(),demo=await f.api('POST','/api/demo');
  assert.equal(demo.status,201);const [a,b]=demo.body.actions;
  const reject=await f.api('POST',route(a),phone.token,decision(a,'reject'));assert.equal(reject.status,200);assert.equal(reject.body.status,'rejected');assert.equal(reject.body.effectCount,0);
  const d=decision(b,'approve');const first=await f.api('POST',route(b),phone.token,d);assert.equal(first.status,200);assert.equal(first.body.effectCount,1);assert.equal(first.body.replayed,false);
  await f.restart();
  const replay=await f.api('POST',route(b),phone.token,d);assert.equal(replay.status,200);assert.equal(replay.body.replayed,true);assert.equal(replay.body.effectCount,1);
  const adminState=(await f.api('GET','/api/state')).body,phoneState=(await f.api('GET','/api/state',phone.token)).body;
  assert.deepEqual(adminState.actions,phoneState.actions);assert.equal(adminState.sequence,phoneState.sequence);
  assert.equal(adminState.actions.find(x=>x.id===a.id).effectCount,0);assert.equal(adminState.actions.find(x=>x.id===b.id).effectCount,1);
  assert.equal(adminState.events.filter(e=>e.kind==='demo_marker_committed'&&e.actionId===b.id).length,1);
});
test('stale and tampered binding blocked, unauthorized and conflicting same key blocked',async t=>{
  const f=await fixture(t),phone=await f.pair(),[a,b]=(await f.api('POST','/api/demo')).body.actions;
  const d=decision(a,'approve');
  assert.equal((await f.api('POST',route(a),null,d)).status,401);
  assert.equal((await f.api('POST',route(a),phone.token,{...d,digest:'0'.repeat(64)})).status,409);
  assert.equal((await f.api('POST',route(a),phone.token,{...d,revision:2})).status,409);
  assert.equal((await f.api('POST',route(a),phone.token,{...d,choice:'execute arbitrary'})).status,400);
  assert.equal(f.store().effectCount(a.id),0);
  assert.equal((await f.api('POST',route(a),phone.token,d)).status,200);
  assert.equal((await f.api('POST',route(b),phone.token,{...decision(b,'approve'),decisionId:d.decisionId})).status,409);
  assert.equal((await f.api('POST',route(a),phone.token,{...d,choice:'reject'})).status,409);
  assert.equal((await f.api('POST',route(a),phone.token,decision(a,'approve'))).status,409);
  assert.equal(f.store().effectCount(a.id),1);assert.equal(f.store().effectCount(b.id),0);
});
test('concurrent decisions from two clients: one wins, at most one marker',async t=>{
  const f=await fixture(t),one=await f.pair('One'),two=await f.pair('Two'),a=(await f.api('POST','/api/demo')).body.actions[0];
  const reqs=await Promise.all([f.api('POST',route(a),one.token,decision(a,'approve')),f.api('POST',route(a),two.token,decision(a,'reject'))]);
  assert.deepEqual(reqs.map(r=>r.status).sort(),[200,409]);
  const state=(await f.api('GET','/api/state')).body.actions.find(x=>x.id===a.id);
  assert.equal(state.effectCount,state.status==='succeeded'?1:0);
});
test('expired, replaced, revoked invitations/devices: no approval after loss of authority',async t=>{
  const f=await fixture(t);
  let code=(await f.api('POST','/api/pair-codes')).body.code;f.advance(5*60*1000);
  assert.equal((await f.api('POST','/api/pair',null,{code,name:'expired'})).status,401);
  code=(await f.api('POST','/api/pair-codes')).body.code;
  const phone=await f.pair();assert.equal((await f.api('POST','/api/pair',null,{code,name:'replaced'})).status,401);
  const a=(await f.api('POST','/api/demo')).body.actions[0];
  assert.equal((await f.api('POST','/api/devices/'+phone.device.id+'/revoke')).status,200);
  assert.equal((await f.api('GET','/api/state',phone.token)).status,401);
  assert.equal((await f.api('POST',route(a),phone.token,decision(a,'approve'))).status,401);
  assert.equal(f.store().effectCount(a.id),0);
  const other=await f.pair();f.advance(24*60*60*1000);
  assert.equal((await f.api('GET','/api/state',other.token)).status,401);
});
