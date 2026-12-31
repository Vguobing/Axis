import test from 'node:test';
import assert from 'node:assert/strict';
import {createGitStatusReadonlyCandidate,parseSyntheticGitStatusCountsForTest} from '../services/host/git_status_readonly_candidate.mjs';
const real={skip:process.env.AXIS_RUN_REAL_GIT_FIXTURE!=='1'?'local fixed Apple Git identity fixture requires explicit opt-in':false};
const start=()=>createGitStatusReadonlyCandidate({fixtureOnly:true,profile:'fixture-loopback-git-status-v1'});
test('default-off and no caller-supplied repo, binary, argv or env',async()=>{
  for(const options of [{},{fixtureOnly:true,profile:'production'},{fixtureOnly:true,profile:'fixture-loopback-git-status-v1',cwd:'/invalid'},
    {fixtureOnly:true,profile:'fixture-loopback-git-status-v1',argv:['status']},{fixtureOnly:true,profile:'fixture-loopback-git-status-v1',path:'/invalid'}]){
    await assert.rejects(createGitStatusReadonlyCandidate(options),/git_status_candidate_denied/);
  }
});
test('pure fixture porcelain parser rejects raw output, path and extra data',()=>{
  const good=' M tracked.txt\0A  staged.txt\0?? untracked.txt\0';
  assert.deepEqual(parseSyntheticGitStatusCountsForTest(Buffer.from(good)),{staged:1,modified:1,untracked:1});
  for(const bad of [good+'?? extra.txt\0',good.replace('tracked.txt','../outside'),good.replace('staged.txt','staged.txt\nrun'),good.slice(0,-1),'R  tracked.txt\0other.txt\0',Buffer.alloc(17000),Buffer.from([255,0])]){
    assert.throws(()=>parseSyntheticGitStatusCountsForTest(Buffer.isBuffer(bad)?bad:Buffer.from(bad)),/git_status_candidate_denied/);
  }
});
test('Apple signed real Git status, fixed toy counts only, one shot and unchanged entire private fixture',real,async()=>{
  const f=await start();try{
    await assert.rejects(f.execute({...f.grant,sessionId:'other'}),/git_status_candidate_denied/);
    await assert.rejects(f.execute({...f.grant}),/git_status_candidate_denied/);
    assert.equal(f.status().executions,0);
    assert.deepEqual(await f.execute(f.grant),{authority:'synthetic_project_real_git_status_candidate',tool:'apple-xcode-git',action:'status-counts',
      staged:1,modified:1,untracked:1,readOnlyFixture:true});
    assert.equal(f.status().executions,1);
    await assert.rejects(f.execute(f.grant),/git_status_candidate_denied/);
  }finally{await f.close();}
});
test('tampered config, symlink, hardlink, alternate and fixture content fail before launching status',real,async()=>{
  for(const kind of ['config','symlink','hardlink','alternate','file','submodule']){
    const f=await start();try{f.tamperForTest(kind);await assert.rejects(f.execute(f.grant),/git_status_candidate_denied/);assert.equal(f.status().executions,0);}
    finally{await f.close();}
  }
});
test('expiry, owner revocation before/while active and no result/replay',real,async()=>{
  const expired=await start();try{await new Promise(r=>setTimeout(r,1850));await assert.rejects(expired.execute(expired.grant),/git_status_candidate_denied/);assert.equal(expired.status().executions,0);}finally{await expired.close();}
  const f=await start();try{f.revoke();await assert.rejects(f.execute(f.grant),/git_status_candidate_denied/);assert.equal(f.status().executions,0);}finally{await f.close();}
  const active=await start();try{const p=active.execute(active.grant);active.revoke();await assert.rejects(p,/git_status_candidate_denied/);assert.equal(active.status().executions,1);await assert.rejects(active.execute(active.grant),/git_status_candidate_denied/);}finally{await active.close();}
});
