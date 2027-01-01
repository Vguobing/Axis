// Disposable ordinary-runtime child, not part of application/CLI.
import fs from 'node:fs';
import {spawnSync} from 'node:child_process';
import {join} from 'node:path';
import {acquireRuntimeLock} from '../services/host/lifecycle.mjs';
import {resumeWorkspaceMigrationV11SourceTest} from '../services/host/remote_workspace_migration_v11.mjs';
const f=JSON.parse(fs.readFileSync(process.argv[2],'utf8'));
let harness,store;
try{
  harness=resumeWorkspaceMigrationV11SourceTest({descriptor:f.descriptor,ownerBearer:f.admin,
    mode:f.mode==='verify'?'verify':'source',clock:()=>f.clock});
  if(['apply-crash','close-fail'].includes(f.mode)){
    store=harness.store;
    const plan=harness.prepare();
    const confirmation={confirm:true,...Object.fromEntries(['migrationId','sourceVersion','targetVersion','runtimeId','journalId','sourceSchemaDigest','sourceDataDigest','backupSha256'].map(k=>[k,plan[k]]))};
    const exec=store.db.exec.bind(store.db);
    store.db.exec=sql=>{
      const result=exec(sql);
      if(sql==='COMMIT'&&store.db.prepare('PRAGMA user_version').get().user_version===11){
        // Actual SQLite COMMIT returned; process dies before the migration
        // function can retire the ordinary source store or report success.
        fs.writeSync(1,JSON.stringify(plan));process.exit(77);
      }
      return result;
    };
    if(f.mode==='close-fail'){
      // Do not use the COMMIT-exit simulation; force the actual old store
      // close to fail after commit, and verify the controlled facade will
      // not continue or release its OS lock. The supervisor exits below.
      store.db.exec=exec;
      store.close=()=>{throw Error('injected close failure');};
      try{harness.apply(plan,confirmation);throw Error('expected close failure');}catch(error){
        let lockStillHeld=false,facadeDenied=false,closeDenied=false,otherProcessDenied=false;
        try{const other=acquireRuntimeLock(harness.root,{existingOnly:true});other.release();}catch(e){lockStillHeld=e.code==='RUNTIME_IN_USE';}
        const deniedInput=join(harness.outer,'poison-independent-verify.json');
        fs.writeFileSync(deniedInput,JSON.stringify({...f,mode:'verify'}),{flag:'wx',mode:0o600});
        const other=spawnSync(process.execPath,[process.argv[1],deniedInput],{encoding:'utf8',timeout:5000});
        try{otherProcessDenied=other.status===1&&JSON.parse(other.stdout).error==='workspace_v11_migration_unavailable';}catch{}
        facadeDenied=[()=>harness.prepare(),()=>harness.apply(plan,confirmation),()=>harness.verify(),()=>harness.store]
          .every(fn=>{try{fn();return false;}catch(e){return e.code==='workspace_v11_source_test_scope_denied';}});
        try{harness.close();}catch(e){closeDenied=e.code==='workspace_v11_source_retired_requires_process_exit';}
        fs.writeSync(1,JSON.stringify({error:error.code,lockStillHeld,otherProcessDenied,facadeDenied,closeDenied}));
        process.exit(78);
      }
    }
    harness.apply(plan,confirmation);
    throw Error('expected process death was not triggered');
  }
  const result=harness.verify();
  fs.writeSync(1,JSON.stringify(result));
}catch(e){fs.writeSync(1,JSON.stringify({error:e.code??'unavailable'}));process.exitCode=1;}
finally{harness?.close();}
