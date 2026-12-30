import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,mkdirSync,writeFileSync,copyFileSync,chmodSync,readFileSync,rmSync} from 'node:fs';
import {join} from 'node:path';
import {createHash,randomBytes,randomUUID} from 'node:crypto';
import {spawnSync} from 'node:child_process';
import {DatabaseSync} from 'node:sqlite';
import {createConnection} from 'node:net';
import {once} from 'node:events';
import {createNativeModelLaunchManifest,NATIVE_QA_LEAVES} from '../services/host/native_model_launch_manifest.mjs';
import {createNativeModelSupervisor} from '../services/host/native_model_supervisor.mjs';
const sha=x=>createHash('sha256').update(x).digest('hex'),id=()=>randomBytes(32).toString('hex');
function command(exe,args){const r=spawnSync(exe,args,{stdio:'pipe',timeout:10000});assert.equal(r.status,0,'build-only signed synthetic fixture failed');}
function signedFixture(t){
  const root=mkdtempSync('/private/tmp/axis-local-model-qa.'),app=join(root,'AxisLocalModelQA.app');
  chmodSync(root,0o700);t.after(()=>rmSync(root,{recursive:true,force:true}));
  for(const leaf of NATIVE_QA_LEAVES){mkdirSync(join(app,leaf,'..'),{recursive:true});}
  const c=join(root,'synthetic.c'),exe=join(app,'Contents/MacOS/AxisLocalModelQA'),lib=join(root,'dummy.dylib');
  writeFileSync(c,'int main(void){return 0;}\n');
  command('/usr/bin/clang',[c,'-o',exe]);command('/usr/bin/clang',['-dynamiclib',c,'-o',lib]);
  for(const leaf of NATIVE_QA_LEAVES.filter(x=>x.endsWith('.dylib')||x.endsWith('.so'))){
    copyFileSync(lib,join(app,leaf));command('/usr/bin/codesign',['--force','--sign','-',join(app,leaf)]);
  }
  const bundleId='com.axis.qa.localmodel.light-fixed.'+randomUUID();
  const plist=(dict)=>'<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>'+dict+'</dict></plist>';
  const kv=(k,v)=>'<key>'+k+'</key><string>'+v+'</string>';
  writeFileSync(join(app,'Contents/Info.plist'),plist(kv('CFBundleIdentifier',bundleId)+kv('CFBundleExecutable','AxisLocalModelQA')+kv('CFBundlePackageType','APPL')+kv('AxisQAReceiptProtocol','container-model-v1')+kv('AxisQAProfile','light-fixed')));
  const ent=join(root,'entitlements.plist');writeFileSync(ent,plist('<key>com.apple.security.app-sandbox</key><true/><key>com.apple.security.files.user-selected.read-only</key><true/>'));
  command('/usr/bin/codesign',['--force','--sign','-','--entitlements',ent,app]);
  const files=Object.fromEntries(NATIVE_QA_LEAVES.map(n=>[n,sha(readFileSync(join(app,n)))]));
  const manifestDigest=sha(JSON.stringify(['axis-native-qa-manifest-v1',bundleId,NATIVE_QA_LEAVES.map(n=>[n,files[n]])]));
  return {root,bundleId,files,manifestDigest};
}
const mac={skip:process.platform!=='darwin'};
function fixtureJournal(t,installation){
  const journalDir=mkdtempSync('/private/tmp/axis-supervisor-journal-');
  const db=new DatabaseSync(join(journalDir,'journal-fixture.sqlite'));
  db.exec('PRAGMA synchronous=FULL; CREATE TABLE claims(request TEXT PRIMARY KEY,approval TEXT UNIQUE,binding TEXT,nonce TEXT,manifest TEXT,state TEXT);');
  t.after(()=>{db.close();rmSync(journalDir,{recursive:true,force:true});});
  const owner={};let current=true,reject=false;
  const journal={
    authorize(c,b){return c===owner&&current&&b.manifestDigest===installation.manifestDigest;},
    commitClaim(c,b,nonce,manifest){
      if(!this.authorize(c,b)||reject)throw Error('deny');
      db.exec('BEGIN IMMEDIATE');
      try{db.prepare('INSERT INTO claims VALUES(?,?,?,?,?,?)').run(b.requestId,b.approvalId,JSON.stringify(b),nonce,manifest,'dispatch_committed');db.exec('COMMIT');return Object.freeze({nonce,request:b.requestId});}
      catch(e){db.exec('ROLLBACK');throw e;}
    },
    isCurrent(c,claim,b){return c===owner&&current&&db.prepare('SELECT * FROM claims WHERE request=?').get(b.requestId)?.state==='dispatch_committed'&&claim.request===b.requestId;},
    settle(){throw Error('no app or result in this test');},
    abort(c,claim,b){return c===owner&&db.prepare("UPDATE claims SET state='unknown' WHERE request=? AND nonce=? AND state='dispatch_committed'").run(b.requestId,claim.nonce).changes===1;}
  };
  // Bind callbacks explicitly, just as host journal composition would.
  const bound=Object.fromEntries(Object.entries(journal).map(([k,v])=>[k,v.bind(journal)]));
  const b=Object.freeze({...Object.fromEntries(['journalId','runtimeId','instanceId','actorId','projectId','sessionId','requestId','approvalId'].map(k=>[k,id()])),
    engineId:'llama-cpp-local',modelId:'qwen2.5-coder:0.5b-instruct-q4_k_m',
    modelDigest:'1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32',modelBytes:491400064,
    inputDigest:sha('Return only the integer: 17 + 25 = ?'),manifestDigest:installation.manifestDigest});
  return {owner,b,bound,row:()=>db.prepare('SELECT * FROM claims WHERE request=?').get(b.requestId),revoke:()=>{current=false;},reject:()=>{reject=true;}};
}
test('default off, no configuration accepted or launch performed',()=>{
  const s=createNativeModelSupervisor();assert.equal(s.supported,false);assert.throws(()=>s.start());
  assert.throws(()=>createNativeModelSupervisor({enabled:true}));
});
test('exact signed synthetic bundle manifest and content verification; mutation denied',mac,t=>{
  const i=signedFixture(t),m=createNativeModelLaunchManifest(i);
  assert.equal(m.verify().manifestDigest,i.manifestDigest);
  assert.throws(()=>createNativeModelLaunchManifest({...i,manifestDigest:'0'.repeat(64)}));
  writeFileSync(join(i.root,'AxisLocalModelQA.app','Contents/Info.plist'),'altered');
  assert.throws(()=>m.verify());
});
test('real temporary five positive listeners, durable claim before single ticket; cancel revokes receipt',mac,async t=>{
  const i=signedFixture(t),j=fixtureJournal(t,i),s=createNativeModelSupervisor({enabled:true,installation:i,journal:j.bound});
  t.after(()=>s.close());
  await assert.rejects(s.start({},j.b));assert.equal(j.row(),undefined);
  await assert.rejects(s.start(j.owner,{...j.b,modelId:'qwen2.5-coder:7b'}));
  const h=await s.start(j.owner,j.b);assert.equal(j.row().state,'dispatch_committed');
  const ticket=h.takeTicket();assert.equal(ticket.args.length,6);assert.equal(ticket.args[5],j.row().nonce);
  // Compile the actual unchanged native helper path/port guards, not a
  // recoded regex. Exercise its pure validation with this actual ticket.
  const abi=join(i.root,'ticket-abi-guard');
  command('/usr/bin/clang',['tests/native-model-ticket-abi-test.c','-framework','CoreFoundation','-framework','Security','-o',abi]);
  command(abi,ticket.args);
  const wrong=[...ticket.args];wrong[4]='/private/tmp/axis-native-supervised-AbCd12/probe.sock';
  assert.equal(spawnSync(abi,wrong,{stdio:'pipe',timeout:1000}).status,1);
  assert.equal(ticket.manifestDigest,j.row().manifest);assert.throws(()=>h.takeTicket());
  assert.equal((await h.cancel()).technical,'unknown');assert.equal(j.row().state,'unknown');
  assert.equal((await h.result).receiptConfirmed,true);await assert.rejects(s.start(j.owner,j.b));
});
test('independent extra TCP traffic invalidates ticket/claim and closes receiver; no native launch',mac,async t=>{
  const i=signedFixture(t),j=fixtureJournal(t,i),s=createNativeModelSupervisor({enabled:true,installation:i,journal:j.bound});
  t.after(()=>s.close());const h=await s.start(j.owner,j.b),ticket=h.takeTicket();
  const sock=createConnection({host:'127.0.0.1',port:Number(ticket.args[0])});await once(sock,'connect');sock.destroy();
  const r=await h.result;assert.equal(r.technical,'unknown');assert.equal(r.reason,'unexpected_local_traffic');assert.equal(j.row().state,'unknown');
});
test('claim refusal never returns ticket, current-scope revocation closes live receiver',mac,async t=>{
  const i=signedFixture(t),j=fixtureJournal(t,i),s=createNativeModelSupervisor({enabled:true,installation:i,journal:j.bound});
  t.after(()=>s.close());j.reject();await assert.rejects(s.start(j.owner,j.b));assert.equal(j.row(),undefined);
  const k=fixtureJournal(t,i);
  // Second supervisor with distinct journal fixture and same verified bundle.
  const s2=createNativeModelSupervisor({enabled:true,installation:i,journal:k.bound});t.after(()=>s2.close());
  const h=await s2.start(k.owner,k.b);h.takeTicket();k.revoke();
  const r=await h.result;assert.equal(r.technical,'unknown');assert.equal(k.row().state,'unknown');
});
test('close during asynchronous baseline setup prevents durable claim and any ticket',mac,async t=>{
  const i=signedFixture(t),j=fixtureJournal(t,i),s=createNativeModelSupervisor({enabled:true,installation:i,journal:j.bound});
  t.after(()=>s.close());
  const starting=s.start(j.owner,j.b);
  const rejected=assert.rejects(starting);
  await s.close();await rejected;
  assert.equal(j.row(),undefined);
});
test('wall clock rollback invalidates claim without a ticket or late authorization',mac,async t=>{
  const i=signedFixture(t),j=fixtureJournal(t,i),s=createNativeModelSupervisor({enabled:true,installation:i,journal:j.bound});
  t.after(()=>s.close());const h=await s.start(j.owner,j.b);
  const original=Date.now,wall=original();
  // Process-local test clock only, never adjust system time.
  Date.now=()=>wall-10000;
  try{
    assert.throws(()=>h.takeTicket());
    const r=await h.result;assert.equal(r.technical,'unknown');assert.equal(j.row().state,'unknown');
  }finally{Date.now=original;}
});
