import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { randomBytes,randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { AxisStore } from '../services/host/store.mjs';
import { createServer } from '../services/host/server.mjs';
import { remoteRoute } from '../services/host/remote_transport.mjs';

async function fixture(t) {
  const admin=randomBytes(32).toString('base64url');
  let now=1000;
  const store=new AxisStore(':memory:',admin,{clock:()=>now});
  const server=createServer(store);
  server.listen(0,'127.0.0.1');
  await once(server,'listening');
  const port=server.address().port;
  t.after(async()=>{
    await new Promise((resolve,reject)=>server.close(err=>err?reject(err):resolve()));
    store.close();
  });
  // Raw HTTP path, so malformed URL spellings aren't silently normalized by fetch.
  async function api(method,path,{token=admin,body,headers={}}={}) {
    return new Promise((resolve,reject)=>{
      const data=body===undefined?null:JSON.stringify(body);
      const req=http.request({hostname:'127.0.0.1',port,path,method,headers:{
        ...(token?{authorization:'Bearer '+token}:{}),
        ...(data===null?{}:{'content-type':'application/json','content-length':Buffer.byteLength(data)}),
        ...headers,
      }},res=>{
        const parts=[];
        res.on('data',chunk=>parts.push(chunk));
        res.on('error',reject);
        res.on('end',()=>{try{
          resolve({status:res.statusCode,headers:res.headers,body:JSON.parse(Buffer.concat(parts).toString('utf8'))});
        }catch(error){reject(error);}});
      });
      req.on('error',reject);
      req.end(data);
    });
  }
  const state=async(sid)=>{const r=await api('GET','/api/state'+(sid?'?sessionId='+sid:''));assert.equal(r.status,200);return r.body;};
  const createSession=async(pid,title)=>{const r=await api('POST','/api/projects/'+pid+'/sessions',{body:{requestId:randomUUID(),title}});assert.equal(r.status,201);return r.body.sessionId;};
  const send=async(sid,body)=>{const r=await api('POST','/api/sessions/'+sid+'/messages',{body:{requestId:randomUUID(),body}});assert.equal(r.status,201);return r.body;};
  const pair=async(name)=>{const invite=await api('POST','/api/pair-codes',{body:{}});assert.equal(invite.status,201);const r=await api('POST','/api/pair',{token:null,body:{code:invite.body.code,name}});assert.equal(r.status,201);return r.body;};
  const history=(sid,beforeSeq,limit,options)=>api('GET','/api/sessions/'+sid+'/history?beforeSeq='+beforeSeq+'&limit='+limit,options);
  return {store,api,state,createSession,send,pair,history,advance:ms=>now+=ms};
}

test('history keyset pages preserve exact session, order, shape, snapshot and read-only journal across concurrent append',async t=>{
  const f=await fixture(t),initial=(await f.state()).workbench,a=initial.selectedSessionId;
  const b=await f.createSession(initial.projects[0].id,'Other synthetic session');
  // 111 messages (one seed and 55 send/reply pairs), interleaved with another
  // session so the global cursor has gaps. All content is synthetic.
  for(let i=0;i<55;i++){
    await f.send(a,'synthetic A '+i);
    if(i%4===0)await f.send(b,'synthetic B '+i);
  }
  // An action-bearing system message must preserve the existing snapshot shape.
  const approval=await f.api('POST','/api/sessions/'+a+'/demo-approval',{body:{requestId:randomUUID()}});
  assert.equal(approval.status,201);
  const snap=await f.state(a);
  const latest=snap.workbench.messages;
  assert.equal(latest.length,100);
  assert.equal(snap.workbench.sessions.find(s=>s.id===a).messageCount,112);
  const currentPage=await f.history(a,Number.MAX_SAFE_INTEGER,50);
  assert.equal(currentPage.status,200);assert.equal(currentPage.headers['cache-control'],'no-store');
  assert.deepEqual(currentPage.body.messages,latest.slice(-50));
  assert.equal(currentPage.body.messages.at(-1).actionId,approval.body.actionId);
  assert.equal(currentPage.body.hasMore,true);
  assert.equal(currentPage.body.nextBeforeSeq,currentPage.body.messages[0].seq);

  const first=await f.history(a,latest[0].seq,5);
  assert.equal(first.status,200);assert.deepEqual(Object.keys(first.body).sort(),['hasMore','messages','nextBeforeSeq','sessionId']);
  assert.equal(first.body.sessionId,a);assert.equal(first.body.messages.length,5);assert.equal(first.body.hasMore,true);
  assert.equal(first.body.nextBeforeSeq,first.body.messages[0].seq);
  assert.deepEqual(await f.state(a),snap); // reads don't add/update messages, audit events, counters or timestamps.
  const beforeSeq=first.body.nextBeforeSeq;
  const [second,appended]=await Promise.all([f.history(a,beforeSeq,5),f.send(a,'later synthetic A')]);
  assert.ok(appended.messageId);assert.equal(second.status,200);
  const third=await f.history(a,second.body.nextBeforeSeq,5);
  assert.equal(third.status,200);assert.equal(third.body.hasMore,false);assert.equal(third.body.nextBeforeSeq,null);
  assert.equal(third.body.messages.length,2);
  assert.deepEqual((await f.history(a,beforeSeq,5)).body,second.body); // request retry is a read, no replay effect.
  assert.deepEqual((await f.history(a,latest[0].seq,5)).body,first.body);
  const merged=[...third.body.messages,...second.body.messages,...first.body.messages,...latest];
  assert.equal(merged.length,112);
  assert.equal(new Set(merged.map(m=>m.seq)).size,112);
  assert.ok(merged.every((m,i)=>m.sessionId===a&&(i===0||merged[i-1].seq<m.seq)));
  assert.equal(merged[0].id,initial.messages[0].id);
  assert.ok(merged.every(m=>!m.body.startsWith('synthetic B')));
  const allB=(await f.history(b,Number.MAX_SAFE_INTEGER,50)).body;
  assert.deepEqual(allB.messages,(await f.state(b)).workbench.messages);
  const stateAfter=await f.state(a);
  assert.equal(stateAfter.workbench.messages.length,100);
  assert.equal(stateAfter.workbench.sessions.find(s=>s.id===a).messageCount,114);
  assert.equal(stateAfter.workbench.messages.at(-2).body,'later synthetic A');
});

test('history terminal exact-limit and empty pages do not fabricate a cursor',async t=>{
  const f=await fixture(t),w=(await f.state()).workbench,sid=w.selectedSessionId;
  const one=await f.history(sid,Number.MAX_SAFE_INTEGER,1);
  assert.deepEqual(one.body,{sessionId:sid,messages:w.messages,hasMore:false,nextBeforeSeq:null});
  const none=await f.history(sid,1,50);
  assert.deepEqual(none.body,{sessionId:sid,messages:[],hasMore:false,nextBeforeSeq:null});
  assert.equal((await f.history('unknown-session',5,1)).status,404);
  // A legacy approval-only session is not a workbench session.
  const legacy=(await f.api('POST','/api/demo',{body:{}})).body;
  assert.equal((await f.history(legacy.sessionId,5,1)).status,404);
  assert.equal((await f.state('unknown-session')).workbench.selectedSessionId,sid); // existing state fallback unchanged.
});

test('history requires authenticated local role, obeys journal pins, revocation and expiration',async t=>{
  const f=await fixture(t),sid=(await f.state()).workbench.selectedSessionId;
  const opts=token=>({token});
  for(const token of [null,'unknown'])assert.equal((await f.history(sid,10,10,opts(token))).status,401);
  const phone=await f.pair('synthetic local device');
  const correct=(await f.history(sid,10,10)).body;
  assert.deepEqual((await f.history(sid,10,10,opts(phone.token))).body,correct);
  assert.equal((await f.history(sid,10,10,{headers:{'x-axis-journal-id':'f'.repeat(64)}})).status,409);
  assert.equal((await f.history(sid,10,10,{headers:{'x-axis-journal-id':'short'}})).status,409);
  assert.deepEqual((await f.history(sid,10,10,{headers:{'x-axis-journal-id':f.store.journalId}})).body,correct);
  assert.equal((await f.history(sid,10,10,{headers:{origin:'http://127.0.0.1'}})).status,403);
  const remote=f.store.issueRemoteDevice('synthetic remote device',{
    endpoint:'https://127.0.0.1:4443',runtimeId:f.store.runtimeId,journalId:f.store.journalId,tlsFingerprint:'a'.repeat(64),
  });
  assert.equal((await f.history(sid,10,10,opts(remote.token))).status,401);
  assert.equal((await f.api('POST','/api/devices/'+phone.device.id+'/revoke',{body:{}})).status,200);
  assert.equal((await f.history(sid,10,10,opts(phone.token))).status,401);
  const expiring=await f.pair('synthetic expiring device');
  f.advance(24*60*60*1000);
  assert.equal((await f.history(sid,10,10,opts(expiring.token))).status,401);
});

test('history rejects missing, malformed, duplicate, aliased and out-of-range query fields',async t=>{
  const f=await fixture(t),sid=(await f.state()).workbench.selectedSessionId,p='/api/sessions/'+sid+'/history';
  const bad=[
    '', '?', '?beforeSeq=5', '?limit=5', '?beforeSeq=5&limit=',
    '?beforeSeq=0&limit=5','?beforeSeq=-1&limit=5','?beforeSeq=01&limit=5',
    '?beforeSeq=1.5&limit=5','?beforeSeq=1e2&limit=5','?beforeSeq=+5&limit=5',
    '?beforeSeq=%35&limit=5','?beforeSeq=9007199254740992&limit=5',
    '?beforeSeq=99999999999999999&limit=5','?beforeSeq=5&limit=0',
    '?beforeSeq=5&limit=51','?beforeSeq=5&limit=01','?beforeSeq=5&limit=1.5',
    '?beforeSeq=5&limit=1e1','?beforeSeq=5&limit=+1','?beforeSeq=5&limit=%31',
    '?beforeSeq=5&limit=5&limit=5','?beforeSeq=5&beforeSeq=5&limit=5',
    '?beforeSeq=5&limit=5&extra=1','?beforeSeq=5&limit=5&',
    '?limit=5&beforeSeq=5','?%62eforeSeq=5&limit=5','?beforeSeq=5&limit=5#fragment',
  ];
  for(const q of bad){
    const r=await f.api('GET',p+q);
    assert.equal(r.status,400,q);assert.equal(r.body.error,'invalid_history',q);
  }
  const q='?beforeSeq=5&limit=5';
  assert.ok((await f.api('GET','/api/health',{token:null})).body.capabilities.includes('history-v1'));
  assert.equal(remoteRoute('GET',p+q),null); // generic remote transport remains fail-closed.
  assert.equal(remoteRoute('GET',p+q,{historyEnabled:true}),'approver');
  for(const alias of [p.replace('/history','/./history'),p.replace('/history','/%2e/history'),'http://127.0.0.1'+p]){
    const r=await f.api('GET',alias+q);
    assert.equal(r.status,400,alias);
  }
  assert.equal((await f.api('POST',p+q,{body:{}})).status,404);
  assert.equal((await f.api('GET',p.replace(sid,'x'.repeat(129))+q)).status,404);
  assert.equal((await f.history(sid,Number.MAX_SAFE_INTEGER,50)).status,200);
});
