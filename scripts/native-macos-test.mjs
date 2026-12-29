import { mkdtempSync,rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join,dirname,resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { spawn } from 'node:child_process';
import assert from 'node:assert/strict';
import { AxisStore } from '../services/host/store.mjs';
import { createServer } from '../services/host/server.mjs';
const root=resolve(dirname(fileURLToPath(import.meta.url)),'..');
const dir=mkdtempSync(join(tmpdir(),'axis-native-test-'));
const token=randomBytes(32).toString('base64url'),store=new AxisStore(join(dir,'temp.sqlite'),token);
const server=createServer(store);
const admin=store.auth(token);
const [a,b]=store.createDemo(admin).actions;
const {code}=store.pairCode(admin);
try{
  server.listen(0,'127.0.0.1');await once(server,'listening');
  // The one-time invite is for this temporary test database only, not a user credential.
  const child=spawn(process.env.FLUTTER_BIN||'flutter',[
    '--no-version-check','test','integration_test/macos_approval_test.dart','-d','macos','--no-pub','--reporter','expanded',
    '--dart-define=AXIS_TEST_URL=http://127.0.0.1:'+server.address().port,'--dart-define=AXIS_TEST_PAIR='+code
  ],{cwd:join(root,'apps/axis_client'),env:{...process.env,CI:'true',FLUTTER_SUPPRESS_ANALYTICS:'true'},stdio:'inherit'});
  const [exit]=await once(child,'close');
  if(exit!==0)throw Error('Native integration test exit '+exit);
  const data=store.snapshot(admin),aa=data.actions.find(x=>x.id===a.id),bb=data.actions.find(x=>x.id===b.id);
  assert.deepEqual([aa.status,aa.effectCount,bb.status,bb.effectCount],['rejected',0,'succeeded',1]);
  console.log('Native macOS UI -> real Node host journal: A=0, B=1 PASS');
}finally{
  await new Promise(resolve=>server.close(resolve));store.close();rmSync(dir,{recursive:true,force:true});
}
