#!/usr/bin/env python3
import argparse, tempfile, os,sys,pathlib,subprocess,json,hashlib,stat,socket,http.client,sqlite3,time,signal,shutil
# Manual, explicit owner-approved QA only. Do not call from normal product or verify.sh.
# This option is a deliberate operator action, not a production authorization capability.
args_parser=argparse.ArgumentParser(description='ONE nonprivate local-only Ollama QA question; do not auto retry')
args_parser.add_argument('--model-file',required=True,type=pathlib.Path)
args_parser.add_argument('--execute-approved-local-test',action='store_true',required=True)
args=args_parser.parse_args()
root=pathlib.Path(tempfile.mkdtemp(prefix='axis-ollama-actual-qa-')).resolve()
print('Private QA directory: '+str(root),flush=True)
src=args.model_file; exe='/Applications/Ollama.app/Contents/Resources/ollama'
hash_expected='1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32'; size_expected=491400064
prompt='用一句话解释什么是 Git'; model='axis-qa-qwen:0.5b'; child=None; dispatched=False; db=None
for name in ('home','models','tmp'): (root/name).mkdir(mode=0o700)
fd=os.open(src,os.O_RDONLY|os.O_NOFOLLOW); h=hashlib.sha256(); count=0; copied=root/'model.gguf'
with os.fdopen(fd,'rb') as f, copied.open('xb') as out:
    st=os.fstat(f.fileno()); assert stat.S_ISREG(st.st_mode) and st.st_uid==os.getuid() and st.st_size==size_expected, 'model file identity'
    while True:
        b=f.read(2**20)
        if not b:break
        count+=len(b);h.update(b);out.write(b)
    out.flush();os.fsync(out.fileno())
assert count==size_expected and h.hexdigest()==hash_expected,'model weight digest';copied.chmod(0o400)
subprocess.run(['/usr/bin/codesign','--verify','--strict','-R=anchor apple generic and identifier "ai.ollama.ollama" and certificate leaf[subject.OU] = "3MU9H2V9Y9"',exe],check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
with socket.socket(socket.AF_INET,socket.SOCK_STREAM) as s:s.bind(('127.0.0.1',0));port=s.getsockname()[1]
assert port!=11434
addr=f'127.0.0.1:{port}';env={'HOME':str(root/'home'),'TMPDIR':str(root/'tmp'),'PATH':'/usr/bin:/bin','LANG':'C','OLLAMA_MODELS':str(root/'models'),'OLLAMA_HOST':addr,'OLLAMA_NO_CLOUD':'1','OLLAMA_KEEP_ALIVE':'0','OLLAMA_MAX_LOADED_MODELS':'1','OLLAMA_NUM_PARALLEL':'1','OLLAMA_CONTEXT_LENGTH':'1024'}
(root/'Modelfile').write_text('FROM '+str(copied)+'\nPARAMETER num_ctx 1024\nPARAMETER num_predict 128\n',encoding='utf-8')
def logline(msg):print(msg,flush=True)
def ask_http(method,path,payload=None,timeout=5,maxbytes=262144):
    if child is None or child.poll() is not None:raise RuntimeError('own daemon exited')
    con=http.client.HTTPConnection('127.0.0.1',port,timeout=timeout)
    try:
        data=None if payload is None else json.dumps(payload,ensure_ascii=False).encode()
        headers={'Connection':'close','Accept':'application/json'}
        if data is not None: headers['Content-Type']='application/json'
        con.request(method,path,body=data,headers=headers);resp=con.getresponse();raw=resp.read(maxbytes+1)
        if resp.status!=200 or len(raw)>maxbytes:raise RuntimeError('local API status/size '+str(resp.status))
        return json.loads(raw.decode('utf-8','strict'), object_pairs_hook=unique)
    finally:con.close()
def unique(pairs):
    z={}
    for k,v in pairs:
        if k in z:raise ValueError('duplicate key')
        z[k]=v
    return z
def verify_owned():
    assert child and child.poll() is None
    q=subprocess.run(['/usr/sbin/lsof','-nP','-a','-p',str(child.pid),'-iTCP:'+str(port),'-sTCP:LISTEN','-Fn'],capture_output=True,text=True)
    assert q.returncode==0 and [x[1:] for x in q.stdout.splitlines() if x.startswith('n')]==[addr], 'owned exact loopback listener not proven'
    snapshot=(root/'server.log').read_text(errors='replace');assert 'Ollama cloud disabled: true' in snapshot,'official local-only log missing'
def shutdown():
    if child and child.poll() is None:
        child.terminate()
        try:child.wait(timeout=7)
        except subprocess.TimeoutExpired:child.kill();child.wait(timeout=5)
try:
    db=sqlite3.connect(root/'receipt.sqlite');db.execute('PRAGMA synchronous=FULL');db.execute('CREATE TABLE attempt (id INTEGER PRIMARY KEY CHECK(id=1),state TEXT,model_sha TEXT,prompt TEXT,reply TEXT)');db.execute('INSERT INTO attempt VALUES(1,?,?,?,NULL)',('approved_preflight',hash_expected,prompt));db.commit()
    with (root/'server.log').open('wb') as log:
        child=subprocess.Popen([exe,'serve'],cwd=root,env=env,stdout=log,stderr=log,stdin=subprocess.DEVNULL)
        deadline=time.monotonic()+18
        while time.monotonic()<deadline:
            if child.poll() is not None:raise RuntimeError('own daemon startup failed')
            try:
                verify_owned(); v=ask_http('GET','/api/version');break
            except (OSError,AssertionError,RuntimeError):time.sleep(.25)
        else:raise RuntimeError('local-only startup/identity preflight failed')
        assert v.get('version')=='0.40.26', 'unexpected daemon version'
        assert ask_http('GET','/api/tags').get('models')==[], 'isolated catalog not empty'
        logline('PRECHECK: verified official signed version 0.40.26, own exact loopback, cloud disabled log, empty model directory')
        # Ollama official local GGUF import – fixed private filename, no model pull/push or cloud API.
        with (root/'import.log').open('wb') as imp:
            cp=subprocess.run([exe,'create',model,'-f',str(root/'Modelfile')],cwd=root,env=env,stdout=imp,stderr=imp,stdin=subprocess.DEVNULL,timeout=100)
        if cp.returncode:raise RuntimeError('local GGUF import failed, exit='+str(cp.returncode))
        verify_owned()
        tags=ask_http('GET','/api/tags').get('models'); assert isinstance(tags,list) and len(tags)==1 and tags[0].get('name')==model and tags[0].get('details',{}).get('format')=='gguf' and not any(k in tags[0] for k in ('remote_model','remote_host')), 'local model catalog verification'
        detail=ask_http('POST','/api/show',{'model':model}); assert detail.get('details',{}).get('format')=='gguf' and 'completion' in detail.get('capabilities',[]) and not any(k in detail for k in ('remote_model','remote_host')), 'local noncloud model metadata'
        blob=(root/'models'/'blobs'/('sha256-'+hash_expected)).resolve(); assert blob.is_relative_to(root/'models') and blob.is_file() and not blob.is_symlink() and blob.stat().st_size==size_expected, 'pinned copied blob absent'
        with blob.open('rb') as f: assert hashlib.file_digest(f,'sha256').hexdigest()==hash_expected,'copied model blob mismatch'
        mf=detail.get('modelfile','');assert isinstance(mf,str) and len(mf)<32768 and any(line.strip()=='FROM '+str(blob) for line in mf.splitlines()), 'actual show model source not bound to copied exact weight'
        logline('MODEL PROOF: exact Ollama show FROM private SHA-verified imported blob')
        caps=detail.get('capabilities',[]);assert 'thinking' not in caps,'thinking model not approved in this test'
        logline('MODEL: exact approved 491400064-byte GGUF imported; one local manifest, SHA-pinned, completion model')
        verify_owned()
        db.execute("UPDATE attempt SET state='burned' WHERE id=1 AND state='approved_preflight'");db.commit();dispatched=True
        logline('DISPATCH: one approved prompt; no retry')
        response=ask_http('POST','/api/chat',{'model':model,'messages':[{'role':'user','content':prompt}],'stream':False,'think':False,'keep_alive':0,'options':{'num_ctx':1024,'num_predict':128}},timeout=120,maxbytes=16384)
        message=response.get('message',{});answer=message.get('content'); assert response.get('model')==model and response.get('done') is True and response.get('done_reason') in ('stop','length') and message.get('role')=='assistant' and isinstance(answer,str) and answer.strip() and len(answer.encode())<=8192 and not any(k in response for k in ('remote_model','remote_host')) and not any(k in message for k in ('thinking','tool_calls')), 'invalid returned terminal scope'
        n=response.get('eval_count');assert isinstance(n,int) and 0<n<=128,'invalid generated count'
        db.execute("UPDATE attempt SET state='completed',reply=? WHERE id=1 AND state='burned'",(answer,));db.commit();db.close();db=sqlite3.connect(root/'receipt.sqlite');assert db.execute('SELECT state,model_sha,prompt,reply FROM attempt').fetchall()==[('completed',hash_expected,prompt,answer)]
        logline('RESULT: '+json.dumps({'state':'completed','reply':answer,'generated_tokens':n,'done_reason':response['done_reason'],'one_request':True,'local_only_flag_verified':True,'persisted_reopened':True,'os_egress_isolation_verified':False},ensure_ascii=False))
except Exception as e:
    if db and dispatched:
        try:db.execute("UPDATE attempt SET state='unknown' WHERE id=1 AND state='burned'");db.commit()
        except Exception:pass
    logline('FAILED: '+type(e).__name__+': '+str(e)+'; dispatched='+str(dispatched))
    sys.exit(2)
finally:
    if db:db.close()
    shutdown()
    # Only own disposable copy and imported blobs; leave private logs and one-message receipt for audit.
    for p in (root/'models',root/'home',root/'tmp'):
        if p.is_dir() and not p.is_symlink():shutil.rmtree(p)
    if copied.exists() and not copied.is_symlink():copied.unlink()
    logline('CLEANUP: own daemon stopped, private copied model removed; existing user daemon untouched')
