// Real ordinary temporary-host worker, never a production invocation.
// The parent owns this process and explicitly asks it to exit only after
// observing a controlled failure and the retained runtime lock.
import {start} from '../services/host/server.mjs';
import {acquireRuntimeLock} from '../services/host/lifecycle.mjs';
const [mode,root,port]=process.argv.slice(2);
if(mode==='lock-probe'){
  try{const lock=acquireRuntimeLock(root,{existingOnly:true});lock.release();console.log('acquired');}
  catch(e){console.log(e.code==='RUNTIME_IN_USE'?'busy':'unconfirmed');}
}else{
  const inventory={supportsStatus:false,dispatch(){throw Error('unused');},
    close(){if(mode==='controller')throw Error('isolated controller close failure');
      if(mode==='controller-async')return Promise.reject(Error('isolated asynchronous close failure'));
      if(mode==='controller-unknown')return {state:'unknown'};}};
  const host=start({runtimeDir:root,port:Number(port),localModelInventoryAdmin:inventory});
  // Keep the intentionally poisoned test process alive until explicit IPC
  // cleanup. Do not release its actual SQLite runtime lock in the meantime.
  const guard=setInterval(()=>{},1000);
  const send=message=>process.send?.(message,()=>{});
  host.server.on('axis-ready',e=>{
    if(mode==='sqlite')host.store.close=()=>{throw Error('isolated SQLite close failure');};
    send({kind:'ready',instanceId:e.instanceId});
  });
  host.server.on('axis-close-unconfirmed',e=>send({kind:'unconfirmed',instanceId:e.instanceId,dbOpen:host.store.db.isOpen}));
  host.server.on('axis-closed',()=>send({kind:'unexpected_clean_close'}));
  host.server.on('error',()=>send({kind:'unexpected_error'}));
  process.on('message',message=>{if(message==='terminate-test-worker'){clearInterval(guard);process.exit(77);}});
}
