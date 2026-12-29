import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync,rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createHash,randomBytes,randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { AxisStore } from '../services/host/store.mjs';
import { createServer } from '../services/host/server.mjs';

const digest=value=>createHash('sha256').update(JSON.stringify(value),'utf8').digest('hex');
const workspace=(requestId,kind,target,payload)=>({type:'workspace',requestId,kind,target,digest:digest(payload)});
const decision=(a,choice,decisionId=randomUUID())=>({
  type:'decision',decisionId,actionId:a.id,revision:a.revision,digest:a.digest,choice
});
const noRecord={state:'not_recorded'};
const conflict={state:'conflict'};

async function fixture(t){
  const dir=mkdtempSync(join(tmpdir(),'axis-request-recovery-')),file=join(dir,'test.sqlite'),admin=randomBytes(32).toString('base64url');
  let store,server,base,current=Date.now();
  async function open(){
    store=new AxisStore(file,admin,{clock:()=>current});
    server=createServer(store);
    server.listen(0,'127.0.0.1');await once(server,'listening');
    base='http://127.0.0.1:'+server.address().port;
  }
  async function close(){
    if(!server)return;
    await new Promise((resolve,reject)=>server.close(e=>e?reject(e):resolve()));
    server=null;store.close();
  }
  await open();t.after(async()=>{await close();rmSync(dir,{recursive:true,force:true});});
  async function api(method,path,actor=admin,args){
    const headers={};
    if(actor)headers.authorization='Bearer '+actor;
    if(method==='POST')headers['content-type']='application/json';
    const r=await fetch(base+path,{method,headers,body:method==='POST'?JSON.stringify(args??{}):undefined});
    return {status:r.status,body:await r.json()};
  }
  async function pair(name='Phone test'){
    const invite=(await api('POST','/api/pair-codes')).body;
    const res=await api('POST','/api/pair',null,{code:invite.code,name});
    assert.equal(res.status,201);return res.body;
  }
  const lookup=(binding,actor=admin)=>api('POST','/api/recovery/lookup',actor,binding);
  async function found(binding,actor=admin){
    const r=await lookup(binding,actor);assert.equal(r.status,200);return r.body;
  }
  async function mutate(path,args,actor=admin){
    const r=await api('POST',path,actor,args);assert.equal(r.status,201);assert.equal(r.body.replayed,false);return r.body;
  }
  async function decide(binding,actor=admin){
    const {actionId,type,...body}=binding;
    return api('POST','/api/actions/'+actionId+'/decisions',actor,body);
  }
  async function snapshot(path='/api/state'){return (await api('GET',path)).body;}
  function writes(){
    return Object.fromEntries(['workspace_requests','workspace_messages','workspace_projects','workspace_sessions','decisions','effects','events']
      .map(table=>[table,store.db.prepare('SELECT count(*) AS n FROM '+table).get().n]));
  }
  return {api,pair,lookup,found,mutate,decide,snapshot,writes,admin,
    restart:async()=>{await close();await open();},advance:ms=>current+=ms};
}
const committed=body=>({state:'committed',result:{...body,replayed:true}});

test('workspace recovery: all four actual HTTP mutations, actor/binding isolation, no writes, persistence',async t=>{
  const f=await fixture(t),phone=await f.pair(),other=await f.pair('Other phone');
  const health=await f.api('GET','/api/health',null);
  assert.ok(health.body.capabilities.includes('request-recovery-v1'));
  const pk=randomUUID(),pname='Project 恢复',pb=workspace(pk,'project','',pname);
  assert.deepEqual(await f.found(pb),noRecord); // absence now does not prevent a later original request
  const p=await f.mutate('/api/projects',{requestId:pk,name:pname});
  const sk=randomUUID(),title='Development 測試 📱',sb=workspace(sk,'session',p.projectId,title);
  const s=await f.mutate('/api/projects/'+p.projectId+'/sessions',{requestId:sk,title});
  const mk=randomUUID(),body='CJK 中文 📱\n"quoted" \\ backslash',mb=workspace(mk,'message',s.sessionId,body);
  const m=await f.mutate('/api/sessions/'+s.sessionId+'/messages',{requestId:mk,body},phone.token);
  const ak=randomUUID(),ab=workspace(ak,'demo_approval',s.sessionId,'demo_marker');
  const a=await f.mutate('/api/sessions/'+s.sessionId+'/demo-approval',{requestId:ak});
  const query='/api/state?sessionId='+s.sessionId,before=await f.snapshot(query),writes=f.writes();
  async function verify(){
    assert.deepEqual(await f.found(pb),committed(p));
    assert.deepEqual(await f.found(sb),committed(s));
    assert.deepEqual(await f.found(mb,phone.token),committed(m));
    assert.deepEqual(await f.found(ab),committed(a));
    const unknown=workspace(randomUUID(),'message',s.sessionId,body);
    assert.deepEqual(await f.found(unknown),noRecord);
    assert.deepEqual(await f.found(mb),noRecord);
    assert.deepEqual(await f.found(mb,other.token),noRecord);
    assert.deepEqual(await f.found(pb,phone.token),noRecord);
    assert.deepEqual(await f.found({...mb,digest:'0'.repeat(64)},phone.token),conflict);
    assert.deepEqual(await f.found({...mb,target:'other-session'},phone.token),conflict);
    assert.deepEqual(await f.found({...mb,kind:'demo_approval'},phone.token),conflict);
    assert.deepEqual(await f.found({...mb,digest:'0'.repeat(64)},other.token),noRecord);
    assert.deepEqual(await f.snapshot(query),before);assert.deepEqual(f.writes(),writes);
  }
  await verify();await f.restart();await verify();
  const replay=await f.api('POST','/api/sessions/'+s.sessionId+'/messages',phone.token,{requestId:mk,body});
  assert.equal(replay.status,201);assert.deepEqual(committed(replay.body),committed(m));assert.equal(replay.body.replayed,true);
  assert.deepEqual(f.writes(),writes);assert.deepEqual(await f.snapshot(query),before);
});

test('decision lookup is tied to stored actor/action/revision/digest/choice, not current terminal action',async t=>{
  const f=await fixture(t),phone=await f.pair(),other=await f.pair('Other phone');
  const sid=(await f.snapshot()).workbench.selectedSessionId;
  await f.mutate('/api/sessions/'+sid+'/demo-approval',{requestId:randomUUID()});
  await f.mutate('/api/sessions/'+sid+'/demo-approval',{requestId:randomUUID()});
  const [a,b]=(await f.snapshot('/api/state?sessionId='+sid)).workbench.actions;
  const approve=decision(a,'approve'),reject=decision(b,'reject');
  assert.deepEqual(await f.found(approve,phone.token),noRecord);
  const appr=await f.decide(approve,phone.token),rej=await f.decide(reject);
  assert.equal(appr.status,200);assert.equal(appr.body.effectCount,1);
  assert.equal(rej.status,200);assert.equal(rej.body.effectCount,0);
  const query='/api/state?sessionId='+sid,before=await f.snapshot(query),writes=f.writes();
  async function verify(){
    assert.deepEqual(await f.found(approve,phone.token),committed(appr.body));
    assert.deepEqual(await f.found(reject),committed(rej.body));
    assert.deepEqual(await f.found(approve),noRecord);
    assert.deepEqual(await f.found(approve,other.token),noRecord);
    assert.deepEqual(await f.found({...approve,choice:'reject'},phone.token),conflict);
    assert.deepEqual(await f.found({...approve,actionId:b.id},phone.token),conflict);
    assert.deepEqual(await f.found({...approve,revision:2},phone.token),conflict);
    assert.deepEqual(await f.found({...approve,digest:'0'.repeat(64)},phone.token),conflict);
    assert.deepEqual(await f.found({...approve,choice:'reject'},other.token),noRecord);
    assert.deepEqual(await f.found(decision(a,'approve'),phone.token),noRecord); // terminal action is not evidence for this exact key
    const competing=decision(a,'reject');
    assert.equal((await f.decide(competing,other.token)).status,409);
    assert.deepEqual(await f.found(competing,other.token),noRecord);
    assert.deepEqual(await f.snapshot(query),before);assert.deepEqual(f.writes(),writes);
  }
  await verify();await f.restart();await verify();
  const replay=await f.decide(approve,phone.token);
  assert.equal(replay.status,200);assert.equal(replay.body.effectCount,1);assert.equal(replay.body.replayed,true);
  assert.deepEqual(f.writes(),writes);assert.deepEqual(await f.snapshot(query),before);
});

test('strict recovery shape validation, current authentication, revoked/expired device',async t=>{
  const f=await fixture(t),phone=await f.pair(),other=await f.pair('Expiring device');
  const sid=(await f.snapshot()).workbench.selectedSessionId;
  const requestId=randomUUID(),wb=workspace(requestId,'message',sid,'phone message');
  const m=await f.mutate('/api/sessions/'+sid+'/messages',{requestId,body:'phone message'},phone.token);
  await f.mutate('/api/sessions/'+sid+'/demo-approval',{requestId:randomUUID()});
  const action=(await f.snapshot('/api/state?sessionId='+sid)).workbench.actions[0];
  const d=decision(action,'approve'),dr=await f.decide(d,phone.token);
  assert.equal(dr.status,200);
  assert.deepEqual(await f.found(wb,phone.token),committed(m));
  const before=await f.snapshot(),writes=f.writes();
  const invalid=[
    {},{type:'unknown'},
    {...wb,actor:phone.device.id},{...wb,requestId:'too short'},{...wb,kind:'decision'},
    {...wb,target:''},{...wb,target:123},{...wb,digest:'bad'}, {...wb,digest:0},
    {...wb,kind:'project'}, {...wb,target:'../other'},
    {...d,id:d.decisionId},{...d,actionId:[]},{...d,revision:0},{...d,revision:1.5},
    {...d,digest:'bad'},{...d,choice:'arbitrary'},{...d,decisionId:'\u0000'},{...d,deviceId:phone.device.id},
    {type:'decision',decisionId:d.decisionId}
  ];
  for(const bad of invalid){
    const r=await f.lookup(bad,phone.token);assert.equal(r.status,400,JSON.stringify(bad));assert.equal(r.body.error,'invalid_recovery');
  }
  assert.equal((await f.lookup(wb,null)).status,401);
  assert.equal((await f.lookup(d,null)).status,401);
  assert.deepEqual(await f.snapshot(),before);assert.deepEqual(f.writes(),writes);
  await f.api('POST','/api/devices/'+phone.device.id+'/revoke',f.admin,{});
  assert.equal((await f.lookup(wb,phone.token)).status,401);
  assert.equal((await f.lookup(d,phone.token)).status,401);
  assert.deepEqual(await f.found(wb),noRecord);
  f.advance(24*60*60*1000);
  assert.equal((await f.lookup(wb,other.token)).status,401);
});
