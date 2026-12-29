import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync,writeFileSync,rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join,resolve } from 'node:path';
import { randomBytes,randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { spawn } from 'node:child_process';
import { AxisStore } from '../services/host/store.mjs';
import { createServer } from '../services/host/server.mjs';

test('actual AxisApi Dart history reads real isolated Node SQLite state without mutations',{timeout:30000},async t=>{
  const dir=mkdtempSync(join(tmpdir(),'axis-history-dart-')),secret=randomBytes(32).toString('base64url'),tokenFile=join(dir,'token');
  writeFileSync(tokenFile,secret,{mode:0o600});
  const store=new AxisStore(join(dir,'test.sqlite'),secret);
  const actor=store.auth(secret),s=store.snapshot(actor).workbench.selectedSessionId;
  const project=store.workbench.createProject(actor,{requestId:randomUUID(),name:'synthetic B'}).projectId;
  const b=store.workbench.createSession(actor,project,{requestId:randomUUID(),title:'another fixture'}).sessionId;
  for(let i=0;i<56;i++){
    if(i%3===0)store.workbench.send(actor,b,{requestId:randomUUID(),body:'synthetic other session'});
    store.workbench.send(actor,s,{requestId:randomUUID(),body:'synthetic history '+i});
  }
  // Ensure the fixture's selected session is deterministic without using clock ties.
  store.db.prepare('UPDATE workspace_sessions SET updated_at=updated_at+10000 WHERE session_id=?').run(s);
  const server=createServer(store); server.listen(0,'127.0.0.1');await once(server,'listening');
  t.after(async()=>{await new Promise(resolve=>server.close(resolve));store.close();rmSync(dir,{recursive:true,force:true});});
  const child=spawn(process.env.DART_BIN||'dart',[resolve('apps/axis_client/test_support/history_smoke.dart'),'http://127.0.0.1:'+server.address().port,tokenFile],{stdio:['ignore','pipe','pipe']});
  let out='',err='';child.stdout.on('data',x=>out+=x);child.stderr.on('data',x=>err+=x);
  const [code]=await once(child,'close');
  assert.equal(code,0,err);assert.match(out,/PASS \(113 ordered, exact session, no journal mutation\)/);console.log(out.trim());
});
