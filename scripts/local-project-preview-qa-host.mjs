// Disposable, read-only synthetic host. No AxisStore, user database, actual
// runtime, file API, external interface, mutation, or arbitrary directory.
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import {randomUUID,randomBytes,createHmac,createHash,timingSafeEqual} from 'node:crypto';
import {once} from 'node:events';
import {makeHostIdentity} from '../services/host/lifecycle.mjs';

export async function createLocalPreviewQAHost(){
  const root='/private/tmp/axis-local-preview-qa-'+randomUUID();
  fs.mkdirSync(root,{mode:0o700});
  const projectRoot=path.join(root,'project');
  fs.mkdirSync(projectRoot,{mode:0o700});
  fs.writeFileSync(path.join(projectRoot,'README.md'),'Axis synthetic preview\nOnly this fixture file is intended for the test.\n',{mode:0o600,flag:'wx'});
  const token=randomBytes(32).toString('base64url'),journalId=randomBytes(32).toString('hex'),projectId=randomUUID(),sessionId=randomUUID();
  const mac=items=>createHmac('sha256',token).update(items.join('\n')).digest('hex');
  const seen=new Set();let identity,port;
  const equal=(a,b)=>typeof a==='string'&&Buffer.byteLength(a)===Buffer.byteLength(b)&&timingSafeEqual(Buffer.from(a),Buffer.from(b));
  const server=http.createServer((req,res)=>{
    const reply=(status,body)=>{res.writeHead(status,{'content-type':'application/json','cache-control':'no-store'});res.end(JSON.stringify(body));};
    if(req.method!=='GET'||req.socket.remoteAddress!=='127.0.0.1'||req.socket.localAddress!=='127.0.0.1'||
       req.headers.host!==`127.0.0.1:${port}`||req.headers.origin||req.headers['transfer-encoding'])return reply(403,{error:'fixture_denied'});
    const match=/^\/api\/host\/identity\?challenge=([0-9a-f]{64})$/.exec(req.url);
    if(match){
      if(req.headers.authorization||seen.size>=1024||seen.has(match[1]))return reply(403,{error:'fixture_denied'});
      seen.add(match[1]);return reply(200,identity.proof(match[1]));
    }
    if(req.url===`/api/state?sessionId=${sessionId}`){
      const nonce=req.headers['x-axis-qa-nonce'];
      if(!equal(req.headers.authorization,'Bearer '+token)||req.headers['x-axis-journal-id']!==journalId||
         typeof nonce!=='string'||!seen.delete(nonce))return reply(403,{error:'fixture_denied'});
      return reply(200,{device:{id:'host-admin',role:'admin'},workbench:{mode:'axis-local-preview-qa-v1',selectedSessionId:sessionId,projects:[{id:projectId}],sessions:[{id:sessionId,projectId}]},
        stateProof:mac(['axis/local-preview-qa-state/v1',identity.runtimeId,identity.instanceId,journalId,String(port),projectId,sessionId,nonce])});
    }
    return reply(404,{error:'fixture_denied'});
  });
  server.listen(0,'127.0.0.1');await once(server,'listening');
  port=server.address().port;identity=makeHostIdentity(token,port,undefined,journalId);
  const info=fs.lstatSync(projectRoot,{bigint:true});
  const filePath=path.join(projectRoot,'README.md'), file=fs.lstatSync(filePath,{bigint:true});
  const split=ns=>String(ns/1000000000n)+'.'+String(ns%1000000000n);
  const fileIdentity={name:'README.md',device:String(file.dev),inode:String(file.ino),birth:split(file.birthtimeNs),size:String(file.size),mtime:split(file.mtimeNs),ctime:split(file.ctimeNs),sha256:createHash('sha256').update(fs.readFileSync(filePath)).digest('hex')};
  const scope={runtimeId:identity.runtimeId,instanceId:identity.instanceId,journalId,port,projectId,sessionId};
  const rootIdentity={path:projectRoot,device:String(info.dev),inode:String(info.ino),birthSeconds:String(info.birthtimeNs/1000000000n),birthNanos:String(info.birthtimeNs%1000000000n)};
  fs.writeFileSync(path.join(root,'fixture-token'),token,{mode:0o600,flag:'wx'});
  fs.writeFileSync(path.join(root,'public-scope.json'),JSON.stringify({scope,rootIdentity,fileIdentity}),{mode:0o600,flag:'wx'});
  const cleanup=[path.join(root,'fixture-token'),path.join(root,'public-scope.json'),filePath,projectRoot,root]
    .map(p=>({p,st:fs.lstatSync(p,{bigint:true})}));
  let stopped=false;
  async function close(){
    if(stopped)return;stopped=true;server.closeAllConnections();await new Promise(resolve=>server.close(resolve));
    // No recursive removal. Exact owned fixture objects only; a replacement
    // or extra member leaves the containing directory untouched.
    for(const {p,st} of cleanup){
      try{
        const live=fs.lstatSync(p,{bigint:true});
        if(live.dev!==st.dev||live.ino!==st.ino||live.birthtimeNs!==st.birthtimeNs)continue;
        if(st.isDirectory())fs.rmdirSync(p);else fs.unlinkSync(p);
      }catch{}
    }
  }
  return {root,scope,rootIdentity,token,close};
}
if(process.argv[1]&&path.resolve(process.argv[1])===new URL(import.meta.url).pathname){
  if(process.argv.length!==2)process.exit(77);
  const f=await createLocalPreviewQAHost();
  // Only the path of the newly owned fixture is printed, never a bearer.
  process.stdout.write(JSON.stringify({ready:true,root:f.root})+'\n');
  const stop=async()=>{await f.close();process.exit(0);};
  process.once('SIGTERM',stop);process.once('SIGINT',stop);
  setTimeout(stop,3600_000).unref();
}
