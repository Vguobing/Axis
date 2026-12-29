import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync,rmSync,readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { once } from 'node:events';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import http from 'node:http';
import { start } from '../services/host/server.mjs';

test('actual Dart admin checks instance proof, rejects spoof before sending bearer',async t=>{
  const dir=mkdtempSync(join(tmpdir(),'axis-dart-proof-'));
  const real=start({runtimeDir:dir,port:0});
  await once(real.server,'axis-ready');
  const token=readFileSync(join(dir,'admin-token'),'utf8').trim(), realPort=real.server.address().port;
  let bearerSeen=false,requests=0;
  const fake=http.createServer((req,res)=>{
    bearerSeen ||= Boolean(req.headers.authorization);requests++;
    res.writeHead(200,{'content-type':'application/json'});
    if(req.url==='/api/health')res.end(JSON.stringify({ok:true,protocol:1,mode:'local-demo-marker',capabilities:['host-proof-v1']}));
    else {
      const nonce=new URL(req.url,'http://127.0.0.1').searchParams.get('challenge');
      res.end(JSON.stringify({runtimeId:'0'.repeat(64),instanceId:'1'.repeat(64),nonce,port:fake.address().port,proof:'2'.repeat(64)}));
    }
  });
  fake.listen(0,'127.0.0.1');await once(fake,'listening');
  let rebound=null;
  t.after(async()=>{for(const server of [real.server,fake,rebound])if(server?.listening)await new Promise(r=>server.close(r));rmSync(dir,{recursive:true,force:true});});
  const child=spawn(process.env.DART_BIN??'dart',['run','test_support/managed_host_smoke.dart'],{
    cwd:fileURLToPath(new URL('../apps/axis_client/',import.meta.url)),
    env:{...process.env,AXIS_QA_LOCAL_TOKEN:token,AXIS_QA_REAL_HOST:'http://127.0.0.1:'+real.server.address().port,AXIS_QA_FAKE_HOST:'http://127.0.0.1:'+fake.address().port,AXIS_QA_REBIND:'yes'},
    stdio:['pipe','pipe','pipe']
  });
  let output='', switched=false;
  const pending=new Promise((resolve,reject)=>{
    child.stdout.on('data',async b=>{
      output+=b;
      if(!switched&&output.includes('QA_READY_FOR_REBIND')){
        switched=true;
        try{
          await new Promise(r=>real.server.close(r));
          // Rebind the exact verified port with an unrelated service.
          rebound=http.createServer((req,res)=>{
            bearerSeen ||= Boolean(req.headers.authorization);
            const nonce=new URL(req.url,'http://127.0.0.1').searchParams.get('challenge');
            res.writeHead(200,{'content-type':'application/json'});
            res.end(JSON.stringify({runtimeId:'0'.repeat(64),instanceId:'1'.repeat(64),port:realPort,nonce,proof:'2'.repeat(64)}));
          });
          rebound.listen(realPort,'127.0.0.1');await once(rebound,'listening');
          child.stdin.end('continue\n');resolve();
        }catch(e){child.kill('SIGTERM');reject(e);}
      }
    });
    child.once('exit',()=>{if(!switched)reject(Error('Dart exited before rebound test'));});
  });
  child.stderr.on('data',b=>output+=b);
  const closed=once(child,'close');await pending;
  const [code]=await closed;
  assert.equal(code,0,output);assert.match(output,/valid host sync and fake host rejected/);assert.match(output,/replacement listener rejected before bearer/);
  assert.match(output,/receipt recovery: exact binding, missing, conflict, approval effect count verified/);
  assert.equal(requests,2);assert.equal(bearerSeen,false);
});
