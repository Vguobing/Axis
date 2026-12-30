// Test-only literal loopback readers on one private synthetic journal. Existing
// transport performs TLS pin/identity/headers/auth admission. No mutation route,
// production host, user credentials or phones; no arbitrary origin supplied.
import http from 'node:http';
import {randomBytes,randomUUID,timingSafeEqual} from 'node:crypto';
import {once} from 'node:events';
import {createRemoteTransport,certificateFingerprint,parseRemoteHistoryPath,closeRemoteTransport} from '../services/host/remote_transport.mjs';
import {Fault} from '../services/host/store.mjs';
const deny=(status=403,code='fixture_read_denied')=>{throw new Fault(status,code,'Synthetic read scope required');};
const same=(a,b)=>typeof a==='string'&&a.length===b.length&&Buffer.byteLength(a)===Buffer.byteLength(b)&&timingSafeEqual(Buffer.from(a),Buffer.from(b));
const macDevice=Object.freeze({id:'host-admin',name:'Synthetic desktop fixture',role:'admin'});
export async function createNativePublicationTransportFixture(f,{key,certificate}){
  const g=f.gateway(f.owner),scope=f.readScope,phoneToken=randomBytes(32).toString('base64url');
  const phoneDevice=Object.freeze({id:'remote-'+randomUUID(),name:'Synthetic phone reader',role:'approver'});
  let closed=false,remoteScope=null,localAddress=null;const localSockets=new Set();
  function read(c,device,path){
    if(closed)deny(503);if(path==='/api/state'||path==='/api/state?sessionId='+scope.sessionId)return f.snapshot(c,scope,device);
    const p=parseRemoteHistoryPath(path);if(!p||p.sessionId!==scope.sessionId)deny(404,'fixture_history_scope');
    const {sessionId,messages,hasMore,nextBeforeSeq}=f.history(c,scope,p.beforeSeq,p.limit);return {sessionId,messages,hasMore,nextBeforeSeq};
  }
  function reply(res,status,body){const bytes=Buffer.from(JSON.stringify(body));res.writeHead(status,{'content-type':'application/json; charset=utf-8','content-length':bytes.length,'cache-control':'no-store','connection':'close'});res.end(bytes);}
  const local=http.createServer({headersTimeout:5000,requestTimeout:7000,maxHeaderSize:8192,keepAliveTimeout:1},(req,res)=>{
    try{
      const count=new Map();for(let i=0;i<req.rawHeaders.length;i+=2){const name=req.rawHeaders[i].toLowerCase();count.set(name,(count.get(name)??0)+1);}
      if(closed||req.socket.remoteAddress!=='127.0.0.1'||req.headers.host!==localAddress||count.get('host')!==1||
        ['origin','sec-fetch-site','proxy-authorization','transfer-encoding','expect'].some(k=>count.has(k))||['authorization','x-axis-journal-id','content-length'].some(k=>(count.get(k)??0)>1)||
        (req.headers['content-length']!==undefined&&req.headers['content-length']!=='0')||req.method!=='GET')deny();
      const challenge=/^\/api\/host\/identity\?challenge=([a-f0-9]{64})$/.exec(req.url);
      if(req.url==='/api/health'||challenge){if(count.has('authorization')||count.has('x-axis-journal-id'))deny();return reply(res,200,challenge?g.proof(local.address().port,challenge[1]):{ok:true,protocol:1,mode:'synthetic-native-publication-fixture',capabilities:['host-proof-v1','journal-proof-v1','history-v1']});}
      if(!same(req.headers.authorization,'Bearer '+g.token))deny(401,'unauthorized');if(req.headers['x-axis-journal-id']!==scope.journalId)deny(409,'journal_mismatch');
      return reply(res,200,read(f.desktop,macDevice,req.url));
    }catch(e){reply(res,e instanceof Fault?e.status:500,{error:e instanceof Fault?e.code:'fixture_unconfirmed'});}
  });
  local.on('connection',s=>{localSockets.add(s);s.once('close',()=>localSockets.delete(s));});
  const remote=createRemoteTransport({key,certificate,getScope:()=>!closed?remoteScope:null,allowTestLoopback:true,historyEnabled:true,
    authorize:token=>same(token,phoneToken)?phoneDevice:null,onPairRequest:()=>deny(),onApproverRequest({actor,method,path}){if(actor!==phoneDevice||method!=='GET')deny();return {status:200,body:read(f.phone,actor,path)};}});
  async function close(){if(closed)return;closed=true;for(const s of localSockets)s.destroy();await Promise.all([new Promise(r=>local.close(r)),closeRemoteTransport(remote)]);}
  try{local.listen(0,'127.0.0.1');await once(local,'listening');localAddress='127.0.0.1:'+local.address().port;remote.listen(0,'127.0.0.1');await once(remote,'listening');
    remoteScope=Object.freeze({endpoint:'https://127.0.0.1:'+remote.address().port,tlsFingerprint:certificateFingerprint(certificate),runtimeId:g.runtimeId,journalId:scope.journalId});
    return Object.freeze({local:'http://'+localAddress,localToken:g.token,remoteScope,phoneToken,phoneId:phoneDevice.id,close});
  }catch(e){await close();throw e;}
}
