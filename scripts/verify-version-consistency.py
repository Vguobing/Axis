#!/usr/bin/env python3
"""Read-only product version consistency; never builds, tags or installs.
Optional bundle is a generated artifact, not a release authorization or signature check.
"""
import argparse,json,plistlib,re,subprocess
from pathlib import Path
ROOT=Path(__file__).resolve().parent.parent

def mapping(text):
    match=re.fullmatch(r'0\.0\.([1-9][0-9]{0,8})\+([1-9][0-9]{0,8})',text)
    if not match or match[1]!=match[2]: raise ValueError('version/build sequence mismatch')
    n=int(match[1]);return (f'0.0.{n}',str(n),f'v0.0.{n:04d}')

def check_bundle(info,version,build,label,release=False,revision=None):
    if info.get('CFBundleShortVersionString')!=version or info.get('CFBundleVersion')!=build: raise ValueError('bundle version/build mismatch')
    if release and (info.get('AxisBuildChannel') not in ('preview','stable') or info.get('AxisSourceRevision')!=revision): raise ValueError('release channel/source revision mismatch')
    return 'release metadata matches tag (signature and artifact still require separate verification)' if release else 'local generated bundle metadata matches source, not a released package'

def main():
    p=argparse.ArgumentParser();p.add_argument('--bundle-plist',type=Path);p.add_argument('--release',action='store_true');a=p.parse_args()
    pub=(ROOT/'apps/axis_client/pubspec.yaml').read_text();matches=re.findall(r'^version:\s*(\S+)\s*$',pub,re.M)
    if len(matches)!=1: raise ValueError('missing or duplicate source version')
    version,build,label=mapping(matches[0]);host=json.loads((ROOT/'services/host/package.json').read_text())
    if host.get('version')!=version: raise ValueError('host source version mismatch')
    for platform in ('macos','ios'):
        info=plistlib.loads((ROOT/f'apps/axis_client/{platform}/Runner/Info.plist').read_bytes())
        if info.get('CFBundleShortVersionString')!='$(FLUTTER_BUILD_NAME)' or info.get('CFBundleVersion')!='$(FLUTTER_BUILD_NUMBER)':raise ValueError('Flutter bundle version mapping mismatch')
    if a.release and not a.bundle_plist:raise ValueError('release consistency requires explicitly selected generated bundle')
    print(f'{label} / {version}+{build} — source version consistency only')
    if a.bundle_plist:
        revision=None
        if a.release: revision=subprocess.check_output(['git','rev-parse','--verify',f'refs/tags/{label}^{{commit}}'],cwd=ROOT,text=True).strip()
        print(check_bundle(plistlib.loads(a.bundle_plist.read_bytes()),version,build,label,a.release,revision))
if __name__=='__main__':
    try:main()
    except (ValueError,KeyError,FileNotFoundError,subprocess.CalledProcessError) as e:raise SystemExit('Version consistency check failed: '+str(e))
