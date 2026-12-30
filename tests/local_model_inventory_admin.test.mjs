import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import net from 'node:net';
import {once} from 'node:events';
import {setTimeout as delay} from 'node:timers/promises';
import {mkdtempSync,readFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomBytes} from 'node:crypto';
import {start,createServer} from '../services/host/server.mjs';
import {AxisStore} from '../services/host/store.mjs';
import {challenge,verifyJournalProof,makeStopProof} from '../services/host/lifecycle.mjs';
import {makeRemoteControlProof} from '../services/host/remote_control.mjs';
import {remoteRoute} from '../services/host/remote_transport.mjs';
import {createLocalModelInventoryAdmin,makeLocalModelInventoryProof} from '../services/host/local_model_inventory_admin.mjs';

const PATH='/api/host/local-model-inventory';
const row=(name='qwen2.5-coder:7b')=>({name,model:name,digest:'a'.repeat(64),size:4680000000,
  capabilities:['completion','tools'],details:{format:'gguf',runner:'ggml',context_length:32768,embedding_length:3584}});
const hex=()=>randomBytes(32).toString('hex');
const usage={status:'unknown',used:null,remaining:null,limit:null,resetAt:null};
function send(res,value,status=200){
  const body=JSON.stringify(value);
  res.writeHead(status,{'content-type':'application/json','content-length':Buffer.byteLength(body)});res.end(body);
}
async function waitFor(check,ms=1000){
  const until=Date.now()+ms;
  do{if(check())return;await delay(5);}while(Date.now()<until);
  throw Error('fixture deadline');
}
async function fixture(t,{timeoutMs=500,ttlMs=1000}={}){
  let at=1_800_000_000_000,handler=(call,res)=>send(res,{models:[row()]});
  const calls=[];
  const daemon=http.createServer((req,res)=>{
    const parts=[];req.on('data',c=>parts.push(c));req.on('end',()=>{
      const call={method:req.method,path:req.url,body:Buffer.concat(parts).toString('utf8'),headers:req.headers};
      calls.push(call);handler(call,res);
    });
  });
  daemon.listen(0,'127.0.0.1');await once(daemon,'listening');
  const daemonPort=daemon.address().port;
  assert.ok(daemonPort>=32768&&daemonPort!==11434);
  const controller=createLocalModelInventoryAdmin({profile:'fixture-loopback',fixtureOrigin:'http://127.0.0.1:'+daemonPort,
    fixtureClock:()=>at,fixtureTimeoutMs:timeoutMs,fixtureTtlMs:ttlMs,gateClock:()=>at});
  const dir=mkdtempSync(join(tmpdir(),'axis-local-model-admin-'));
  const host=start({runtimeDir:dir,port:0,localModelInventoryAdmin:controller});
  await once(host.server,'axis-ready');
  let closed=false;const hostClosed=new Promise(resolve=>host.server.once('axis-closed',()=>{closed=true;resolve();}));
  t.after(async()=>{
    daemon.closeAllConnections();await new Promise(resolve=>daemon.close(resolve));
    if(!closed){host.server.close();await hostClosed;}
    rmSync(dir,{recursive:true,force:true});
  });
  const token=readFileSync(join(dir,'admin-token'),'utf8').trim();
  const port=host.server.address().port,base='http://127.0.0.1:'+port;
  const nonce=challenge(),id=await(await fetch(base+'/api/host/identity?challenge='+nonce)).json();
  assert.ok(verifyJournalProof(token,port,nonce,id));
  const signed=(action,params=action==='status'?{}:{confirm:true},opts={})=>makeLocalModelInventoryProof(token,id,action,params,{now:at,...opts});
  const headers=(auth=token,extras={})=>({'authorization':'Bearer '+auth,'x-axis-journal-id':id.journalId,'content-type':'application/json',...extras});
  async function api(action,data=signed(action),{path=PATH+'/'+action,auth=token,extraHeaders={},raw=null,method='POST'}={}){
    const response=await fetch(base+path,{method,headers:headers(auth,extraHeaders),
      ...(method==='POST'?{body:raw??JSON.stringify(data)}:{})});
    return {status:response.status,body:await response.json(),headers:response.headers};
  }
  return {calls,host,hostClosed,controller,token,id,base,signed,headers,api,
    advance(ms){at+=ms;},get at(){return at;},handler(fn){handler=fn;}};
}
function assertDenied(r){assert.ok([400,401,403,404].includes(r.status),JSON.stringify(r.body));assert.equal(Object.hasOwn(r.body,'inventory'),false);}
function assertScope(r,f){
  assert.equal(r.status,200);assert.equal(r.body.version,1);
  assert.deepEqual(r.body.scope,{runtimeId:f.id.runtimeId,instanceId:f.id.instanceId,port:f.id.port,journalId:f.id.journalId});
  assert.equal(r.headers.get('cache-control'),'no-store');
}
test('managed temporary host advertises inventory; startup, health, signed status and ordinary workspace never dial daemon',async t=>{
  const f=await fixture(t);
  const health=await(await fetch(f.base+'/api/health')).json();
  assert.ok(health.capabilities.includes('local-model-inventory-v1'));
  assert.ok(health.capabilities.includes('remote-control-v1'));assert.ok(health.capabilities.includes('workbench-v1'));
  const status=await f.api('status');assertScope(status,f);
  assert.equal(status.body.inventory.state,'unknown');assert.equal(status.body.inventory.models,null);
  assert.deepEqual(status.body.inventory.usage,usage);assert.deepEqual(f.calls,[]);
  const state=await(await fetch(f.base+'/api/state',{headers:{authorization:'Bearer '+f.token}})).json();
  const session=state.workbench.selectedSessionId;
  const msg=await fetch(f.base+'/api/sessions/'+session+'/messages',{method:'POST',headers:f.headers(),
    body:JSON.stringify({requestId:hex(),body:'Synthetic ordinary workspace text'})});
  assert.equal(msg.status,201);assert.deepEqual(f.calls,[]);
  const proof=f.signed('refresh');
  const refresh=await f.api('refresh',proof);assertScope(refresh,f);
  assert.equal(refresh.body.inventory.state,'fresh');assert.equal(refresh.body.inventory.models[0].canonicalId,'qwen2.5-coder:7b');
  assert.equal(refresh.body.inventory.models[0].executionStatus,'not_tested');
  assert.deepEqual(refresh.body.inventory.usage,usage);
  assert.equal(refresh.body.inventory.observedAt,f.at);
  assert.deepEqual(f.calls.map(c=>[c.method,c.path,c.body]),[['GET','/api/tags','']]);
  assert.equal(f.calls[0].headers.authorization,undefined);assert.equal(f.calls[0].headers.cookie,undefined);
  assert.ok(!JSON.stringify(refresh.body).includes(f.token));
  assertDenied(await f.api('refresh',proof)); // nonce consumed, no GET replay
  const cached=await f.api('status');assertScope(cached,f);assert.deepEqual(cached.body.inventory,refresh.body.inventory);
  f.advance(1000);
  const stale=await f.api('status');assert.equal(stale.body.inventory.state,'stale');assert.equal(stale.body.inventory.observedAt,refresh.body.inventory.observedAt);
  assert.deepEqual(stale.body.inventory.models,refresh.body.inventory.models);
  assert.equal(f.calls.length,1);
  assert.equal(remoteRoute('POST',PATH+'/refresh',{pairingVersion:2}),null);
});

test('proof/action/nonce/expiry, wrong instance/journal, device actor and browser/path/header denial cause zero daemon I/O',async t=>{
  const f=await fixture(t);
  const proof=f.signed('refresh');
  assertDenied(await f.api('refresh',{...proof,proof:'f'.repeat(64)}));
  assertDenied(await f.api('refresh',{...proof,params:{confirm:false}}));
  assertDenied(await f.api('refresh',{...proof,params:{confirm:true,origin:'http://127.0.0.1:11434'}}));
  assertDenied(await f.api('refresh',f.signed('status')));
  assertDenied(await f.api('refresh',f.signed('refresh',{confirm:true},{now:f.at-30000})));
  assertDenied(await f.api('refresh',f.signed('refresh',{confirm:true},{now:f.at+5001})));
  assertDenied(await f.api('refresh',{...proof,instanceId:hex()}));
  assertDenied(await f.api('refresh',{...proof,journalId:hex()}));
  assertDenied(await f.api('refresh',makeLocalModelInventoryProof(f.token,{...f.id,instanceId:hex()},'refresh',{confirm:true},{now:f.at})));
  assertDenied(await f.api('refresh',makeLocalModelInventoryProof(f.token,{...f.id,journalId:hex()},'refresh',{confirm:true},{now:f.at})));
  assertDenied(await f.api('refresh',proof,{extraHeaders:{'x-axis-journal-id':hex()}}));
  assertDenied(await f.api('refresh',proof,{extraHeaders:{origin:'https://example.invalid'}}));
  assertDenied(await f.api('refresh',proof,{extraHeaders:{origin:''}}));
  assertDenied(await f.api('refresh',proof,{extraHeaders:{'sec-fetch-site':'same-origin'}}));
  assertDenied(await f.api('refresh',proof,{extraHeaders:{'proxy-authorization':'synthetic'}}));
  assertDenied(await f.api('refresh',proof,{path:PATH+'/refresh?x=1'}));
  assertDenied(await f.api('refresh',proof,{path:PATH+'/%72efresh'}));
  assertDenied(await f.api('refresh',proof,{raw:JSON.stringify(proof,null,2)}));
  assertDenied(await f.api('refresh',proof,{raw:JSON.stringify(proof).replace('"action":"refresh"','"action":"refresh","action":"refresh"')}));
  assertDenied(await f.api('refresh',proof,{method:'GET'}));
  const invite=await(await fetch(f.base+'/api/pair-codes',{method:'POST',headers:f.headers(),body:'{}'})).json();
  const paired=await(await fetch(f.base+'/api/pair',{method:'POST',headers:{'content-type':'application/json'},
    body:JSON.stringify({code:invite.code,name:'Disposable local test device'})})).json();
  assertDenied(await f.api('refresh',proof,{auth:paired.token}));
  const remote=f.host.store.issueRemoteDevice('Disposable remote test device',{
    runtimeId:f.id.runtimeId,journalId:f.id.journalId,tlsFingerprint:hex(),endpoint:'https://127.0.0.1:8044'});
  assertDenied(await f.api('refresh',proof,{auth:remote.token}));
  // Same valid admin, action and body shape, but different control domain.
  const remoteProof=makeRemoteControlProof(f.token,f.id,'status',{}, {now:f.at});
  assertDenied(await f.api('status',remoteProof));
  const nonce=hex();
  assert.equal((await f.api('status',f.signed('status',{},{nonce}))).status,200);
  assertDenied(await f.api('refresh',f.signed('refresh',{confirm:true},{nonce})));
  assert.deepEqual(f.calls,[]);
});

test('signed refresh single flight; daemon error/empty returns stale/observed empty without fake quota',async t=>{
  const f=await fixture(t);let held;
  f.handler((call,res)=>{held=res;});
  const pending=f.api('refresh');await waitFor(()=>held);
  const status=await f.api('status');assert.equal(status.body.inventory.refreshing,true);assert.equal(status.body.inventory.models,null);
  const busy=await f.api('refresh');assert.equal(busy.status,409);assert.equal(busy.body.error,'model_inventory_busy');
  assert.equal(f.calls.length,1);
  send(held,{models:[row()]});
  const result=await pending;assertScope(result,f);assert.equal(result.body.inventory.state,'fresh');
  f.handler((call,res)=>send(res,{error:'default'},503));
  const failed=await f.api('refresh');assertScope(failed,f);assert.equal(failed.body.inventory.state,'stale');
  assert.deepEqual(failed.body.inventory.models,result.body.inventory.models);
  assert.equal(failed.body.inventory.observedAt,result.body.inventory.observedAt);
  f.handler((call,res)=>send(res,{models:[]}));
  const empty=await f.api('refresh');assertScope(empty,f);
  assert.equal(empty.body.inventory.state,'fresh');assert.equal(empty.body.inventory.localCandidateCount,0);
  assert.deepEqual(empty.body.inventory.models,[]);assert.deepEqual(empty.body.inventory.usage,usage);
  assert.equal(f.calls.length,3);
});

test('post-dispatch admin credential loss and expired proof cannot publish candidate or cached data; fresh status preserves stale prior evidence',async t=>{
  const f=await fixture(t),initial=await f.api('refresh');
  let held;f.handler((call,res)=>{held=res;});
  const pending=f.api('refresh');await waitFor(()=>held);
  const oldHash=f.host.store.adminHash;
  f.host.store.adminHash='0'.repeat(64); // synthetic loss of authority, no real credential
  send(held,{models:[row('withhold-after-revoke:latest')]});
  const denied=await pending;assert.equal(denied.status,403);assert.equal(denied.body.error,'model_inventory_admin_denied');
  assert.equal(Object.hasOwn(denied.body,'inventory'),false);
  f.host.store.adminHash=oldHash;
  const cached=await f.api('status');assert.equal(cached.body.inventory.state,'stale');
  assert.deepEqual(cached.body.inventory.models,initial.body.inventory.models);
  held=null;const later=f.api('refresh');await waitFor(()=>held);
  f.advance(30000);send(held,{models:[row('withhold-after-expiry:latest')]});
  const expired=await later;assertDenied(expired);
  const after=await f.api('status');
  assert.equal(after.body.inventory.state,'stale');assert.deepEqual(after.body.inventory.models,initial.body.inventory.models);
  assert.equal(f.calls.length,3);
});

test('signed host stop during pending refresh invalidates controller before draining; no inventory publication or replay',async t=>{
  const f=await fixture(t);await f.api('refresh');let held;
  f.handler((call,res)=>{held=res;});
  const pending=f.api('refresh');await waitFor(()=>held);
  const stop=await fetch(f.base+'/api/host/stop',{method:'POST',headers:{'content-type':'application/json'},
    body:JSON.stringify(makeStopProof(f.token,f.id))});
  assert.equal(stop.status,200);assert.equal((await stop.json()).accepted,true);
  assert.equal(f.controller.supportsStatus,false);
  send(held,{models:[row('late-after-stop:latest')]});
  const result=await pending;assertDenied(result);await f.hostClosed;
  assert.equal(f.calls.length,2);
  await assert.rejects(f.api('refresh'));
  assert.equal(f.calls.length,2);
});

test('default managed host capability/status is inert even if a real-port dial would be trapped; plain server remains disconnected',async t=>{
  const dir=mkdtempSync(join(tmpdir(),'axis-local-model-default-'));
  const old=net.createConnection;let realDial=0;
  net.createConnection=function(...args){
    const first=args[0];
    if((typeof first==='object'&&first?.port===11434)||first===11434){realDial++;throw Error('real port trap');}
    return old.apply(this,args);
  };
  const host=start({runtimeDir:dir,port:0});
  await once(host.server,'axis-ready');
  const closed=once(host.server,'axis-closed');
  t.after(async()=>{host.server.close();await closed;net.createConnection=old;rmSync(dir,{recursive:true,force:true});});
  const port=host.server.address().port,base='http://127.0.0.1:'+port,token=readFileSync(join(dir,'admin-token'),'utf8').trim();
  const nonce=challenge(),identity=await(await fetch(base+'/api/host/identity?challenge='+nonce)).json();
  assert.ok(verifyJournalProof(token,port,nonce,identity));
  assert.ok((await(await fetch(base+'/api/health')).json()).capabilities.includes('local-model-inventory-v1'));
  const data=makeLocalModelInventoryProof(token,identity,'status',{});
  const status=await fetch(base+PATH+'/status',{method:'POST',headers:{authorization:'Bearer '+token,
    'x-axis-journal-id':identity.journalId,'content-type':'application/json'},body:JSON.stringify(data)});
  assert.equal(status.status,200);
  const body=await status.json();assert.equal(body.inventory.sourceProfile,'local-ollama');
  assert.equal(body.inventory.state,'unknown');assert.equal(realDial,0);
  const plainStore=new AxisStore(':memory:','b'.repeat(43)),plain=createServer(plainStore);
  plain.listen(0,'127.0.0.1');await once(plain,'listening');
  try{
    const root='http://127.0.0.1:'+plain.address().port;
    const health=await(await fetch(root+'/api/health')).json();
    assert.ok(!health.capabilities.includes('local-model-inventory-v1'));
    assert.equal((await fetch(root+PATH+'/status',{method:'POST',headers:{'content-type':'application/json'},body:'{}'})).status,404);
    assert.equal(realDial,0);
  }finally{await new Promise(resolve=>plain.close(resolve));plainStore.close();}
});

test('duplicate authorization header and disconnected caller cannot trigger or expose a new observation',async t=>{
  const f=await fixture(t);
  const raw=JSON.stringify(f.signed('refresh'));
  const duplicate=await new Promise((resolve,reject)=>{
    const req=http.request(f.base+PATH+'/refresh',{method:'POST',headers:{...f.headers(),
      authorization:['Bearer '+f.token,'Bearer '+f.token],'content-length':Buffer.byteLength(raw)}},res=>{
      const chunks=[];res.on('data',c=>chunks.push(c));res.on('end',()=>resolve({status:res.statusCode,body:JSON.parse(Buffer.concat(chunks).toString())}));
    });
    req.once('error',reject);req.end(raw);
  });
  assertDenied(duplicate);assert.equal(f.calls.length,0);
  const initial=await f.api('refresh');
  let held;f.handler((call,res)=>{held=res;});
  const responseClosed=new Promise(resolve=>{
    const listener=(req,res)=>{if(req.url===PATH+'/refresh'){f.host.server.off('request',listener);res.once('close',resolve);}};
    f.host.server.on('request',listener);
  });
  const body=JSON.stringify(f.signed('refresh'));
  const req=http.request(f.base+PATH+'/refresh',{method:'POST',headers:{...f.headers(),'content-length':Buffer.byteLength(body)}});
  req.on('error',()=>{});req.end(body);
  await waitFor(()=>held);req.destroy();await responseClosed;
  send(held,{models:[row('withhold-after-disconnect:latest')]});
  // Status is separately signed local cache read; wait for bounded failed GET
  // completion, never trigger a second refresh to reconcile it.
  let cached;
  for(let n=0;n<30;n++){
    cached=await f.api('status');if(!cached.body.inventory.refreshing)break;
    await delay(10);
  }
  assert.equal(cached.body.inventory.refreshing,false);
  assert.equal(cached.body.inventory.state,'stale');
  assert.equal(cached.body.inventory.reason,'authority_changed');
  assert.deepEqual(cached.body.inventory.models,initial.body.inventory.models);
  assert.equal(f.calls.length,2);
});

test('postflight journal metadata replacement fails closed; new exact status keeps prior observation',async t=>{
  const f=await fixture(t),initial=await f.api('refresh');let held;
  f.handler((call,res)=>{held=res;});
  const pending=f.api('refresh');await waitFor(()=>held);
  const db=f.host.store.db;
  // Disposable fault only: change persisted identity while in flight; the
  // in-memory host identity must never validate a different journal.
  db.prepare("UPDATE axis_metadata SET value=? WHERE key='journal_id'").run(hex());
  send(held,{models:[row('withhold-other-journal:latest')]});
  const denied=await pending;assertDenied(denied);
  db.prepare("UPDATE axis_metadata SET value=? WHERE key='journal_id'").run(f.id.journalId);
  const status=await f.api('status');
  assert.equal(status.body.inventory.state,'stale');
  assert.deepEqual(status.body.inventory.models,initial.body.inventory.models);
  assert.equal(f.calls.length,2);
  assert.throws(()=>createLocalModelInventoryAdmin({origin:'http://127.0.0.1:11434'}),/Invalid model inventory admin configuration/);
  assert.throws(()=>createLocalModelInventoryAdmin({profile:'local-ollama',fixtureOrigin:'http://127.0.0.1:40000'}),/Invalid model inventory admin configuration/);
});
