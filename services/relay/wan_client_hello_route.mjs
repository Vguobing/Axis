// Pure candidate for a future bounded SNI passthrough. Does not bind sockets,
// terminate TLS, authenticate a device, or expose payload/credentials in logs.
// A route hint is never a permission. Trusted ingress owns its deadline timer,
// admission counters and subsequent authenticated host attachment.
import {performance} from 'node:perf_hooks';
import {createWANPolicy} from './wan_scope_contract.mjs';
const RAW_MAX=32768,HELLO_MAX=24576,RECORD_MAX=16384,RECORDS_MAX=16;
export const WAN_CLIENT_HELLO_LIMITS=Object.freeze({rawBytes:RAW_MAX,helloBytes:HELLO_MAX,recordBytes:RECORD_MAX,records:RECORDS_MAX,maxRoutes:1024,maxDeadlineMs:3000});
const invalid=()=>{throw Error('wan_client_hello_denied');};
const isRoute=id=>typeof id==='string'&&/^[0-9a-f]{32}$/.exec(id)?.[0]===id&&id!=='0'.repeat(32);
const denied=Object.freeze({state:'denied'}),need=Object.freeze({state:'need_more'});
class Reader{
  constructor(buf,start=0,end=buf.length){this.buf=buf;this.at=start;this.end=end;}
  take(n){if(!Number.isSafeInteger(n)||n<0||n>this.end-this.at)invalid();const s=this.buf.subarray(this.at,this.at+n);this.at+=n;return s;}
  u8(){return this.take(1)[0];}
  u16(){return this.take(2).readUInt16BE(0);}
  vector8(){return this.take(this.u8());}
  vector16(){return this.take(this.u16());}
  done(){return this.at===this.end;}
  finish(){if(!this.done())invalid();}
}
const grease=v=>((v>>8)&0xff)===(v&0xff)&&(v&0x0f0f)===0x0a0a;
function sni(data,domain,routes,controlHost){
  const ext=new Reader(data),names=new Reader(ext.vector16());ext.finish();
  if(names.u8()!==0)invalid();const bytes=names.vector16();names.finish();
  if(bytes.length<1||bytes.length>253||bytes.some(x=>x>127))invalid();
  const host=bytes.toString('ascii'),suffix='.'+domain;
  if(controlHost!==null&&host===controlHost)return Object.freeze({state:'control'});
  if(!host.endsWith(suffix))invalid();const route=host.slice(0,-suffix.length);
  if(!isRoute(route)||!routes.has(route)||host!==route+suffix)invalid();return Object.freeze({state:'route',routeId:route});
}
function parseHello(body,domain,routes,controlHost){
  const r=new Reader(body);if(r.u16()!==0x0303)invalid();r.take(32);
  if(r.vector8().length>32)invalid();const ciphers=r.vector16();if(ciphers.length<2||ciphers.length%2!==0)invalid();
  const compression=r.vector8();if(compression.length!==1||compression[0]!==0)invalid();
  const e=new Reader(r.vector16());r.finish();const seen=new Set();let route=null;
  while(!e.done()){
    const type=e.u16(),value=e.vector16();if(seen.has(type))invalid();seen.add(type);
    // ECH (current + obsolete encrypted/SNI codepoint) and pre-auth early
    // data cannot be transparently routed with this narrowly scoped profile.
    if(type===0xfe0d||type===0xffce||type===0x002a)invalid();
    if(type===0)route=sni(value,domain,routes,controlHost);
    if(type===0x002b){const outer=new Reader(value),versions=new Reader(outer.vector8());outer.finish();let allowed=false;const vset=new Set();
      while(!versions.done()){const v=versions.u16();if(vset.has(v))invalid();vset.add(v);if(v===0x0303||v===0x0304)allowed=true;else if(!grease(v))invalid();}
      if(!allowed)invalid();
    }
  }
  // TLS1.2 clients may omit supported_versions; legacy_version must be 0x0303.
  if(route===null)invalid();return route;
}
// Existing route-only lane retains exactly its previous public result/API.
export function createWANClientHelloRouteParser(options={}){return createParser(options,false);}
// Separate explicit front-door classifier; control is a routing hint, not
// registration authority. Both lanes preserve exact original bytes once.
export function createWANIngressHelloClassifier(options={}){return createParser(options,true);}
function createParser({policy,routes,timeoutMs=1500,clock=()=>performance.now()}={},allowControl){
  const p=createWANPolicy(policy);
  if(!Array.isArray(routes)||routes.length<1||routes.length>WAN_CLIENT_HELLO_LIMITS.maxRoutes||!routes.every(isRoute)||new Set(routes).size!==routes.length||typeof clock!=='function'||!Number.isSafeInteger(timeoutMs)||timeoutMs<1||timeoutMs>WAN_CLIENT_HELLO_LIMITS.maxDeadlineMs)invalid();
  const registered=new Set(routes),raw=Buffer.alloc(RAW_MAX),hello=Buffer.alloc(HELLO_MAX+4);
  let state='need_more',result=need,used=0,recordAt=0,helloUsed=0,records=0,expected=null,replayTaken=false;
  let latest=clock();if(!Number.isFinite(latest)||latest<0)invalid();const deadline=latest+timeoutMs;
  function current(){try{const n=clock();if(!Number.isFinite(n)||n<latest||n>=deadline)return false;latest=n;return true;}catch{return false;}}
  function erase(){raw.fill(0);hello.fill(0);used=helloUsed=0;}
  function reject(){state='denied';result=denied;erase();return denied;}
  function feed(chunk){
    if(state!=='need_more')return state==='route'||state==='control'?reject():denied;
    if(!current()||!Buffer.isBuffer(chunk)||chunk.length===0||chunk.length>RAW_MAX-used)return reject();
    chunk.copy(raw,used);used+=chunk.length;
    try{
      while(used-recordAt>=5){
        const type=raw[recordAt],version=raw.readUInt16BE(recordAt+1),length=raw.readUInt16BE(recordAt+3);
        if(type!==0x16||![0x0301,0x0303].includes(version)||length<1||length>RECORD_MAX)invalid();
        if(used-recordAt-5<length)break;
        if(++records>RECORDS_MAX||helloUsed+length>hello.length)invalid();
        raw.copy(hello,helloUsed,recordAt+5,recordAt+5+length);helloUsed+=length;recordAt+=5+length;
        if(helloUsed>=4&&expected===null){if(hello[0]!==1)invalid();expected=4+hello.readUIntBE(1,3);if(expected<4||expected>hello.length)invalid();}
        if(expected!==null&&helloUsed>=expected){
          // ClientHello must be the only handshake message in its final
          // record; later already received TCP bytes remain unchanged in raw.
          if(helloUsed!==expected||!current())invalid();
          const hint=parseHello(hello.subarray(4,expected),p.routeDomain,registered,allowControl?p.controlHost:null);
          if(!current())invalid();state=hint.state;result=hint;hello.fill(0);return result;
        }
      }
      return need;
    }catch{return reject();}
  }
  function takeReplay(){
    if((state!=='route'&&state!=='control')||replayTaken||!current()){reject();return null;}
    replayTaken=true;const out=Buffer.from(raw.subarray(0,used));erase();state='consumed';result=denied;return out;
  }
  return Object.freeze({feed,takeReplay,close:reject,status:()=>state==='need_more'||state==='route'||state==='control'?(!current()?reject():result):denied});
}
