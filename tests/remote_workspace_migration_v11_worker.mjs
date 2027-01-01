// Disposable ordinary-runtime child, not part of application/CLI.
import fs from 'node:fs';
import {join} from 'node:path';
import {AxisStore} from '../services/host/store.mjs';
import {acquireRuntimeLock} from '../services/host/lifecycle.mjs';
import {prepareWorkspaceMigrationV11,applyWorkspaceMigrationV11,verifyMigratedWorkspaceV11} from '../services/host/remote_workspace_migration_v11.mjs';
const f=JSON.parse(fs.readFileSync(process.argv[2],'utf8')),lock=acquireRuntimeLock(f.root,{existingOnly:true});
let store;
try{
  if(f.mode==='apply-crash'){
    store=new AxisStore(join(f.root,'axis.sqlite'),f.admin,{clock:()=>f.clock});
    const plan=prepareWorkspaceMigrationV11({store,runtimeDir:f.root,lock,ownerBearer:f.admin,confirm:true});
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
    applyWorkspaceMigrationV11({plan,ownerBearer:f.admin,confirmation});
    throw Error('expected process death was not triggered');
  }
  const result=verifyMigratedWorkspaceV11({runtimeDir:f.root,lock,ownerBearer:f.admin,expectedJournalId:f.journal});
  fs.writeSync(1,JSON.stringify(result));
}catch(e){fs.writeSync(1,JSON.stringify({error:e.code??'unavailable'}));process.exitCode=1;}
finally{if(store?.db.isOpen)store.close();lock.release();}
