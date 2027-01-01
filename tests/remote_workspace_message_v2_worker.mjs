// Private disposable DB child for real multi-process contention/crash tests.
import { readFileSync } from 'node:fs';
import { AxisStore } from '../services/host/store.mjs';
import { createRemoteWorkspaceMessageV2 } from '../services/host/remote_workspace_message_v2.mjs';
const f=JSON.parse(readFileSync(process.argv[2],'utf8')),scope=Object.freeze(f.scope);
let armed=false,observations=0;
const store=new AxisStore(f.path,f.admin,{allowRemoteCredentialRenewalFixture:true,clock:()=>{
  // No production hook: the existing injected clock calls once per fence.
  // Terminate after the first durable burn, before the second transaction can
  // write any business records. SQLite rolls back that transaction on exit.
  if(armed&&++observations===2&&f.mode==='crash')process.exit(77);
  return f.at;
}});
try{
  const lane=createRemoteWorkspaceMessageV2({store,scope,getScope:()=>scope});
  armed=true;
  const result=lane.dispatch({method:'POST',path:'/api/remote/workspace-message-v2',scope,
    journalId:scope.journalId,bearer:f.token,body:f.intent});
  process.stdout.write(JSON.stringify({state:result.state}));lane.close();
}catch(e){
  process.stdout.write(JSON.stringify({state:e.code==='workspace_message_denied'?'denied':'unavailable'}));
}finally{store.close();}
