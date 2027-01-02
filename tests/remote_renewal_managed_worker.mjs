// Test worker only. The trusted fixture owner transmits the opaque resume
// descriptor through its inherited private IPC channel, never argv/env/logs.
import {once} from 'node:events';
import {startRemoteCredentialRenewalFixture,resumeRemoteCredentialRenewalFixture} from '../services/host/server.mjs';
let host=null,at=null;
function send(data){return new Promise(resolve=>process.send(data,()=>resolve()));}
process.on('message',async data=>{
  if(data?.kind==='launch'&&!host){
    try{
      if(!Number.isSafeInteger(data.at)||!['create','resume'].includes(data.mode))throw Error();
      at=data.at;
      const opts={fixtureOnly:true,clock:()=>at,...(Object.hasOwn(data,'credentialOnlyFixture')?{credentialOnlyFixture:data.credentialOnlyFixture}:{})};
      host=data.mode==='create'?startRemoteCredentialRenewalFixture(opts):resumeRemoteCredentialRenewalFixture({...opts,descriptor:data.descriptor});
      await once(host.server,'axis-ready');
      await send({kind:'ready',root:host.root,localPort:host.server.address().port,descriptor:host.resumeDescriptor});
    }catch(error){
      await send({kind:'denied',code:['RUNTIME_IN_USE','REMOTE_RENEWAL_FIXTURE_DENIED'].includes(error?.code)?error.code:'FIXTURE_START_FAILED'});
      process.exit(1);
    }
  }else if(data?.kind==='advance'&&host&&Number.isSafeInteger(data.delta)){
    at+=data.delta;await send({kind:'advanced',at});
  }else if(data?.kind==='close'&&host){
    const closed=once(host.server,'axis-closed');
    host.server.close();await closed;await send({kind:'closed'});process.exit(0);
  }
});
if(typeof process.send!=='function')process.exit(1);
