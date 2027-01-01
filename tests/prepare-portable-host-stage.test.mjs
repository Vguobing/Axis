import test from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
const script=fileURLToPath(new URL('../scripts/prepare-portable-host-stage.py',import.meta.url));
const prefix='import runpy,sys,pathlib,tempfile,os,struct,hashlib\nm=runpy.run_path(sys.argv[1],run_name="stage_test")\n';
function python(code){
  const r=spawnSync('python3',['-c',prefix+code,script],{encoding:'utf8',env:{...process.env,PYTHONDONTWRITEBYTECODE:'1'},timeout:30000});
  assert.equal(r.status,0,r.stderr||r.error?.message);
}

test('offline portable stage rejects ambiguous checksum and signer metadata without invoking GPG',()=>{
  python(`
pin=m["PIN"]; sha=m["ARCHIVE_SHA"]; name=m["ARCHIVE_NAME"]
line=f"{sha}  {name}".encode()
head=b"-----BEGIN PGP SIGNED MESSAGE-----\\nHash: SHA256\\n\\n"
tail=b"-----BEGIN PGP SIGNATURE-----\\nfixture\\n-----END PGP SIGNATURE-----\\n"
assert m["parse_signed_sums"](head+line+b"\\n"+tail)==[line]
status=f"[GNUPG:] VALIDSIG {pin} 2026-12-09 1796804246 0 4 0 22 8 01 {pin}".encode()
assert m["parse_gpgv_status"](status).startswith("[GNUPG:] VALIDSIG")
def deny(fn,*args):
 try: fn(*args)
 except m["StageError"]: return
 raise AssertionError("unexpected acceptance")
for raw in [head+line+b"\\n"+line+b"\\n"+tail,head+b"0"*64+b"  "+name.encode()+b"\\n"+tail,head+line+b"\\n"+tail+b"extra",head+tail]:
 deny(m["parse_signed_sums"],raw)
for raw in [status.replace(pin.encode(),b"0"*40),status+b"\\n"+status,status.replace(b"2026-12-09",b"2026-12-10"),status+b"\\n[GNUPG:] BADSIG fixture"]:
 deny(m["parse_gpgv_status"],raw)
`);
});

test('offline pinned input rejects wrong length/hash, symlink, hardlink, nonregular and relative path',()=>{
  python(`
def deny(path,n,sha):
 try:
  with m["PinnedInput"](str(path),n,sha):pass
 except (m["StageError"],OSError):return
 raise AssertionError("unexpected acceptance")
with tempfile.TemporaryDirectory() as tmp:
 root=pathlib.Path(tmp);f=root/"fixture";data=b"test"
 f.write_bytes(data);sha=hashlib.sha256(data).hexdigest()
 with m["PinnedInput"](str(f),4,sha) as r: assert r.read()==data
 deny(f,5,sha);deny(f,4,"0"*64);deny(root,4,sha);deny("relative",4,sha)
 link=root/"sym";link.symlink_to(f);deny(link,4,sha)
 hard=root/"hard";os.link(f,hard);deny(f,4,sha);deny(hard,4,sha)
`);
});

test('offline archive path checks refuse traversal, wrong prefix, alias and absolute names',()=>{
  python(`
safe=m["safe_tar_name"]
assert str(safe("root/bin/node","root"))=="root/bin/node"
for bad in ["/root/bin/node","root/../node","root//node","other/node","root/./node","root\\\\node"]:
 try:safe(bad,"root")
 except m["StageError"]:continue
 raise AssertionError(bad)
`);
});

test('offline synthetic Mach-O shape rejects wrong minimum and unexpected RPATH',()=>{
  python(`
def command(code,name,offset):
 body=name.encode()+b"\\0";size=offset+len(body);size=(size+7)//8*8
 return struct.pack("<III",code,size,offset)+bytes(offset-12)+body+bytes(size-offset-len(body))
def data(minos,rpath=False):
 items=[struct.pack("<6I",0x32,24,1,minos,0xF0000,0)]
 items.extend(command(0xC,x,24) for x in m["SYSTEM_DYLIBS"])
 items.append(command(0xE,"/usr/lib/dyld",12))
 if rpath:items.append(command(0x8000001C,"/private",12))
 body=b"".join(items)
 return struct.pack("<8I",0xFEEDFACF,0x0100000C,0,2,len(items),len(body),0,0)+body
with tempfile.TemporaryDirectory() as tmp:
 f=pathlib.Path(tmp)/"fake-not-executable"
 f.write_bytes(data(0xD0500));assert m["macho_metadata"](f)["minOS"]=="13.5"
 for raw in [data(0xC0000),data(0xD0500,True)]:
  f.write_bytes(raw)
  try:m["macho_metadata"](f)
  except m["StageError"]:continue
  raise AssertionError("unexpected acceptance")
`);
});

test('independent local fixture Git snapshot validates from repo-less archive; altered bytes and version/dynamic drift rejected',()=>{
  python(`
import subprocess
with tempfile.TemporaryDirectory() as tmp:
 root=pathlib.Path(tmp);repo=root/"fixture-repo";repo.mkdir();home=root/"home";home.mkdir()
 env={"HOME":str(home),"PATH":"/usr/bin:/bin","LANG":"C","TMPDIR":tmp,
      "GIT_CONFIG_NOSYSTEM":"1","GIT_CONFIG_GLOBAL":"/dev/null","GIT_TERMINAL_PROMPT":"0","GIT_NO_REPLACE_OBJECTS":"1"}
 def git(*args):
  return subprocess.check_output([m["GIT"],"-C",str(repo),*args],env=env,stderr=subprocess.PIPE)
 git("init","--quiet")
 names=tuple("services/host/"+x for x in m["MODULES"])+m["METADATA"]
 for name in names:
  destination=repo/name;destination.parent.mkdir(parents=True,exist_ok=True)
  destination.write_bytes((m["ROOT"]/name).read_bytes())
 git("add","--",*names)
 git("-c","user.name=Axis Fixture","-c","user.email=axis-fixture@example.invalid","-c","commit.gpgSign=false",
     "commit","--quiet","-m","synthetic source fixture")
 commit=git("rev-parse","HEAD").decode("ascii").strip()
 assert len(commit)==40
 files=m["git_snapshot"](commit,env,repo=repo)
 version=m["validate_source"](files);assert version.startswith("0.0.")
 assert len(m["MODULES"])==22 and "remote_workspace_guard_schema.mjs" in m["MODULES"]
 assert not set(m["MODULES"]).intersection({"provider_recovery_runtime_fixture.mjs","remote_workspace_migration_v11.mjs","remote_workspace_schema_v11.mjs","remote_workspace_message_v2.mjs","ordinary_schema_evidence.mjs","portable_runtime_admission.mjs"})
 changed=dict(files);changed.pop("services/host/remote_workspace_guard_schema.mjs")
 try:m["validate_source"](changed)
 except m["StageError"] as e:assert str(e)=="source closure inventory mismatch"
 else:raise AssertionError("missing ordinary dependency accepted")
 changed=dict(files);changed["services/host/remote_workspace_schema_v11.mjs"]=b"fixture-only"
 try:m["validate_source"](changed)
 except m["StageError"] as e:assert str(e)=="source closure inventory mismatch"
 else:raise AssertionError("unreachable schema migration admitted to ordinary closure")
 bytes_=b"same size bytes";oid=hashlib.sha1(b"blob "+str(len(bytes_)).encode()+b"\\0"+bytes_).hexdigest().encode()
 assert m["git_blob_matches"](bytes_,oid)
 assert not m["git_blob_matches"](b"same size Bytes",oid)
 changed=dict(files);changed["apps/axis_client/pubspec.yaml"]=b"version: 0.0.1+1\\n"
 try:m["validate_source"](changed)
 except m["StageError"]:pass
 else:raise AssertionError("version mismatch accepted")
 changed=dict(files);changed["services/host/server.mjs"]+=b"\\nimport('./extra-fixture.mjs');\\n"
 try:m["validate_source"](changed)
 except m["StageError"]:pass
 else:raise AssertionError("unexpected dynamic import accepted")
 changed=dict(files);changed["services/host/server.mjs"]+=b"\\nrequire('unexpected');\\n"
 try:m["validate_source"](changed)
 except m["StageError"]:pass
 else:raise AssertionError("unexpected loader accepted")
 for invalid in [commit[:7],"f"*40]:
  try:m["git_snapshot"](invalid,env,repo=repo)
  except m["StageError"]:pass
  else:raise AssertionError("bad commit accepted")
 # Actual git archive export-subst mutates a blob without changing length.
 # The 11-byte format token expands to the 11-byte commit subject.
 source=repo/"services/host/server.mjs"
 source.write_bytes(source.read_bytes()+b"\\n// $Format:%s$\\n")
 (repo/".gitattributes").write_text("services/host/server.mjs export-subst\\n")
 git("add","--","services/host/server.mjs",".gitattributes")
 git("-c","user.name=Axis Fixture","-c","user.email=axis-fixture@example.invalid","-c","commit.gpgSign=false",
     "commit","--quiet","-m","fixture1234")
 altered=git("rev-parse","HEAD").decode("ascii").strip()
 try:m["git_snapshot"](altered,env,repo=repo)
 except m["StageError"] as e:assert str(e)=="source archive Git blob mismatch",str(e)
 else:raise AssertionError("same-length export substitution accepted")
`);
});
