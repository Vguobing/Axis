// Isolated synthetic loopback HTTP transport. A catalogue entry is NOT proof
// of runtime identity, local-only mode, immutable weights or network isolation.
// Production stays closed until an independently verified, sealed runtime and
// authoritative claim/dispatch journal exist. No real Ollama process is used.
import http from 'node:http';
import net from 'node:net';
import {once} from 'node:events';
import {createHash,randomBytes} from 'node:crypto';
import {createLocalModelInventory} from './local_model_inventory.mjs';
const HEX=/^[a-f0-9]{64}$/, MODEL=/^[A-Za-z0-9][A-Za-z0-9._-]*(?:\/[A-Za-z0-9][A-Za-z0-9._-]*){0,2}:[A-Za-z0-9][A-Za-z0-9._-]*$/, ID=/^[A-Za-z0-9_-]{1,128}$/;
const MAX=16*1024, SCOPE=['journalId','runtimeId','actorId','projectId','sessionId','requestId','approvalId'];
const MANIFEST=Object.freeze({format:'axis-local-ollama-chat-fixture-v1',provenance:'synthetic_loopback_service',method:'POST',path:'/api/chat',stream:false,maxPromptBytes:1024,maxReplyBytes:8192,maxTokens:128,maxContext:1024});
const digest=s=>createHash('sha256').update(s,'utf8').digest('hex');
const match=(s,re)=>typeof s==='string'&&re.exec(s)?.[0]===s;
const cloud=s=>/(?:^|[-_.:/])(?:cloud|remote)(?:$|[-_.:/])/i.test(s);
function exact(o,keys,optional=[]){try{if(!o||![Object.prototype,null].includes(Object.getPrototypeOf(o)))return false;const d=Object.getOwnPropertyDescriptors(o),k=Reflect.ownKeys(d);return keys.every(x=>Object.hasOwn(d,x))&&k.every(x=>[...keys,...optional].includes(x)&&Object.hasOwn(d[x],'value'));}catch{return false;}}
function validText(s,bytes,units){return typeof s==='string'&&s.trim().length>0&&s.length<=units&&Buffer.byteLength(s)<=bytes&&Buffer.from(s).toString('utf8')===s&&!/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069\ufeff]/.test(s);}
// Read only bounded JSON, validate duplicate decoded keys before interpreting.
function strictJSON(buffer){const source=new TextDecoder('utf-8',{fatal:true}).decode(buffer);let at=0,count=0;
  const ws=()=>{while(at<source.length&&/[\t\r\n ]/.test(source[at]))at++;};
  const take=c=>{ws();if(source[at++]!==c)throw Error();};
  function string(){ws();let begin=at;take('"');while(at<source.length){const c=source[at++];if(c==='\\'){if(at>=source.length)throw Error();at++;}else if(c==='"'){const s=JSON.parse(source.slice(begin,at));if(Buffer.from(s).toString('utf8')!==s)throw Error();return s;}}throw Error();}
  function value(depth){if(++count>512||depth>8)throw Error();ws();if(source[at]==='{'){at++;ws();const keys=new Set();if(source[at]==='}'){at++;return;}for(;;){const k=string();if(keys.has(k))throw Error();keys.add(k);take(':');value(depth+1);ws();if(source[at]==='}'){at++;return;}take(',');}}if(source[at]==='['){at++;ws();if(source[at]===']'){at++;return;}for(;;){value(depth+1);ws();if(source[at]===']'){at++;return;}take(',');}}if(source[at]==='"'){string();return;}const t=/^(?:true|false|null|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)/.exec(source.slice(at));if(!t)throw Error();at+=t[0].length;}
  value(0);ws();if(at!==source.length)throw Error();return JSON.parse(source);
}
function envelope(r,model){const metrics=['total_duration','load_duration','prompt_eval_count','prompt_eval_cached_count','prompt_eval_duration','eval_count','eval_duration'];
 if(!exact(r,['model','created_at','message','done','done_reason','eval_count'],metrics)||r.model!==model||!match(r.created_at,/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?Z$/)||!Number.isFinite(Date.parse(r.created_at))||r.done!==true||!['stop','length'].includes(r.done_reason)||!exact(r.message,['role','content'])||r.message.role!=='assistant'||!validText(r.message.content,8192,2000)||!Number.isSafeInteger(r.eval_count)||r.eval_count<1||r.eval_count>128||metrics.some(k=>Object.hasOwn(r,k)&&(!Number.isSafeInteger(r[k])||r[k]<0))||(Object.hasOwn(r,'prompt_eval_cached_count')&&(r.prompt_eval_cached_count>MANIFEST.maxContext||(Object.hasOwn(r,'prompt_eval_count')&&r.prompt_eval_cached_count>r.prompt_eval_count))))throw Error('invalid_response');
 return Object.freeze({kind:'completed',provenance:MANIFEST.provenance,content:r.message.content,outputDigest:digest(r.message.content),end:r.done_reason,generated:r.eval_count});
}
function headersOK(r){const c={};for(let i=0;i<r.rawHeaders.length;i+=2){const k=r.rawHeaders[i].toLowerCase();c[k]=(c[k]??0)+1;}const h=r.headers,l=h['content-length'];return r.statusCode===200&&['content-length','transfer-encoding','content-type','content-encoding'].every(k=>(c[k]??0)<=1)&&!(c['content-length']&&c['transfer-encoding'])&&typeof h['content-type']==='string'&&/^application\/json(?:\s*;\s*charset=utf-8)?$/i.test(h['content-type'])&&(!h['content-encoding']||h['content-encoding']==='identity')&&(!h['transfer-encoding']||h['transfer-encoding']==='chunked')&&(l===undefined||(/^(0|[1-9][0-9]{0,5})$/.test(l)&&Number(l)<=MAX));}
const unknown=reason=>Object.freeze({kind:'unknown',reason});
const rejected=reason=>Object.freeze({kind:'not_dispatched',reason});
function dispatchBound(port,model,prompt,deadline){return new Promise(resolve=>{const agent=new http.Agent({keepAlive:false,maxSockets:1,proxyEnv:{}});agent.createConnection=()=>net.createConnection({host:'127.0.0.1',port,family:4});let req,res,timer,done=false;
 const finish=result=>{if(done)return;done=true;clearTimeout(timer);res?.destroy();req?.destroy();agent.destroy();resolve(result);};
 try{const body=JSON.stringify({model,messages:[{role:'user',content:prompt}],stream:false,think:false,keep_alive:0,options:{num_predict:MANIFEST.maxTokens,num_ctx:MANIFEST.maxContext}});
 req=http.request({host:'127.0.0.1',port,family:4,path:MANIFEST.path,method:MANIFEST.method,agent,maxHeaderSize:8192,insecureHTTPParser:false,headers:{host:`127.0.0.1:${port}`,accept:'application/json','content-type':'application/json','content-length':Buffer.byteLength(body),connection:'close'}},r=>{res=r;if(!headersOK(r)){finish(unknown('response_framing'));return;}let size=0,chunks=[];r.on('data',chunk=>{size+=chunk.length;if(size>MAX){finish(unknown('response_size'));return;}chunks.push(chunk);});r.once('aborted',()=>finish(unknown('transport')));r.once('error',()=>finish(unknown('transport')));r.once('close',()=>finish(unknown('transport')));r.once('end',()=>{try{finish(envelope(strictJSON(Buffer.concat(chunks)),model));}catch{finish(unknown('invalid_response'));}});});req.once('error',()=>finish(unknown('transport')));timer=setTimeout(()=>finish(unknown('deadline')),deadline);req.end(body);}catch{finish(unknown('transport'));}});}
export function createProductionLocalOllamaChatAdapter(){throw Error('local_ollama_isolation_unverified');}
// Fixture owns its listener, transport and capability. No endpoint, public URL,
// process path or arbitrary authorization boolean can be supplied. Fake handler
// is ONLY for the disposable local test server; never a production authority.
export async function createSyntheticLocalOllamaChatFixture(options){if(!exact(options,['handler'],['timeoutMs']))throw Error('invalid_fixture');const {handler,timeoutMs=1000}=options;if(typeof handler!=='function'||!Number.isSafeInteger(timeoutMs)||timeoutMs<20||timeoutMs>5000)throw Error('invalid_fixture');
 const server=http.createServer(handler);server.listen(0,'127.0.0.1');await once(server,'listening');const {port}=server.address();if(port<32768||port>65535){server.close();throw Error('fixture_port');}
 let closed=false,active=false;const auth=Object.freeze({}),runtimeId=randomBytes(32).toString('hex'),tickets=new WeakMap(),used=new WeakSet(),issued=new Set();
 const inventory=createLocalModelInventory({profile:'fixture-loopback',origin:`http://127.0.0.1:${port}`,authorizeLocal:x=>x===auth&&!closed,isCurrent:x=>x===auth&&!closed});
 function eligible(b,s){return s.state==='fresh'&&s.sourceProfile==='fixture-loopback'&&s.observedAt===b.observedAt&&s.models.filter(m=>m.canonicalId===b.model&&m.modelDigest===b.modelDigest&&m.evidence==='positive_size_gguf_catalogue_entry').length===1;}
 function issue(binding,prompt){if(closed||active||!exact(binding,[...SCOPE,'model','modelDigest','observedAt','inputDigest'])||SCOPE.some(k=>!match(binding[k],ID))||binding.runtimeId!==runtimeId||!match(binding.model,MODEL)||cloud(binding.model)||!match(binding.modelDigest,HEX)||!validText(prompt,1024,512)||digest(prompt)!==binding.inputDigest||!eligible(binding,inventory.inspect(auth)))throw Error('fixture_binding_denied');const key=JSON.stringify([binding.journalId,binding.actorId,binding.requestId]);if(issued.has(key)||issued.size>=128)throw Error('fixture_request_already_issued');issued.add(key);const ticket=Object.freeze({});tickets.set(ticket,{binding:Object.freeze({...binding}),prompt});return ticket;}
 async function run(ticket){if(!ticket||typeof ticket!=='object'||!tickets.has(ticket))return rejected('unissued_ticket');if(used.has(ticket))return unknown('ticket_consumed');if(closed||active)return rejected('unavailable');const {binding,prompt}=tickets.get(ticket);if(!eligible(binding,inventory.inspect(auth)))return rejected('stale_inventory');used.add(ticket);active=true;try{const result=await dispatchBound(port,binding.model,prompt,timeoutMs);return closed?unknown('closed'):result;}finally{active=false;}}
 function close(){closed=true;server.closeAllConnections();return new Promise(resolve=>server.close(resolve));}
 return Object.freeze({manifest:MANIFEST,runtimeId,refresh:()=>{if(closed||active)throw Error('unavailable');return inventory.refresh(auth);},issue,run,close});
}
