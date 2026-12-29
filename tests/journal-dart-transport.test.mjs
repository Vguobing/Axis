import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync,rmSync,writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { start } from '../services/host/server.mjs';

test('actual Dart pinned journal rejects same-token replacement before bearer and fresh scope differs',async t=>{
  const dirs=[mkdtempSync(join(tmpdir(),'axis-journal-dart-a-')),mkdtempSync(join(tmpdir(),'axis-journal-dart-b-'))];
  const token=randomBytes(32).toString('base64url');
  for(const dir of dirs)writeFileSync(join(dir,'admin-token'),token+'\n',{flag:'wx',mode:0o600});
  const initial=start({runtimeDir:dirs[0],port:0});await once(initial.server,'axis-ready');
  const port=initial.server.address().port;
  let replacement,authorized=0,child,switched=false,output='';
  t.after(async()=>{if(child?.exitCode===null)child.kill('SIGTERM'); for(const host of [initial,replacement])if(host?.server.listening)await new Promise(r=>host.server.close(r));for(const dir of dirs)rmSync(dir,{recursive:true,force:true});});
  child=spawn(process.env.DART_BIN??'dart',['run','test_support/journal_scope_smoke.dart'],{
    cwd:fileURLToPath(new URL('../apps/axis_client/',import.meta.url)),
    env:{...process.env,AXIS_QA_LOCAL_TOKEN:token,AXIS_QA_REAL_HOST:'http://127.0.0.1:'+port},stdio:['pipe','pipe','pipe']
  });
  const swap=new Promise((resolve,reject)=>{
    child.stdout.on('data',async b=>{output+=b;if(!switched&&output.includes('QA_READY_TO_REPLACE_JOURNAL')){
      switched=true;try{
        await new Promise(r=>initial.server.close(r));replacement=start({runtimeDir:dirs[1],port});
        replacement.server.prependListener('request',req=>{if(req.headers.authorization)authorized++;});
        await once(replacement.server,'axis-ready');child.stdin.end('continue\n');resolve();
      }catch(e){child.kill('SIGTERM');reject(e);}
    }});
    child.once('exit',()=>{if(!switched)reject(Error('Dart stopped before replacement'));});
  });
  child.stderr.on('data',b=>output+=b);const closed=once(child,'close');await swap;
  const [code]=await closed;assert.equal(code,0,output);assert.match(output,/Pinned journal mismatch rejected before bearer/);
  assert.equal(authorized,1,'only fresh scope may transmit bearer to replacement');
});
