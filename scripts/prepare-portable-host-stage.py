#!/usr/bin/env python3
"""Offline developer input stage only; no install, launch, signing or release.
Accepts exact official Node 24.24.0 ARM64 release artifacts already obtained
from the official origins. Keeps original Node non-executable and never
produces a production manifest or a staged application ready to launch.
"""
import argparse
import hashlib
import io
import json
import os
import pathlib
import re
import shutil
import stat
import struct
import subprocess
import tarfile
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
NODE_VERSION = "24.24.0"
NODE_PREFIX = "node-v24.24.0-darwin-arm64"
ARCHIVE_NAME = NODE_PREFIX + ".tar.gz"
PIN = "5BE8A3F6C8A5C01D106C0AD820B1A390B168D356"
ARCHIVE_BYTES = 53188409
ARCHIVE_SHA = "a729e07b7a04780eaf657544ab0a6d6c25a64a06f835cbc4caf50d9fe4126e14"
SIGNED_BYTES = 3449
SIGNED_SHA = "c72c1756262c6a8e044c73da5773727c8a693a5d30122216afd2e13ffee52e18"
PUBLIC_KEY_BYTES = 623
PUBLIC_KEY_SHA = "067260a186848e8e35937eb8b1a3d5649d204f0153274b5f844b762dc5cea77a"
NODE_BYTES = 122846176
NODE_SHA = "83f766c7d54f39f0f8f99bf6ae4364c1db505399c2fb270155d3d975d2789c37"
LICENSE_BYTES = 157609
LICENSE_SHA = "0d3371e921ea91519c5fb046f169eb2fb3ac3a9cee53d06a7e87604425dc491b"
UPSTREAM_TEAM = "HX7739G8FX"
MIN_OS = "13.5"
SYSTEM_DYLIBS = (
    "/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation",
    "/System/Library/Frameworks/Security.framework/Versions/A/Security",
    "/usr/lib/libc++.1.dylib", "/usr/lib/libSystem.B.dylib",
)
MODULES = tuple(sorted((
    "host-manager.mjs","lifecycle.mjs","server.mjs","store.mjs","workbench.mjs",
    "directory_project_admin.mjs","directory_project_registry.mjs","local_model_inventory.mjs",
    "local_model_inventory_admin.mjs","native_model_qa_admin.mjs","provider_account_admin.mjs",
    "remote_pairing.mjs","remote_control.mjs","remote_certificate.mjs","remote_listener.mjs",
    "remote_store_bridge.mjs","remote_store_bridge_v2.mjs","remote_device_identity_registry.mjs",
    "remote_device_list_v2.mjs","remote_device_identity_contract.mjs","remote_transport.mjs",
    "remote_workspace_guard_schema.mjs",
)))
METADATA = ("services/host/package.json","apps/axis_client/pubspec.yaml","scripts/package-host-helper.sh")
GIT = "/usr/bin/git"
GPGV = "/opt/homebrew/bin/gpgv"
GPG = "/opt/homebrew/bin/gpg"
CODESIGN = "/usr/bin/codesign"

class StageError(ValueError):
    pass

def require(ok, message):
    if not ok:
        raise StageError(message)

def digest(data):
    return hashlib.sha256(data).hexdigest()

def canonical(value):
    return (json.dumps(value,sort_keys=True,ensure_ascii=True,separators=(",",":"))+"\n").encode("ascii")

def same_file(a,b):
    return (a.st_dev,a.st_ino,a.st_size,a.st_uid,a.st_nlink,a.st_mtime_ns,a.st_ctime_ns)==(b.st_dev,b.st_ino,b.st_size,b.st_uid,b.st_nlink,b.st_mtime_ns,b.st_ctime_ns)

class PinnedInput:
    def __init__(self,name,length,sha):
        self.path=pathlib.Path(name)
        require(self.path.is_absolute(),"input must be an explicit absolute path")
        self.length,self.sha=length,sha
        self.fd=None
    def __enter__(self):
        before=self.path.lstat()
        require(stat.S_ISREG(before.st_mode) and before.st_nlink==1 and before.st_uid==os.getuid() and before.st_size==self.length,"unsafe input identity or size")
        self.fd=os.fdopen(os.open(self.path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK),"rb")
        try:
            self.before=os.fstat(self.fd.fileno())
            require(same_file(before,self.before),"input changed opening")
            self.revalidate()
            return self.fd
        except BaseException:
            self.fd.close();raise
    def revalidate(self):
        self.fd.seek(0)
        require(hashlib.file_digest(self.fd,"sha256").hexdigest()==self.sha,"pinned input SHA mismatch")
        require(same_file(self.before,os.fstat(self.fd.fileno())) and same_file(self.before,self.path.lstat()),"input identity changed")
        self.fd.seek(0)
    def __exit__(self,*exc):
        try:
            if exc[0] is None:self.revalidate()
        finally:self.fd.close()

def write_private(path, data):
    fd=os.open(path,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600)
    with os.fdopen(fd,"wb") as f:
        f.write(data);f.flush();os.fsync(f.fileno())
    path.chmod(0o400)

def checksum_rows(body):
    rows=[line for line in body.split(b"\n") if line]
    require(rows and all(re.fullmatch(rb"[0-9a-f]{64}  [A-Za-z0-9._/-]+",line) for line in rows),"signed checksum syntax")
    names=[line[66:] for line in rows]
    require(len(names)==len(set(names)),"duplicate signed checksum")
    target=[line for line in rows if line[66:]==ARCHIVE_NAME.encode("ascii")]
    require(target==[(ARCHIVE_SHA+"  "+ARCHIVE_NAME).encode("ascii")],"signed archive SHA mismatch")
    return rows

def parse_signed_sums(raw):
    header=b"-----BEGIN PGP SIGNED MESSAGE-----\nHash: SHA256\n\n"
    marker=b"-----BEGIN PGP SIGNATURE-----\n"
    require(raw.startswith(header) and raw.count(marker)==1 and raw.endswith(b"-----END PGP SIGNATURE-----\n"),"signed checksum framing")
    body,_=raw[len(header):].split(marker)
    return checksum_rows(body)

def parse_gpgv_status(raw):
    require(len(raw)<=16384,"gpgv status bound")
    try: lines=raw.decode("ascii").splitlines()
    except UnicodeError: raise StageError("gpgv status encoding")
    expected=f"[GNUPG:] VALIDSIG {PIN} 2026-12-09 1796804246 0 4 0 22 8 01 {PIN}"
    valid=[x for x in lines if x.startswith("[GNUPG:] VALIDSIG ")]
    require(valid==[expected],"unexpected release signer or signature date")
    require(not any(x.startswith("[GNUPG:] "+bad) for x in lines for bad in ("BADSIG ","ERRSIG ","NO_PUBKEY ","EXPSIG ","EXPKEYSIG ","REVKEYSIG ")),"bad signature status")
    return expected

def run_tool(args,env,timeout=30):
    try: r=subprocess.run(args,env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=timeout,check=False)
    except (OSError,subprocess.TimeoutExpired):raise StageError("offline verification tool unavailable or timed out")
    require(r.returncode==0,"offline verification tool rejected")
    require(len(r.stdout)<=16*1024*1024 and len(r.stderr)<=1024*1024,"tool output bound")
    return r.stdout

def verify_signature(signed,keyring,root,env):
    q=root/"verification";q.mkdir(mode=0o700);home=q/"gnupg";home.mkdir(mode=0o700)
    source=q/"SHASUMS256.txt.asc";key=q/"pinned-release-key.gpg"
    write_private(source,signed);write_private(key,keyring)
    status=run_tool([GPGV,"--homedir",str(home),"--keyring",str(key),"--status-fd","1",str(source)],env)
    verified=parse_gpgv_status(status)
    # gpgv establishes the exact verified signed bytes. Its installed build
    # does not output cleartext; independently extract/re-verify via gpg with
    # the same isolated pinned keyring, no automatic key retrieval. Compare
    # extracted rows to the canonical clearsigned body, not unsigned suffixes.
    try:
        clear=subprocess.run([GPG,"--no-options","--batch","--homedir",str(home),"--no-default-keyring",
                              "--keyring",str(key),"--no-auto-key-retrieve","--status-fd","2","--decrypt",str(source)],
                             env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=30,check=False)
    except (OSError,subprocess.TimeoutExpired):raise StageError("signed cleartext extraction unavailable")
    require(clear.returncode==0 and len(clear.stdout)<=16384 and len(clear.stderr)<=16384,"signed cleartext extraction failed")
    clear_status=b"\n".join(x for x in clear.stderr.splitlines() if x.startswith(b"[GNUPG:] "))
    require(parse_gpgv_status(clear_status)==verified,"cleartext signer mismatch")
    require(checksum_rows(clear.stdout)==parse_signed_sums(signed),"verified cleartext framing mismatch")
    # Disposable public key material only; retain no keyring or GPG writes
    # inside the stage output.
    shutil.rmtree(q)
    return verified

def safe_tar_name(name,prefix=None):
    p=pathlib.PurePosixPath(name)
    require(bool(p.parts) and not p.is_absolute() and "\\" not in name and all(x not in (".","..") for x in p.parts) and str(p)==name.rstrip("/"),"archive path escape or alias")
    if prefix is not None:require(p.parts[0]==prefix,"archive destination prefix")
    return p

def copy_node_members(f,root):
    wanted={NODE_PREFIX+"/bin/node":(root/"Contents/MacOS/AxisNode",NODE_BYTES,NODE_SHA),
            NODE_PREFIX+"/LICENSE":(root/"Contents/Resources/Node-LICENSE",LICENSE_BYTES,LICENSE_SHA)}
    seen=set();found=set();total=0
    with tarfile.open(fileobj=f,mode="r|gz") as tar:
        for m in tar:
            safe_tar_name(m.name,NODE_PREFIX)
            require(m.name not in seen and len(seen)<50000,"archive duplicate or member bound")
            seen.add(m.name);total+=m.size
            require(m.size>=0 and total<=1073741824,"archive advertised size bound")
            if m.name not in wanted:continue # Never extract arbitrary paths or links.
            dest,length,sha=wanted[m.name]
            require(m.isfile() and not m.issym() and not m.islnk() and m.size==length,"pinned archive member identity")
            source=tar.extractfile(m);require(source is not None,"missing archive member data")
            h=hashlib.sha256();count=0
            fd=os.open(dest,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600)
            with os.fdopen(fd,"wb") as out:
                while True:
                    chunk=source.read(1024*1024)
                    if not chunk:break
                    count+=len(chunk);require(count<=length,"archive member grew")
                    h.update(chunk);out.write(chunk)
                out.flush();os.fsync(out.fileno())
            require(count==length and h.hexdigest()==sha,"pinned archive member SHA mismatch")
            dest.chmod(0o400);found.add(m.name)
    require(found==set(wanted),"missing pinned archive member")

def macho_metadata(path):
    with path.open("rb") as f:
        header=f.read(32)
        require(len(header)==32,"Mach-O header")
        magic,cpu,subtype,filetype,ncmds,sz,flags,reserved=struct.unpack("<8I",header)
        require(magic==0xFEEDFACF and cpu==0x0100000C and subtype==0 and filetype==2 and 1<=ncmds<=1024 and 8<=sz<=4*1024*1024,"unsupported Mach-O executable")
        commands=f.read(sz);require(len(commands)==sz,"Mach-O command truncation")
    at=0;dylibs=[];minimum=[];linkers=[]
    for _ in range(ncmds):
        require(at+8<=sz,"Mach-O command bound")
        cmd,length=struct.unpack_from("<II",commands,at)
        require(length>=8 and length%8==0 and at+length<=sz,"Mach-O command length")
        blob=commands[at:at+length];at+=length
        if cmd==0x32: # LC_BUILD_VERSION
            require(length>=24,"build version length")
            _,_,platform,minos,sdk,ntools=struct.unpack_from("<6I",blob)
            require(length==24+8*ntools and platform==1,"build version platform")
            minimum.append(minos)
        if cmd in (0x0C,0x0E):
            require(length>=12,"load command length")
            off=struct.unpack_from("<I",blob,8)[0]
            require((24 if cmd==0x0C else 12)<=off<length,"load name offset")
            end=blob.find(b"\0",off)
            require(end>off,"load name termination")
            try:name=blob[off:end].decode("ascii")
            except UnicodeError:raise StageError("load name encoding")
            (dylibs if cmd==0x0C else linkers).append(name)
        # Reject all alternate dynamic library and search-path commands.
        require(cmd not in (0x8000001C,0x80000018,0x8000001F,0x80000023,0x20,0x0D,0x24),"unexpected Mach-O dependency or minimum command")
    require(at==sz and minimum==[0x000D0500] and linkers==["/usr/lib/dyld"] and tuple(dylibs)==SYSTEM_DYLIBS,"Mach-O minimum/dependency mismatch")
    return {"architecture":"arm64","minOS":MIN_OS,"systemDylibs":dylibs,"rpaths":[]}

def git_blob_matches(data,oid):
    return hashlib.sha1(b"blob "+str(len(data)).encode("ascii")+b"\0"+data).hexdigest().encode("ascii")==oid

def git_snapshot(commit,env,repo=ROOT):
    require(re.fullmatch(r"[0-9a-f]{40}",commit) is not None,"exact full source commit required")
    def git(*args):return run_tool([GIT,"-C",str(repo),*args],env)
    require(git("rev-parse","--verify",commit+"^{commit}").decode("ascii").strip()==commit,"source commit mismatch")
    paths=tuple("services/host/"+x for x in MODULES)+METADATA
    listing=git("ls-tree","-l","-r","-z",commit,"--",*paths)
    seen={}
    for row in listing.split(b"\0"):
        if not row:continue
        info,name=row.split(b"\t",1); mode,kind,oid,size=info.split()
        name=name.decode("ascii")
        require(name in paths and name not in seen and mode in (b"100644",b"100755") and kind==b"blob" and re.fullmatch(rb"[0-9a-f]{40}",oid) is not None and size.isdigit() and 0<int(size)<=1024*1024,"source tree entry invalid")
        seen[name]=(int(size),oid)
    require(set(seen)==set(paths) and sum(size for size,_ in seen.values())<=8*1024*1024,"source closure bound")
    archive=git("archive","--format=tar",commit,"--",*paths)
    files={}
    with tarfile.open(fileobj=io.BytesIO(archive),mode="r:") as tar:
        for m in tar:
            p=safe_tar_name(m.name)
            if m.isdir():
                require(any(pathlib.PurePosixPath(x).is_relative_to(p) for x in paths),"unexpected archive directory")
                continue
            require(m.name in seen and m.name not in files and m.isfile() and not m.issym() and not m.islnk() and m.size==seen[m.name][0],"source archive entry mismatch")
            data=tar.extractfile(m).read()
            require(len(data)==m.size and git_blob_matches(data,seen[m.name][1]),"source archive Git blob mismatch");files[m.name]=data
    require(set(files)==set(paths),"incomplete source archive")
    return files

def validate_source(files):
    require(set(files)==(set("services/host/"+name for name in MODULES)|set(METADATA)),"source closure inventory mismatch")
    def unique(pairs):
        out={}
        for key,value in pairs:
            require(key not in out,"duplicate host metadata field");out[key]=value
        return out
    version=json.loads(files[METADATA[0]],object_pairs_hook=unique)["version"]
    require(isinstance(version,str) and re.fullmatch(r"0\.0\.([1-9][0-9]{0,8})",version) is not None,"invalid host version")
    pub=files[METADATA[1]].decode("utf-8")
    matches=re.findall(r"^version:\s*(\S+)\s*$",pub,re.M)
    require(matches==[version+"+"+version.split(".")[-1]],"host/client version mismatch")
    pack=files[METADATA[2]].decode("utf-8")
    listed=re.findall(r"^for f in ([a-z0-9_. -]+); do$",pack,re.M)
    require(len(listed)==1 and sorted(listed[0].split())==list(MODULES),"package copy list differs from fixed closure")
    graph={}
    for name in MODULES:
        text=files["services/host/"+name].decode("utf-8")
        require(not re.search(r"\brequire\s*\(|\bcreateRequire\b|import\.meta\.resolve|\beval\s*\(|\bnew Function\s*\(",text),"unexpected dynamic source loader")
        refs=re.findall(r"(?:\bfrom\s*|\bimport\s+|new URL\()(['\"])([^'\"]+)\1",text)
        edges=set()
        for _,ref in refs:
            if ref.startswith("node:") or ref.startswith("http://127.0.0.1") or ref.startswith("https://127.0.0.1"):continue
            require(ref.startswith("./") and ref[2:] in MODULES,"source closure dependency unknown");edges.add(ref[2:])
        dyn=re.findall(r"\bimport\s*\(([^)]*)\)",text)
        if name=="server.mjs":
            require(dyn==["'./provider_recovery_runtime_fixture.mjs'","'node:sqlite'"] and "export async function startProviderAccountRecoveryFixture(" in text,"unexpected dynamic fixture import")
        else:require(not dyn,"unexpected dynamic source import")
        graph[name]=edges
    reachable=set();stack=["host-manager.mjs"]
    while stack:
        n=stack.pop()
        if n in reachable:continue
        reachable.add(n);stack.extend(graph[n])
    require(reachable==set(MODULES),"fixed static module closure mismatch")
    return version

def stage(args):
    require(os.uname().sysname=="Darwin" and os.uname().machine=="arm64","arm64 macOS staging only")
    # Never create a stage in a caller-supplied output directory or overwrite.
    root=pathlib.Path(tempfile.mkdtemp(prefix="axis-portable-host-input-stage-")).resolve()
    root.chmod(0o700)
    try:
        home=root/"home";home.mkdir(mode=0o700)
        env={"HOME":str(home),"PATH":"/usr/bin:/bin","LANG":"C","TMPDIR":str(home),
             "GIT_CONFIG_NOSYSTEM":"1","GIT_CONFIG_GLOBAL":"/dev/null","GIT_TERMINAL_PROMPT":"0","GIT_NO_REPLACE_OBJECTS":"1"}
        with PinnedInput(args.signed_shasums,SIGNED_BYTES,SIGNED_SHA) as f:signed=f.read()
        with PinnedInput(args.keyring,PUBLIC_KEY_BYTES,PUBLIC_KEY_SHA) as f:key=f.read()
        with PinnedInput(args.archive,ARCHIVE_BYTES,ARCHIVE_SHA) as archive:
            status=verify_signature(signed,key,root,env)
            files=git_snapshot(args.commit,env);version=validate_source(files)
            for rel in ("Contents","Contents/MacOS","Contents/Resources","Contents/Resources/host"):
                (root/rel).mkdir(mode=0o700)
            copy_node_members(archive,root)
        node=root/"Contents/MacOS/AxisNode"
        require(node.stat().st_mode&0o111==0,"staged Node must be non-executable")
        mach=macho_metadata(node)
        requirement='anchor apple generic and identifier "node" and certificate leaf[subject.OU] = "'+UPSTREAM_TEAM+'"'
        run_tool([CODESIGN,"--verify","--strict","-R="+requirement,str(node)],env)
        with PinnedInput(node,NODE_BYTES,NODE_SHA):pass
        records=[]
        for name in MODULES:
            rel="Contents/Resources/host/"+name;data=files["services/host/"+name]
            write_private(root/rel,data)
            records.append({"path":rel,"length":len(data),"sha256":digest(data)})
        closure={"format":"axis-host-source-closure-v1","sourceRevision":args.commit,"hostVersion":version,
                 "architecture":"arm64","minOS":MIN_OS,"files":records}
        closure_bytes=canonical(closure)
        write_private(root/"source-closure.json",closure_bytes)
        receipt={"format":"axis-portable-host-input-stage-v1","status":"development_stage_not_production",
                 "productionAllowed":False,"sourceRevision":args.commit,"hostVersion":version,
                 "nodeVersion":NODE_VERSION,"architecture":"arm64","minOS":MIN_OS,
                 "archive":{"name":ARCHIVE_NAME,"length":ARCHIVE_BYTES,"sha256":ARCHIVE_SHA},
                 "upstreamSignature":{"pgpStatus":status,"appleTeam":UPSTREAM_TEAM,"appleStrictVerified":True},
                 "node":{"path":"Contents/MacOS/AxisNode","length":NODE_BYTES,"sha256":NODE_SHA,"executable":False,"machO":mach},
                 "license":{"path":"Contents/Resources/Node-LICENSE","length":LICENSE_BYTES,"sha256":LICENSE_SHA},
                 "closure":{"path":"source-closure.json","sha256":digest(closure_bytes),"moduleCount":len(records)},
                 "finalSignedNodeSha256":None,"productionTeam":None,"productionManifest":None}
        write_private(root/"development-stage-receipt.json",canonical(receipt))
        shutil.rmtree(home)
        return root,receipt
    except BaseException:
        # The script owns only this newly created temp root. No source/user
        # paths are ever erased, changed or used as stage destinations.
        shutil.rmtree(root)
        raise

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--archive",required=True)
    p.add_argument("--signed-shasums",required=True)
    p.add_argument("--keyring",required=True)
    p.add_argument("--commit",required=True)
    args=p.parse_args()
    try:
        root,receipt=stage(args)
        print(json.dumps({"stagePath":str(root),"status":receipt["status"],"sourceRevision":receipt["sourceRevision"],"closureSha256":receipt["closure"]["sha256"]},sort_keys=True))
    except StageError as e:
        print("Portable host input stage rejected: "+str(e))
        return 2
    except (OSError,ValueError,tarfile.TarError,KeyError,TypeError):
        # No private input path/contents or tool diagnostics surfaced.
        print("Portable host input stage rejected.")
        return 2
    return 0

if __name__=="__main__":raise SystemExit(main())
