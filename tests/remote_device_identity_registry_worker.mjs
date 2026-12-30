// Worker fixture: receives only synthetic temporary DB and P-256 test key.
import { parentPort, workerData } from 'node:worker_threads';
import { createPrivateKey, sign } from 'node:crypto';
import { AxisStore } from '../services/host/store.mjs';
import { createDurableRemoteDeviceIdentityRegistry } from '../services/host/remote_device_identity_registry.mjs';
import { enrollmentTranscript } from '../services/host/remote_device_identity_contract.mjs';

const {path,admin,scope:rawScope,key,pub,mode,target,at}=workerData;
const store=new AxisStore(path,admin,{clock:()=>at});
const registry=createDurableRemoteDeviceIdentityRegistry(store,{allowTestLoopback:true});
const scope=Object.freeze(rawScope);
const invitation=registry.issue(admin,scope,{mode,target});
const name='iPhone 15 Pro Max';
const signature=sign('sha256',enrollmentTranscript(invitation,pub,name),
  {key:createPrivateKey(key),dsaEncoding:'ieee-p1363'}).toString('base64url');
parentPort.postMessage({type:'ready'});
parentPort.once('message',command=>{
  if(command!=='go')throw Error('unexpected fixture command');
  try {
    const result=registry.consume({invitation,publicKey:pub,signature,name},scope);
    parentPort.postMessage({type:'result',result});
  } catch(e) { parentPort.postMessage({type:'result',code:e.message}); }
  finally{registry.close();store.close();parentPort.close();}
});
