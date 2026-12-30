// Explicit disposable signed native helper test transport. Not imported by
// production or packaged helper. No provider key, Keychain, API, public socket,
// or renderer authority. Ad-hoc signature is fixture artifact integrity ONLY.
import {createHash,createHmac,randomBytes,timingSafeEqual} from 'node:crypto';
import {spawn,spawnSync} from 'node:child_process';
import {lstatSync,realpathSync,readFileSync} from 'node:fs';
import {basename,dirname,join} from 'node:path';
import {tmpdir} from 'node:os';
const UUID=/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/;
const HEX=/^[a-f0-9]{64}$/;
const account=/^account-[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/;
const ref=/^nativecred-[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/;
const requestProtocol='axis/provider-native-fixture/request/v1',responseProtocol='axis/provider-native-fixture/response/v1';
const max=8192,match=(x,p)=>typeof x==='string'&&p.exec(x)?.[0]===x;
const time=x=>Number.isSafeInteger(x)&&x>0&&x<=8640000000000000-35000;
const safe=(x)=>Number.isSafeInteger(x)&&x>0;
const sha=x=>createHash('sha256').update(x).digest('hex');
const mac=(key,x)=>createHmac('sha256',key).update(JSON.stringify(x),'utf8').digest('hex');
const equal=(a,b)=>match(a,HEX)&&match(b,HEX)&&timingSafeEqual(Buffer.from(a,'hex'),Buffer.from(b,'hex'));
const exact=(v,k)=>!!v&&[Object.prototype,null].includes(Object.getPrototypeOf(v))&&Reflect.ownKeys(v).length===k.length&&k.every(x=>Object.hasOwn(Object.getOwnPropertyDescriptor(v,x)??{},'value'));
function fail(){throw new Error('Native fixture binding unconfirmed');}
function current(ctx){try{return ctx.isCurrent()===true;}catch{return false;}}
function canonical(text){
  if(typeof text!=='string'||Buffer.byteLength(text)>max||!text.endsWith('\n')||text.indexOf('\n')!==text.length-1)fail();
  let v;try{v=JSON.parse(text);}catch{fail();}
  if(!Array.isArray(v)||JSON.stringify(v)+'\n'!==text)fail();
  return v;
}
export function makeNativeBindingFixtureRequest(expected,ctx,key,nonce,now,deadline){
  if(!exact(expected,['attemptId','accountRef','ownerId','provider','runtimeId','journalId','credentialEpoch','expiresAt'])||
     !exact(ctx,['fixtureOnly','scope','intentId','attemptExpiresAt','isCurrent'])||ctx.fixtureOnly!==true||!current(ctx)||
     !exact(ctx.scope,['runtimeId','instanceId','port','journalId'])||ctx.scope.runtimeId!==expected.runtimeId||ctx.scope.journalId!==expected.journalId||
     !match(ctx.scope.runtimeId,HEX)||!match(ctx.scope.instanceId,HEX)||!match(ctx.scope.journalId,HEX)||
     !Number.isSafeInteger(ctx.scope.port)||ctx.scope.port<1024||ctx.scope.port>65535||
     expected.ownerId!=='host-admin'||expected.provider!=='deepseek'||!match(expected.attemptId,UUID)||!match(expected.accountRef,account)||
     !safe(expected.credentialEpoch)||!match(ctx.intentId,UUID)||!time(now)||!time(deadline)||deadline<=now||deadline-now>15000||
     !time(ctx.attemptExpiresAt)||ctx.attemptExpiresAt<=now||ctx.attemptExpiresAt-now>300000||deadline>ctx.attemptExpiresAt||
     !time(expected.expiresAt)||expected.expiresAt<=now||deadline>expected.expiresAt||
     !(key instanceof Uint8Array)||key.length!==32||!match(nonce,HEX))fail();
  const payload=Object.freeze([requestProtocol,ctx.scope.runtimeId,ctx.scope.instanceId,ctx.scope.port,ctx.scope.journalId,
    expected.ownerId,expected.provider,expected.accountRef,expected.attemptId,expected.credentialEpoch,ctx.attemptExpiresAt,
    expected.expiresAt,ctx.intentId,nonce,now,deadline,'complete-binding']);
  return Object.freeze({payload,digest:sha(JSON.stringify(payload)),wire:JSON.stringify([payload,mac(key,payload)])+'\n'});
}
export function verifyNativeBindingFixtureReply(text,request,key,expected){
  if(!(key instanceof Uint8Array)||key.length!==32||
     !exact(expected,['attemptId','accountRef','ownerId','provider','runtimeId','journalId','credentialEpoch','expiresAt'])||
     !request||!Array.isArray(request.payload)||request.payload.length!==17||
     request.digest!==sha(JSON.stringify(request.payload))||
     request.payload[0]!==requestProtocol||request.payload[1]!==expected.runtimeId||request.payload[4]!==expected.journalId||
     request.payload[5]!==expected.ownerId||request.payload[6]!==expected.provider||request.payload[7]!==expected.accountRef||
     request.payload[8]!==expected.attemptId||request.payload[9]!==expected.credentialEpoch||request.payload[11]!==expected.expiresAt)fail();
  const v=canonical(text);
  if(v.length!==2||!Array.isArray(v[0])||v[0].length!==5)fail();
  const [protocol,digest,nonce,status,credentialRef]=v[0];
  if(protocol!==responseProtocol||digest!==request.digest||nonce!==request.payload[13]||status!=='verified'||!match(credentialRef,ref)||
     !equal(v[1],mac(key,v[0])))fail();
  // Only the opaque identifier is accepted from the native side. The trusted
  // request supplies all other exact metadata. No OS persistent reference.
  return Object.freeze({...expected,credentialRef});
}
export function createNativeBindingIPCFixture({fixtureOnly,helperPath,sha256,clock=Date.now,onVerifiedReply=async()=>{}}){
  if(fixtureOnly!==true||!match(sha256,HEX)||typeof clock!=='function'||typeof onVerifiedReply!=='function')fail();
  const root=dirname(helperPath);
  let initial,rootIdentity;
  function verify(){
    try{
      const r=lstatSync(root),s=lstatSync(helperPath);
      if(realpathSync.native(root)!==root||dirname(root)!==realpathSync.native(tmpdir())||
         !/^axis-provider-native-ipc-fixture-[A-Za-z0-9]{6}$/.test(basename(root))||
         helperPath!==join(root,'axis-provider-native-fixture')||realpathSync.native(helperPath)!==helperPath||
         !r.isDirectory()||r.uid!==process.getuid()||(r.mode&0o777)!==0o700||
         (rootIdentity&&(r.dev!==rootIdentity.dev||r.ino!==rootIdentity.ino))||
         !s.isFile()||s.uid!==process.getuid()||s.nlink!==1||(s.mode&0o777)!==0o500||
         (initial&&(s.dev!==initial.dev||s.ino!==initial.ino))||sha(readFileSync(helperPath))!==sha256)fail();
      const result=spawnSync('/usr/bin/codesign',['--verify','--strict',helperPath],{
        stdio:'ignore',timeout:5000,env:{PATH:'/usr/bin:/bin',HOME:root,TMPDIR:root}});
      if(result.status!==0)fail();initial=s;rootIdentity=r;
    }catch{fail();}
  }
  verify();let closed=false,last=-1,clockFault=false,launches=0;
  const spent=new Set(),children=new Set(),operations=new Set();
  function now(){
    let t;try{t=clock();}catch{clockFault=true;fail();}
    if(clockFault||!time(t)||t<last){clockFault=true;fail();}last=t;return t;
  }
  const stop=child=>{try{if(child.exitCode===null&&child.signalCode===null)child.kill('SIGKILL');}catch{}};
  const ipc=Object.freeze({
    get fixtureLaunchCount(){return launches;},
    async completeNativeBinding(expected,signal,ctx){
      if(closed||!(signal instanceof AbortSignal)||signal.aborted||!current(ctx))fail();
      const t=now(),deadline=Math.min(t+12000,ctx.attemptExpiresAt,expected.expiresAt),nonce=randomBytes(32).toString('hex'),key=randomBytes(32);
      const request=makeNativeBindingFixtureRequest(expected,ctx,key,nonce,t,deadline);
      const attempt=[expected.runtimeId,expected.journalId,expected.attemptId,expected.credentialEpoch].join(':');
      if(spent.has(attempt)||spent.size>=512)fail();
      // Burn before any spawn or send, never replay after cancellation or loss.
      spent.add(attempt);
      const aborter=new AbortController(),life=AbortSignal.any([signal,aborter.signal]);
      let settle;
      const operation={aborter,done:new Promise(r=>{settle=r})};
      operations.add(operation);
      const deadlineTimer=setTimeout(()=>aborter.abort(),Math.max(1,deadline-t));
      function barrier(work){
        return new Promise((resolve,reject)=>{
          const abort=()=>{life.removeEventListener('abort',abort);reject(new Error('Native fixture binding unconfirmed'));};
          if(life.aborted){abort();return;}
          life.addEventListener('abort',abort,{once:true});
          Promise.resolve().then(()=>{if(life.aborted)fail();return work();}).then(
            value=>{life.removeEventListener('abort',abort);if(life.aborted)abort();else resolve(value);},
            error=>{life.removeEventListener('abort',abort);reject(error);});
        });
      }
      let child;
      try{
        verify();if(closed||life.aborted||!current(ctx)||now()>=deadline)fail();
        launches++;child=spawn(helperPath,[],{cwd:root,env:{PATH:'/usr/bin:/bin',HOME:root,TMPDIR:root},stdio:['pipe','pipe','ignore']});
        const record={child,done:null};children.add(record);
        const result=new Promise((resolve,reject)=>{
          let chunks=[],bytes=0,invalid=false;
          const abort=()=>{invalid=true;stop(child);};
          life.addEventListener('abort',abort,{once:true});
          if(life.aborted||closed)abort();
          child.stdout.on('data',part=>{
            bytes+=part.length;
            if(bytes>max){invalid=true;stop(child);return;}
            chunks.push(part);
          });
          child.stdin.on('error',()=>{invalid=true;stop(child);});
          child.on('error',()=>{invalid=true;stop(child);});
          child.on('close',code=>{
            life.removeEventListener('abort',abort);children.delete(record);
            if(invalid||code!==0||closed||life.aborted){reject(new Error('Native fixture binding unconfirmed'));return;}
            try{resolve(new TextDecoder('utf-8',{fatal:true,ignoreBOM:true}).decode(Buffer.concat(chunks)));}
            catch{reject(new Error('Native fixture binding unconfirmed'));}
          });
          // Secret only refers to synthetic IPC MAC key. No provider key/ref.
          child.stdin.end(key.toString('hex')+'\n'+request.wire);
        });
        record.done=result.catch(()=>{});
        const text=await result;
        if(closed||life.aborted||!current(ctx)||now()>=deadline)fail();
        verify();
        const evidence=verifyNativeBindingFixtureReply(text,request,key,expected);
        // Trusted test-only barrier; never choose or change receipt metadata.
        await barrier(()=>onVerifiedReply(Object.freeze({accountRef:expected.accountRef,credentialEpoch:expected.credentialEpoch,signal:life})));
        if(closed||life.aborted||!current(ctx)||now()>=deadline)fail();
        return evidence;
      }catch{if(child)stop(child);fail();}
      finally{clearTimeout(deadlineTimer);key.fill(0);operations.delete(operation);settle();}
    },
    async close(){closed=true;
      const active=[...children],ops=[...operations];
      for(const op of ops)op.aborter.abort();for(const r of active)stop(r.child);
      await Promise.allSettled([...active.map(r=>r.done),...ops.map(r=>r.done)]);
    }
  });
  return ipc;
}
