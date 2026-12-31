// Synthetic-only cross-process owner. IPC carries fixture data only; no real
// runtime, network, token stdout, installed DB, or user application.
import {createHash} from 'node:crypto';
import {createSyntheticWorkbenchLocalCandidateJournalForTest,reopenSyntheticWorkbenchLocalCandidateJournalForTest} from '../../services/host/workbench_local_candidate_journal.mjs';
let j;
const proof=()=>({profile:j.profile,scope:j.scope,runtimeId:j.runtimeId,tokenDigest:createHash('sha256').update(j.token).digest('hex'),databasePath:j.databasePath});
process.on('message',async({serial,cmd,args={}})=>{
  try{
    let data;
    switch(cmd){
      case 'create':j=createSyntheticWorkbenchLocalCandidateJournalForTest();data=proof();break;
      case 'reopen':j=reopenSyntheticWorkbenchLocalCandidateJournalForTest({profile:args.profile});data=proof();break;
      case 'begin':{const plan=j.prepare(j.scope,{requestId:args.key,body:args.body});data=j.begin(j.scope,plan);break;}
      case 'finish':data=j.finish(j.scope,{requestId:args.key,inputDigest:args.digest,reply:args.reply,generatedTokens:1,doneReason:'stop'});break;
      case 'snapshot':data=j.snapshot(j.scope);break;
      case 'close':await j.close();data=true;break;
      case 'cleanup':await j.cleanup();data=true;break;
      default:throw Error('unknown command');
    }
    process.send({serial,ok:true,data});
  }catch(e){process.send({serial,ok:false,code:e?.code??null,message:String(e.message)});}
});
