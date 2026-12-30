// Trusted disposable test child, never CLI/production. First private stdin
// frame carries exact boot mode/root and in-memory witness from test parent.
import {createInterface} from 'node:readline';
import {once} from 'node:events';
import {readFileSync} from 'node:fs';
import {join} from 'node:path';
import {randomUUID} from 'node:crypto';
import {startProviderAccountRecoveryFixture} from '../services/host/server.mjs';
import {createDisposableProviderRecoveryController} from '../services/host/provider_account_recovery_fixture.mjs';
import {createNativeBindingIPCFixture} from '../services/host/provider_native_binding_ipc_fixture.mjs';
const rl=createInterface({input:process.stdin}),lines=rl[Symbol.asyncIterator]();
const out=v=>console.log(JSON.stringify(v));
let host,permit=null,pause=null,nativeCalls=0,closing=false,ipc=null;
function barrier(type,v){
 if(pause!==type)return;
 out({type,operation:v.operation??'binding_complete',intentId:v.binding?.intentId??null});
 return new Promise(()=>{}); // test parent intentionally kills this exact child
}
try{
 const first=await lines.next();if(first.done)throw Error();
 const cfg=JSON.parse(first.value);
 if(cfg.signed){const {helperPath,sha256}=cfg.signed;
   ipc=createNativeBindingIPCFixture({fixtureOnly:true,helperPath,sha256,onVerifiedReply:v=>barrier('native_reply',v)});
 }
 host=await startProviderAccountRecoveryFixture({fixtureOnly:true,root:cfg.root,mode:cfg.mode,witness:cfg.witness,
  controllerFactory:args=>createDisposableProviderRecoveryController({fixtureOnly:true,...args,
    approved:v=>JSON.stringify(v)===permit,
    completeNativeBinding:async(...args)=>{nativeCalls++;if(ipc)return ipc.completeNativeBinding(...args);
      const expected=args[0];return {...expected,credentialRef:'nativecred-'+randomUUID()};},
    onClaim:v=>barrier('claim',v),onCommitted:v=>barrier('committed',v),
    closeNative:()=>ipc?.close()})});
 await once(host.server,'axis-ready');
 const token=readFileSync(join(cfg.root,'host','admin-token'),'utf8').trim(),port=host.server.address().port;
 out({type:'ready',token,port,witness:host.witness});
 for(;;){
   const line=await lines.next();if(line.done||line.value==='stop')break;
   if(line.value==='counts'){out({type:'counts',nativeCalls,launches:ipc?.fixtureLaunchCount??0});continue;}
   const x=JSON.parse(line.value);
   if(x.type==='approve'){permit=JSON.stringify({scope:x.scope,action:x.action,params:x.params});pause=x.pause??null;out({type:'approved'});}
   else out({type:'rejected'});
 }
 closing=true;const done=once(host.server,'axis-closed');host.server.close();await done;rl.close();process.stdin.destroy();
}catch{
 if(host&&!closing){try{host.server.close();}catch{}}
 out({type:'denied'});rl.close();process.stdin.destroy();process.exitCode=1;
}
