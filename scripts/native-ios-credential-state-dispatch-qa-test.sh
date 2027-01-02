#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-ios-state-dispatch-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
fixture=tests/ios-credential-state-qa
sources=(tests/ios-credential-readiness-qa/AxisCredentialReadinessQA.swift "$fixture/AxisCredentialStateQA.swift" "$fixture/AxisCredentialStateDispatchQA.swift")
xcrun swiftc -parse-as-library -module-cache-path "$qa/cache" "${sources[@]}" "$fixture/AxisCredentialStateDispatchQA-test.swift" -o "$qa/probe"
"$qa/probe"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
sources+=("$fixture/AxisCredentialStateMetadata.swift" "$fixture/AxisCredentialStateMarkers.swift" "$fixture/AxisCredentialStateQA-app.swift")
xcrun swiftc -typecheck -target arm64-apple-ios15.0 -sdk "$sdk" -module-cache-path "$qa/ios-cache" "${sources[@]}"
python3 - "$fixture" "${1:-}" <<'PYQA'
import pathlib,sys,plistlib,re
p=pathlib.Path(sys.argv[1])
info=plistlib.loads((p/'Info.plist').read_bytes())
base=plistlib.loads(pathlib.Path('tests/ios-credential-readiness-qa/Info.plist').read_bytes())
assert info['CFBundleVersion']=='4' and base['CFBundleVersion']=='3'
assert info['CFBundleIdentifier']==base['CFBundleIdentifier']=='com.axis.qa.credentialPersistence.6b3d875d'
assert info['AxisCredentialPersistenceQAGroup']==base['AxisCredentialPersistenceQAGroup']=='$(AXIS_QA_ACCESS_GROUP)'
assert info['UIApplicationSceneManifest']['UIApplicationSupportsMultipleScenes'] is False
assert info['UIApplicationSceneManifest']['UISceneConfigurations']['UIWindowSceneSessionRoleApplication']==[
    {'UISceneClassName':'UIWindowScene','UISceneConfigurationName':'AxisCredentialStateQA','UISceneDelegateClassName':'AxisCredentialStateQAScene'}]
assert not any(k.startswith('AxisV2') for k in info)
files=['AxisCredentialStateQA.swift','AxisCredentialStateDispatchQA.swift','AxisCredentialStateMetadata.swift','AxisCredentialStateMarkers.swift','AxisCredentialStateQA-app.swift']
source='\n'.join((p/f).read_text() for f in files)
appSource=(p/'AxisCredentialStateQA-app.swift').read_text()
assert appSource.count('UIButton(type:')==1 and appSource.count('dispatch.run(')==1
assert appSource.count('AxisCredentialStateMarkers.exactMarkers(')==1 and appSource.count('AxisCredentialStateMetadata.exactSlot(')==1
assert appSource.count('private let dispatch=AxisCredentialStateDispatchQA()')==1
assert source.count('SecItemCopyMatching(')==1
banned=('SecItemAdd','SecItemDelete','SecItemUpdate','AxisV2SelectionFileStore','AxisV2CredentialVault','AxisSecureInstallationKeyStorage','AxisRemoteCredentialRenewal','URLSession','FileManager','O_CREAT','O_WRONLY','O_RDWR','renameat','unlinkat','mkdir','createNow','verifyNow','cleanup')
for name in banned:
    assert name not in source, 'unexpected storage mutation/transport source: '+name
print('PASS: exact independent build4 source and single explicit read-only dispatch; no mutation entry')
if sys.argv[2]:
    q=pathlib.Path(sys.argv[2]).resolve()
    assert q.parent==pathlib.Path('/private/tmp') and q.name.startswith('axis-ios-state-unsigned.')
    symbols=(q/'symbols').read_text()
    assert '_OBJC_CLASS_$_AxisCredentialStateQAScene' in symbols and 'UIApplicationMain' in symbols
    assert '_SecItemCopyMatching' in symbols
    for name in banned:
        assert name not in symbols, 'unexpected mutation/transport symbol: '+name
    assert not re.search(r'\b_(write|pwrite|fwrite|rename|unlink|truncate|ftruncate|mkdir|chmod|fchmod|fsync)\b',symbols)
    assert 'platform IOS' in (q/'build-platform').read_text() and 'minos 15.0' in (q/'build-platform').read_text()
    assert 'LC_CODE_SIGNATURE' not in (q/'load-commands').read_text()
    app=q/'build/AxisCredentialPersistenceQA.app'
    assert sorted(x.name for x in app.iterdir())==['AxisCredentialPersistenceQA','Info.plist']
    assert (app/'Info.plist').read_bytes()==(p/'Info.plist').read_bytes()
    print('PASS: actual linked unsigned build4; read-only metadata symbol, no write/credential-mutation symbols')
PYQA
