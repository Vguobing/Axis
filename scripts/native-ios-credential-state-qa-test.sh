#!/usr/bin/env bash
# Offline synthetic tests only; never read a real app container or Keychain.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-ios-state-source-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
fixture=tests/ios-credential-state-qa
xcrun swiftc -D AXIS_CREDENTIAL_STATE_TEST -parse-as-library -module-cache-path "$qa/cache" tests/ios-credential-readiness-qa/AxisCredentialReadinessQA.swift "$fixture/AxisCredentialStateQA.swift" "$fixture/AxisCredentialStateMetadata.swift" "$fixture/AxisCredentialStateMarkers.swift" "$fixture/AxisCredentialStateQA-test.swift" -o "$qa/probe"
"$qa/probe"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun swiftc -typecheck -target arm64-apple-ios15.0 -sdk "$sdk" -module-cache-path "$qa/ios-cache" tests/ios-credential-readiness-qa/AxisCredentialReadinessQA.swift "$fixture/AxisCredentialStateQA.swift" "$fixture/AxisCredentialStateMetadata.swift" "$fixture/AxisCredentialStateMarkers.swift"
echo 'PASS: actual iPhoneOS SDK typecheck of unwired metadata-only diagnostic source'
