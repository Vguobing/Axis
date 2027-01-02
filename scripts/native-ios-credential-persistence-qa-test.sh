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
