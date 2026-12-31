// Explicit synthetic-only V3 WAN read-only candidate. No production authority,
// external DB/path/store/reader, phone or public listener. Fresh actor + journal
// on each instance; private SQLite nonce ledger for the life of that instance.
import https from 'node:https';
import {createPublicKey, randomUUID, randomBytes, verify} from 'node:crypto';
import {DatabaseSync} from 'node:sqlite';
import {mkdtempSync,chmodSync,rmSync,realpathSync,lstatSync,openSync,closeSync,constants} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {once} from 'node:events';
import {performance} from 'node:perf_hooks';
import {canonicalWANScope,expectedWANInnerDNS,createWANPolicy,wanDeviceTranscript} from '../relay/wan_scope_contract.mjs';
import {exactDNSLeaf,pin} from '../relay/wan_outer_protocol.mjs';
import {installationFingerprint} from './remote_device_identity_contract.mjs';
import {createSyntheticWorkbenchLocalCandidateJournalForTest} from './workbench_local_candidate_journal.mjs';

const hex=()=>randomBytes(32).toString('hex');
const AUTHORITY='synthetic_wan_readonly_candidate';
const WINDOW=60_000, MAX_ISSUED=24, MAX_PENDING=4, TTL=2_000;
const deny=()=>{throw Error('wan_readonly_denied');};
const own=(v,ks)=>v&&Object.getPrototypeOf(v)===Object.prototype&&Reflect.ownKeys(v).length===ks.length&&ks.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(v,k)??{},'value'));
function keyFor(raw){
  installationFingerprint(raw);
  const bytes=Buffer.from(raw,'base64url');
  return createPublicKey({format:'jwk',key:{kty:'EC',crv:'P-256',x:bytes.subarray(1,33).toString('base64url'),y:bytes.subarray(33).toString('base64url')}});
}
function signature(s){
  if(typeof s!=='string'||!/^[A-Za-z0-9_-]{86}$/.test(s))deny();
  const b=Buffer.from(s,'base64url');if(b.length!==64||b.toString('base64url')!==s)deny();return b;
}
function exactHeader(req,name){
  const values=[];for(let i=0;i<req.rawHeaders.length;i+=2)if(req.rawHeaders[i].toLowerCase()===name)values.push(req.rawHeaders[i+1]);
  if(values.length!==1)deny();return values[0];
}
function noHeader(req,name){if(req.rawHeaders.some((v,i)=>i%2===0&&v.toLowerCase()===name))deny();}

export async function createWANReadonlyCandidateBridge(options={}){
  if(!own(options,['fixtureOnly','profile','policy','routeId','certificate','key','installationPublicKey'])||
    options.fixtureOnly!==true||options.profile!=='fixture-loopback-v3-readonly')deny();
  const policy=createWANPolicy(options.policy),pub=keyFor(options.installationPublicKey),fingerprint=installationFingerprint(options.installationPublicKey);
  const actorId='remote-'+randomUUID(),host=options.routeId+'.'+policy.routeDomain;
  if(!exactDNSLeaf(options.certificate,host,pin(options.certificate),options.key))deny();
  let j,db,dir,ledgerPath,rootIdentity,fileIdentity,server,closing=false,revoked=false,closeFlight=null;
  const sockets=new Set();let reads=0;
  function identity(path,kind,mode){
    const x=lstatSync(path,{bigint:true});
    if((kind==='dir'?!x.isDirectory():!x.isFile()||x.nlink!==1n)||x.uid!==BigInt(process.getuid())||(x.mode&0o777n)!==BigInt(mode))deny();
    return x.dev+':'+x.ino;
  }
  function assertOwned(){
    if(identity(dir,'dir',0o700)!==rootIdentity||identity(ledgerPath,'file',0o600)!==fileIdentity)deny();
  }
  function cleanupLedger(){
    if(!dir||!rootIdentity)return;
    // Refuse recursive cleanup if the private root was replaced; no recovery
    // from same-UID adversarial replacement is claimed in this fixture.
    try{if(identity(dir,'dir',0o700)===rootIdentity)rmSync(dir,{recursive:true,force:true});}catch{}
  }
  try{
    j=createSyntheticWorkbenchLocalCandidateJournalForTest();
    // Fixed synthetic messages only; the remote routes have no mutation API.
    const requestId=hex(),plan=j.prepare(j.scope,{requestId,body:'synthetic WAN read-only question'});
    j.begin(j.scope,plan);
    j.finish(j.scope,{requestId,inputDigest:plan.inputDigest,reply:'synthetic WAN read-only answer',generatedTokens:5,doneReason:'stop'});
    const scope=canonicalWANScope({v:1,routeId:options.routeId,endpoint:'https://'+host+':443',innerTlsFingerprint:pin(options.certificate),
      runtimeId:j.runtimeId,journalId:j.journalId},policy);
    if(expectedWANInnerDNS(scope,policy)!==host)deny();
    const sid=j.sessionId,statePath='/api/state?sessionId='+sid;
    if(!/^[a-zA-Z0-9-]{1,128}$/.test(sid))deny();
    dir=mkdtempSync(join(realpathSync(tmpdir()),'axis-wan-readonly-'));chmodSync(dir,0o700);
    rootIdentity=identity(dir,'dir',0o700);
    ledgerPath=join(dir,'auth.sqlite');
    closeSync(openSync(ledgerPath,constants.O_CREAT|constants.O_EXCL|constants.O_NOFOLLOW|constants.O_WRONLY,0o600));
    fileIdentity=identity(ledgerPath,'file',0o600);assertOwned();
    db=new DatabaseSync(ledgerPath);assertOwned();
    db.exec(`PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL;
      CREATE TABLE owner (one INTEGER PRIMARY KEY CHECK(one=1), actor TEXT NOT NULL, fingerprint TEXT NOT NULL, route TEXT NOT NULL, pin TEXT NOT NULL, runtime TEXT NOT NULL, journal TEXT NOT NULL, session TEXT NOT NULL, revoked INTEGER NOT NULL CHECK(revoked IN(0,1)));
      CREATE TABLE nonce (id TEXT PRIMARY KEY, actor TEXT NOT NULL, fingerprint TEXT NOT NULL, route TEXT NOT NULL, journal TEXT NOT NULL, session TEXT NOT NULL, target TEXT NOT NULL, issued INTEGER NOT NULL, expires INTEGER NOT NULL, consumed INTEGER NOT NULL CHECK(consumed IN(0,1)));
    `);
    db.prepare('INSERT INTO owner VALUES(1,?,?,?,?,?,?,?,0)').run(actorId,fingerprint,scope.routeId,scope.innerTlsFingerprint,scope.runtimeId,scope.journalId,sid);
    const epoch=Date.now(),mono=performance.now();let high=epoch;
    function now(){
      const t=Date.now();if(!Number.isSafeInteger(t)||t<high||t+1000<epoch+performance.now()-mono)deny();high=t;return t;
    }
    function tx(f){assertOwned();db.exec('BEGIN IMMEDIATE');try{const v=f();assertOwned();db.exec('COMMIT');return v;}catch(e){db.exec('ROLLBACK');throw e;}}
    function owner(){
      assertOwned();const o=db.prepare('SELECT * FROM owner WHERE one=1').get();
      if(closing||revoked||o?.revoked!==0||o.actor!==actorId||o.fingerprint!==fingerprint||o.route!==scope.routeId||
        o.pin!==scope.innerTlsFingerprint||o.runtime!==scope.runtimeId||o.journal!==scope.journalId||o.session!==sid)deny();
    }
    function readRoute(p){
      if(p===statePath)return {kind:'state',path:p};
      const re=/^\/api\/sessions\/([A-Za-z0-9-]{1,128})\/history\?beforeSeq=([1-9][0-9]{0,15})&limit=([1-9][0-9]?)$/;
      const m=re.exec(p);if(!m||m[0]!==p||m[1]!==sid||!Number.isSafeInteger(Number(m[2]))||Number(m[3])>50)deny();
      return {kind:'history',path:p,beforeSeq:Number(m[2]),limit:Number(m[3])};
    }
    function challengeTarget(p){
      const base='/api/wan-v3/challenge?sessionId='+sid+'&kind=';
      if(p===base+'state')return statePath;
      if(!p.startsWith(base+'history&'))deny();
      const target='/api/sessions/'+sid+'/history?'+p.slice((base+'history&').length);
      return readRoute(target).path;
    }
    function wire(row){return {actorId,installationFingerprint:fingerprint,intent:'authenticate',nonce:row.id,issuedAt:row.issued,expiresAt:row.expires};}
    function challenge(target,t){return tx(()=>{
      owner();db.prepare('DELETE FROM nonce WHERE issued<=?').run(t-WINDOW);
      // Reuse a pending challenge for the exact path; strangers guessing
      // actor metadata cannot continually replace a valid challenge.
      const r=db.prepare('SELECT * FROM nonce WHERE target=? AND consumed=0 AND expires>?').get(target,t);
      if(r)return wire(r);
      if(db.prepare('SELECT count(*) AS n FROM nonce').get().n>=MAX_ISSUED||
        db.prepare('SELECT count(*) AS n FROM nonce WHERE consumed=0 AND expires>?').get(t).n>=MAX_PENDING)deny();
      const row={id:hex(),issued:t,expires:t+TTL};
      db.prepare('INSERT INTO nonce VALUES(?,?,?,?,?,?,?,?,?,0)').run(row.id,actorId,fingerprint,scope.routeId,scope.journalId,sid,target,row.issued,row.expires);
      return wire(row);
    });}
    function consume(target,id,sig,t){return tx(()=>{
      owner();if(!/^[0-9a-f]{64}$/.test(id))deny();
      const r=db.prepare('SELECT * FROM nonce WHERE id=?').get(id);
      if(!r||r.consumed!==0||r.expires<=t||r.issued>t||r.target!==target||r.actor!==actorId||r.fingerprint!==fingerprint||
        r.route!==scope.routeId||r.journal!==scope.journalId||r.session!==sid)deny();
      const bytes=wanDeviceTranscript(scope,policy,wire(r),{now:t});
      if(!verify('sha256',bytes,{key:pub,dsaEncoding:'ieee-p1363'},signature(sig)))deny();
      if(db.prepare('UPDATE nonce SET consumed=1 WHERE id=? AND consumed=0').run(id).changes!==1)deny();
    });}
    function send(res,status,data){const b=Buffer.from(JSON.stringify(data));if(b.length>512*1024)deny();res.writeHead(status,{'content-type':'application/json','content-length':b.length,'cache-control':'no-store','connection':'close'});res.end(b);}
    server=https.createServer({key:options.key,cert:options.certificate,minVersion:'TLSv1.2',handshakeTimeout:2000,headersTimeout:2000,requestTimeout:2500,maxHeaderSize:8192},(req,res)=>{
      try{
        owner();
        if(req.method!=='GET'||typeof req.url!=='string'||req.url.length>256||/[\x00-\x20\x7f%#]/.test(req.url)||
          req.socket.servername!==host||exactHeader(req,'host')!==host+':443')deny();
        for(const name of ['authorization','cookie','content-length','transfer-encoding','expect'])noHeader(req,name);
        if(exactHeader(req,'x-axis-wan-actor')!==actorId||exactHeader(req,'x-axis-wan-installation')!==fingerprint||
          exactHeader(req,'x-axis-wan-journal')!==scope.journalId||exactHeader(req,'x-axis-wan-runtime')!==scope.runtimeId)deny();
        const t=now();
        if(req.url.startsWith('/api/wan-v3/challenge?')){
          noHeader(req,'x-axis-wan-nonce');noHeader(req,'x-axis-wan-signature');
          return send(res,200,{authority:AUTHORITY,challenge:challenge(challengeTarget(req.url),t)});
        }
        const route=readRoute(req.url);
        consume(route.path,exactHeader(req,'x-axis-wan-nonce'),exactHeader(req,'x-axis-wan-signature'),t);
        owner();const data=route.kind==='state'?j.snapshot(j.scope):j.history(j.scope,{beforeSeq:route.beforeSeq,limit:route.limit});reads++;
        return send(res,200,{authority:AUTHORITY,sessionId:sid,journalId:scope.journalId,data});
      }catch{try{send(res,403,{error:'wan_readonly_denied'});}catch{res.destroy();}}
    });
    server.maxConnections=8;server.maxRequestsPerSocket=1;server.keepAliveTimeout=1;server.on('connection',s=>{sockets.add(s);s.once('close',()=>sockets.delete(s));});
    server.on('clientError',(_error,s)=>s.destroy());
    server.listen(0,'127.0.0.1');await once(server,'listening');
    function revoke(){if(closing||revoked)return;revoked=true;try{tx(()=>{db.prepare('UPDATE owner SET revoked=1 WHERE one=1').run();db.prepare('UPDATE nonce SET consumed=1').run();});}finally{for(const s of sockets)s.destroy();}}
    function close(){if(closeFlight)return closeFlight;closing=true;closeFlight=(async()=>{for(const s of sockets)s.destroy();try{await new Promise(r=>server.close(r));}finally{try{db.close();}finally{try{await j.cleanup();}finally{cleanupLedger();}}}})();return closeFlight;}
    return Object.freeze({authority:AUTHORITY,server,scope,actorId,installationFingerprint:fingerprint,sessionId:sid,status:()=>Object.freeze({reads,revoked}),revoke,close});
  }catch(error){closing=true;for(const s of sockets)s.destroy();if(server?.listening)await new Promise(r=>server.close(r));db?.close();if(j)await j.cleanup();cleanupLedger();throw error;}
}
