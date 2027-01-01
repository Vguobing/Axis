// Real disposable AxisStore + HTTP server + sidecar. Selection broker in
// these fixtures is synthetic trusted in-process authority, NOT actual native
// PowerBox or a production registration capability.
import test from 'node:test';
import assert from 'node:assert/strict';
import {DatabaseSync} from 'node:sqlite';
import {mkdtempSync,mkdirSync,realpathSync,chmodSync,renameSync,writeFileSync,readFileSync,existsSync,readdirSync,rmSync,statSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomBytes,randomUUID,createHmac} from 'node:crypto';
import {once} from 'node:events';
import http from 'node:http';
import {AxisStore} from '../services/host/store.mjs';
import {createServer} from '../services/host/server.mjs';
import {makeHostIdentity,makeStopProof} from '../services/host/lifecycle.mjs';
import {createDirectoryProjectRegistry} from '../services/host/directory_project_registry.mjs';
import {createDirectoryProjectAdmin,createDirectoryProjectAdminGate,directorySelectionDigest,makeDirectoryAdminProof} from '../services/host/directory_project_admin.mjs';
const secret=()=>randomBytes(32).toString('base64url');
const hex=()=>randomBytes(32).toString('hex');
function fixture(t){
  const dir=mkdtempSync(join(tmpdir(),'axis-directory-admin-')),root=realpathSync.native(dir),sidecarDir=join(root,'sidecar');
  mkdirSync(sidecarDir,{mode:0o700});chmodSync(sidecarDir,0o700);
  const admin=secret(),store=new AxisStore(join(root,'workbench.sqlite'),admin),providers=[];
  let at=Date.now(),brokerCalls=0;
  const choices=new Map(),context=Object.freeze({});
  const inspectorDb=new DatabaseSync(':memory:');
  const inspector=createDirectoryProjectRegistry({db:inspectorDb,journalId:store.journalId,authorizeLocalAdmin:(ctx,intent)=>ctx===context&&intent.operation==='inspect-directory'});
  const broker=intent=>{
    brokerCalls++;
    const found=choices.get(intent.selectionId);
    choices.delete(intent.selectionId); // fixture models host-side consume, no HTTP-created choices
    if(!found)return null;
    return found;
  };
  const controller=(enabled=true)=>{
    const c=createDirectoryProjectAdmin({store,sidecarDir,clock:()=>at,...(enabled?{takeApprovedSelection:broker}:{})});
    providers.push(c);return c;
  };
  const pathFor=name=>{const selected=join(root,name);mkdirSync(selected);return selected;};
  function approved(identity,projectId,canonicalPath,overrides={}){
    // Only test code invokes this after creating its own disposable directory.
    const observed=inspector.inspect(context,canonicalPath);
    const selected=Object.freeze({runtimeId:identity.runtimeId,instanceId:identity.instanceId,journalId:identity.journalId,
      projectId,requestId:randomUUID(),selectionId:hex(),...observed,expiresAt:at+300000,...overrides});
    choices.set(selected.selectionId,selected);
    return {requestId:selected.requestId,projectId:selected.projectId,selectionId:selected.selectionId,
      selectionDigest:directorySelectionDigest(selected),confirm:true};
  }
  t.after(()=>{for(const c of providers)c.close();inspectorDb.close();store.close();rmSync(dir,{recursive:true,force:true});});
  return {root,sidecarDir,admin,store,controller,approved,pathFor,clock:()=>at,advance:n=>at+=n,brokerCalls:()=>brokerCalls};
}
async function listen(t,f,controller=null){
  let identity;
  const server=createServer(f.store,{identity:()=>identity,directoryProjectAdmin:controller,directoryClock:f.clock});
  server.listen(0,'127.0.0.1');await once(server,'listening');
  const port=server.address().port,base='http://127.0.0.1:'+port;
  identity=makeHostIdentity(f.admin,port,undefined,f.store.journalId);
  const close=()=>new Promise((resolve,reject)=>server.close(error=>error?reject(error):resolve()));
  t.after(()=>server.listening?close():undefined);
  async function send(action,data,{bearer=f.admin,journal=identity.journalId,route=action,origin=null,raw=null}={}){
    const response=await fetch(base+'/api/host/directory-projects/'+route,{method:'POST',
      headers:{'content-type':'application/json',authorization:'Bearer '+bearer,'x-axis-journal-id':journal,...(origin?{origin}:{})},
      body:raw??JSON.stringify(data)});
    return {status:response.status,body:await response.json()};
  }
  async function createProject(name){
    const r=await fetch(base+'/api/projects',{method:'POST',headers:{'content-type':'application/json',authorization:'Bearer '+f.admin,'x-axis-journal-id':identity.journalId},
      body:JSON.stringify({requestId:randomUUID(),name})});
    assert.equal(r.status,201);return (await r.json()).projectId;
  }
  const proof=(action,params,options={})=>makeDirectoryAdminProof(f.admin,identity,action,params,{now:f.clock(),...options});
  return {identity,server,base,close,send,proof,createProject,health:async()=>await(await fetch(base+'/api/health')).json()};
}
const hidden=(response,...secrets)=>secrets.every(s=>!JSON.stringify(response).includes(s));
test('actual opt-in HTTP register exact trusted directory metadata; project/journal unchanged, private sidecar reopen and stale status',async t=>{
  const f=fixture(t);
  const controller=f.controller(),h=await listen(t,f,controller);
  const health=await h.health();
  assert.ok(health.capabilities.includes('directory-project-status-v1'));
  assert.ok(health.capabilities.includes('directory-project-register-v1'));
  const a=await h.createProject('synthetic directory workspace'),b=await h.createProject('synthetic second workspace');
  const original=f.store.db.prepare('SELECT * FROM workspace_projects ORDER BY id').all();
  const events=f.store.db.prepare('SELECT count(*) AS n FROM events').get().n;
  const p=f.pathFor('synthetic directory'),item=join(p,'fixture.txt');
  writeFileSync(item,'private synthetic bytes');
  const before=await h.send('status',h.proof('status',{projectId:a}));
  assert.deepEqual(before,{status:200,body:{version:1,projectId:a,state:'unregistered',bindingDigest:null,metadataOnly:true,fileAccess:false,engineAccess:false}});
  const params=f.approved(h.identity,a,p),proof=h.proof('register',params);
  const response=await h.send('register',proof);
  assert.equal(response.status,200);assert.equal(response.body.state,'active');assert.match(response.body.bindingDigest,/^[0-9a-f]{64}$/);
  assert.ok(hidden(response,p,'private synthetic bytes',f.admin,params.selectionId,params.selectionDigest));
  assert.deepEqual(Object.keys(response.body),['version','projectId','state','bindingDigest','metadataOnly','fileAccess','engineAccess']);
  assert.equal(response.body.fileAccess,false);assert.equal(response.body.engineAccess,false);
  assert.equal(f.brokerCalls(),1);
  assert.equal((await h.send('register',proof)).status,403); // same nonce
  assert.equal((await h.send('register',h.proof('register',params))).status,409); // used choice/request, fresh nonce
  assert.equal(f.brokerCalls(),1);
  assert.deepEqual(await h.send('status',h.proof('status',{projectId:a})),response);
  assert.equal((await h.send('status',h.proof('status',{projectId:b}))).body.state,'unregistered');
  assert.deepEqual(f.store.db.prepare('SELECT * FROM workspace_projects ORDER BY id').all(),original);
  assert.equal(f.store.db.prepare('SELECT count(*) AS n FROM events').get().n,events);
  assert.equal(f.store.db.prepare('PRAGMA user_version').get().user_version,2);
  assert.equal(f.store.db.prepare("SELECT name FROM sqlite_schema WHERE name LIKE 'axis_directory_%'").all().length,0);
  assert.equal(readFileSync(item,'utf8'),'private synthetic bytes');
  assert.deepEqual(readdirSync(f.sidecarDir),['axis-directory-registry.sqlite']);
  assert.equal(statSync(join(f.sidecarDir,'axis-directory-registry.sqlite')).mode&0o777,0o600);
  const closed=h.close();assert.equal(controller.supportsStatus,false);await closed;
  const reopened=f.controller(false),next=await listen(t,f,reopened); // no broker after reopen
  assert.ok((await next.health()).capabilities.includes('directory-project-status-v1'));
  assert.ok(!(await next.health()).capabilities.includes('directory-project-register-v1'));
  assert.deepEqual(await next.send('status',next.proof('status',{projectId:a})),response);
  renameSync(p,p+'-old');mkdirSync(p);
  const stale=await next.send('status',next.proof('status',{projectId:a}));
  assert.equal(stale.body.state,'stale');assert.equal(stale.body.bindingDigest,response.body.bindingDigest);
  renameSync(p,p+'-replacement');renameSync(p+'-old',p);
  assert.equal((await next.send('status',next.proof('status',{projectId:a}))).body.state,'stale');
  assert.deepEqual(f.store.db.prepare('SELECT * FROM workspace_projects ORDER BY id').all(),original);
});
test('default host has no declaration or sidecar; status-only opted host cannot substitute HTTP path or confirmation for chooser',async t=>{
  const f=fixture(t),h=await listen(t,f);
  const p=await h.createProject('synthetic project');
  assert.ok(!(await h.health()).capabilities.some(x=>x.startsWith('directory-project-')));
  assert.equal((await h.send('status',h.proof('status',{projectId:p}))).status,404);
  assert.equal(existsSync(join(f.sidecarDir,'axis-directory-registry.sqlite')),false);
  const next=await listen(t,f,f.controller(false));
  const selected=f.pathFor('synthetic path'),params=f.approved(next.identity,p,selected);
  const r=await next.send('register',next.proof('register',params));
  assert.equal(r.status,409);assert.equal(r.body.error,'directory_selection_unavailable');
  assert.ok(hidden(r,selected,f.admin,params.selectionId,params.selectionDigest));
  assert.equal(f.brokerCalls(),0);
  const bad={...next.proof('register',params),params:{...params,canonicalPath:selected}};
  assert.equal((await next.send('register',bad)).status,403);
  assert.equal((await next.send('status',next.proof('status',{projectId:p}))).body.state,'unregistered');
});
test('tampered proof/foreign project/instance/journal/remote actor and native-choice digest/scope/expiry mismatch deny before registration',async t=>{
  const f=fixture(t),h=await listen(t,f,f.controller()),a=await h.createProject('synthetic a'),b=await h.createProject('synthetic b');
  const selected=f.pathFor('fixture-only'),params=f.approved(h.identity,a,selected),proof=h.proof('register',params);
  const expected=createHmac('sha256',f.admin).update(JSON.stringify(['axis/host-directory-project/v1',proof.runtimeId,proof.instanceId,proof.port,proof.journalId,proof.nonce,proof.issuedAt,'register',
    [params.requestId,a,params.selectionId,params.selectionDigest,true]])).digest('hex');
  assert.equal(proof.proof,expected);
  for(const bad of [{...proof,params:{...params,projectId:b}},{...proof,params:{...params,confirm:false}},
    {...proof,params:{...params,canonicalPath:selected}},{...proof,instanceId:hex()},{...proof,journalId:hex()},
    {...proof,action:'status'},{...proof,proof:hex()}])
    assert.equal((await h.send('register',bad)).status,403);
  assert.equal((await h.send('register',proof,{journal:hex()})).status,403);
  assert.equal((await h.send('register',proof,{route:'register?x=1'})).status,403);
  assert.equal((await h.send('register',proof,{origin:'https://example.invalid'})).status,403);
  assert.equal((await h.send('register',proof,{raw:JSON.stringify(proof)+' '})).status,400);
  const remote=f.store.issueRemoteDevice('fixture phone',Object.freeze({endpoint:'https://127.0.0.1:8044',tlsFingerprint:hex(),runtimeId:f.store.runtimeId,journalId:f.store.journalId}));
  assert.equal((await h.send('register',proof,{bearer:remote.token})).status,403);
  assert.equal(f.brokerCalls(),0);
  // Correct new signed request but selecting the wrong project cannot reuse
  // the opaque choice, and mismatch consumes the one-use fixture selection.
  const wrong={...params,projectId:b};
  assert.equal((await h.send('register',h.proof('register',wrong))).body.error,'directory_selection_unavailable');
  assert.equal((await h.send('register',h.proof('register',params))).status,409);
  for(const override of [{journalId:hex()},{instanceId:hex()},{expiresAt:f.clock()-1},{expiresAt:f.clock()+300001}]){
    const p=f.approved(h.identity,a,selected,override);
    assert.equal((await h.send('register',h.proof('register',p))).status,409);
  }
  const expired=h.proof('status',{projectId:a},{now:f.clock()-30000});
  assert.equal((await h.send('status',expired)).status,403);
  const missing=randomUUID();
  assert.equal((await h.send('status',h.proof('status',{projectId:missing}))).status,404);
  assert.throws(()=>h.proof('status',{projectId:'axis-demo'}),e=>e.code==='directory_admin_denied');
  // Actual path replacement after trusted broker evidence, prior to request.
  const changed=f.approved(h.identity,a,selected);renameSync(selected,selected+'-old');mkdirSync(selected);
  assert.equal((await h.send('register',h.proof('register',changed))).body.error,'directory_registration_conflict');
  assert.equal((await h.send('status',h.proof('status',{projectId:a}))).body.state,'unregistered');
  assert.equal((await h.send('status',h.proof('status',{projectId:b}))).body.state,'unregistered');
});
test('private sidecar rejects unsafe directory, non-private file, and wrong journal; no automatic repair',t=>{
  const f=fixture(t);
  chmodSync(f.sidecarDir,0o755);assert.throws(()=>f.controller(),e=>e.code==='directory_registry_unavailable');
  assert.equal(statSync(f.sidecarDir).mode&0o777,0o755);chmodSync(f.sidecarDir,0o700);
  const file=join(f.sidecarDir,'axis-directory-registry.sqlite');
  writeFileSync(file,'unsafe fixture',{mode:0o644});assert.throws(()=>f.controller(),e=>e.code==='directory_registry_unavailable');
  assert.equal(statSync(file).mode&0o777,0o644);
  assert.equal(readFileSync(file,'utf8'),'unsafe fixture');
  const unrelated=join(f.root,'unrelated');mkdirSync(unrelated,{mode:0o700});
  const unrelatedFile=join(unrelated,'axis-directory-registry.sqlite');writeFileSync(unrelatedFile,'',{mode:0o600});
  const otherDb=new DatabaseSync(unrelatedFile);otherDb.exec('CREATE TABLE unrelated(value TEXT)');otherDb.close();
  assert.throws(()=>createDirectoryProjectAdmin({store:f.store,sidecarDir:unrelated}),e=>e.code==='directory_registry_unavailable');
  const check=new DatabaseSync(unrelatedFile,{readOnly:true});
  assert.deepEqual(check.prepare("SELECT name FROM sqlite_schema WHERE type='table'").all().map(r=>r.name),['unrelated']);check.close();
  // separate sidecar with valid but foreign journal metadata
  const foreign=join(f.root,'foreign');mkdirSync(foreign,{mode:0o700});
  const foreignFile=join(foreign,'axis-directory-registry.sqlite');writeFileSync(foreignFile,'',{mode:0o600});
  const db=new DatabaseSync(foreignFile);
  createDirectoryProjectRegistry({db,journalId:hex(),authorizeLocalAdmin:()=>false});db.close();
  assert.throws(()=>createDirectoryProjectAdmin({store:f.store,sidecarDir:foreign}),e=>e.code==='directory_registry_unavailable');
});

test('accepted host stop closes sidecar before pending request body drains; no directory broker dispatch',{timeout:10000},async t=>{
  const f=fixture(t),controller=f.controller(),h=await listen(t,f,controller),p=await h.createProject('synthetic shutdown');
  const selected=f.pathFor('synthetic shutdown directory'),params=f.approved(h.identity,p,selected),data=JSON.stringify(h.proof('register',params));
  // Wait for the actual request headers, not a scheduling delay. The handler
  // has entered body admission but cannot complete until the rest is sent.
  const started=once(h.server,'request',{signal:AbortSignal.timeout(3000)});
  const pending=http.request(h.base+'/api/host/directory-projects/register',{method:'POST',signal:AbortSignal.timeout(6000),headers:{
    'content-type':'application/json',authorization:'Bearer '+f.admin,'x-axis-journal-id':h.identity.journalId,
    'content-length':Buffer.byteLength(data)
  }});
  const received=new Promise((resolve,reject)=>{
    pending.on('error',reject);pending.on('response',r=>{
      let raw='';r.on('error',reject);r.on('data',c=>raw+=c);r.on('end',()=>{
        try{resolve({status:r.statusCode,body:JSON.parse(raw)});}catch(error){reject(error);}
      });
    });
  });
  // Observe early rejection while awaiting the stop/health responses.
  received.catch(()=>{});
  try{
    pending.write(data.slice(0,20));
    const [request]=await started;
    assert.equal(request.url,'/api/host/directory-projects/register');
    const stopping=await fetch(h.base+'/api/host/stop',{method:'POST',signal:AbortSignal.timeout(3000),headers:{'content-type':'application/json'},body:JSON.stringify(makeStopProof(f.admin,h.identity))});
    assert.equal(stopping.status,200);assert.equal((await stopping.json()).accepted,true);
    assert.equal(controller.supportsStatus,false);assert.equal(controller.supportsRegister,false);
    // The global closing fence deliberately denies even new health requests.
    const health=await fetch(h.base+'/api/health',{signal:AbortSignal.timeout(3000)});
    assert.equal(health.status,503);assert.equal((await health.json()).error,'host_stopping');
    pending.end(data.slice(20));
    const denied=await received;
    assert.equal(denied.status,503);assert.equal(denied.body.error,'host_stopping');
    assert.equal(f.brokerCalls(),0);
  }finally{
    // If an assertion fails before end(), never leave server.close waiting
    // on a partial Content-Length request during test cleanup.
    pending.destroy();
  }
  const closed=once(h.server,'close',{signal:AbortSignal.timeout(3000)});
  await Promise.all([closed,h.close()]);
  const reopened=f.controller(false),next=await listen(t,f,reopened);
  assert.equal((await next.send('status',next.proof('status',{projectId:p}))).body.state,'unregistered');
});
