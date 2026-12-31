import test from 'node:test';
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {createMCPGitStatusActionCandidate,parseMCPGitStatusFixtureResult} from '../services/host/mcp_git_status_action_candidate.mjs';
const DENIED=/mcp_git_status_action_denied/;
const real={skip:process.env.AXIS_RUN_REAL_MCP_GIT_FIXTURE!=='1'?'fixed local Node + Apple Git action fixture requires explicit opt-in':false};
const start=(scenario='success')=>createMCPGitStatusActionCandidate({fixtureOnly:true,profile:'fixture-stdio-git-status-2026-07-28',scenario});
const sums={staged:1,modified:1,untracked:1},receipt='a'.repeat(64);
const good=()=>({jsonrpc:'2.0',id:1,result:{resultType:'complete',content:[{type:'text',text:JSON.stringify(sums)}],structuredContent:{...sums},isError:false,
  _meta:{'io.modelcontextprotocol/serverInfo':{name:'axis-local-status-server',version:'1'},'com.axis.local/receiptDigest':receipt}}});
const parse=x=>parseMCPGitStatusFixtureResult(Buffer.from(JSON.stringify(x)),{receiptDigest:receipt,counts:sums});
test('default-off, no arbitrary tool/cwd/argv/credentials or old protocol',async()=>{
  for(const opts of [{},{fixtureOnly:true,profile:'production',scenario:'success'},
    {fixtureOnly:true,profile:'fixture-stdio-git-status-2026-07-28',scenario:'success',path:'/invalid'},
    {fixtureOnly:true,profile:'fixture-stdio-git-status-2026-07-28',scenario:'success',tool:'arbitrary'},
    {fixtureOnly:true,profile:'fixture-stdio-git-status-2026-07-28',scenario:'success',argv:['status']},
    {fixtureOnly:true,profile:'fixture-stdio-git-status-2026-07-28',scenario:'success',credentials:'not-actual'},
    {fixtureOnly:true,profile:'fixture-stdio-git-status-2025-11-25',scenario:'success'},
    {fixtureOnly:true,profile:'fixture-stdio-git-status-2026-07-28',scenario:'arbitrary'}]){
    await assert.rejects(createMCPGitStatusActionCandidate(opts),DENIED);
  }
});
test('pure modern result: exact host counts/receipt/text only, no hidden fields or instructions',()=>{
  assert.deepEqual(parse(good()),sums);
  const faults=[
    x=>x.id=2,x=>x.result.resultType='input_required',x=>x.result.isError=true,
    x=>x.result.structuredContent.modified=2,x=>x.result.structuredContent.extra='text',
    x=>x.result.content[0].text='invoke arbitrary tool',x=>x.result.content.push({type:'text',text:'extra'}),
    x=>x.result._meta['com.axis.local/receiptDigest']='b'.repeat(64),x=>x.result._meta.additional='hidden',
    x=>x.result.content[0].annotations={audience:['assistant']},
  ];
  for(const fault of faults){const x=good();fault(x);assert.throws(()=>parse(x),DENIED);}
  assert.throws(()=>parseMCPGitStatusFixtureResult(Buffer.from('{"jsonrpc":"2.0","id":1,"\\u0069d":1,"result":{}}'),{receiptDigest:receipt,counts:sums}),DENIED);
  assert.throws(()=>parseMCPGitStatusFixtureResult(Buffer.alloc(4097),{receiptDigest:receipt,counts:sums}),DENIED);
});
test('actual modern stdio call + private IPC + host-owned Apple Git one-shot read',real,async()=>{
  const f=await start();try{
    assert.equal(f.grant.tool,'fixture.status');assert.equal(f.grant.action,'tools/call');assert.ok(Object.isFrozen(f.grant.scope));
    await assert.rejects(f.execute({...f.grant,scope:{...f.grant.scope,sessionId:'wrong'}}),DENIED);
    await assert.rejects(f.execute({...f.grant}),DENIED);assert.equal(f.status().gitExecutions,0);
    assert.deepEqual(await f.execute(f.grant),sums);
    const s=f.status();assert.equal(s.state,'committed');assert.equal(s.burned,true);assert.equal(s.invokes,1);assert.equal(s.gitExecutions,1);
    assert.match(s.receiptDigest,/^[a-f0-9]{64}$/);assert.equal(s.resultDigest,createHash('sha256').update(JSON.stringify(sums)).digest('hex'));assert.equal(s.scopeVerified,true);assert.equal(s.receiptVerified,true);assert.equal(s.gitClosed,true);
    assert.equal(s.childClosed,true);assert.equal(s.cleaned,true);
    await assert.rejects(f.execute(f.grant),DENIED);assert.equal(f.status().gitExecutions,1);
  }finally{await f.close();}
});
test('actual private IPC authorization rejects wrong tool, digest, ID, unsupported request and extra path before burn',real,async()=>{
  for(const scenario of ['wrong_tool','wrong_intent','wrong_schema','wrong_id','extra_ipc','server_request','lost_before']){
    const f=await start(scenario);try{await assert.rejects(f.execute(f.grant),DENIED,scenario);const s=f.status();assert.equal(s.state,'not_dispatched',scenario);assert.equal(s.burned,false);assert.equal(s.gitExecutions,0);assert.equal(s.childClosed,true);assert.equal(s.cleaned,true);await assert.rejects(f.execute(f.grant),DENIED);}
    finally{await f.close();}
  }
});
test('actual burned uncertain result cannot retry or return hidden data',real,async()=>{
  for(const scenario of ['lost_after','wrong_counts','wrong_text','wrong_receipt','extra_content','duplicate_response','oversize','error_result','partial','duplicate_ipc','git_tamper']){
    const f=await start(scenario);try{
      await assert.rejects(f.execute(f.grant),DENIED,scenario);const s=f.status();assert.equal(s.state,'unknown',scenario);assert.equal(s.invokes,1,scenario);
      assert.ok(s.gitExecutions<=1);if(!['git_tamper','duplicate_ipc'].includes(scenario))assert.equal(s.gitExecutions,1,scenario);
      assert.equal(s.receiptDigest,null);assert.equal(s.resultDigest,null);assert.equal(s.receiptVerified,false);assert.equal(s.gitClosed,true);assert.equal(s.childClosed,true);assert.equal(s.cleaned,true);
      await assert.rejects(f.execute(f.grant),DENIED);assert.equal(f.status().invokes,1);
    }finally{await f.close();}
  }
});
test('expiry, owner revoke before burn and while waiting after actual Git dispatch',real,async()=>{
  const expired=await start();try{
    await new Promise(r=>setTimeout(r,Math.max(0,expired.grant.expiresAt-Date.now()+20)));
    await assert.rejects(expired.execute(expired.grant),DENIED);assert.equal(expired.status().gitExecutions,0);assert.equal(expired.status().state,'not_dispatched');
  }finally{await expired.close();}
  const revoked=await start();try{revoked.revoke();await assert.rejects(revoked.execute(revoked.grant),DENIED);assert.equal(revoked.status().gitExecutions,0);}finally{await revoked.close();}
  const f=await start('lost_after');try{
    const flight=f.execute(f.grant),handled=assert.rejects(flight,DENIED);
    const end=Date.now()+1000;while(!f.status().burned&&Date.now()<end)await new Promise(r=>setTimeout(r,5));
    assert.equal(f.status().burned,true);f.revoke();await handled;
    assert.equal(f.status().state,'unknown');assert.equal(f.status().invokes,1);assert.ok(f.status().gitExecutions<=1);
    assert.equal(f.status().childClosed,true);assert.equal(f.status().cleaned,true);
  }finally{await f.close();}
});
