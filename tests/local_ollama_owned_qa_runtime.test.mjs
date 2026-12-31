import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import path from 'node:path';
import os from 'node:os';
import {openOwnedLocalQaRuntime,isOwnedLocalQaRuntime} from '../services/host/local_ollama_owned_qa_runtime.mjs';

test('untrusted forged objects never become QA runtime capabilities',()=>{
  for (const x of [null,undefined,1,'trusted-local-qa-preview',Object.freeze({mode:'trusted-local-qa-preview',localOnlyFlagObserved:true,ownedLoopbackObserved:true,importedBlobVerified:true,prepare(){},runOnce(){},inspect(){}})]) {
    assert.equal(isOwnedLocalQaRuntime(x),false);
  }
});

test('requires explicit absolute GGUF path; no endpoint or approval flag bypass',async()=>{
  for (const options of [{},{modelFile:'relative.gguf'},{endpoint:'http://127.0.0.1:11434',approved:true},{modelFile:17}]) {
    await assert.rejects(openOwnedLocalQaRuntime(options),/explicit absolute local GGUF required|Mac QA only/);
  }
});

test('rejects wrong size, missing path and symlink before executable launch', {skip:process.platform!=='darwin'},async()=>{
  const tmp=await fs.mkdtemp(path.join(os.tmpdir(),'axis-runtime-test-'));
  try {
    const tiny=path.join(tmp,'small.gguf');const link=path.join(tmp,'link.gguf');
    await fs.writeFile(tiny,'invalid',{mode:0o600});await fs.symlink(tiny,link);
    await assert.rejects(openOwnedLocalQaRuntime({modelFile:tiny}),/unexpected model identity/);
    await assert.rejects(openOwnedLocalQaRuntime({modelFile:link}),/ELOOP/);
    await assert.rejects(openOwnedLocalQaRuntime({modelFile:path.join(tmp,'absent.gguf')}),/ENOENT/);
    assert.equal(await fs.readFile(tiny,'utf8'),'invalid');
  } finally { await fs.rm(tmp,{recursive:true,force:true}); }
});

import {strictOwnedQaJSON,ownedQaHeadersOK,ownedQaChatEnvelope,validOwnedQaText} from '../services/host/local_ollama_owned_qa_protocol.mjs';

test('strict decoded JSON rejects duplicate escaped keys, Unicode corruption, garbage and bounds',()=>{
  assert.deepEqual(strictOwnedQaJSON(Buffer.from('{"model":"qwen","nested":[1,true,null]}')),{model:'qwen',nested:[1,true,null]});
  for(const raw of ['{"m":1,"\\u006d":2}','{"a":{"x":1,"x":2}}','{"a":"\\ud800"}','{"a":1}{}','{"a":01}','[1,]'])assert.throws(()=>strictOwnedQaJSON(Buffer.from(raw)));
  assert.throws(()=>strictOwnedQaJSON(Buffer.from([0x22,0xff,0x22])));
  assert.throws(()=>strictOwnedQaJSON(Buffer.from([0xef,0xbb,0xbf,0x7b,0x7d])));
  assert.throws(()=>strictOwnedQaJSON(Buffer.from('[[[1]]]'),{maxDepth:2}));
  assert.throws(()=>strictOwnedQaJSON(Buffer.from('[1,2,3]'),{maxNodes:3}));
});
test('response framing allows bounded JSON length or chunked, rejects ambiguities',()=>{
  const head=(extra=[],statusCode=200)=>{
    const rawHeaders=['Content-Type','application/json',...extra],headers={};
    for(let i=0;i<rawHeaders.length;i+=2)headers[rawHeaders[i].toLowerCase()]=rawHeaders[i+1];
    return {statusCode,rawHeaders,headers};
  };
  assert.equal(ownedQaHeadersOK(head(['Content-Length','17']),100),true);
  assert.equal(ownedQaHeadersOK(head(['Transfer-Encoding','chunked']),100),true);
  for(const raw of [[],['Content-Length','101'],['Content-Length','01'],['Content-Length','1','Transfer-Encoding','chunked'],
    ['Content-Length','5','Content-Length','6'],['Content-Type','text/plain','Content-Length','5'],
    ['Content-Length','5','Content-Encoding','gzip'],['Transfer-Encoding','chunked','Trailer','X-Foo']])assert.equal(ownedQaHeadersOK(head(raw),100),false);
  assert.equal(ownedQaHeadersOK(head(['Content-Length','5'],302),100),false);
});
test('actual v0.40.26 chat envelope allows explicit metrics, rejects extras/cloud/thinking/oversize',()=>{
  const model='axis-qa-qwen:0.5b';
  const valid={model,created_at:'2026-12-31T10:12:13.123456789Z',message:{role:'assistant',content:'Git 是版本管理工具。'},
    done:true,done_reason:'stop',eval_count:73,total_duration:100000,prompt_eval_count:100,prompt_eval_cached_count:8};
  assert.deepEqual(ownedQaChatEnvelope(valid,model),{reply:'Git 是版本管理工具。',generatedTokens:73,doneReason:'stop'});
  for(const altered of [{...valid,remote_host:'host'},{...valid,unexpected:1},{...valid,message:{...valid.message,thinking:''}},
    {...valid,message:{...valid.message,tool_calls:[]}},{...valid,eval_count:129},{...valid,prompt_eval_cached_count:101},
    {...valid,eval_duration:-1},{...valid,created_at:'yesterday'},{...valid,message:{...valid.message,content:'我'.repeat(2001)}}])assert.throws(()=>ownedQaChatEnvelope(altered,model));
  assert.equal(validOwnedQaText('a\u202e',8192,2000),false);
  assert.equal(validOwnedQaText('a\ud800',8192,2000),false);
  assert.equal(validOwnedQaText('我'.repeat(2000),8192,2000),true);
});
