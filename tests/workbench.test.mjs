import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync,rmSync,readdirSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { randomBytes,randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { DatabaseSync } from 'node:sqlite';
import { AxisStore } from '../services/host/store.mjs';
import { createServer } from '../services/host/server.mjs';
const token=()=>randomBytes(32).toString('base64url');
async function fixture(t){
  const dir=mkdtempSync(join(tmpdir(),'axis-workbench-test-')),file=join(dir,'test.sqlite'),admin=token();
  let store,server,base;
  async function open(){store=new AxisStore(file,admin);server=createServer(store);server.listen(0,'127.0.0.1');await once(server,'listening');base='http://127.0.0.1:'+server.address().port;}
  async function close(){if(!server)return;await new Promise((resolve,reject)=>server.close(e=>e?reject(e):resolve()));server=null;store.close();}
  await open();t.after(async()=>{await close();rmSync(dir,{recursive:true,force:true});});
  async function api(method,path,auth=admin,body){
    const headers={};if(auth)headers.authorization='Bearer '+auth;
    if(method==='POST')headers['content-type']='application/json';
    const r=await fetch(base+path,{method,headers,body:method==='POST'?JSON.stringify(body??{}):undefined});
    return {status:r.status,body:await r.json()};
  }
  async function pair(name='iPhone demo'){
    const invite=(await api('POST','/api/pair-codes')).body;
    const r=await api('POST','/api/pair',null,{code:invite.code,name});assert.equal(r.status,201);return r.body;
  }
  return {api,pair,admin,restart:async()=>{await close();await open();}};
}
const work=(r)=>r.body.workbench;
test('v1 backup + atomic schema upgrade keeps legacy session, reopening does not duplicate seed',()=>{
  const dir=mkdtempSync(join(tmpdir(),'axis-upgrade-test-')),file=join(dir,'axis.sqlite'),secret=token();
  try{
    const old=new DatabaseSync(file);old.exec('CREATE TABLE sessions(id TEXT PRIMARY KEY,title TEXT NOT NULL,created_at INTEGER NOT NULL); PRAGMA user_version=1;');
    old.prepare('INSERT INTO sessions VALUES(?,?,?)').run('legacy','M1 approval old session',10);old.close();
    let store=new AxisStore(file,secret),actor=store.auth(secret),state=store.snapshot(actor);
    assert.equal(store.db.prepare('PRAGMA user_version').get().user_version,2);
    assert.equal(state.sessions.find(s=>s.id==='legacy').title,'M1 approval old session');
    assert.equal(state.workbench.sessions.length,1);
    assert.equal(state.workbench.messages.length,1);
    assert.equal(state.workbench.modelCalls,0);
    const backup=readdirSync(dir).filter(x=>x.includes('.v1-backup-'));assert.equal(backup.length,1);
    const bak=new DatabaseSync(join(dir,backup[0]),{readOnly:true});
    assert.equal(bak.prepare('PRAGMA user_version').get().user_version,1);
    assert.equal(bak.prepare('SELECT title FROM sessions WHERE id=?').get('legacy').title,'M1 approval old session');bak.close();
    store.close();store=new AxisStore(file,secret);state=store.snapshot(store.auth(secret));
    assert.equal(state.workbench.sessions.length,1);assert.equal(readdirSync(dir).filter(x=>x.includes('.v1-backup-')).length,1);store.close();
  }finally{rmSync(dir,{recursive:true,force:true});}
});
test('two clients share project, new conversation, messages and restart persistence, replay is idempotent',async t=>{
  const f=await fixture(t),phone=await f.pair();
  const initial=work(await f.api('GET','/api/state',phone.token));assert.equal(initial.projects.length,1);assert.equal(initial.modelCalls,0);
  const requestId=randomUUID();
  const pj=await f.api('POST','/api/projects',f.admin,{requestId,name:'Project A'});assert.equal(pj.status,201);
  const repeated=await f.api('POST','/api/projects',f.admin,{requestId,name:'Project A'});assert.equal(repeated.body.projectId,pj.body.projectId);assert.equal(repeated.body.replayed,true);
  const p=pj.body.projectId;
  const session=await f.api('POST','/api/projects/'+p+'/sessions',f.admin,{requestId:randomUUID(),title:'Feature demo'});assert.equal(session.status,201);
  const s=session.body.sessionId,route='/api/sessions/'+s+'/messages',query='/api/state?sessionId='+s;
  const send={requestId:randomUUID(),body:'Try on phone, line 1\\nline 2'};
  const first=await f.api('POST',route,phone.token,send);assert.equal(first.status,201);
  const replay=await f.api('POST',route,phone.token,send);assert.equal(replay.body.replayed,true);assert.equal(replay.body.messageId,first.body.messageId);
  assert.equal((await f.api('POST',route,f.admin,send)).status,409);
  assert.equal((await f.api('POST',route,phone.token,{...send,body:'changed'})).status,409);
  const admin=work(await f.api('GET',query)),other=work(await f.api('GET',query,phone.token));
  assert.deepEqual(admin.messages,other.messages);assert.equal(admin.messages.length,3);
  assert.equal(admin.messages[1].body,send.body);assert.equal(admin.messages[2].role,'assistant');
  assert.equal(admin.sessions.find(x=>x.id===s).messageCount,3);
  assert.equal(admin.selectedSessionId,s);
  await f.restart();
  assert.deepEqual(work(await f.api('GET',query,phone.token)).messages,admin.messages);
  assert.equal(work(await f.api('GET',query)).modelCalls,0);
});
test('workbench approval belongs to exact conversation and updates one system message, legacy demo remains separate',async t=>{
  const f=await fixture(t),phone=await f.pair(),s=work(await f.api('GET','/api/state')).selectedSessionId;
  const query='/api/state?sessionId='+s,route='/api/sessions/'+s+'/demo-approval',requestId=randomUUID();
  assert.equal((await f.api('POST',route,phone.token,{requestId})).status,403);
  const created=await f.api('POST',route,f.admin,{requestId});assert.equal(created.status,201);
  assert.equal((await f.api('POST',route,f.admin,{requestId})).body.replayed,true);
  let ws=work(await f.api('GET',query));assert.equal(ws.actions.length,1);assert.equal(ws.messages.length,2);
  const a=ws.actions[0],d={decisionId:randomUUID(),revision:a.revision,digest:a.digest,choice:'approve'},decision='/api/actions/'+a.id+'/decisions';
  assert.equal((await f.api('POST',decision,phone.token,{...d,digest:'0'.repeat(64)})).status,409);
  assert.equal((await f.api('POST',decision,phone.token,d)).body.effectCount,1);
  assert.equal((await f.api('POST',decision,phone.token,d)).body.replayed,true);
  ws=work(await f.api('GET',query));assert.equal(ws.messages.length,3);assert.equal(ws.actions[0].effectCount,1);
  assert.equal(ws.messages.at(-1).actionId,a.id);assert.equal(ws.sessions.find(x=>x.id===s).pendingCount,0);
  assert.equal((await f.api('POST','/api/demo',f.admin)).status,201);
  assert.equal(work(await f.api('GET',query)).actions.length,1);
});
test('role boundaries, input validation and revoke apply to workspace',async t=>{
  const f=await fixture(t),phone=await f.pair(),w=work(await f.api('GET','/api/state')),s=w.selectedSessionId;
  assert.equal((await f.api('POST','/api/projects',phone.token,{requestId:randomUUID(),name:'Demo'})).status,403);
  assert.equal((await f.api('POST','/api/projects/'+w.projects[0].id+'/sessions',phone.token,{requestId:randomUUID(),title:'Demo'})).status,403);
  assert.equal((await f.api('POST','/api/sessions/'+s+'/messages',phone.token,{requestId:'short',body:'x'})).status,400);
  assert.equal((await f.api('POST','/api/sessions/'+s+'/messages',phone.token,{requestId:randomUUID(),body:'  '})).status,400);
  assert.equal((await f.api('POST','/api/sessions/not-real/messages',phone.token,{requestId:randomUUID(),body:'demo'})).status,404);
  await f.api('POST','/api/devices/'+phone.device.id+'/revoke',f.admin);
  assert.equal((await f.api('POST','/api/sessions/'+s+'/messages',phone.token,{requestId:randomUUID(),body:'demo'})).status,401);
  assert.equal(work(await f.api('GET','/api/state')).messages.length,1);
});
test('startup port already occupied does not create or migrate runtime files',async t=>{
  const {start}=await import('../services/host/server.mjs');
  const {existsSync}=await import('node:fs');
  const {createServer:netServer}=await import('node:net');
  const parent=mkdtempSync(join(tmpdir(),'axis-bind-test-')),runtime=join(parent,'must-not-create');
  const blocker=netServer();blocker.listen(0,'127.0.0.1');await once(blocker,'listening');
  t.after(async()=>{await new Promise(resolve=>blocker.close(resolve));rmSync(parent,{recursive:true,force:true});});
  const attempt=start({runtimeDir:runtime,port:blocker.address().port});
  const [err]=await once(attempt.server,'error');
  assert.equal(err.code,'EADDRINUSE');assert.equal(existsSync(runtime),false);assert.equal(attempt.store,null);
});
test('normal host startup creates a private valid token and a workbench-capable ready state',async t=>{
  const {start}=await import('../services/host/server.mjs');
  const {readFileSync,statSync}=await import('node:fs');
  const dir=mkdtempSync(join(tmpdir(),'axis-start-ready-'));
  const started=start({runtimeDir:dir,port:0});
  await once(started.server,'axis-ready');
  t.after(async()=>{await new Promise(resolve=>started.server.close(resolve));rmSync(dir,{recursive:true,force:true});});
  const path=join(dir,'admin-token'),raw=readFileSync(path,'utf8');
  assert.match(raw,/^[A-Za-z0-9_-]{43}\n$/);
  if(process.platform!=='win32')assert.equal(statSync(path).mode&0o777,0o600);
  const base='http://127.0.0.1:'+started.server.address().port;
  const health=await (await fetch(base+'/api/health')).json();
  assert.ok(health.capabilities.includes('workbench-v1'));
  const state=await fetch(base+'/api/state',{headers:{authorization:'Bearer '+raw.trim()}});
  assert.equal(state.status,200);assert.equal((await state.json()).workbench.modelCalls,0);
});


test('bounded conversation reserves both chat messages and pending approval audit; replay stays available',async t=>{
  const f=await fixture(t),phone=await f.pair(),s=work(await f.api('GET','/api/state')).selectedSessionId;
  const query='/api/state?sessionId='+s, route='/api/sessions/'+s+'/messages', approval='/api/sessions/'+s+'/demo-approval';
  let last;
  for(let i=0;i<248;i++){
    last={requestId:randomUUID(),body:'synthetic capacity '+i};
    assert.equal((await f.api('POST',route,phone.token,last)).status,201);
  }
  const inv={requestId:randomUUID()};
  assert.equal((await f.api('POST',approval,f.admin,inv)).status,201);
  const before=work(await f.api('GET',query)), action=before.actions[0];
  assert.equal(before.sessions.find(x=>x.id===s).messageCount,498);
  assert.equal(before.sessions.find(x=>x.id===s).pendingCount,1);
  assert.equal((await f.api('POST',route,phone.token,{requestId:randomUUID(),body:'cannot fit'})).status,409);
  assert.equal((await f.api('POST',approval,f.admin,{requestId:randomUUID()})).status,409);
  assert.equal((await f.api('POST',route,phone.token,last)).body.replayed,true);
  assert.equal((await f.api('POST',approval,f.admin,inv)).body.replayed,true);
  const decision={decisionId:randomUUID(),revision:action.revision,digest:action.digest,choice:'approve'};
  const path='/api/actions/'+action.id+'/decisions';
  const decided=await f.api('POST',path,phone.token,decision);assert.equal(decided.status,200);assert.equal(decided.body.effectCount,1);
  assert.equal((await f.api('POST',path,phone.token,decision)).body.replayed,true);
  const after=work(await f.api('GET',query));
  assert.equal(after.sessions.find(x=>x.id===s).messageCount,499);
  assert.equal(after.sessions.find(x=>x.id===s).pendingCount,0);
  assert.equal(after.actions[0].effectCount,1);
  await f.restart();
  assert.equal((await f.api('POST',route,phone.token,last)).body.replayed,true);
  assert.equal((await f.api('POST',route,phone.token,{requestId:randomUUID(),body:'cannot fit pair'})).status,409);
  assert.equal(work(await f.api('GET',query)).sessions.find(x=>x.id===s).messageCount,499);
});

test('grandfathered over-capacity conversation can always resolve an existing approval',()=>{
  const dir=mkdtempSync(join(tmpdir(),'axis-legacy-capacity-')),file=join(dir,'test.sqlite'),secret=token();
  const store=new AxisStore(file,secret);
  try{
    const actor=store.auth(secret),sid=store.snapshot(actor).workbench.selectedSessionId;
    const result=store.workbench.requestApproval(actor,sid,{requestId:randomUUID()});
    // Explicit legacy fixture: prior implementation could exceed cap through system messages.
    store.transaction(()=>{for(let i=0;i<499;i++)store.workbench.message(sid,'system','legacy synthetic message',i+1);});
    const action=store.snapshot(actor,sid).workbench.actions[0];
    assert.equal(action.id,result.actionId);
    assert.throws(()=>store.workbench.send(actor,sid,{requestId:randomUUID(),body:'cannot fit'}),e=>e.code==='capacity');
    const decision={decisionId:randomUUID(),revision:action.revision,digest:action.digest,choice:'reject'};
    const receipt=store.decide(actor,action.id,decision);
    assert.equal(receipt.effectCount,0);assert.equal(receipt.status,'rejected');
    assert.equal(store.decide(actor,action.id,decision).replayed,true);
    const after=store.snapshot(actor,sid).workbench;
    assert.equal(after.sessions.find(x=>x.id===sid).messageCount,502);
    assert.equal(after.sessions.find(x=>x.id===sid).pendingCount,0);
  }finally{store.close();rmSync(dir,{recursive:true,force:true});}
});
