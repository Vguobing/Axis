// Developer-only isolated A04/A12 candidate. Not a production tool adapter or
// filesystem sandbox. Only its own fresh toy repository can be inspected.
import {spawn,spawnSync} from 'node:child_process';
import {createHash,randomUUID,randomBytes} from 'node:crypto';
import {constants,lstatSync,fstatSync,realpathSync,readFileSync,writeFileSync,mkdirSync,
  mkdtempSync,rmSync,readdirSync,openSync,closeSync,symlinkSync,linkSync} from 'node:fs';
import {join,dirname} from 'node:path';
import {tmpdir} from 'node:os';
import {performance} from 'node:perf_hooks';

const TOOL='/Applications/Xcode.app/Contents/Developer/usr/bin/git';
const SHA='5a2701e55d3e440d1dea1ede8a5444eebdcd238fc620f205fe2b7b43269ddc65';
const TEAM='59GAB85EFG',CDHASH='c17d4dd452c4f27bbf4cdd8a875de609348e37b5';
const AUTHORITY='synthetic_project_real_git_status_candidate';
const CONFIG='[core]\n\trepositoryformatversion = 0\n\tfilemode = true\n\tbare = false\n\tlogallrefupdates = true\n';
const LIMIT=16*1024,TTL=1800,DEADLINE=1500;
const sha=b=>createHash('sha256').update(b).digest('hex');
const deny=()=>{throw Error('git_status_candidate_denied');};
const exact=(o,ks)=>o&&Object.getPrototypeOf(o)===Object.prototype&&Reflect.ownKeys(o).length===ks.length&&ks.every(k=>Object.hasOwn(Object.getOwnPropertyDescriptor(o,k)??{},'value'));
const id=()=>randomBytes(32).toString('hex');
function identity(st){return [st.dev,st.ino,st.uid,st.mode,st.nlink,st.birthtimeNs,st.mtimeNs,st.ctimeNs,st.size].map(String).join(':');}
function trustedTool(){
  if(process.platform!=='darwin'||realpathSync.native(TOOL)!==TOOL)deny();
  let p=TOOL;const lineage=[];
  while(true){
    const s=lstatSync(p,{bigint:true}),file=p===TOOL;
    if(s.uid!==0n||s.isSymbolicLink()||(s.mode&0o002n)!==0n||(file?(!s.isFile()||!(s.mode&0o111n)||s.nlink!==1n):!s.isDirectory()))deny();
    lineage.push(identity(s));if(p==='/')break;p=dirname(p);
  }
  if(sha(readFileSync(TOOL))!==SHA)deny();
  return lineage.join('|');
}
function toolSignature(){
  const before=trustedTool(),env={PATH:'/usr/bin:/bin',LANG:'C',LC_ALL:'C'};
  const verify=spawnSync('/usr/bin/codesign',['--verify','--strict','--all-architectures','-R=anchor apple and identifier "com.apple.git"',TOOL],{env,encoding:'utf8',timeout:5000,maxBuffer:LIMIT});
  if(verify.error||verify.status!==0)deny();
  const detail=spawnSync('/usr/bin/codesign',['-dv','--verbose=4',TOOL],{env,encoding:'utf8',timeout:5000,maxBuffer:LIMIT});
  if(detail.error||detail.status!==0)deny();
  const lines=(detail.stderr+'\n'+detail.stdout).split('\n');
  for(const [k,v] of [['Identifier','com.apple.git'],['TeamIdentifier',TEAM],['CDHash',CDHASH]]){
    if(lines.filter(s=>s.startsWith(k+'=')).length!==1||!lines.includes(k+'='+v))deny();
  }
  if(trustedTool()!==before)deny();return before;
}
function ownedDir(p){const s=lstatSync(p,{bigint:true});if(!s.isDirectory()||s.isSymbolicLink()||s.uid!==BigInt(process.getuid())||(s.mode&0o777n)!==0o700n||realpathSync.native(p)!==p)deny();return s.dev+':'+s.ino;}
function snapshot(root){
  const rows=[];let bytes=0,count=0;
  function walk(p,rel,depth){
    if(depth>24||++count>256)deny();const s=lstatSync(p,{bigint:true});
    if(s.uid!==BigInt(process.getuid())||s.isSymbolicLink()||(s.mode&0o022n)!==0n)deny();
    let digest=null;
    if(s.isDirectory()){
      if(realpathSync.native(p)!==p)deny();
      // Every entry is visited, including all .git metadata.
      for(const name of readdirSync(p).sort())walk(join(p,name),rel+'/'+name,depth+1);
    }else{
      if(!s.isFile()||s.nlink!==1n||s.size>1024n*1024n)deny();
      const fd=openSync(p,constants.O_RDONLY|constants.O_NOFOLLOW);
      try{if(identity(fstatSync(fd,{bigint:true}))!==identity(s))deny();const b=readFileSync(fd);bytes+=b.length;if(bytes>4*1024*1024||BigInt(b.length)!==s.size||identity(fstatSync(fd,{bigint:true}))!==identity(s))deny();digest=sha(b);}finally{closeSync(fd);}
    }
    if(identity(lstatSync(p,{bigint:true}))!==identity(s))deny();
    rows.push([rel,identity(s),digest]);
  }
  walk(root,'',0);return sha(JSON.stringify(rows));
}
function gitEnv(home,empty,repo,git){return {
  PATH:empty,HOME:home,XDG_CONFIG_HOME:home,LANG:'C',LC_ALL:'C',TZ:'UTC',
  GIT_DIR:git,GIT_WORK_TREE:repo,GIT_EXEC_PATH:empty,GIT_CONFIG_NOSYSTEM:'1',
  GIT_CONFIG_GLOBAL:'/dev/null',GIT_CONFIG_SYSTEM:'/dev/null',GIT_CONFIG_COUNT:'0',
  GIT_OPTIONAL_LOCKS:'0',GIT_TERMINAL_PROMPT:'0',GIT_ATTR_NOSYSTEM:'1',
  GIT_ALLOW_PROTOCOL:'',GIT_PROTOCOL_FROM_USER:'0',GIT_NO_LAZY_FETCH:'1',GIT_NO_REPLACE_OBJECTS:'1',
};}
function args(git,repo){
  return ['--no-pager','--no-optional-locks','--git-dir='+git,'--work-tree='+repo,
    '-c','core.hooksPath=/dev/null','-c','core.fsmonitor=false','-c','core.untrackedCache=false',
    '-c','core.splitIndex=false','-c','core.attributesFile=/dev/null','-c','core.excludesFile=/dev/null',
    '-c','core.pager=','-c','diff.external=','-c','submodule.recurse=false','-c','protocol.allow=never',
    '-c','credential.helper=','-c','gc.auto=0','-c','maintenance.auto=false','-c','commit.gpgSign=false',
    '-c','user.name=Axis Fixture','-c','user.email=axis-fixture@example.invalid'];
}
export function parseSyntheticGitStatusCountsForTest(out){
  if(!Buffer.isBuffer(out)||out.length>LIMIT)deny();
  const text=out.toString('utf8');
  if(Buffer.from(text,'utf8').compare(out)!==0||!text.endsWith('\0'))deny();
  const records=text.slice(0,-1).split('\0'),seen=new Set();let staged=0,modified=0,untracked=0;
  // Only the three fixed fixture names are expected; never return names/raw
  // stdout or accept instructions from tool output.
  for(const r of records){
    if(r.length<4||r[2]!==' ')deny();
    const code=r.slice(0,2),name=r.slice(3);if(seen.has(name))deny();seen.add(name);
    if(code==='A '&&name==='staged.txt')staged++;
    else if(code===' M'&&name==='tracked.txt')modified++;
    else if(code==='??'&&name==='untracked.txt')untracked++;
    else deny();
  }
  if(staged!==1||modified!==1||untracked!==1)deny();
  return {staged,modified,untracked};
}
function runStatus({repo,env,argv,onChild}){
  return new Promise((resolve,reject)=>{
    let out=[],n=0,err=0,failed=false;
    const child=spawn(TOOL,argv,{cwd:repo,env,stdio:['ignore','pipe','pipe'],shell:false,detached:true});
    const kill=()=>{failed=true;try{process.kill(-child.pid,'SIGKILL');}catch{try{child.kill('SIGKILL');}catch{}}};
    onChild(kill);
    const timer=setTimeout(kill,DEADLINE);
    child.stdout.on('data',b=>{n+=b.length;if(n>LIMIT)kill();else out.push(b);});
    child.stderr.on('data',b=>{err+=b.length;if(err>0)kill();});
    child.on('error',()=>{failed=true;});
    child.once('close',(code,signal)=>{clearTimeout(timer);onChild(null);if(failed||code!==0||signal||err)reject(Error('git_status_candidate_denied'));else resolve(Buffer.concat(out));});
  });
}
export async function createGitStatusReadonlyCandidate(options={}){
  if(!exact(options,['fixtureOnly','profile'])||options.fixtureOnly!==true||options.profile!=='fixture-loopback-git-status-v1')deny();
  // No caller-controlled executable/path/argv/env or production registry.
  const toolIdentity=toolSignature();let root,rootId,repo,git,active=null,kill=null,revoked=false,spent=false,closed=false,closeFlight=null;
  let executions=0;
  function cleanup(){if(root&&rootId){try{if(ownedDir(root)===rootId)rmSync(root,{recursive:true,force:true});}catch{}}}
  try{
    root=mkdtempSync(join(realpathSync.native(tmpdir()),'axis-git-status-candidate-'));rootId=ownedDir(root);
    repo=join(root,'repo');git=join(repo,'.git');const home=join(root,'home'),empty=join(root,'empty');
    for(const p of [repo,home,empty])mkdirSync(p,{mode:0o700});
    const env=gitEnv(home,empty,repo,git),prefix=args(git,repo);
    function setup(command){
      if(trustedTool()!==toolIdentity||ownedDir(root)!==rootId)deny();
      const r=spawnSync(TOOL,[...prefix,...command],{cwd:repo,env,encoding:'utf8',timeout:3000,maxBuffer:LIMIT});
      if(r.error||r.status!==0||trustedTool()!==toolIdentity)deny();
    }
    // Setup is deliberately separate from the one authorized read; only toy
    // fixture bytes are ever written. Never accept commands from callers.
    setup(['init','--quiet','--initial-branch=axis-fixture','--template='+empty]);
    writeFileSync(join(git,'config'),CONFIG,{mode:0o600});
    writeFileSync(join(repo,'tracked.txt'),'initial fixture\n',{mode:0o600});
    setup(['add','--','tracked.txt']);setup(['commit','--quiet','-m','synthetic fixture baseline']);
    writeFileSync(join(repo,'tracked.txt'),'changed fixture\n');
    writeFileSync(join(repo,'staged.txt'),'staged fixture\n',{mode:0o600});setup(['add','--','staged.txt']);
    writeFileSync(join(repo,'untracked.txt'),'untracked fixture\n',{mode:0o600});
    if(readFileSync(join(git,'config'),'utf8')!==CONFIG)deny();
    const baseline=snapshot(root),wall=Date.now(),mono=performance.now(),expiresAt=wall+TTL;
    const grant=Object.freeze({authority:AUTHORITY,actorId:'fixture-'+randomUUID(),projectId:id(),sessionId:id(),journalId:id(),grantId:id(),tool:'apple-xcode-git',action:'status-counts',expiresAt});
    function unchanged(){
      if(ownedDir(root)!==rootId||trustedTool()!==toolIdentity||snapshot(root)!==baseline||
        readFileSync(join(git,'config'),'utf8')!==CONFIG)deny();
    }
    function allowed(){
      const t=Date.now();if(revoked||closed||t<wall||t>=expiresAt||performance.now()-mono>=TTL)deny();unchanged();
    }
    async function execute(approved){
      if(approved!==grant||spent||active)deny();spent=true;
      allowed();executions++;
      const command=['status','--porcelain=v1','-z','--untracked-files=all','--ignore-submodules=all','--no-renames'];
      active=runStatus({repo,env,argv:[...prefix,...command],onChild:k=>{kill=k;}});
      try{
        const raw=await active;allowed();
        const result=parseSyntheticGitStatusCountsForTest(raw);allowed();
        return Object.freeze({authority:AUTHORITY,tool:'apple-xcode-git',action:'status-counts',...result,readOnlyFixture:true});
      }finally{try{unchanged();}finally{active=null;kill=null;}}
    }
    function revoke(){revoked=true;kill?.();}
    function close(){if(closeFlight)return closeFlight;revoke();closed=true;closeFlight=(async()=>{try{await active;}catch{}finally{cleanup();}})();return closeFlight;}
    // Trusted owner-only, fixed test attacks against this newly created toy
    // tree. This intentionally cannot receive paths or commands.
    function tamperForTest(kind){
      if(closed||spent||ownedDir(root)!==rootId)deny();
      if(kind==='config')writeFileSync(join(git,'config'),CONFIG+'[include]\n\tpath = /dev/null\n');
      else if(kind==='symlink')symlinkSync('tracked.txt',join(repo,'alias'));
      else if(kind==='hardlink')linkSync(join(repo,'tracked.txt'),join(repo,'alias'));
      else if(kind==='alternate'){mkdirSync(join(git,'objects','info'),{recursive:true});writeFileSync(join(git,'objects','info','alternates'),'/invalid-fixture-only\n');}
      else if(kind==='file')writeFileSync(join(repo,'tracked.txt'),'unexpected replacement\n');
      else if(kind==='submodule')writeFileSync(join(repo,'.gitmodules'),'fixture-only invalid config\n');
      else deny();
    }
    return Object.freeze({grant,execute,revoke,close,tamperForTest,status:()=>Object.freeze({executions,spent,revoked,closed})});
  }catch(e){cleanup();throw e;}
}
