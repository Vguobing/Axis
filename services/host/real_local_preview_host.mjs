// Explicit, private, one-request REAL local QA only. Never a production server.
// Fresh owned journal; no existing data, accounts, remote pairing, tools or fallback.
import {createServer} from 'node:http';
import {createHash,createHmac,randomBytes,timingSafeEqual} from 'node:crypto';
import {mkdtempSync,chmodSync,lstatSync,realpathSync,rmSync,writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {DatabaseSync} from 'node:sqlite';
import {AxisStore} from './store.mjs';
import {WorkbenchStore} from './workbench.mjs';
import {openOwnedLocalQaRuntime,isOwnedLocalQaRuntime} from './local_ollama_owned_qa_runtime.mjs';
const model='axis-qa-qwen:0.5b', engine='ollama-local', weightSha='1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32';
const hash=s=>createHash('sha256').update(s,'utf8').digest('hex');
const digest=s=>hash(JSON.stringify(s));
const random=()=>randomBytes(32).toString('hex');
const hex=v=>typeof v==='string'&&v.length===64&&/^[0-9a-f]{64}$/.test(v);
const requestId=v=>typeof v==='string'&&/^[a-zA-Z0-9_-]{16,128}$/.exec(v)?.[0]===v;
const fields=(v,keys)=>v!==null&&typeof v==='object'&&!Array.isArray(v)&&Object.keys(v).length===keys.length&&keys.every(k=>Object.hasOwn(v,k));
const validPrompt=s=>typeof s==='string'&&s.length>0&&s.trim()===s&&Buffer.byteLength(s)<=512&&Buffer.from(s,'utf8').toString('utf8')===s&&!/[\u0000-\u001f\u007f]/u.test(s);
const validReply=s=>typeof s==='string'&&s.trim().length>0&&s.length<=2000&&Buffer.byteLength(s)<=8192&&Buffer.from(s,'utf8').toString('utf8')===s&&!/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f]/u.test(s);
const actor={id:'host-admin',name:'Host admin',role:'admin'};
const mode='real-local-preview';
const marker='axis_real_local_preview_v1';
const source='local_ollama';
const fail=(status,code)=>{throw Object.assign(Error(code),{status,code});};
const assert=(yes,code)=>{if(!yes)throw Error(code);};

function openJournal({synthetic=false}={}){
  const root=realpathSync(mkdtempSync(join(tmpdir(),'axis-real-local-preview-')));
  chmodSync(root,0o700);
  const original=lstatSync(root), path=join(root,'axis.sqlite'), token=randomBytes(32).toString('base64url');
  let db, core, workbench, sessionId, projectId, journalId, file, closed=false;
  const sign=s=>createHmac('sha256',token).update(s).digest('hex');
  const runtimeId=sign('axis/runtime-identity/v1');
  function fileOK(){
    try{const r=lstatSync(root),f=lstatSync(path);return r.isDirectory()&&!r.isSymbolicLink()&&r.dev===original.dev&&r.ino===original.ino&&
      f.isFile()&&!f.isSymbolicLink()&&f.dev===file.dev&&f.ino===file.ino&&f.nlink===1&&(r.mode&0o777)===0o700&&(f.mode&0o777)===0o600&&
      r.uid===process.getuid()&&f.uid===process.getuid();}catch{return false;}
  }
  function current(){return !closed&&fileOK()&&db.prepare('PRAGMA user_version').get().user_version===8&&db.prepare('SELECT value FROM axis_metadata WHERE key=?').get(marker)?.value===journalId;}
  function transaction(fn){
    assert(current(),'preview_journal_unavailable');
    db.exec('BEGIN IMMEDIATE');try{assert(current(),'preview_journal_changed');const result=fn();db.exec('COMMIT');return result;}
    catch(e){try{db.exec('ROLLBACK');}catch{}throw e;}
  }
  function init(){
    const seed=new AxisStore(path,token);
    try{
      chmodSync(path,0o600);db=seed.db;file=lstatSync(path);journalId=seed.journalId;
      const s=seed.workbench.snapshot(null,()=>{});sessionId=s.selectedSessionId;projectId=s.sessions[0].projectId;
      seed.transaction(()=>{
        db.exec(`CREATE TABLE axis_preview_request(
          id TEXT PRIMARY KEY, actor TEXT NOT NULL, session_id TEXT NOT NULL REFERENCES workspace_sessions(session_id),
          instance TEXT NOT NULL, input_digest TEXT NOT NULL, model TEXT NOT NULL, weight_sha TEXT NOT NULL,
          user_id TEXT UNIQUE NOT NULL REFERENCES workspace_messages(id),
          state TEXT NOT NULL CHECK(state IN('burned','completed','unknown')), reason TEXT NOT NULL,
          assistant_id TEXT UNIQUE REFERENCES workspace_messages(id), output_digest TEXT,
          generated_tokens INTEGER, done_reason TEXT,
          CHECK((state='completed' AND assistant_id IS NOT NULL AND output_digest IS NOT NULL AND generated_tokens BETWEEN 1 AND 128 AND done_reason IN ('stop','length')) OR
            (state!='completed' AND assistant_id IS NULL AND output_digest IS NULL AND generated_tokens IS NULL AND done_reason IS NULL)));
          CREATE TABLE axis_preview_marker(singleton INTEGER PRIMARY KEY CHECK(singleton=1),journal TEXT NOT NULL, runtime TEXT NOT NULL,
            project TEXT NOT NULL,session TEXT NOT NULL,model TEXT NOT NULL,weight_sha TEXT NOT NULL,kind TEXT NOT NULL);
          CREATE TRIGGER axis_preview_completed_immutable BEFORE UPDATE ON axis_preview_request WHEN OLD.state!='burned' BEGIN SELECT RAISE(ABORT,'terminal immutable'); END;
          CREATE TRIGGER axis_preview_request_no_delete BEFORE DELETE ON axis_preview_request BEGIN SELECT RAISE(ABORT,'intent immutable'); END;
        `);
        db.prepare('DELETE FROM workspace_messages WHERE session_id=?').run(sessionId);
        db.exec('DELETE FROM events');
        db.prepare('UPDATE workspace_projects SET name=? WHERE id=?').run('Axis · 本地模型测试',projectId);
        db.prepare('UPDATE sessions SET title=? WHERE id=?').run('本地模型 · 单轮问答',sessionId);
        db.prepare('INSERT INTO axis_preview_marker VALUES(1,?,?,?,?,?,?,?)').run(journalId,runtimeId,projectId,sessionId,model,weightSha,synthetic?'synthetic_test':'trusted_local_qa');
        db.prepare('INSERT INTO axis_metadata(key,value) VALUES(?,?)').run(marker,journalId);
        db.exec('PRAGMA user_version=8');
      });
    }finally{seed.close();}
    open();
  }
  function open(){
    assert(fileOK(),'preview_journal_file');
    db=new DatabaseSync(path);
    db.exec('PRAGMA foreign_keys=ON; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA busy_timeout=2000;');
    assert(current(),'preview_journal_marker');
    const row=db.prepare('SELECT * FROM axis_preview_marker WHERE singleton=1').get();
    assert(row?.journal===journalId&&row.runtime===runtimeId&&row.project===projectId&&row.session===sessionId&&
      row.model===model&&row.weight_sha===weightSha&&row.kind===(synthetic?'synthetic_test':'trusted_local_qa'),'preview_scope');
    assert(db.prepare('SELECT project_id FROM workspace_sessions WHERE session_id=?').get(sessionId)?.project_id===projectId,'preview_session_scope');
    core={db,clock:Date.now,transaction,event(kind,a,actionId,detail){db.prepare('INSERT INTO events(kind,actor,action_id,at,detail) VALUES(?,?,?,?,?)').run(kind,a,actionId,Date.now(),detail);}};
    workbench=new WorkbenchStore(core,path,8);
    transaction(()=>{
      for(const r of db.prepare("SELECT id FROM axis_preview_request WHERE state='burned'").all()){
        db.prepare("UPDATE axis_preview_request SET state='unknown',reason='journal_reopened' WHERE id=? AND state='burned'").run(r.id);
        core.event('preview_unknown',actor.id,null,r.id);
      }
    });
  }
  try{init();}catch(e){try{db?.close();}catch{}rmSync(root,{recursive:true,force:true});throw e;}
  function row(){return db.prepare('SELECT * FROM axis_preview_request').get();}
  function checked(r){
    if(!r)return null;
    assert(r.actor===actor.id&&r.session_id===sessionId&&hex(r.instance)&&r.model===model&&r.weight_sha===weightSha&&hex(r.input_digest),'preview_receipt_scope');
    const u=db.prepare('SELECT * FROM workspace_messages WHERE id=?').get(r.user_id);
    assert(u?.session_id===sessionId&&u?.role==='user'&&digest(u.body)===r.input_digest,'preview_user_integrity');
    if(r.state==='completed'){
      const a=db.prepare('SELECT * FROM workspace_messages WHERE id=?').get(r.assistant_id);
      assert(a?.session_id===sessionId&&a?.role==='assistant'&&hash(a.body)===r.output_digest&&validReply(a.body),'preview_assistant_integrity');
      const ev=db.prepare("SELECT count(*) AS n FROM events WHERE kind='preview_local_reply_completed' AND actor=? AND detail=?").get(actor.id,JSON.stringify([r.id,r.assistant_id,r.output_digest]));
      assert(ev?.n===1,'preview_completion_event_integrity');
    }
    return r;
  }
  function receipt(r){
    if(!r)return {state:'not_recorded'};
    checked(r);
    const result={sessionId,messageId:r.user_id,requestId:r.id};
    if(r.state==='completed')return {state:'committed',result:{...result,replyId:r.assistant_id,replayed:true}};
    return {...result,state:r.state==='burned'?'pending':'unknown'};
  }
  function lookup(id,inputDigest){
    return transaction(()=>{const r=row();if(!r||r.id!==id)return {state:'not_recorded'};if(r.input_digest!==inputDigest)return {state:'conflict'};return receipt(r);});
  }
  function burn(id,body,instance){
    return transaction(()=>{
      const existing=row();
      if(existing){
        if(existing.id===id&&existing.input_digest===digest(body))return {fresh:false,receipt:receipt(existing)};
        fail(409,'preview_request_spent');
      }
      workbench.reserveMessageCapacity(sessionId,2);
      const userId=workbench.message(sessionId,'user',body,Date.now());
      db.prepare("INSERT INTO axis_preview_request(id,actor,session_id,instance,input_digest,model,weight_sha,user_id,state,reason) VALUES(?,?,?,?,?,?,?,?,'burned','dispatch_committed')").run(id,actor.id,sessionId,instance,digest(body),model,weightSha,userId);
      core.event('preview_dispatch_committed',actor.id,null,id);
      return {fresh:true,receipt:receipt(row())};
    });
  }
  function unknown(id,reason){
    return transaction(()=>{const r=row();if(r?.id===id&&r.state==='burned'){
      db.prepare("UPDATE axis_preview_request SET state='unknown',reason=? WHERE id=? AND state='burned'").run(reason,id);
      core.event('preview_unknown',actor.id,null,id);
    }return receipt(row());});
  }
  function complete(id,result){
    assert(fields(result,['reply','generatedTokens','doneReason'])&&validReply(result.reply)&&
      Number.isSafeInteger(result.generatedTokens)&&result.generatedTokens>=1&&result.generatedTokens<=128&&['stop','length'].includes(result.doneReason),'preview_unverified_reply');
    return transaction(()=>{
      const r=row();assert(r?.id===id&&r.state==='burned','preview_terminal');
      workbench.reserveMessageCapacity(sessionId,1);
      const replyId=workbench.message(sessionId,'assistant',result.reply,Date.now()), outputDigest=hash(result.reply);
      assert(db.prepare("UPDATE axis_preview_request SET state='completed',reason='verified_local_reply',assistant_id=?,output_digest=?,generated_tokens=?,done_reason=? WHERE id=? AND state='burned'").run(replyId,outputDigest,result.generatedTokens,result.doneReason,id).changes===1,'preview_commit');
      core.event('preview_local_reply_completed',actor.id,null,JSON.stringify([id,replyId,outputDigest]));
      return receipt(row());
    });
  }
  function withProvenance(messages,r){
    return messages.map(m=>m.id===r?.assistant_id?{...m,provenance:{source:synthetic?'synthetic_test':source,engineId:engine,modelId:model,modelDigest:weightSha,outputDigest:r.output_digest,requestId:r.id,generatedTokens:r.generated_tokens,doneReason:r.done_reason}}:m);
  }
  function snapshot(){
    return transaction(()=>{
      const r=checked(row()), w=workbench.snapshot(sessionId,()=>{throw Error('preview_actions_forbidden');});
      const events=db.prepare('SELECT seq,kind,action_id AS actionId,actor,at,detail FROM events ORDER BY seq').all();
      return {device:actor,sessions:[{id:sessionId,title:w.sessions[0].title,createdAt:db.prepare('SELECT created_at FROM sessions WHERE id=?').get(sessionId).created_at}],actions:[],events,sequence:events.at(-1)?.seq??0,serverTime:Date.now(),
        workbench:{...w,mode:synthetic?'synthetic-test':mode,modelCalls:r?(r.state==='completed'?1:null):0,messages:withProvenance(w.messages,r),preview:{state:r?(r.state==='burned'?'pending':r.state):'ready',modelId:model,modelDigest:weightSha,singleTurn:true,productionAllowed:false}}};
    });
  }
  function history(beforeSeq,limit){
    return transaction(()=>{const r=checked(row()),h=workbench.history(sessionId,beforeSeq,limit);return {...h,messages:withProvenance(h.messages,r)};});
  }
  function reopen(){assert(!closed,'preview_closed');db.close();open();}
  function close(){if(closed)return;closed=true;db.close();}
  return {root,path,token,journalId,runtimeId,projectId,sessionId,sign,lookup,burn,unknown,complete,snapshot,history,reopen,close};
}

// This helper exercises only durable journal state with explicitly synthetic
// provenance. It does not create a listener or offer a runtime injection path.
export function createSyntheticPreviewJournalForTest(){
  const j=openJournal({synthetic:true});
  return Object.freeze({...j,cleanup(){j.close();rmSync(j.root,{recursive:true,force:true});}});
}
function reply(res,status,json){
  if(res.destroyed)return;const bytes=Buffer.from(JSON.stringify(json));
  res.writeHead(status,{'Content-Type':'application/json; charset=utf-8','Content-Length':bytes.length,'Cache-Control':'no-store','Connection':'close'});
  res.end(bytes);
}
async function readBody(req){
  const length=Number(req.headers['content-length']);
  if(!Number.isSafeInteger(length)||length<2||length>4096||req.headers['content-type']!=='application/json')fail(400,'invalid_body');
  const chunks=[];let n=0;
  for await(const b of req){n+=b.length;if(n>length||n>4096)fail(400,'invalid_body');chunks.push(b);}
  if(n!==length)fail(400,'invalid_body');
  try{const raw=new TextDecoder('utf-8',{fatal:true}).decode(Buffer.concat(chunks));const value=JSON.parse(raw);if(JSON.stringify(value)!==raw)fail(400,'invalid_body');return value;}catch{fail(400,'invalid_body');}
}

export async function openRealLocalPreviewHost({modelFile}={}){
  const runtime=await openOwnedLocalQaRuntime({modelFile});
  let j,server,closed=false,active,running=false,port,instanceId=random();
  try{
    assert(isOwnedLocalQaRuntime(runtime),'preview_runtime_unverified');
    const proof=runtime.inspect();
    assert(proof.mode==='trusted-local-qa-preview'&&proof.model===model&&proof.weightSha256===weightSha&&proof.localOnlyFlagObserved===true&&proof.ownedLoopbackObserved===true&&proof.importedBlobVerified===true&&proof.productionAllowed===false,'preview_runtime_identity');
    j=openJournal();
    function auth(req){
      const count=k=>req.rawHeaders.filter((v,i)=>i%2===0&&v.toLowerCase()===k).length;
      const expected=Buffer.from('Bearer '+j.token), actual=Buffer.from(req.headers.authorization??'');
      if(count('authorization')!==1||count('x-axis-journal-id')!==1||req.headers['x-axis-journal-id']!==j.journalId||
         actual.length!==expected.length||!timingSafeEqual(actual,expected))fail(403,'preview_authorization');
      if(req.method==='POST'&&(['content-type','content-length'].some(k=>count(k)!==1)||count('transfer-encoding')!==0))fail(400,'invalid_body');
    }
    server=createServer(async(req,res)=>{
      try{
        const method=req.method,url=req.url, count=k=>req.rawHeaders.filter((v,i)=>i%2===0&&v.toLowerCase()===k).length;
        if(closed||req.socket.localAddress!=='127.0.0.1'||req.socket.remoteAddress!=='127.0.0.1'||req.socket.localPort!==port||
          req.headers.host!=='127.0.0.1:'+port||count('host')!==1||['origin','sec-fetch-site','proxy-authorization','expect'].some(k=>count(k)!==0))fail(403,'preview_local_only');
        if(method==='GET'&&url==='/api/health')return reply(res,200,{ok:true,protocol:1,mode,host:'127.0.0.1',capabilities:['host-proof-v1','journal-proof-v1','real-local-preview-v1']});
        const challenge=/^\/api\/host\/identity\?challenge=([0-9a-f]{64})$/.exec(url);
        if(method==='GET'&&challenge){
          const nonce=challenge[1], p=port.toString();
          return reply(res,200,{runtimeId:j.runtimeId,instanceId,port,nonce,journalId:j.journalId,
            proof:j.sign(['axis/host-proof/v1',j.runtimeId,instanceId,p,nonce].join('\n')),
            journalProof:j.sign(['axis/journal-proof/v1',j.runtimeId,instanceId,p,nonce,j.journalId].join('\n'))});
        }
        auth(req);
        if(method==='GET'&&(url==='/api/state'||url==='/api/state?sessionId='+j.sessionId))return reply(res,200,j.snapshot());
        if(method==='GET'&&url==='/api/local-preview/status'){
          const s=j.snapshot().workbench;
          return reply(res,200,{...s.preview,modelCalls:s.modelCalls,runtime:proof});
        }
        const history=new RegExp('^/api/sessions/'+j.sessionId+'/history\\?beforeSeq=([1-9][0-9]{0,15})&limit=([1-9][0-9]?)$').exec(url);
        if(method==='GET'&&history){
          const before=Number(history[1]),limit=Number(history[2]);
          if(!Number.isSafeInteger(before)||limit>50)fail(400,'invalid_history');
          return reply(res,200,j.history(before,limit));
        }
        if(method==='POST'&&url==='/api/recovery/lookup'){
          const b=await readBody(req);if(closed)fail(503,'preview_closed');
          if(!fields(b,['type','kind','target','requestId','digest'])||b.type!=='workspace'||b.kind!=='message'||b.target!==j.sessionId||!requestId(b.requestId)||!hex(b.digest))fail(400,'invalid_recovery');
          return reply(res,200,j.lookup(b.requestId,b.digest));
        }
        if(method==='POST'&&url==='/api/sessions/'+j.sessionId+'/messages'){
          const b=await readBody(req);if(closed)fail(503,'preview_closed');
          if(!fields(b,['requestId','body'])||!requestId(b.requestId)||!validPrompt(b.body))fail(400,'invalid_prompt');
          const prior=j.lookup(b.requestId,digest(b.body));
          if(prior.state==='conflict')fail(409,'preview_conflict');
          if(prior.state!=='not_recorded')return reply(res,prior.state==='pending'?202:200,prior);
          if(j.snapshot().workbench.preview.state!=='ready')fail(409,'preview_request_spent');
          let ticket;try{ticket=runtime.prepare(b.body);}catch{fail(409,'preview_runtime_unavailable');}
          // Durable user message and burn before runOnce, invoked synchronously
          // with no intervening await. HTTP loss does not trigger another call.
          const claimed=j.burn(b.requestId,b.body,instanceId);
          if(!claimed.fresh)return reply(res,200,claimed.receipt);
          running=true;active=(async()=>{
            try{const result=await runtime.runOnce(ticket);if(!closed)j.complete(b.requestId,result);}
            catch{if(!closed)try{j.unknown(b.requestId,'result_unconfirmed');}catch{}}
            finally{running=false;}
          })();
          return reply(res,202,claimed.receipt);
        }
        fail(404,'preview_route_unavailable');
      }catch(e){reply(res,e?.status??500,{error:e?.status?e.code:'preview_state_unconfirmed'});}
    });
    server.requestTimeout=10000;server.headersTimeout=5000;
    await new Promise((resolve,reject)=>{server.once('error',reject);server.listen(0,'127.0.0.1',()=>{port=server.address().port;resolve();});});
    assert(port!==11434,'preview_port_forbidden');
    return Object.freeze({origin:'http://127.0.0.1:'+port,token:j.token,journalId:j.journalId,instanceId,sessionId:j.sessionId,projectId:j.projectId,databasePath:j.path,
      reopenForQa(){
        assert(!closed&&!running,'preview_audit_unavailable');
        const audit=()=>{const s=j.snapshot(),w=s.workbench;return {journalId:j.journalId,sessionId:j.sessionId,state:w.preview.state,modelCalls:w.modelCalls,
          userCount:w.messages.filter(m=>m.role==='user').length,assistantCount:w.messages.filter(m=>m.role==='assistant').length,
          dispatchCommits:s.events.filter(e=>e.kind==='preview_dispatch_committed').length,completions:s.events.filter(e=>e.kind==='preview_local_reply_completed').length,
          messageIds:w.messages.map(m=>m.id),provenance:w.messages.find(m=>m.role==='assistant')?.provenance??null};};
        const before=audit();j.reopen();const after=audit();
        assert(JSON.stringify(before)===JSON.stringify(after),'preview_audit_changed');
        return Object.freeze({before,after,persisted:true});
      },
      async close(){
        if(closed)return;closed=true;
        const stopped=new Promise(resolve=>server.close(resolve));
        try{await runtime.close();if(active)await active;}finally{
          try{j.reopen();}finally{j.close();await stopped;}
        }
      }});
  }catch(e){try{server?.close();j?.close();}finally{await runtime.close();}throw e;}
}
