#!/usr/bin/env python3
"""Future authorized signing step: after all six exact-ID runtime files are
signed, before outer app signing, create one fixed sealed resource. This never
signs, launches, reads models, accesses accounts/containers, or overwrites.
The final publisher manifest pins the *subsequently signed* outer CDHash.
"""
import hashlib, os, pathlib, plistlib, re, stat, subprocess, sys

ITEMS=(
 ("Frameworks/libAxisLocalLightInference.dylib","com.axis.local.chatRealPreview.guided.resource.runtime.inference"),
 ("Frameworks/libllama.1.dylib","com.axis.local.chatRealPreview.guided.resource.runtime.llama"),
 ("Frameworks/libggml.1.dylib","com.axis.local.chatRealPreview.guided.resource.runtime.ggml"),
 ("Frameworks/libggml-base.1.dylib","com.axis.local.chatRealPreview.guided.resource.runtime.ggml-base"),
 ("Frameworks/libomp.dylib","com.axis.local.chatRealPreview.guided.resource.runtime.omp"),
 ("Resources/CPU/libggml-cpu-apple_m1.so","com.axis.local.chatRealPreview.guided.resource.runtime.cpu"),
)
def require(condition):
    if not condition: raise RuntimeError("runtime seal gate refused; no identity or signature data printed")
def run(args):
    # No personal identity text or codesign logs leave this private operation.
    p=subprocess.run(args,stdout=subprocess.PIPE,stderr=subprocess.PIPE)
    require(p.returncode==0);return p.stdout,p.stderr
def same(a,b):
    return (a.st_dev,a.st_ino,a.st_size,a.st_uid,a.st_nlink,a.st_mode,a.st_mtime_ns,a.st_ctime_ns)==(b.st_dev,b.st_ino,b.st_size,b.st_uid,b.st_nlink,b.st_mode,b.st_mtime_ns,b.st_ctime_ns)
def main():
    require(len(sys.argv)==2)
    root=pathlib.Path(os.path.realpath(sys.argv[1]));require(re.fullmatch(r"/private/tmp/axis-native-real-chat-build\.[A-Za-z0-9]{6}/AxisLocalChatGuidedResourcePreview\.app",str(root)) is not None)
    require(root.is_dir() and root.stat().st_uid==os.getuid())
    result=["axis/native-local-chat-real-runtime-seal/v1\n"];team=None
    for relative,expected in ITEMS:
        path=root/"Contents"/relative;before=path.lstat();require(path==path.resolve() and stat.S_ISREG(before.st_mode) and before.st_uid==os.getuid() and before.st_nlink==1 and 0<before.st_size<=256*1024*1024)
        run(["/usr/bin/codesign","--verify","--strict","--all-architectures",str(path)])
        _,details=run(["/usr/bin/codesign","-dvvv",str(path)]);details=details.decode("utf-8")
        def one(pattern):
            matched=re.findall(pattern,details,re.M);require(len(matched)==1);return matched[0]
        require(one(r"^Identifier=([A-Za-z0-9.-]+)$")==expected)
        actual_team=one(r"^TeamIdentifier=([A-Z0-9]{10})$");require(team is None or team==actual_team);team=actual_team
        cdhash=one(r"^CDHash=([0-9a-f]{40})$");flags=one(r"^CodeDirectory .* flags=0x([0-9a-fA-F]+)\(")
        require(int(flags,16)&0x10000 and "Authority=Apple Development:" in details)
        ent,_=run(["/usr/bin/codesign","-d","--entitlements",":-",str(path)]);require(not ent.strip() or plistlib.loads(ent)=={})
        fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK);digest=hashlib.sha256()
        try:
            require(same(before,os.fstat(fd)))
            with os.fdopen(os.dup(fd),"rb") as stream:
                for chunk in iter(lambda:stream.read(65536),b""):digest.update(chunk)
            require(same(before,os.fstat(fd)) and same(before,path.lstat()))
        finally:os.close(fd)
        result.append(f"{relative} {expected} {cdhash} {digest.hexdigest()}\n")
    data="".join(result).encode("ascii");require(len(data)<=2048)
    parent=root/"Contents/Resources";require(parent==parent.resolve() and parent.stat().st_uid==os.getuid())
    dfd=os.open(parent,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW)
    try:
        fd=os.open("axis-real-runtime-seal-v1.txt",os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600,dir_fd=dfd)
        try:
            require(os.write(fd,data)==len(data));os.fsync(fd)
        finally:os.close(fd)
        os.fsync(dfd)
    finally:os.close(dfd)
    require((parent/"axis-real-runtime-seal-v1.txt").read_bytes()==data)
    print("PASS six exact already-signed runtime artifacts sealed; outer helper signing still required")
if __name__=="__main__":
    try:main()
    except Exception:sys.exit("Runtime resource seal refused or uncertain; do not retry or overwrite this package")
