import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { randomBytes } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { AxisStore,Fault } from './store.mjs';
import { privateDirectory,privateFile,assertRuntimeFiles,acquireRuntimeLock,makeHostIdentity } from './lifecycle.mjs';
const LIMIT=16*1024;
async function body(req){
  if(!String(req.headers['content-type']??'').toLowerCase().startsWith('application/json'))throw new Fault(415,'json_required','Use application/json');
  const parts=[];let len=0;
  for await (const part of req){len+=part.length;if(len>LIMIT)throw new Fault(413,'too_large','Request too large');parts.push(part);}
  try { const val=JSON.parse(Buffer.concat(parts).toString('utf8'));if(!val||typeof val!=='object'||Array.isArray(val))throw Error();return val;}
  catch{throw new Fault(400,'bad_json','Expected JSON object');}
}
function reply(res,status,obj){
  res.writeHead(status,{'content-type':'application/json; charset=utf-8','cache-control':'no-store','x-content-type-options':'nosniff'});
  res.end(JSON.stringify(obj));
}
export function createServer(storeOrProvider,{identity:identityProvider=()=>null,onStop=()=>{}}={}){
  return http.createServer({requestTimeout:10000,headersTimeout:5000,maxHeaderSize:8192}, async(req,res)=>{
    try{
      const store=typeof storeOrProvider==='function'?storeOrProvider():storeOrProvider;
      if(!store)throw new Fault(503,'host_starting','Host has not finished starting');
      // Native clients only; this milestone intentionally denies browser cross-origin calls and arbitrary Host headers.
      if(req.headers.origin || req.headers['sec-fetch-site'])throw new Fault(403,'browser_origin','Only native clients at this milestone');
      if(!/^127\.0\.0\.1(?::\d{1,5})?$/.test(req.headers.host??''))throw new Fault(403,'bad_host','Loopback host required');
      const url=new URL(req.url,'http://127.0.0.1'),p=url.pathname,m=req.method;
      const identity=identityProvider();
      // Never sign an identity for a journal other than the actual open store.
      if(identity?.journalId!=null&&identity.journalId!==store.journalId)
        throw new Fault(503,'journal_identity_mismatch','Host journal identity could not be confirmed');
      if(m==='GET'&&p==='/api/health')return reply(res,200,{ok:true,protocol:1,mode:'local-demo-marker',host:'127.0.0.1',capabilities:['workbench-v1','request-recovery-v1',...(identity?['host-proof-v1']:[]),...(identity?.journalId?['journal-proof-v1']:[])]});
      if(m==='GET'&&p==='/api/host/identity'){
        if(!identity)throw new Fault(404,'not_found','Managed host identity unavailable');
        const nonce=url.searchParams.get('challenge');
        if(!nonce||!(/^[0-9a-f]{64}$/.test(nonce)))throw new Fault(400,'bad_challenge','Expected a 64 digit hex challenge');
        return reply(res,200,identity.proof(nonce));
      }
      if(m==='POST'&&p==='/api/host/stop'){
        // Stop is instance-bound and authenticated without transmitting the
        // admin token or trusting any health JSON/PID claim.
        if(!identity)throw new Fault(404,'not_found','Managed host control unavailable');
        const data=await body(req);
        if(!identity.authorizeStop(data))throw new Fault(403,'stop_denied','Invalid or stale host stop proof');
        let shutdownRequested=false;
        const shutdown=()=>{if(!shutdownRequested){shutdownRequested=true;onStop();}};
        res.once('finish',shutdown);res.once('close',shutdown);
        return reply(res,200,{accepted:true,instanceId:identity.instanceId});
      }
      if(m==='POST'&&p==='/api/pair')return reply(res,201,store.pair(await body(req)));
      const header=req.headers.authorization??'';
      // POST data read before auth: re-evaluate expiry/revocation after an async request body.
      const data=m==='POST'?await body(req):null;
      const actor=store.auth(header.startsWith('Bearer ')?header.slice(7):null);
      // Legacy clients may omit the field. A new managed client pins its
      // authenticated request to the exact verified SQLite journal. Reject
      // malformed/other-journal claims before any authorized read or mutation.
      const expectedJournal=req.headers['x-axis-journal-id'];
      if(expectedJournal!==undefined&&
        (typeof expectedJournal!=='string'||!/^[0-9a-f]{64}$/.test(expectedJournal)||expectedJournal!==store.journalId))
        throw new Fault(409,'journal_mismatch','The requested journal is not the current host journal; reconnect and review');
      if(m==='GET'&&p==='/api/state')return reply(res,200,store.snapshot(actor,url.searchParams.get("sessionId")));
      if(m==='POST'&&p==='/api/recovery/lookup')return reply(res,200,store.recovery(actor,data));
      if(m==='POST'&&p==='/api/pair-codes')return reply(res,201,store.pairCode(actor));
      if(m==='GET'&&p==='/api/devices')return reply(res,200,{devices:store.devices(actor)});
      if(m==='POST'&&p==='/api/demo')return reply(res,201,store.createDemo(actor));
      if(m==='POST'&&p==='/api/projects')return reply(res,201,store.workbench.createProject(actor,data));
      const projectSessions=p.match(/^\/api\/projects\/([a-zA-Z0-9-]+)\/sessions$/);
      if(m==='POST'&&projectSessions)return reply(res,201,store.workbench.createSession(actor,projectSessions[1],data));
      const messages=p.match(/^\/api\/sessions\/([a-zA-Z0-9-]+)\/messages$/);
      if(m==='POST'&&messages)return reply(res,201,store.workbench.send(actor,messages[1],data));
      const approvals=p.match(/^\/api\/sessions\/([a-zA-Z0-9-]+)\/demo-approval$/);
      if(m==='POST'&&approvals)return reply(res,201,store.workbench.requestApproval(actor,approvals[1],data));

      const revoke=p.match(/^\/api\/devices\/([a-zA-Z0-9-]+)\/revoke$/);
      if(m==='POST'&&revoke)return reply(res,200,store.revoke(actor,revoke[1]));
      const decision=p.match(/^\/api\/actions\/([a-zA-Z0-9-]+)\/decisions$/);
      if(m==='POST'&&decision)return reply(res,200,store.decide(actor,decision[1],data));
      throw new Fault(404,'not_found','Endpoint not found');
    }catch(err){
      if(res.headersSent){res.end();return;}
      if(err instanceof Fault)return reply(res,err.status,{error:err.code,message:err.message});
      // Avoid printing request bodies or credentials, even on error.
      console.error('Axis internal error:',err?.name??'Error');
      reply(res,500,{error:'internal',message:'Host state could not be confirmed; refresh before taking any further action'});
    }
  });
}
export function start({runtimeDir,port=8788,instanceId}){
  let store=null,lock=null,identity=null;
  const server=createServer(()=>store,{identity:()=>identity,onStop:()=>server.close()});
  server.on('close',()=>{
    try{store?.close();}finally{lock?.release();}
  });
  // Bind BEFORE touching runtime files; lock BEFORE token/DB migration.
  server.listen(port,'127.0.0.1',()=>{
    try{
      const dir=privateDirectory(runtimeDir);
      assertRuntimeFiles(dir);
      lock=acquireRuntimeLock(dir);
      assertRuntimeFiles(dir);
      const tokenPath=path.join(dir,'admin-token');
      try{fs.writeFileSync(tokenPath,randomBytes(32).toString('base64url')+'\n',{flag:'wx',mode:0o600});}
      catch(e){if(e.code!=='EEXIST')throw e;}
      privateFile(tokenPath,{restrict:true});
      const token=fs.readFileSync(tokenPath,'utf8').trim();
      if(!/^[A-Za-z0-9_-]{43}$/.test(token))throw Object.assign(Error('Invalid private token file'),{code:'INVALID_RUNTIME_TOKEN'});
      store=new AxisStore(path.join(dir,'axis.sqlite'),token);
      identity=makeHostIdentity(token,server.address().port,instanceId,store.journalId);
      console.log('Axis local demo host: http://127.0.0.1:'+server.address().port+' (admin token stored privately in runtime directory)');
      server.emit('axis-ready');
    }catch(err){server.close();server.emit('error',err);}
  });
  return {server,get store(){return store;}};
}
if(process.argv[1]&&path.resolve(process.argv[1])===fileURLToPath(import.meta.url)){
  const args=process.argv.slice(2);
  const get=(flag,def)=>{const i=args.indexOf(flag);return i<0?def:args[i+1];};
  const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'../..');
  const port=Number(get('--port','8788'));
  if(!Number.isSafeInteger(port)||port<1024||port>65535)throw Error('Invalid local port');
  const {server}=start({runtimeDir:path.resolve(get('--runtime',path.join(root,'.axis-runtime'))),port,instanceId:get('--instance-id',undefined)});
  server.on('error',err=>{console.error('Axis host startup failed:',err?.code??err?.name);process.exitCode=1;});
  for(const sig of ['SIGINT','SIGTERM'])process.on(sig,()=>server.close());
}
