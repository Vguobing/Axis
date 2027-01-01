#!/usr/bin/env python3
"""Synthetic filesystem/metadata tests; no actual device, runtime or accounts."""
import importlib.util
import hashlib
import json
import os
from pathlib import Path
import plistlib
import struct
import subprocess
import tempfile
import unittest

SCRIPT=Path(__file__).resolve().parents[1]/'scripts/audit-release-artifact.py'
SPEC=importlib.util.spec_from_file_location('release_preflight',SCRIPT)
A=importlib.util.module_from_spec(SPEC);SPEC.loader.exec_module(A)

class Tests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(); self.root=Path(self.temp.name).resolve()
        self.app=self.root/'Axis.app';self.app.mkdir()
        self.e={'platform':'macos','version':'0.0.129','build':'129','revision':'a'*40,'channel':'preview','team':'A123456789'}
    def tearDown(self):self.temp.cleanup()
    def meta(self,identifier=A.APP_ID,exe='Axis',**extra):
        return {'CFBundleIdentifier':identifier,'CFBundleExecutable':exe,'CFBundlePackageType':'APPL',
            'CFBundleShortVersionString':self.e['version'],'CFBundleVersion':self.e['build'],
            'AxisSourceRevision':self.e['revision'],'AxisBuildChannel':self.e['channel'],
            'LSMinimumSystemVersion':'13.5',**extra}
    def write(self,relative,data):
        target=self.app/relative;target.parent.mkdir(parents=True,exist_ok=True);target.write_bytes(data);return target
    def test_metadata_old_or_demo_fails(self):
        b=[];m=self.meta(CFBundleShortVersionString='0.0.128',CFBundleVersion='128',AxisBuildChannel='local-development',LSMinimumSystemVersion='12.0',AxisSourceRevision='b'*40)
        self.assertIsNone(A.check_metadata(m,self.e,'Axis',A.APP_ID,A.os_number('13.5'),'LSMinimumSystemVersion',b.append))
        self.assertEqual(set(b),{'VERSION','BUILD','CHANNEL','MINIMUM_OS','SOURCE_REVISION'})
        with self.assertRaises(A.Invalid):A.expected_version('0.0.0129')
    def test_legacy_paths_and_unknown_evidence_fail_closed(self):
        self.write('Contents/Info.plist',plistlib.dumps(self.meta()))
        hp='Contents/Helpers/AxisHost.app/Contents/Info.plist'
        self.write(hp,plistlib.dumps(self.meta(A.HELPER_ID,'AxisHost',AxisNodePath='/DO_NOT_READ_NODE',AxisRuntimePath='/DO_NOT_READ_USER_DATA')))
        result=A.audit(self.app,self.e)
        for code in ('HELPER_LEGACY_PATH_KEYS_FORBIDDEN','APP_SIGNATURE_UNAVAILABLE_OR_UNSIGNED','EMBEDDED_NODE_MISSING_OR_INVALID','MACOS_NOTARIZATION_STAPLE_UNVERIFIED','RELEASE_PROVENANCE_UNVERIFIED'):
            self.assertIn(code,result)
        cli=subprocess.run([os.fsdecode(Path(os.sys.executable)),'-B',str(SCRIPT),'--app',str(self.app),'--platform','macos','--version','0.0.129','--revision','a'*40,'--channel','preview'],capture_output=True,text=True)
        self.assertEqual(cli.returncode,1);answer=json.loads(cli.stdout);self.assertFalse(answer['ready']);self.assertNotIn(str(self.root),cli.stdout);self.assertNotIn('DO_NOT_READ',cli.stdout)
    def test_unsafe_fixed_paths_do_not_follow_links(self):
        outside=self.root/'SECRET';outside.write_bytes(b'never read')
        (self.app/'Contents').mkdir();(self.app/'Contents'/'Info.plist').symlink_to(outside)
        with self.assertRaises(A.Invalid):A.plist(A.Bundle(self.app),'Contents/Info.plist')
        (self.app/'Contents'/'Info.plist').unlink();os.link(outside,self.app/'Contents'/'Info.plist')
        with self.assertRaises(A.Invalid):A.plist(A.Bundle(self.app),'Contents/Info.plist')
        with self.assertRaises(A.Invalid):A.Bundle(self.app).fixed('../SECRET')
        self.assertIn('APP_TREE_LINK_OR_INVENTORY_UNSAFE',A.audit(self.app,self.e))
        (self.app/'Contents'/'Info.plist').unlink()
        (self.app/'Contents'/'Info.plist').symlink_to('../../SECRET')
        self.assertIn('APP_TREE_LINK_OR_INVENTORY_UNSAFE',A.audit(self.app,self.e))
    def test_canonical_root_alias_denied(self):
        alias=self.root/'alias';alias.symlink_to(self.root,target_is_directory=True)
        with self.assertRaises(A.Invalid):A.Bundle(alias/'Axis.app')
        with self.assertRaises(A.Invalid):A.Bundle(self.root/'alias'/'..'/'Axis.app')
        with self.assertRaises(A.Invalid):A.Bundle(str(self.root)+'/./Axis.app')
        with self.assertRaises(A.Invalid):A.Bundle(str(self.root)+'//Axis.app')
    def test_axis_license_exact_pinned_bytes(self):
        # Synthetic metadata; only the approved public root license is copied.
        self.write('Contents/Info.plist',plistlib.dumps(self.meta()))
        name='Contents/Resources/LICENSE';self.write(name,b'invalid')
        self.assertIn('AXIS_LICENSE_MISSING_OR_MISMATCH',A.audit(self.app,self.e))
        public=(SCRIPT.parents[1]/'LICENSE').read_bytes()
        self.write(name,public);self.assertNotIn('AXIS_LICENSE_MISSING_OR_MISMATCH',A.audit(self.app,self.e))
        self.assertIn('COMPLETE_LICENSE_SBOM_UNVERIFIED',A.audit(self.app,self.e))
    def test_notice_and_orca_asset_require_exact_reviewed_bytes(self):
        notice=(SCRIPT.parents[1]/'THIRD_PARTY_NOTICES.md').read_bytes()
        orca=(SCRIPT.parents[1]/'apps/axis_client/assets/licenses/ORCA-MIT.txt').read_bytes()
        paths={
            'macos':('Contents/Resources/THIRD_PARTY_NOTICES.md',
                'Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/assets/licenses/ORCA-MIT.txt'),
            'ios':('THIRD_PARTY_NOTICES.md','Frameworks/App.framework/flutter_assets/assets/licenses/ORCA-MIT.txt'),
        }
        for platform,(notice_path,orca_path) in paths.items():
            with self.subTest(platform=platform):
                self.e['platform']=platform
                # Nonempty files with exactly the expected lengths cannot substitute
                # for the reviewed notice and license bytes.
                n=self.write(notice_path,b'x'*len(notice))
                o=self.write(orca_path,b'x'*len(orca))
                b=A.audit(self.app,self.e)
                self.assertIn('THIRD_PARTY_NOTICE_MISSING_OR_MISMATCH',b)
                self.assertIn('ORCA_LICENSE_ASSET_MISSING_OR_MISMATCH',b)
                cli=subprocess.run([os.sys.executable,'-B',str(SCRIPT),'--app',str(self.app),
                    '--platform',platform,'--version','0.0.129','--revision','a'*40,
                    '--channel','preview'],capture_output=True,text=True)
                self.assertEqual(cli.returncode,1)
                report=json.loads(cli.stdout)
                self.assertFalse(report['ready'])
                self.assertIn('THIRD_PARTY_NOTICE_MISSING_OR_MISMATCH',report['blockers'])
                self.assertIn('ORCA_LICENSE_ASSET_MISSING_OR_MISMATCH',report['blockers'])
                self.assertNotIn(str(self.root),cli.stdout)
                n.write_bytes(notice)
                b=A.audit(self.app,self.e)
                self.assertNotIn('THIRD_PARTY_NOTICE_MISSING_OR_MISMATCH',b)
                self.assertIn('ORCA_LICENSE_ASSET_MISSING_OR_MISMATCH',b)
                n.write_bytes(b'x'*len(notice));o.write_bytes(orca)
                b=A.audit(self.app,self.e)
                self.assertIn('THIRD_PARTY_NOTICE_MISSING_OR_MISMATCH',b)
                self.assertNotIn('ORCA_LICENSE_ASSET_MISSING_OR_MISMATCH',b)
                n.write_bytes(notice)
                b=A.audit(self.app,self.e)
                self.assertNotIn('THIRD_PARTY_NOTICE_MISSING_OR_MISMATCH',b)
                self.assertNotIn('ORCA_LICENSE_ASSET_MISSING_OR_MISMATCH',b)
                self.assertIn('COMPLETE_LICENSE_SBOM_UNVERIFIED',b)
                self.assertIn('RELEASE_NOTICE_OR_SBOM_MISSING',b)  # no SBOM
                n.unlink();o.unlink()
                b=A.audit(self.app,self.e)
                self.assertIn('THIRD_PARTY_NOTICE_MISSING_OR_MISMATCH',b)
                self.assertIn('ORCA_LICENSE_ASSET_MISSING_OR_MISMATCH',b)

    def test_duplicate_plist_fields_denied(self):
        self.write('Contents/Info.plist',b'<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleVersion</key><string>129</string><key>CFBundleVersion</key><string>130</string></dict></plist>')
        with self.assertRaises(A.Invalid):A.plist(A.Bundle(self.app),'Contents/Info.plist')
        self.assertIn('APP_INFO_INVALID_OR_MISSING',A.audit(self.app,self.e))
        self.write('Contents/Info.plist',b'<?xml version="1.0"?><plist><dict>')
        self.assertIn('APP_INFO_INVALID_OR_MISSING',A.audit(self.app,self.e))
    def test_mach_platform_arch_and_minimum(self):
        def binary(cpu,platform,minimum):
            lc=struct.pack('<6I',0x32,24,platform,minimum,minimum,0)
            return struct.pack('<8I',0xfeedfacf,cpu,0,2,1,len(lc),0,0)+lc
        rel='Contents/MacOS/Axis';data=binary(0x0100000c,1,A.os_number('13.5'))
        self.write(rel,data);m=A.mach(A.Bundle(self.app),rel);A.check_mach(m,1,A.os_number('13.5'),True)
        for cpu,platform,minimum in ((0x01000007,1,'13.5'),(0x0100000c,7,'13.5'),(0x0100000c,1,'14.0')):
            self.write(rel,binary(cpu,platform,A.os_number(minimum)))
            with self.assertRaises(A.Invalid):A.check_mach(A.mach(A.Bundle(self.app),rel),1,A.os_number('13.5'),True)
        self.write(rel,data[:-1]);
        with self.assertRaises(A.Invalid):A.mach(A.Bundle(self.app),rel)
    def test_signature_requires_expected_team_and_apple_anchor(self):
        out=b'Identifier=com.axis.local.axisClient\nSignature=adhoc\nTeamIdentifier=not set\n'
        def fake(args,path):return (0,out) if args[0]=='-dv' else (1,b'path hidden')
        b=[];A.check_seal(self.app,A.APP_ID,self.e['team'],b.append,fake)
        self.assertEqual(set(b),{'ADHOC_SIGNATURE','SIGNATURE_TEAM_UNVERIFIED','SIGNATURE_INVALID','APPLE_TEAM_REQUIREMENT_FAILED'})
        self.assertNotIn('path hidden',str(b))
    def test_manifest_binds_team_source_and_fixed_paths(self):
        fields=('axis-portable-host-v1','portable-release','macos','arm64','13.5',A.APP_ID,A.HELPER_ID,self.e['team'],self.e['revision'],self.e['version'],self.e['build'],A.NODE_VERSION,'Contents/MacOS/AxisNode','b'*64,'122846176','Contents/Resources/host/host-manager.mjs','c'*64,'Library/Application Support/com.axis.local.hostHelper/runtime')
        raw=''.join(k+'='+v+'\n' for k,v in zip(A.PORTABLE_FIELDS,fields)).encode()
        self.assertEqual(A.check_portable_manifest(raw,self.e)['node-version'],A.NODE_VERSION)
        for broken in (raw.replace(b'Contents/MacOS/AxisNode',b'/usr/local/node'),raw.replace(b'a'*40,b'd'*40),raw+b'team=extra\n',raw.replace(b'A123456789',b'Z987654321')):
            with self.assertRaises(A.Invalid):A.check_portable_manifest(broken,self.e)
    def test_host_closure_requires_guard_module_and_rejects_extra_schema_migration(self):
        prefix='Contents/Resources/host/'
        rows=[]
        for name in A.MODULES:
            data=('synthetic module: '+name).encode()
            self.write(prefix+name,data)
            rows.append({'path':prefix+name,'length':len(data),'sha256':hashlib.sha256(data).hexdigest()})
        raw=lambda:json.dumps({'format':'axis-host-source-closure-v1','sourceRevision':self.e['revision'],
            'hostVersion':self.e['version'],'architecture':'arm64','minOS':'13.5','files':rows}).encode()
        helper=A.Bundle(self.app)
        A.check_closure(raw(),self.e,helper)
        extra=self.write(prefix+'remote_workspace_migration_v11.mjs',b'fixture-only')
        with self.assertRaises(A.Invalid):A.check_closure(raw(),self.e,helper)
        extra.unlink()
        missing=self.app/(prefix+'remote_workspace_guard_schema.mjs')
        missing.unlink()
        with self.assertRaises(A.Invalid):A.check_closure(raw(),self.e,helper)
        rows[:]=[row for row in rows if row['path']!=prefix+'remote_workspace_guard_schema.mjs']
        with self.assertRaises(A.Invalid):A.check_closure(raw(),self.e,helper)
    def test_ios_cannot_claim_unsigned_fixture_ready(self):
        self.e['platform']='ios'
        self.write('Info.plist',plistlib.dumps(self.meta(exe='Runner',MinimumOSVersion='15.0',CFBundleSupportedPlatforms=['iPhoneOS'],UIDeviceFamily=[1,2])))
        b=A.audit(self.app,self.e)
        self.assertIn('IOS_PROVISIONING_SIGNATURE_ENTITLEMENTS_UNVERIFIED',b);self.assertIn('IOS_EMBEDDED_PROFILE_MISSING',b)
        self.assertIn('APP_SIGNATURE_UNAVAILABLE_OR_UNSIGNED',b);self.assertNotIn('APP_BUNDLE_ID',b)

if __name__=='__main__':unittest.main()
