import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createHash,randomBytes,createHmac} from 'node:crypto';
import {fork} from 'node:child_process';
import {once} from 'node:events';
import {fileURLToPath} from 'node:url';
import {existsSync,readFileSync,writeFileSync,lstatSync,mkdtempSync,realpathSync,chmodSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {DatabaseSync} from 'node:sqlite';
import {AxisStore} from '../services/host/store.mjs';
import {createSyntheticWorkbenchLocalCandidateJournalForTest,reopenSyntheticWorkbenchLocalCandidateJournalForTest,reopenWorkbenchLocalCandidateJournal} from '../services/host/workbench_local_candidate_journal.mjs';
const fixture=fileURLToPath(new URL('./fixtures/workbench_local_candidate_profile_child.mjs',import.meta.url));
const key=()=>randomBytes(32).toString('hex');
const digest=value=>createHash('sha256').update(value).digest('hex');
function owner(){
  const child=fork(fixture,[],{stdio:['ignore','ignore','ignore','ipc']});
  let serial=0;const exited=once(child,'exit');
  async function rpc(cmd,args={}){
    const n=++serial;
    return new Promise((resolve,reject)=>{
      const timer=setTimeout(()=>{cleanup();reject(Error('child RPC deadline'));},5000);
      function cleanup(){clearTimeout(timer);child.off('message',message);child.off('exit',exit);}
      function message(m){if(m.serial!==n)return;cleanup();m.ok?resolve(m.data):reject(Object.assign(Error(m.message),{code:m.code}));}
      function exit(){cleanup();reject(Error('child exited before reply'));}
      child.on('message',message);child.on('exit',exit);
      child.send({serial:n,cmd,args});
    });
  }
  async function stop(signal='SIGTERM'){if(child.exitCode===null&&child.signalCode===null)child.kill(signal);return exited;}
  return {child,rpc,stop};
}
test('cross-process candidate profile: completed survives orderly close; active OS lock refuses other opener; SIGKILL burned becomes unknown without replay',async()=>{
  let first,second,latest,profile;
  const q1='synthetic first',q2='synthetic second',k1=key(),k2=key();
  try{
    first=owner();const proof=await first.rpc('create');profile=proof.profile;
    for(const file of ['admin-token','candidate-profile.json','axis.sqlite','.host-lock.sqlite'])assert.equal(lstatSync(join(profile.directory,file)).mode&0o777,0o600);
    assert.equal(lstatSync(profile.directory).mode&0o777,0o700);
    assert.throws(()=>reopenSyntheticWorkbenchLocalCandidateJournalForTest({profile}),e=>e.code==='RUNTIME_IN_USE');
    const b1=await first.rpc('begin',{key:k1,body:q1});
    const f1=await first.rpc('finish',{key:k1,digest:b1.inputDigest,reply:'synthetic answer'});
    assert.equal(f1.state,'committed');
    const completed=await first.rpc('snapshot');
    await first.rpc('close');await first.stop();
    second=owner();const again=await second.rpc('reopen',{profile});
    assert.deepEqual(again,proof);
    const retained=await second.rpc('snapshot');
    assert.deepEqual(retained.workbench.messages,completed.workbench.messages);
    assert.deepEqual(retained.workbench.localCandidate.provenance,completed.workbench.localCandidate.provenance);
    assert.equal(retained.workbench.localCandidate.canSend,true);
    const dup=await second.rpc('begin',{key:k1,body:q1});assert.equal(dup.fresh,false);assert.equal(dup.receipt.result.replyId,f1.result.replyId);
    const b2=await second.rpc('begin',{key:k2,body:q2});
    assert.equal(b2.receipt.state,'pending');assert.equal(b2.messages.length,3);
    assert.equal(b2.messages[1].content,'synthetic answer');
    assert.throws(()=>reopenSyntheticWorkbenchLocalCandidateJournalForTest({profile}),e=>e.code==='RUNTIME_IN_USE');
    // Exactly our synthetic fixture child; no other processes signaled.
    const death=await second.stop('SIGKILL');assert.equal(death[1],'SIGKILL');
    latest=reopenSyntheticWorkbenchLocalCandidateJournalForTest({profile});
    assert.deepEqual(latest.scope,proof.scope);
    assert.equal(latest.runtimeId,proof.runtimeId);assert.equal(digest(latest.token),proof.tokenDigest);
    assert.equal(latest.lookup(latest.scope,{requestId:k1,inputDigest:b1.inputDigest}).result.replyId,f1.result.replyId);
    assert.equal(latest.lookup(latest.scope,{requestId:k2,inputDigest:b2.inputDigest}).state,'unknown');
    assert.equal(latest.begin(latest.scope,latest.prepare(latest.scope,{requestId:k2,body:q2})).fresh,false);
    assert.throws(()=>latest.prepare(latest.scope,{requestId:key(),body:'no re-run'}),/candidate_busy_or_unavailable/);
    const final=latest.snapshot(latest.scope);
    assert.equal(final.workbench.messages.length,3);
    assert.equal(final.workbench.localCandidate.provenance.length,1);
    assert.equal(final.workbench.localCandidate.state,'unknown');
    assert.equal(final.events.filter(e=>e.kind==='candidate_dispatch_committed').length,2);
    assert.equal(final.events.filter(e=>e.kind==='candidate_local_reply_completed').length,1);
    await latest.cleanup();
    assert.equal(existsSync(profile.directory),false);
  }finally{
    await first?.stop().catch(()=>{});await second?.stop().catch(()=>{});
    if(latest&&existsSync(profile.directory))await latest.cleanup().catch(()=>{});
    if(profile&&existsSync(profile.directory))rmSync(profile.directory,{recursive:true,force:true});
  }
});
test('profile ownership: stale cleanup cannot delete active or subsequently reopened candidate',async()=>{
  const old=createSyntheticWorkbenchLocalCandidateJournalForTest();
  let current;
  try{
    await old.close();
    current=reopenSyntheticWorkbenchLocalCandidateJournalForTest({profile:old.profile});
    await assert.rejects(old.cleanup(),e=>e.code==='RUNTIME_IN_USE');
    assert.ok(existsSync(old.databasePath));
    await current.close();
    await assert.rejects(old.cleanup(),/candidate_cleanup_stale_owner/);
    assert.ok(existsSync(old.databasePath));
    await current.cleanup();assert.equal(existsSync(old.profile.directory),false);
  }finally{if(current)await current.cleanup().catch(()=>{});else await old.cleanup().catch(()=>{});}
});
test('foreign/tampered profile fails closed before opening as writer: wrong ref, source, v2 marker and arbitrary ordinary DB',async()=>{
  const original=createSyntheticWorkbenchLocalCandidateJournalForTest();
  const other=realpathSync(mkdtempSync(join(tmpdir(),'axis-workbench-local-candidate-')));
  chmodSync(other,0o700);
  let ordinary;
  try{
    await original.close();
    const p=original.profile,descPath=join(p.directory,'candidate-profile.json');
    assert.throws(()=>reopenSyntheticWorkbenchLocalCandidateJournalForTest({profile:{...p,profileId:key()}}),/candidate_profile_binding/);
    assert.throws(()=>reopenWorkbenchLocalCandidateJournal({runtime:{},profile:p}),/candidate_runtime_authority/);
    const originalDescriptor=readFileSync(descPath);
    const envelope=JSON.parse(originalDescriptor);
    envelope.payload.source='local_ollama';
    const tok=readFileSync(join(p.directory,'admin-token'),'utf8').trim();
    envelope.mac=createHmac('sha256',tok).update(JSON.stringify(envelope.payload)).digest('hex');
    writeFileSync(descPath,JSON.stringify(envelope)+'\n');
    assert.throws(()=>reopenSyntheticWorkbenchLocalCandidateJournalForTest({profile:p}),/candidate_profile_binding/);
    writeFileSync(descPath,originalDescriptor);
    const db=new DatabaseSync(original.databasePath);try{db.exec('PRAGMA user_version=2');}finally{db.close();}
    assert.throws(()=>reopenSyntheticWorkbenchLocalCandidateJournalForTest({profile:p}),/candidate_profile_marker/);
    const readOnly=new DatabaseSync(original.databasePath,{readOnly:true});try{assert.equal(readOnly.prepare('PRAGMA user_version').get().user_version,2);}finally{readOnly.close();}
    const repair=new DatabaseSync(original.databasePath);try{repair.exec('PRAGMA user_version=9');}finally{repair.close();}
    ordinary=new AxisStore(join(other,'axis.sqlite'),randomBytes(32).toString('base64url'));
    ordinary.close();ordinary=null;chmodSync(join(other,'axis.sqlite'),0o600);
    assert.throws(()=>reopenSyntheticWorkbenchLocalCandidateJournalForTest({profile:{directory:other,profileId:key()}}));
    assert.equal(existsSync(join(other,'.host-lock.sqlite')),false);
    const before=new DatabaseSync(join(other,'axis.sqlite'),{readOnly:true});try{assert.equal(before.prepare('PRAGMA user_version').get().user_version,2);}finally{before.close();}
  }finally{ordinary?.close();await original.cleanup().catch(()=>{});if(existsSync(original.profile.directory))rmSync(original.profile.directory,{recursive:true,force:true});rmSync(other,{recursive:true,force:true});}
});
