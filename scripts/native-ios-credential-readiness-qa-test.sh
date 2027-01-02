#!/usr/bin/env bash
# Readiness-only independent app. Never runs on simulator/device or signs.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-ios-readiness-source-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
fixture=tests/ios-credential-readiness-qa
xcrun swiftc -parse-as-library -module-cache-path "$qa/cache" "$fixture/AxisCredentialReadinessQA.swift" "$fixture/AxisCredentialReadinessQA-test.swift" -o "$qa/probe"
"$qa/probe"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun swiftc -typecheck -target arm64-apple-ios15.0 -sdk "$sdk" -module-cache-path "$qa/ios-cache" "$fixture/AxisCredentialReadinessQA.swift" "$fixture/AxisCredentialReadinessQA-app.swift"
echo 'PASS: iPhoneOS readiness-only source typecheck'
# Optional independently linked unsigned artifact check. The artifact path is
# a Mac-only build stage, never the diagnostic app's device storage.
python3 - "$fixture" "${1:-}" <<'PYQA'
import pathlib,sys,plistlib,re
p=pathlib.Path(sys.argv[1])
info=plistlib.loads((p/'Info.plist').read_bytes())
base=plistlib.loads(pathlib.Path('tests/ios-credential-persistence-qa/Info.plist').read_bytes())
assert base['CFBundleVersion']=='2', 'original mutation QA build2 must remain separate'
assert info['CFBundleVersion']=='3'
assert info['CFBundleIdentifier']==base['CFBundleIdentifier']=='com.axis.qa.credentialPersistence.6b3d875d'
assert info['AxisCredentialPersistenceQAGroup']==base['AxisCredentialPersistenceQAGroup']=='$(AXIS_QA_ACCESS_GROUP)'
assert info['UIApplicationSceneManifest']['UIApplicationSupportsMultipleScenes'] is False
assert info['UIApplicationSceneManifest']['UISceneConfigurations']['UIWindowSceneSessionRoleApplication']==[
    {'UISceneClassName':'UIWindowScene','UISceneConfigurationName':'AxisCredentialReadinessQA','UISceneDelegateClassName':'AxisCredentialReadinessQAScene'}]
assert not any(k.startswith('AxisV2') for k in info)
source='\n'.join((p/f).read_text() for f in ['AxisCredentialReadinessQA.swift','AxisCredentialReadinessQA-app.swift'])
banned=('SecItemCopyMatching','SecItemAdd','SecItemDelete','SecItemUpdate','AxisV2Selection','AxisV2CredentialVault','AxisSecureInstallationKeyStorage','AxisRemoteCredentialRenewal','URLSession','FileManager','mkdir','UIButton','createNow','verifyNow','cleanup')
for name in banned:
    assert name not in source, 'unexpected storage/mutation/transport source entry: '+name
assert 'SecureEnclave.isAvailable' in source and 'Bundle.main.object' in source
print('PASS: separate exact diagnostic source/scene, no storage, mutation or network entry')
if sys.argv[2]:
    q=pathlib.Path(sys.argv[2]).resolve()
    assert q.parent==pathlib.Path('/private/tmp') and q.name.startswith('axis-ios-readiness-unsigned.')
    symbols=(q/'symbols').read_text()
    assert '_OBJC_CLASS_$_AxisCredentialReadinessQAScene' in symbols and 'UIApplicationMain' in symbols
    for name in banned:
        assert name not in symbols, 'unexpected storage/mutation/transport symbol: '+name
    assert 'platform IOS' in (q/'build-platform').read_text() and 'minos 15.0' in (q/'build-platform').read_text()
    assert 'LC_CODE_SIGNATURE' not in (q/'load-commands').read_text()
    app=q/'AxisCredentialPersistenceQA.app'
    assert sorted(x.name for x in app.iterdir())==['AxisCredentialPersistenceQA','Info.plist']
    assert (app/'Info.plist').read_bytes()==(p/'Info.plist').read_bytes()
    print('PASS: independently linked unsigned diagnostic-only iPhoneOS bundle, no storage/mutation/network symbols')
PYQA
