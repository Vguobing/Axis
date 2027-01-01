#!/usr/bin/env python3
"""Read-only, intentionally fail-closed local release artifact preflight.

No package installation, archive extraction, app/Node execution, network or
credential lookups. The input is one explicitly selected local .app, never
an IPA/DMG/archive. A blocker-free *future* preflight would not itself grant
release authorization; production trust/provisioning/notarization, complete
compliance and actual installation/upgrade acceptance are not implemented.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import struct
import subprocess
import selectors
import time
from xml.parsers.expat import ExpatError

APP_ID = 'com.axis.local.axisClient'
HELPER_ID = 'com.axis.local.hostHelper'
NODE_VERSION = '24.24.0'
LICENSE_SHA = '0d3371e921ea91519c5fb046f169eb2fb3ac3a9cee53d06a7e87604425dc491b'
LICENSE_LENGTH = 157609
AXIS_LICENSE_LENGTH = 1065
AXIS_LICENSE_SHA = '1e78b209ee8d149dac6dab028eac4f5b0220bc42fbfefd5fb04c59fe239977e7'
# Pinned reviewed public notice/asset bytes, not blanket license approval.
# A source notice change requires explicit evidence review and a pin update.
THIRD_PARTY_NOTICE_LENGTH = 1595
THIRD_PARTY_NOTICE_SHA = '4890362367adf64b7fe1f8209aa99dc5fdf97c4d5b0f5f07eb6300ba2571fa3f'
ORCA_LICENSE_LENGTH = 1070
ORCA_LICENSE_SHA = 'ff1b611f80580d49f4b97e93a97b24eb050b0671b26b8afe16341fab699112f3'
HEX64 = re.compile('[0-9a-f]{64}')
MODULES = tuple(sorted(('host-manager.mjs','lifecycle.mjs','server.mjs','store.mjs','workbench.mjs',
    'directory_project_admin.mjs','directory_project_registry.mjs','local_model_inventory.mjs',
    'local_model_inventory_admin.mjs','native_model_qa_admin.mjs','provider_account_admin.mjs',
    'remote_pairing.mjs','remote_control.mjs','remote_certificate.mjs','remote_listener.mjs',
    'remote_store_bridge.mjs','remote_store_bridge_v2.mjs','remote_device_identity_registry.mjs',
    'remote_device_list_v2.mjs','remote_device_identity_contract.mjs','remote_transport.mjs',
    'remote_workspace_guard_schema.mjs')))
NODE_LIBS = ('/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation',
             '/System/Library/Frameworks/Security.framework/Versions/A/Security',
             '/usr/lib/libc++.1.dylib','/usr/lib/libSystem.B.dylib')
PORTABLE_FIELDS = ('format','channel','platform','architecture','minimum-os','app-id','helper-id',
                   'team','source','version','build','node-version','node-path','node-sha256',
                   'node-length','entry-path','closure-sha256','runtime-suffix')

class Invalid(ValueError):
    pass

class UniqueDict(dict):
    def __setitem__(self, key, value):
        if key in self: raise Invalid('duplicate')
        super().__setitem__(key, value)

def unique_pairs(rows):
    result = UniqueDict()
    for k, v in rows: result[k] = v
    return result

def need(value):
    if not value: raise Invalid('invalid')

def stat_id(s):
    return (s.st_dev, s.st_ino, s.st_mode, s.st_uid, s.st_nlink, s.st_size,s.st_mtime_ns,s.st_ctime_ns)

class Bundle:
    """No path taken from artifact metadata is used as a pathname."""
    def __init__(self, path):
        raw=os.fspath(path);need(isinstance(raw,str) and raw.startswith('/') and all(part not in ('','.','..') for part in raw.split('/')[1:]))
        self.root=Path(raw)
        need(self.root.is_absolute() and self.root.suffix=='.app')
        need(self.root.resolve(strict=True)==self.root)
        need(stat.S_ISDIR(self.root.lstat().st_mode) and not self.root.is_symlink())
        self.root_identity=stat_id(self.root.lstat())
    def fixed(self, rel, directory=False):
        need(rel and not rel.startswith('/') and all(p not in ('','.','..') for p in rel.split('/')))
        path=self.root
        for i,p in enumerate(rel.split('/')):
            path=path/p
            st=path.lstat()
            if i<len(rel.split('/'))-1 or directory: need(stat.S_ISDIR(st.st_mode))
            else: need(stat.S_ISREG(st.st_mode) and st.st_nlink==1)
        need(stat_id(self.root.lstat())==self.root_identity)
        return path
    def read(self, rel, cap):
        path=self.fixed(rel); before=path.lstat(); need(0<before.st_size<=cap)
        with os.fdopen(os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK),'rb') as f:
            need(stat_id(os.fstat(f.fileno()))==stat_id(before))
            data=f.read(cap+1); need(len(data)==before.st_size)
            need(stat_id(os.fstat(f.fileno()))==stat_id(before))
        need(stat_id(self.fixed(rel).lstat())==stat_id(before)); return data
    def digest(self, rel, cap):
        path=self.fixed(rel); before=path.lstat(); need(0<before.st_size<=cap)
        with os.fdopen(os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK),'rb') as f:
            need(stat_id(os.fstat(f.fileno()))==stat_id(before))
            h=hashlib.sha256(); count=0
            while True:
                chunk=f.read(1024*1024)
                if not chunk:break
                count+=len(chunk); need(count<=before.st_size); h.update(chunk)
            need(count==before.st_size and stat_id(os.fstat(f.fileno()))==stat_id(before))
        need(stat_id(self.fixed(rel).lstat())==stat_id(before)); return count,h.hexdigest()

def plist(bundle, rel):
    value=plistlib.loads(bundle.read(rel,1024*1024),dict_type=UniqueDict)
    need(isinstance(value,dict)); return value

def expected_version(version):
    m=re.fullmatch(r'0\.0\.([1-9][0-9]{0,8})',version)
    need(m is not None); return m[1]

def os_number(v):
    need(isinstance(v,str) and re.fullmatch(r'[0-9]{1,3}\.[0-9]{1,3}(\.[0-9]{1,3})?',v))
    p=[int(x) for x in v.split('.')]; p+=(3-len(p))*[0]
    need(p[1]<256 and p[2]<256); return p[0]<<16 | p[1]<<8 | p[2]

def check_metadata(info, expected, executable, identifier, floor, min_key, add):
    for k,v,code in (('CFBundleIdentifier',identifier,'BUNDLE_ID'),
        ('CFBundleExecutable',executable,'EXECUTABLE_NAME'),('CFBundlePackageType','APPL','PACKAGE_TYPE'),
        ('CFBundleShortVersionString',expected['version'],'VERSION'),('CFBundleVersion',expected['build'],'BUILD'),
        ('AxisSourceRevision',expected['revision'],'SOURCE_REVISION'),('AxisBuildChannel',expected['channel'],'CHANNEL')):
        if info.get(k)!=v: add(code)
    try:
        minimum=os_number(info.get(min_key)); need(minimum>=floor)
        return minimum
    except (Invalid,TypeError): add('MINIMUM_OS'); return None

def mach(bundle,rel):
    """Read bounded 64-bit Mach-O headers/load commands; never execute them."""
    path=bundle.fixed(rel); before=path.lstat(); need(32<=before.st_size<=1024**3)
    with os.fdopen(os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK),'rb') as f:
        need(stat_id(os.fstat(f.fileno()))==stat_id(before))
        header=f.read(8); fatmagic,n=struct.unpack('>II',header)
        if fatmagic in (0xcafebabe,0xcafebabf):
            need(1<=n<=8); fmt='>IIQQII' if fatmagic==0xcafebabf else '>IIIII'; width=struct.calcsize(fmt)
            entries=[]
            for _ in range(n):
                data=f.read(width);need(len(data)==width)
                cpu,subtype,off,size,align,*reserved=struct.unpack(fmt,data)
                need(off>=8+n*width and size>=32 and off+size<=before.st_size and align<=31 and off%(1<<align)==0)
                need(not any(off<old+length and old<off+size for _,old,length in entries)); entries.append((cpu,off,size))
        else: entries=[(None,0,before.st_size)]
        out={}
        for declared,off,size in entries:
            f.seek(off); raw=f.read(32);need(len(raw)==32)
            magic,cpu,subtype,kind,ncmds,cmdbytes,flags,reserved=struct.unpack('<8I',raw)
            need(magic==0xfeedfacf and kind==2 and cpu in (0x01000007,0x0100000c) and (declared is None or cpu==declared))
            need(cpu not in out and 1<=ncmds<=4096 and 8<=cmdbytes<=min(4*1024**2,size-32))
            commands=f.read(cmdbytes);need(len(commands)==cmdbytes)
            at=0; minimum=[]; loads=[]; rpaths=[]; linkers=[]; alternate=False
            for _ in range(ncmds):
                need(at+8<=cmdbytes); cmd,length=struct.unpack_from('<II',commands,at)
                need(length>=8 and length%8==0 and at+length<=cmdbytes)
                blob=commands[at:at+length];at+=length
                if cmd==0x32:
                    need(length>=24);_,_,platform,minos,sdk,ntools=struct.unpack_from('<6I',blob)
                    need(length==24+ntools*8);minimum.append((platform,minos))
                elif cmd in (0x24,0x25):
                    need(length==16);minimum.append((1 if cmd==0x24 else 2,struct.unpack_from('<I',blob,8)[0]))
                if cmd in (0xc,0xe,0x8000001c,0x80000018,0x8000001f,0x80000023,0x20,0xd):
                    need(length>=12); nameoff=struct.unpack_from('<I',blob,8)[0]
                    need((24 if cmd in (0xc,0x80000018,0x8000001f,0x80000023,0x20,0xd) else 12)<=nameoff<length)
                    end=blob.find(b'\0',nameoff);need(end>nameoff);name=blob[nameoff:end].decode('ascii')
                    if cmd==0xc: loads.append(name)
                    elif cmd==0xe:linkers.append(name)
                    elif cmd==0x8000001c:rpaths.append(name)
                    else:alternate=True
            need(at==cmdbytes and len(minimum)==1)
            out[cpu]={'platform':minimum[0][0],'minos':minimum[0][1],'loads':loads,'rpaths':rpaths,'linkers':linkers,'alternate':alternate}
        need(stat_id(os.fstat(f.fileno()))==stat_id(before))
    need(stat_id(bundle.fixed(rel).lstat())==stat_id(before));return out

def check_mach(rows, platform, minimum, arm_only=False):
    need(0x0100000c in rows and (not arm_only or len(rows)==1))
    need(all(r['platform']==platform and (minimum is None or r['minos']<=minimum) for r in rows.values()))

def seal_scope(bundle):
    """Check bounded bundle tree without following any relative link.

    Legitimate framework links may be relative and internal. Absolute links,
    lexical escapes, additional volume mounts, hard-linked/special files or
    excessive inventories deny the signing tool invocation. This is a local
    preflight for a quiescent staged artifact, not adversarial race isolation.
    """
    dev=bundle.root.lstat().st_dev; pending=[(bundle.root,0)]; count=0
    while pending:
        directory,depth=pending.pop(); need(depth<=32)
        with os.scandir(directory) as entries:
            for entry in entries:
                count+=1;need(count<=20000); info=entry.stat(follow_symlinks=False)
                need(info.st_dev==dev)
                if stat.S_ISLNK(info.st_mode):
                    target=os.readlink(entry.path);need(not os.path.isabs(target))
                    resolved=os.path.normpath(os.path.join(directory,target))
                    need(os.path.commonpath([str(bundle.root),resolved])==str(bundle.root))
                elif stat.S_ISDIR(info.st_mode):pending.append((Path(entry.path),depth+1))
                else:need(stat.S_ISREG(info.st_mode) and info.st_nlink==1)
    need(stat_id(bundle.root.lstat())==bundle.root_identity)

def run_codesign(args,path):
    # No caller-controlled executable, no shell, no keychain/profile commands,
    # no output forwarded. This reads only an explicitly selected local object.
    deadline=time.monotonic()+45; cap=65536; data=bytearray()
    with subprocess.Popen(['/usr/bin/codesign',*args,str(path)],stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,stderr=subprocess.STDOUT,cwd='/',
        env={'PATH':'/usr/bin:/bin','LC_ALL':'C'}) as child:
        try:
            with selectors.DefaultSelector() as selector:
                selector.register(child.stdout,selectors.EVENT_READ)
                while True:
                    remaining=deadline-time.monotonic()
                    need(remaining>0 and selector.select(remaining))
                    chunk=os.read(child.stdout.fileno(),min(8192,cap-len(data)+1))
                    if not chunk:break
                    data.extend(chunk);need(len(data)<=cap)
            remaining=deadline-time.monotonic();need(remaining>0)
            return child.wait(timeout=remaining),bytes(data)
        except BaseException:
            child.kill();child.wait();raise


def check_seal(path,identifier,team,add,display=run_codesign):
    try:
        status,raw=display(['-dv','--verbose=4'],path);need(status==0)
        lines=raw.decode('utf-8','replace').splitlines()
        ids=[x[11:] for x in lines if x.startswith('Identifier=')]
        teams=[x[15:] for x in lines if x.startswith('TeamIdentifier=')]
        if ids!=[identifier]:add('SIGNATURE_ID')
        if any(x=='Signature=adhoc' or '(adhoc)' in x for x in lines):add('ADHOC_SIGNATURE')
        if team is None or teams!=[team]:add('SIGNATURE_TEAM_UNVERIFIED')
        if display(['--verify','--deep','--strict'],path)[0]!=0:add('SIGNATURE_INVALID')
        if team and display(['--verify','--strict','-R=anchor apple generic and identifier "'+identifier+'" and certificate leaf[subject.OU] = "'+team+'"'],path)[0]!=0:
            add('APPLE_TEAM_REQUIREMENT_FAILED')
    except (OSError,Invalid,subprocess.SubprocessError):add('SIGNATURE_UNAVAILABLE_OR_UNSIGNED')

def check_portable_manifest(raw,expected):
    need(len(raw)<=4096 and all(c==10 or 32<=c<=126 for c in raw) and raw.endswith(b'\n'))
    lines=raw.decode('ascii')[:-1].split('\n');need(len(lines)==len(PORTABLE_FIELDS))
    d={}
    for k,row in zip(PORTABLE_FIELDS,lines):
        need(row.startswith(k+'='));d[k]=row[len(k)+1:]
    values={'format':'axis-portable-host-v1','channel':'portable-release','platform':'macos','architecture':'arm64',
        'minimum-os':'13.5','app-id':APP_ID,'helper-id':HELPER_ID,'team':expected['team'],
        'source':expected['revision'],'version':expected['version'],'build':expected['build'],
        'node-version':NODE_VERSION,'node-path':'Contents/MacOS/AxisNode','entry-path':'Contents/Resources/host/host-manager.mjs',
        'runtime-suffix':'Library/Application Support/com.axis.local.hostHelper/runtime'}
    need(all(d[k]==v for k,v in values.items()))
    need(HEX64.fullmatch(d['node-sha256']) and HEX64.fullmatch(d['closure-sha256']))
    need(re.fullmatch('[1-9][0-9]{0,9}',d['node-length']) and int(d['node-length'])<=1024**3)
    return d

def check_closure(raw,expected,helper):
    value=json.loads(raw,object_pairs_hook=unique_pairs,parse_constant=lambda _: (_ for _ in ()).throw(Invalid('number')))
    need(isinstance(value,dict) and set(value)=={'format','sourceRevision','hostVersion','architecture','minOS','files'})
    need(value['format']=='axis-host-source-closure-v1' and value['sourceRevision']==expected['revision'] and
         value['hostVersion']==expected['version'] and value['architecture']=='arm64' and value['minOS']=='13.5')
    need(isinstance(value['files'],list) and len(value['files'])==len(MODULES))
    prefix='Contents/Resources/host/'
    need(sorted(p.name for p in helper.fixed(prefix[:-1],True).iterdir())==list(MODULES))
    for name,row in zip(MODULES,value['files']):
        need(isinstance(row,dict) and set(row)=={'path','length','sha256'})
        need(row['path']==prefix+name and type(row['length']) is int and 0<row['length']<=8*1024**2 and
            isinstance(row['sha256'],str) and HEX64.fullmatch(row['sha256']))
        need(helper.digest(prefix+name,8*1024**2)==(row['length'],row['sha256']))

def audit(path,expected):
    blockers=[]
    def add(code):
        if code not in blockers:blockers.append(code)
    def scoped(prefix): return lambda code:add(prefix+code)
    def trycheck(code,fn):
        try:return fn()
        except (OSError,Invalid,ValueError,TypeError,KeyError,AttributeError,struct.error,plistlib.InvalidFileException,OverflowError,subprocess.SubprocessError,ExpatError,RecursionError):
            add(code);return None
    # Permanent explicit stops until trusted production verifiers and actual
    # final artifact acceptance (and their independent tests) are implemented.
    for code in ('RELEASE_PROVENANCE_UNVERIFIED','COMPLETE_LICENSE_SBOM_UNVERIFIED','INSTALL_UPDATE_ROLLBACK_UNVERIFIED'):
        add(code)
    if not expected['team']:add('EXPECTED_DISTRIBUTION_TEAM_NOT_CONFIGURED')
    is_mac=expected['platform']=='macos'
    for code in (('MACOS_NOTARIZATION_STAPLE_UNVERIFIED','MACOS_PRODUCTION_PORTABLE_TRUST_UNVERIFIED') if is_mac else
                 ('IOS_PROVISIONING_SIGNATURE_ENTITLEMENTS_UNVERIFIED','IOS_TESTFLIGHT_DEVICE_ACCEPTANCE_UNVERIFIED')):add(code)
    app=trycheck('APP_PATH_UNSAFE_OR_MISSING',lambda:Bundle(path));
    if app is None:return sorted(blockers)
    try:
        seal_scope(app)
    except (OSError,Invalid,ValueError):
        add('APP_TREE_LINK_OR_INVENTORY_UNSAFE');return sorted(blockers)
    rel='Contents/' if is_mac else ''
    info=trycheck('APP_INFO_INVALID_OR_MISSING',lambda:plist(app,rel+'Info.plist'))
    floor=os_number('13.5' if is_mac else '15.0');exe='Axis' if is_mac else 'Runner';minimum=None
    if info is not None:
        minimum=check_metadata(info,expected,exe,APP_ID,floor,'LSMinimumSystemVersion' if is_mac else 'MinimumOSVersion',scoped('APP_'))
        if not is_mac and (info.get('CFBundleSupportedPlatforms')!=['iPhoneOS'] or info.get('UIDeviceFamily')!=[1,2]):add('IOS_DEVICE_PLATFORM_MISMATCH')
    binary=trycheck('APP_MACHO_INVALID_OR_MISSING',lambda:mach(app,rel+('MacOS/' if is_mac else '')+exe))
    if binary is not None:trycheck('APP_ARCH_OR_MACHO_PLATFORM_MISMATCH',lambda:check_mach(binary,1 if is_mac else 2,minimum,not is_mac))
    check_seal(app.root,APP_ID,expected['team'],scoped('APP_'))
    resource=rel+('Resources/' if is_mac else '')
    trycheck('AXIS_LICENSE_MISSING_OR_MISMATCH',lambda:need(app.digest(resource+'LICENSE',AXIS_LICENSE_LENGTH)==(AXIS_LICENSE_LENGTH,AXIS_LICENSE_SHA)))
    for name in ('THIRD_PARTY_NOTICES.md','axis-sbom.json'):
        trycheck('RELEASE_NOTICE_OR_SBOM_MISSING',lambda name=name:app.digest(resource+name,16*1024**2))
    trycheck('THIRD_PARTY_NOTICE_MISSING_OR_MISMATCH',
        lambda:need(app.digest(resource+'THIRD_PARTY_NOTICES.md',THIRD_PARTY_NOTICE_LENGTH)
            ==(THIRD_PARTY_NOTICE_LENGTH,THIRD_PARTY_NOTICE_SHA)))
    # The physical Flutter asset path is fixed per platform; the macOS
    # framework's symlink aliases must not be followed by Bundle.digest.
    assets=('Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/' if is_mac
        else 'Frameworks/App.framework/flutter_assets/')
    trycheck('ORCA_LICENSE_ASSET_MISSING_OR_MISMATCH',
        lambda:need(app.digest(assets+'assets/licenses/ORCA-MIT.txt',ORCA_LICENSE_LENGTH)
            ==(ORCA_LICENSE_LENGTH,ORCA_LICENSE_SHA)))
    if not is_mac:
        # Presence isn't a verified Apple-signed provisioning profile; do not
        # decode user device lists or entitlements in this preflight.
        trycheck('IOS_EMBEDDED_PROFILE_MISSING',lambda:app.fixed('embedded.mobileprovision'))
        return sorted(blockers)
    helper_path=trycheck('MACOS_HELPER_MISSING_OR_UNSAFE',lambda:app.fixed('Contents/Helpers/AxisHost.app',True))
    if helper_path is None:return sorted(blockers)
    helper=trycheck('MACOS_HELPER_PATH_UNSAFE',lambda:Bundle(helper_path))
    if helper is None:return sorted(blockers)
    hi=trycheck('HELPER_INFO_INVALID_OR_MISSING',lambda:plist(helper,'Contents/Info.plist'))
    hmin=None
    if hi is not None:
        hmin=check_metadata(hi,expected,'AxisHost',HELPER_ID,floor,'LSMinimumSystemVersion',scoped('HELPER_'))
        # Do not return or open the contents of former developer paths.
        if 'AxisNodePath' in hi or 'AxisRuntimePath' in hi:add('HELPER_LEGACY_PATH_KEYS_FORBIDDEN')
    hb=trycheck('HELPER_MACHO_INVALID_OR_MISSING',lambda:mach(helper,'Contents/MacOS/AxisHost'))
    if hb is not None:trycheck('HELPER_ARCH_OR_PLATFORM_MISMATCH',lambda:check_mach(hb,1,hmin,True))
    check_seal(helper.root,HELPER_ID,expected['team'],scoped('HELPER_'))
    node='Contents/MacOS/AxisNode'; nb=trycheck('EMBEDDED_NODE_MISSING_OR_INVALID',lambda:mach(helper,node))
    if nb is not None:
        def nodecheck():
            check_mach(nb,1,floor,True);v=nb[0x0100000c]
            need(v['minos']==floor and tuple(v['loads'])==NODE_LIBS and v['linkers']==['/usr/lib/dyld'] and not v['rpaths'] and not v['alternate'])
            need(helper.fixed(node).lstat().st_mode&0o111)
        trycheck('EMBEDDED_NODE_ARCH_DEPENDENCY_OR_MINOS_MISMATCH',nodecheck)
        trycheck('NODE_SIGNATURE_INPUT_UNSAFE',lambda:check_seal(helper.fixed(node),'node',expected['team'],scoped('NODE_')))
    def licensecheck():need(helper.digest('Contents/Resources/Node-LICENSE',LICENSE_LENGTH)==(LICENSE_LENGTH,LICENSE_SHA))
    trycheck('NODE_LICENSE_MISSING_OR_MISMATCH',licensecheck)
    # Proposed fixed staging names, not a claim that current launcher opens
    # or trusts them. This preflight never consumes paths embedded in manifest.
    manifest=trycheck('PORTABLE_MANIFEST_MISSING_OR_MISMATCH',lambda:check_portable_manifest(helper.read('Contents/Resources/AxisPortableHost.manifest',4096),expected))
    closure=trycheck('HOST_CLOSURE_MISSING_OR_INVALID',lambda:helper.read('Contents/Resources/source-closure.json',128*1024))
    if closure is not None:trycheck('HOST_CLOSURE_CONTENT_MISMATCH',lambda:check_closure(closure,expected,helper))
    if manifest is not None:
        def bindings():
            need(helper.digest(node,1024**3)==(int(manifest['node-length']),manifest['node-sha256']))
            need(closure is not None and hashlib.sha256(closure).hexdigest()==manifest['closure-sha256'])
        trycheck('PORTABLE_MANIFEST_ARTIFACT_BINDING_MISMATCH',bindings)
    return sorted(blockers)

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--app',required=True);p.add_argument('--platform',choices=['macos','ios'],required=True)
    p.add_argument('--version',required=True);p.add_argument('--revision',required=True);p.add_argument('--channel',choices=['preview','stable'],required=True)
    p.add_argument('--team',help='explicit expected public Apple Team ID; no identity discovery')
    a=p.parse_args()
    try:
        need(re.fullmatch('[0-9a-f]{40}',a.revision));need(a.team is None or re.fullmatch('[A-Z0-9]{10}',a.team))
        expected={'platform':a.platform,'version':a.version,'build':expected_version(a.version),'revision':a.revision,'channel':a.channel,'team':a.team}
        blockers=audit(a.app,expected)
    except (Invalid,ValueError,OSError,TypeError,RuntimeError,ExpatError):
        blockers=['INVALID_OR_UNVERIFIABLE_AUDIT_INPUT']
    # No absolute input path, tool outputs, profile contents or keys in JSON.
    print(json.dumps({'format':'axis-release-artifact-preflight-v1','platform':a.platform,'ready':False,'blockers':blockers},sort_keys=True))
    return 1

if __name__=='__main__':raise SystemExit(main())
