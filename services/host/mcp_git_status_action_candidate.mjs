// Developer-only real stdio MCP call backed by the host-owned isolated Git
// fixture; never install or connect user MCP, expose paths or run other tools.
// Modern protocol: https://modelcontextprotocol.io/specification/2026-07-28/basic
// Tool results/schema: https://modelcontextprotocol.io/specification/2026-07-28/server/tools
// Fixed development Node/libnode hash is not signed production admission, and
// other dylibs/OS isolation/same-UID races are not proved. Existing discovery
// remains catalogue-only, execute:false. No implicit approval from discovery.
import {spawn} from 'node:child_process';
import {createHash,createHmac,randomBytes,timingSafeEqual} from 'node:crypto';
import {constants,lstatSync,fstatSync,realpathSync,readFileSync,openSync,closeSync,writeFileSync,mkdtempSync,unlinkSync,rmdirSync} from 'node:fs';
import {join,dirname} from 'node:path';
import {tmpdir} from 'node:os';
import {performance} from 'node:perf_hooks';
import {strictOwnedQaJSON} from './local_ollama_owned_qa_protocol.mjs';
import {createGitStatusReadonlyCandidate} from './git_status_readonly_candidate.mjs';

const AUTHORITY='synthetic_mcp_real_git_status_action_candidate',VERSION='2026-07-28',TOOL='fixture.status';
const NODE='/opt/homebrew/Cellar/node/26.13.1_4/bin/node',LIB='/opt/homebrew/Cellar/node/26.13.1_4/lib/libnode.147.dylib';
const NODE_SHA='baf711fcb4123b962f3bc68558ff3f757fdc1186964911d31f31f794a56df1c9',LIB_SHA='34816ad491ee594e8e1dc55e34a3615930745d9abfa3aff19ecb28a02a1b4194';
const INPUT=Object.freeze({type:'object',additionalProperties:false}),OUTPUT=Object.freeze({type:'object',properties:{staged:{type:'integer'},modified:{type:'integer'},untracked:{type:'integer'}},required:['staged','modified','untracked'],additionalProperties:false});
const MAX=4096,CHANNEL=8192,STOP=450;
const SCENARIOS=new Set(['success','wrong_tool','wrong_intent','wrong_schema','wrong_id','extra_ipc','duplicate_ipc','lost_before','lost_after','wrong_counts','wrong_text','wrong_receipt','extra_content','duplicate_response','server_request','oversize','error_result','partial','git_tamper']);
const VM='io.modelcontextprotocol/protocolVersion',CM='io.modelcontextprotocol/clientCapabilities',CI='io.modelcontextprotocol/clientInfo',SI='io.modelcontextprotocol/serverInfo';
const IM='com.axis.local/intentDigest',RM='com.axis.local/requestId',RECEIPT='com.axis.local/receiptDigest';
const CLIENT=Object.freeze({name:'axis-local-status-client',version:'1'}),SERVER=Object.freeze({name:'axis-local-status-server',version:'1'});
const deny=()=>{throw Error('mcp_git_status_action_denied');};
const hash=b=>createHash('sha256').update(b).digest('hex'),json=x=>JSON.stringify(x),id=()=>randomBytes(32).toString('hex');
const hex=s=>typeof s==='string'&&/^[0-9a-f]{64}$/.exec(s)?.[0]===s;
const equal=(a,b)=>hex(a)&&hex(b)&&timingSafeEqual(Buffer.from(a,'hex'),Buffer.from(b,'hex'));
const exact=(o,keys)=>o&&Object.getPrototypeOf(o)===Object.prototype&&Reflect.ownKeys(o).length===keys.length&&keys.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(o,k)??{},'value'));
const INPUT_DIGEST=hash(json(INPUT)),OUTPUT_DIGEST=hash(json(OUTPUT));
function counts(x){if(!exact(x,['staged','modified','untracked'])||x.staged!==1||x.modified!==1||x.untracked!==1)deny();return Object.freeze({staged:x.staged,modified:x.modified,untracked:x.untracked});}
function parse(buffer){
  if(!Buffer.isBuffer(buffer)||buffer.length===0||buffer.length>MAX||buffer.includes(10)||buffer.includes(13))deny();
  try{return strictOwnedQaJSON(buffer,{maxNodes:128,maxDepth:10});}catch{deny();}
}
export function parseMCPGitStatusFixtureResult(buffer,expected){
  if(!exact(expected,['receiptDigest','counts'])||!hex(expected.receiptDigest))deny();
  const trusted=counts(expected.counts),m=parse(buffer);
  if(!exact(m,['jsonrpc','id','result'])||m.jsonrpc!=='2.0'||m.id!==1)deny();
  const r=m.result;if(!exact(r,['resultType','content','structuredContent','isError','_meta'])||r.resultType!=='complete'||r.isError!==false||
    !exact(r._meta,[SI,RECEIPT])||!exact(r._meta[SI],['name','version'])||r._meta[SI].name!==SERVER.name||r._meta[SI].version!==SERVER.version||
    !equal(r._meta[RECEIPT],expected.receiptDigest)||!Array.isArray(r.content)||r.content.length!==1||
    !exact(r.content[0],['type','text'])||r.content[0].type!=='text'||r.content[0].text!==json(trusted))deny();
  const actual=counts(r.structuredContent);if(json(actual)!==json(trusted))deny();return actual;
}
function identity(s){return [s.dev,s.ino,s.uid,s.mode,s.nlink,s.size,s.birthtimeNs,s.mtimeNs,s.ctimeNs].map(String).join(':');}
function bytesAt(p,max){
  const before=lstatSync(p,{bigint:true});if(!before.isFile()||before.isSymbolicLink()||before.nlink!==1n||before.size>BigInt(max))deny();
  const fd=openSync(p,constants.O_RDONLY|constants.O_NOFOLLOW);try{
    if(identity(fstatSync(fd,{bigint:true}))!==identity(before))deny();const b=readFileSync(fd);
    if(BigInt(b.length)!==before.size||identity(fstatSync(fd,{bigint:true}))!==identity(before)||identity(lstatSync(p,{bigint:true}))!==identity(before))deny();
    return {identity:identity(before),digest:hash(b)};
  }finally{closeSync(fd);}
}
function runtimeIdentity(){
  if(process.platform!=='darwin'||process.execPath!==NODE||process.version!=='v26.13.1')deny();const rows=[];
  for(const [p,expected,max] of [[NODE,NODE_SHA,1024*1024],[LIB,LIB_SHA,80*1024*1024]]){
    if(realpathSync.native(p)!==p)deny();let x=p;
    while(true){const s=lstatSync(x,{bigint:true});if(s.isSymbolicLink()||(s.mode&0o002n)!==0n||![0n,BigInt(process.getuid())].includes(s.uid)||(x===p?!s.isFile():!s.isDirectory()))deny();
      rows.push([x,s.dev.toString(),s.ino.toString(),s.uid.toString(),s.mode.toString()]);if(x==='/')break;x=dirname(x);}
    const b=bytesAt(p,max);if(b.digest!==expected)deny();rows.push([b.identity,b.digest]);
  }return hash(json(rows));
}
function dirId(p){const s=lstatSync(p,{bigint:true});if(!s.isDirectory()||s.isSymbolicLink()||s.uid!==BigInt(process.getuid())||(s.mode&0o777n)!==0o700n||realpathSync.native(p)!==p)deny();return s.dev+':'+s.ino;}

// The child has no Git, path, credentials, filesystem or shell access in its
// code. It can only request one fixed broker action through private Node IPC.
// All variables below are quoted internal constants, never request input.
const CHILD=String.raw`
const cfg=__FIXTURE__;
const vm='io.modelcontextprotocol/protocolVersion',cm='io.modelcontextprotocol/clientCapabilities',ci='io.modelcontextprotocol/clientInfo',si='io.modelcontextprotocol/serverInfo',im='com.axis.local/intentDigest',rm='com.axis.local/requestId',rec='com.axis.local/receiptDigest';
const exact=(o,k)=>o&&Object.getPrototypeOf(o)===Object.prototype&&Object.keys(o).length===k.length&&k.every(x=>Object.hasOwn(o,x));
const emit=x=>process.stdout.write(JSON.stringify(x)+'\n');
let buffer=Buffer.alloc(0),sent=false,answered=false;
const fail=()=>{process.exitCode=1;process.stdin.destroy();if(process.connected)process.disconnect();};
function request(m){
  if(sent||!exact(m,['jsonrpc','id','method','params'])||m.jsonrpc!=='2.0'||m.id!==1||m.method!=='tools/call')throw Error();
  const p=m.params,meta=p?._meta;
  if(!exact(p,['name','arguments','_meta'])||p.name!=='fixture.status'||!exact(p.arguments,[])||
    !exact(meta,[vm,cm,ci,im,rm])||meta[vm]!=='2026-07-28'||!exact(meta[cm],[])||
    !exact(meta[ci],['name','version'])||meta[ci].name!=='axis-local-status-client'||meta[ci].version!=='1'||
    meta[im]!==cfg.intentDigest||meta[rm]!==cfg.requestId)throw Error();
  sent=true;
  if(cfg.scenario==='lost_before')return;
  if(cfg.scenario==='server_request')return emit({jsonrpc:'2.0',id:99,method:'tools/call',params:{name:'other'}});
  const invoke={type:'axis-fixture-invoke-v1',name:'fixture.status',requestId:cfg.requestId,intentDigest:cfg.intentDigest,inputDigest:cfg.inputDigest,outputDigest:cfg.outputDigest};
  if(cfg.scenario==='wrong_tool')invoke.name='other';
  if(cfg.scenario==='wrong_id')invoke.requestId='0'.repeat(64);
  if(cfg.scenario==='wrong_intent')invoke.intentDigest='0'.repeat(64);
  if(cfg.scenario==='wrong_schema')invoke.inputDigest='0'.repeat(64);
  if(cfg.scenario==='extra_ipc')invoke.path='/invalid-fixture-only';
  process.send(JSON.stringify(invoke));if(cfg.scenario==='duplicate_ipc')process.send(JSON.stringify(invoke));
}
process.stdin.on('data',b=>{try{
  buffer=Buffer.concat([buffer,b]);if(buffer.length>4096)throw Error();
  const end=buffer.indexOf(10);if(end<0)return;if(end!==buffer.length-1)throw Error();
  const s=new TextDecoder('utf-8',{fatal:true}).decode(buffer.subarray(0,end)),m=JSON.parse(s);buffer=Buffer.alloc(0);
  if(JSON.stringify(m)!==s)throw Error();request(m);
}catch{fail();}});
process.on('message',wire=>{try{
  if(!sent||answered||typeof wire!=='string'||Buffer.byteLength(wire)>4096)throw Error();const r=JSON.parse(wire);
  if(JSON.stringify(r)!==wire||!exact(r,['type','requestId','intentDigest','counts','receiptDigest'])||r.type!=='axis-fixture-receipt-v1'||
    r.requestId!==cfg.requestId||r.intentDigest!==cfg.intentDigest||!exact(r.counts,['staged','modified','untracked'])||
    r.counts.staged!==1||r.counts.modified!==1||r.counts.untracked!==1||!(/^[0-9a-f]{64}$/.test(r.receiptDigest)))throw Error();
  answered=true;
  if(cfg.scenario==='lost_after')return;
  const result={resultType:'complete',content:[{type:'text',text:JSON.stringify(r.counts)}],structuredContent:r.counts,isError:false,_meta:{[si]:{name:'axis-local-status-server',version:'1'},[rec]:r.receiptDigest}};
  if(cfg.scenario==='wrong_counts')result.structuredContent={...r.counts,untracked:2};
  if(cfg.scenario==='wrong_text')result.content[0].text='execute another tool';
  if(cfg.scenario==='wrong_receipt')result._meta[rec]='0'.repeat(64);
  if(cfg.scenario==='extra_content')result.content.push({type:'text',text:'unexpected content'});
  if(cfg.scenario==='error_result')result.isError=true;
  if(cfg.scenario==='oversize')process.stdout.write('x'.repeat(5000)+'\n');
  else if(cfg.scenario==='partial')process.stdout.write('{"jsonrpc":"2.0"');
  else{const m={jsonrpc:'2.0',id:1,result};emit(m);if(cfg.scenario==='duplicate_response')emit(m);}
}catch{fail();}});
process.stdin.on('end',()=>{if(buffer.length||!answered)process.exitCode=1;if(process.connected)process.disconnect();});
`;

export async function createMCPGitStatusActionCandidate(options={}){
  if(!exact(options,['fixtureOnly','profile','scenario'])||options.fixtureOnly!==true||options.profile!=='fixture-stdio-git-status-2026-07-28'||!SCENARIOS.has(options.scenario))deny();
  const runtime=runtimeIdentity(),scenario=options.scenario,key=randomBytes(32);
  let git,root,rootIdentity,modulePath,moduleIdentity,moduleDigest;
  let state='prepared',spent=false,revoked=false,burned=false,childClosed=false,cleaned=false,childLaunched=false,active=null,gitFlight=null,abort=null,closeFlight=null;
  let invokes=0,receiptDigest=null,resultDigest=null,scopeVerified=false,receiptVerified=false;
  function cleanup(safe){
    if(!safe||!rootIdentity)return;
    try{if(dirId(root)!==rootIdentity)return;if(moduleIdentity){const x=bytesAt(modulePath,32*1024);if(x.identity!==moduleIdentity||x.digest!==moduleDigest)return;unlinkSync(modulePath);}rmdirSync(root);cleaned=true;}catch{}
  }
  try{
    // Only the existing host-owned synthetic repo is created. Its internal
    // opaque grant never leaves this process; MCP child gets no repo location.
    git=await createGitStatusReadonlyCandidate({fixtureOnly:true,profile:'fixture-loopback-git-status-v1'});
    const g=git.grant,requestId=id();
    const scope=Object.freeze({actorId:g.actorId,projectId:g.projectId,sessionId:g.sessionId,journalId:g.journalId});
    const expiresAt=g.expiresAt,wall=Date.now(),mono=performance.now(),budget=expiresAt-wall;if(budget<=0)deny();
    const intentDigest=hash(json(['axis/mcp-git-status/intent-v1',scope.actorId,scope.projectId,scope.sessionId,scope.journalId,g.grantId,requestId,'tools/call',TOOL,INPUT_DIGEST,OUTPUT_DIGEST,expiresAt]));
    const grant=Object.freeze({authority:AUTHORITY,scope,requestId,action:'tools/call',tool:TOOL,inputSchemaDigest:INPUT_DIGEST,outputSchemaDigest:OUTPUT_DIGEST,intentDigest,expiresAt});
    root=mkdtempSync(join(realpathSync.native(tmpdir()),'axis-mcp-git-action-'));rootIdentity=dirId(root);modulePath=join(root,'server.mjs');
    const source=CHILD.replace('__FIXTURE__',json({scenario,requestId,intentDigest,inputDigest:INPUT_DIGEST,outputDigest:OUTPUT_DIGEST}));
    moduleDigest=hash(source);writeFileSync(modulePath,source,{flag:'wx',mode:0o600});const module=bytesAt(modulePath,32*1024);
    if(module.digest!==moduleDigest)deny();moduleIdentity=module.identity;
    if(scenario==='git_tamper')git.tamperForTest('config');
    function owned(){
      if(runtimeIdentity()!==runtime||dirId(root)!==rootIdentity)deny();
      const m=bytesAt(modulePath,32*1024),s=lstatSync(modulePath,{bigint:true});
      if(s.uid!==BigInt(process.getuid())||(s.mode&0o777n)!==0o600n||m.identity!==moduleIdentity||m.digest!==moduleDigest)deny();
    }
    function live(){const t=Date.now();if(revoked||t<wall||t>=expiresAt||performance.now()-mono>=budget)deny();}
    function sameScope(){
      if(git.grant!==g||!['actorId','projectId','sessionId','journalId'].every(k=>grant.scope[k]===g[k])||
        g.expiresAt!==grant.expiresAt||g.tool!=='apple-xcode-git'||g.action!=='status-counts')deny();
    }
    function receiptFor(result){return createHmac('sha256',key).update(json(['axis/mcp-git-status/receipt-v1',intentDigest,requestId,hash(json(result))])).digest('hex');}
    function execute(approved){
      if(approved!==grant||spent||active)return Promise.reject(Error('mcp_git_status_action_denied'));
      spent=true;try{live();owned();sameScope();}catch{state='not_dispatched';return Promise.reject(Error('mcp_git_status_action_denied'));}
      active=new Promise((resolve,reject)=>{
        let child,finished=false,stopping=false,deadline=null,hard=null,buffer=Buffer.alloc(0),total=0,stderr=0,accepted=null,validResponse=false;
        async function settle(ok,safe){
          if(finished)return;finished=true;clearTimeout(deadline);clearTimeout(hard);abort=null;
          if(!safe){child?.stdin.destroy();child?.stdout.destroy();child?.stderr.destroy();try{if(child?.connected)child.disconnect();}catch{}child?.unref();}
          if(!ok)git.revoke();
          try{await gitFlight;}catch{ok=false;}
          try{await git.close();}catch{ok=false;}
          cleanup(safe);
          try{live();sameScope();if(!scopeVerified||!receiptVerified)ok=false;}catch{ok=false;}
          key.fill(0);
          if(ok&&!revoked){state='committed';resolve(accepted);}else{state=burned?'unknown':'not_dispatched';receiptDigest=null;resultDigest=null;receiptVerified=false;reject(Error('mcp_git_status_action_denied'));}
        }
        function stop(){
          if(finished||stopping)return;stopping=true;git.revoke();
          if(child?.pid){try{process.kill(-child.pid,'SIGKILL');}catch{try{child.kill('SIGKILL');}catch{}}}
          child?.stdin.destroy();hard=setTimeout(()=>{void settle(false,false);},STOP);
        }
        abort=stop;
        async function invoke(wire){
          try{
            live();if(stopping||finished||burned||typeof wire!=='string'||Buffer.byteLength(wire)>MAX)deny();
            const m=parse(Buffer.from(wire));if(!exact(m,['type','name','requestId','intentDigest','inputDigest','outputDigest'])||
              m.type!=='axis-fixture-invoke-v1'||m.name!==TOOL||!equal(m.requestId,requestId)||!equal(m.intentDigest,intentDigest)||
              !equal(m.inputDigest,INPUT_DIGEST)||!equal(m.outputDigest,OUTPUT_DIGEST))deny();
            owned();live();sameScope();scopeVerified=true;burned=true;state='burned';invokes++;
            gitFlight=git.execute(g);const result=await gitFlight;
            live();if(stopping||finished||!exact(result,['authority','tool','action','staged','modified','untracked','readOnlyFixture'])||
              result.authority!=='synthetic_project_real_git_status_candidate'||result.tool!=='apple-xcode-git'||result.action!=='status-counts'||result.readOnlyFixture!==true||
              git.status().executions!==1)deny();
            accepted=counts({staged:result.staged,modified:result.modified,untracked:result.untracked});
            sameScope();resultDigest=hash(json(accepted));receiptDigest=receiptFor(accepted);
            if(!child.connected)deny();child.send(json({type:'axis-fixture-receipt-v1',requestId,intentDigest,counts:accepted,receiptDigest}),err=>{if(err)stop();});
          }catch{stop();}
        }
        function frame(b){
          live();if(stopping||finished||validResponse||!accepted||!receiptDigest)deny();
          sameScope();if(!equal(receiptDigest,receiptFor(accepted))||!equal(resultDigest,hash(json(accepted))))deny();
          parseMCPGitStatusFixtureResult(b,{receiptDigest,counts:accepted});receiptVerified=true;validResponse=true;child.stdin.end();
        }
        try{
          child=spawn(NODE,[modulePath],{cwd:root,env:{},shell:false,detached:true,stdio:['pipe','pipe','pipe','ipc'],serialization:'json'});childLaunched=true;
          child.stdin.on('error',stop);child.stdout.on('error',stop);child.stderr.on('error',stop);child.on('error',stop);
          child.on('message',wire=>{void invoke(wire);});
          child.stdout.on('data',b=>{if(stopping||finished)return;try{
            total+=b.length;if(total>CHANNEL)deny();buffer=Buffer.concat([buffer,b]);while(true){const n=buffer.indexOf(10);if(n<0)break;if(n>MAX)deny();const line=buffer.subarray(0,n);buffer=buffer.subarray(n+1);frame(line);}if(buffer.length>MAX)deny();
          }catch{stop();}});
          child.stderr.on('data',b=>{stderr+=b.length;if(stderr>4096)stop();});
          child.once('close',(code,signal)=>{childClosed=true;if(finished)return;let ok=false;try{owned();live();ok=validResponse&&!stopping&&buffer.length===0&&code===0&&!signal&&burned&&invokes===1&&git.status().executions===1;}catch{}void settle(ok,true);});
          deadline=setTimeout(stop,Math.max(1,Math.ceil(Math.min(expiresAt-Date.now(),budget-(performance.now()-mono)))));
          const req={jsonrpc:'2.0',id:1,method:'tools/call',params:{name:TOOL,arguments:{},_meta:{[VM]:VERSION,[CM]:{},[CI]:CLIENT,[IM]:intentDigest,[RM]:requestId}}};
          live();child.stdin.write(json(req)+'\n');
        }catch{if(child)stop();else void settle(false,true);}
      });return active;
    }
    function revoke(){if(state==='committed')return;revoked=true;git.revoke();abort?.();}
    function close(){if(closeFlight)return closeFlight;revoke();closeFlight=(async()=>{
      if(active){try{await active;}catch{}}
      else{await git.close();cleanup(!childLaunched||childClosed);key.fill(0);if(state==='prepared')state='not_dispatched';}
    })();return closeFlight;}
    return Object.freeze({grant,execute,revoke,close,status:()=>Object.freeze({state,spent,revoked,burned,invokes,gitExecutions:git.status().executions,gitClosed:git.status().closed,childClosed,cleaned,scopeVerified,receiptVerified,
      receiptDigest:state==='committed'?receiptDigest:null,resultDigest:state==='committed'?resultDigest:null})});
  }catch(error){try{await git?.close();}finally{cleanup(true);key.fill(0);}throw error;}
}
