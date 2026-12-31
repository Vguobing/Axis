// Synthetic lifecycle only. The installed CLI is never launched by this module.
// https://docs.ollama.com/faq : OLLAMA_NO_CLOUD=1 disables cloud features;
// it does not establish an OS-enforced network boundary or process identity.
import {fork} from 'node:child_process';
import {mkdtemp, mkdir, lstat, realpath, rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import http from 'node:http';
import {once} from 'node:events';

const fixture = fileURLToPath(new URL('./ollama_runtime_fixture_child.mjs', import.meta.url));
export const installedOllamaCandidate = Object.freeze({
  app: '/Applications/Ollama.app',
  executable: '/Applications/Ollama.app/Contents/Resources/ollama',
  observedBundleVersion: '0.40.26',
  identifier: 'ai.ollama.ollama', team: '3MU9H2V9Y9',
  status: 'observed_signing_metadata_only',
});
export function createProductionOllamaRuntime(){throw new Error('local_ollama_egress_identity_unverified');}
function envFor(root){return Object.freeze({HOME:join(root,'home'), OLLAMA_MODELS:join(root,'models'), TMPDIR:join(root,'tmp'),PATH:'/usr/bin:/bin',LANG:'C',OLLAMA_HOST:'127.0.0.1:0',OLLAMA_NO_CLOUD:'1'});}
function waitReady(child){return new Promise((resolve,reject)=>{
  let done=false;const timer=setTimeout(()=>finish(new Error('startup_timeout')),3000);
  function finish(error,value){if(done)return;done=true;clearTimeout(timer);child.off('message',message);child.off('exit',exited);child.off('error',errorEvent);error?reject(error):resolve(value);}
  function message(m){if(!m||Object.keys(m).sort().join(',')!=='kind,port'||m.kind!=='synthetic_ready'||!Number.isSafeInteger(m.port)||m.port<1024||m.port>65535||m.port===11434)return finish(new Error('invalid_fixture_ready'));finish(null,m.port);}
  function exited(){finish(new Error('fixture_early_exit'));} function errorEvent(){finish(new Error('fixture_launch_failed'));}
  child.once('message',message);child.once('exit',exited);child.once('error',errorEvent);
});}
function probe(port){return new Promise((resolve,reject)=>{
  let done=false,timer,req;function finish(error,result){if(done)return;done=true;clearTimeout(timer);req?.destroy();error?reject(error):resolve(result);}
  timer=setTimeout(()=>finish(new Error('probe_timeout')),1000);
  req=http.get({hostname:'127.0.0.1',family:4,port,path:'/api/version',agent:false,headers:{connection:'close'}},r=>{let size=0;const chunks=[];if(r.statusCode!==200||r.headers['content-type']!=='application/json')return finish(new Error('bad_probe'));r.on('data',c=>{size+=c.length;if(size>1024)return finish(new Error('oversize_probe'));chunks.push(c);});r.once('error',()=>finish(new Error('bad_probe')));r.once('end',()=>{try{const value=JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(Buffer.concat(chunks)));if(Object.keys(value).join(',')!=='version'||value.version!=='synthetic-no-model')throw Error();finish(null,Object.freeze({provenance:'synthetic_lifecycle_only',version:value.version,loopback:true,productionAuthorized:false}));}catch{finish(new Error('bad_probe'));}});});req.once('error',()=>finish(new Error('probe_transport')));
});}
export async function startSyntheticOllamaRuntime(...args){
  if(args.length)throw new Error('fixture_no_options');
  const root=await mkdtemp(join(await realpath(tmpdir()),'axis-ollama-lifecycle-'));const identity=await lstat(root);
  let child, closed=false, closePromise, deadline;
  function close(){if(closePromise)return closePromise;closed=true;clearTimeout(deadline);closePromise=(async()=>{
    if(child?.pid&&child.exitCode===null&&child.signalCode===null){const exited=once(child,'exit');let timeout;child.kill('SIGTERM');const timer=setTimeout(()=>{if(child.exitCode===null&&child.signalCode===null)child.kill('SIGKILL');},500);try{await Promise.race([exited,new Promise((_,reject)=>{timeout=setTimeout(()=>reject(new Error('fixture_shutdown_unconfirmed')),2000);})]);}finally{clearTimeout(timer);clearTimeout(timeout);}}
    const current=await lstat(root).catch(()=>null);if(current&&current.isDirectory()&&!current.isSymbolicLink()&&current.dev===identity.dev&&current.ino===identity.ino)await rm(root,{recursive:true,force:true});
  })();return closePromise;}
  try{for(const name of ['home','models','tmp'])await mkdir(join(root,name),{mode:0o700});
    child=fork(fixture,[],{cwd:root,env:envFor(root),execArgv:[],stdio:['ignore','ignore','ignore','ipc']});const port=await waitReady(child);
    const evidence=await probe(port);deadline=setTimeout(()=>{void close().catch(()=>{});},3000);
    return Object.freeze({evidence,inspect:()=>{if(closed||child.exitCode!==null||child.signalCode!==null)throw new Error('fixture_closed');return probe(port);},close});
  }catch(error){await close();throw error;}
}
