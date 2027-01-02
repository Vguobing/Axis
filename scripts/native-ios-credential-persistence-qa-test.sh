#!/usr/bin/env bash
# Synthetic host tests and real iPhoneOS SDK typecheck only. Never executes on a device.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-ios-credential-source-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
runner=apps/axis_client/ios/Runner
sources=("$runner/AxisPinnedRemoteTransport.swift" "$runner/AxisRemoteInstallationProof.swift" "$runner/AxisNativeEnrollmentTransport.swift" "$runner/AxisSecureInstallationKeyStorage.swift" "$runner/AxisRemoteCredentialsV2.swift" "$runner/AxisRemoteCredentialRenewal.swift" "$runner/AxisV2SelectedLocator.swift")
fixture=tests/ios-credential-persistence-qa
# These unsigned templates must never contain production access groups or gates.
python3 - "$fixture" <<'PYQA'
import plistlib, pathlib, sys
p=pathlib.Path(sys.argv[1])
info=plistlib.loads((p/'Info.plist').read_bytes())
ent=plistlib.loads((p/'AxisCredentialPersistenceQA.entitlements').read_bytes())
bundle='com.axis.qa.credentialPersistence.6b3d875d'
assert info['CFBundleIdentifier']==bundle and info['AxisCredentialPersistenceQAGroup']=='$(AXIS_QA_ACCESS_GROUP)'
assert info['CFBundleExecutable']=='AxisCredentialPersistenceQA'
# iOS 27 rejects the legacy-only AppDelegate lifecycle at startup. The
# single UIWindowScene must resolve to an exact native QA scene delegate.
scene_class='AxisCredentialPersistenceQAScene'
assert info.get('UIApplicationSceneManifest')=={
    'UIApplicationSupportsMultipleScenes':False,
    'UISceneConfigurations':{'UIWindowSceneSessionRoleApplication':[{
        'UISceneClassName':'UIWindowScene',
        'UISceneConfigurationName':'AxisCredentialPersistenceQA',
        'UISceneDelegateClassName':scene_class,
    }]},
}, 'missing/invalid single-scene manifest'
assert info.get('CFBundleSupportedPlatforms')==['iPhoneOS']
assert info.get('UIDeviceFamily')==[1]
assert info.get('CFBundleVersion')=='2'
app=(p/'AxisCredentialPersistenceQA-app.swift').read_text()
assert '@objc('+scene_class+')' in app and 'UIWindowSceneDelegate' in app
assert 'UIWindow(windowScene:' in app and 'UIWindow(frame:' not in app
assert app.count('private var operationAttempted=false')==1
assert app.count('private var controller:AxisCredentialPersistenceQA?')==1
assert 'UIApplication.shared.delegate as? AxisCredentialPersistenceQAApp' in app
assert 'rootForScene()' in app and 'didFinishLaunchingWithOptions' not in app
assert not any(k.startswith('AxisV2') for k in info)
assert ent=={'keychain-access-groups':['$(AXIS_QA_ACCESS_GROUP)']}
assert bundle in (p/'AxisCredentialPersistenceQA.swift').read_text()
assert bundle not in pathlib.Path('apps/axis_client/ios/Runner.xcodeproj/project.pbxproj').read_text()
print('PASS: exact standalone unsigned identity/group templates; no Runner target or production gates')
PYQA
xcrun swiftc -D AXIS_V2_SELECTION_TEST -parse-as-library -module-cache-path "$qa/cache" "${sources[@]}" "$fixture/AxisCredentialPersistenceQA.swift" "$fixture/AxisCredentialPersistenceQA-test.swift" -o "$qa/probe"
"$qa/probe"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun swiftc -typecheck -target arm64-apple-ios15.0 -sdk "$sdk" -module-cache-path "$qa/cache-ios" "${sources[@]}" "$fixture/AxisCredentialPersistenceQA.swift" "$fixture/AxisCredentialPersistenceQA-app.swift"
echo 'PASS: actual iPhoneOS SDK typecheck (unsigned source only; no device execution)'

# Link the actual unsigned standalone bundle, not just the source. The
# fixed @objc name must survive dead stripping so UIKit can instantiate its
# delegate from the plist on actual iOS. Do not launch or sign the result.
app="$qa/AxisCredentialPersistenceQA.app"
mkdir "$app"
cp "$fixture/Info.plist" "$app/Info.plist"
xcrun swiftc -target arm64-apple-ios15.0 -sdk "$sdk" -O -whole-module-optimization -parse-as-library \
  -module-cache-path "$qa/cache-ios" -module-name AxisCredentialPersistenceQA \
  -Xlinker -dead_strip -Xlinker -no_adhoc_codesign \
  "${sources[@]}" "$fixture/AxisCredentialPersistenceQA.swift" "$fixture/AxisCredentialPersistenceQA-app.swift" \
  -o "$app/AxisCredentialPersistenceQA"
plutil -lint "$app/Info.plist"
xcrun nm -m "$app/AxisCredentialPersistenceQA" > "$qa/symbols"
xcrun vtool -show-build "$app/AxisCredentialPersistenceQA" > "$qa/build-platform"
xcrun otool -l "$app/AxisCredentialPersistenceQA" > "$qa/load-commands"
python3 - "$qa" <<'PYQA'
import pathlib,sys
q=pathlib.Path(sys.argv[1])
symbols=(q/'symbols').read_text()
assert '_OBJC_CLASS_$_AxisCredentialPersistenceQAScene' in symbols, 'exact scene runtime class stripped'
assert 'UIApplicationMain' in symbols
platform=(q/'build-platform').read_text()
assert 'platform IOS' in platform and 'minos 15.0' in platform
assert 'LC_CODE_SIGNATURE' not in (q/'load-commands').read_text()
app=q/'AxisCredentialPersistenceQA.app'
assert sorted(p.name for p in app.iterdir())==['AxisCredentialPersistenceQA','Info.plist']
print('PASS: linked unsigned iPhoneOS bundle contains exact ObjC scene delegate, standard metadata, and no code signature')
PYQA
