// Trusted disposable fixture only; no real runtime, accounts, secrets or API.
// stdin is the explicit test approval channel; stdout is ephemeral metadata.
import {once} from 'node:events';
import {createInterface} from 'node:readline';
import {mkdtempSync,readFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {randomBytes,randomUUID} from 'node:crypto';
import {start} from '../services/host/server.mjs';
import {createDisposableProviderAccountController} from '../services/host/provider_account_controller_fixture.mjs';
const enabled=process.argv[2]==='enabled';
const runtimeDir=mkdtempSync(join(tmpdir(),'axis-provider-account-http-fixture-'));
let permit=null,nativeCalls=0,balanceCalls=0;
const controller=enabled?createDisposableProviderAccountController({fixtureOnly:true,runtimeDir,
 approved:b=>permit===JSON.stringify(b),
 completeNativeBinding:async expected=>{nativeCalls++;return {...expected,credentialRef:'nativecred-'+randomUUID()};},
 onBalanceRead:async()=>{balanceCalls++;}
}):null;
const host=start({runtimeDir,port:0,providerAccountController:controller});
await once(host.server,'axis-ready');
const token=readFileSync(join(runtimeDir,'admin-token'),'utf8').trim(),port=host.server.address().port;
const base='http://127.0.0.1:'+port;
const identity=await(await fetch(base+'/api/host/identity?challenge='+randomBytes(32).toString('hex'))).json();
const scope={runtimeId:identity.runtimeId,instanceId:identity.instanceId,port,journalId:identity.journalId};
console.log(JSON.stringify({type:'ready',token,scope}));
const rl=createInterface({input:process.stdin});let closing=false;
async function close(){
 if(closing)return;closing=true;rl.close();const done=once(host.server,'axis-closed');host.server.close();await done;
 rmSync(runtimeDir,{recursive:true,force:true});process.stdin.destroy();process.exitCode=0;
}
rl.on('line',line=>{
 if(line==='stop'){void close();return;}
 if(line==='counts'){console.log(JSON.stringify({type:'counts',nativeCalls,balanceCalls}));return;}
 try{
   const value=JSON.parse(line);
   if(value.type!=='approve'||JSON.stringify(value.scope)!==JSON.stringify(scope)||typeof value.action!=='string'||typeof value.params!=='object')throw Error();
   permit=JSON.stringify({scope:value.scope,action:value.action,params:value.params});
   console.log(JSON.stringify({type:'approved'}));
 }catch{console.log(JSON.stringify({type:'rejected'}));}
});
rl.on('close',()=>void close());process.once('SIGTERM',()=>void close());
