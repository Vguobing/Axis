#!/usr/bin/env bash
# Isolated evidence verifier with fake transport; no phone or Keychain.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-verified-actor-state-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
sources=(apps/axis_client/ios/Runner/AxisPinnedRemoteTransport.swift apps/axis_client/ios/Runner/AxisRemoteInstallationProof.swift apps/axis_client/ios/Runner/AxisNativeEnrollmentTransport.swift apps/axis_client/ios/Runner/AxisSecureInstallationKeyStorage.swift apps/axis_client/ios/Runner/AxisRemoteCredentialsV2.swift apps/axis_client/ios/Runner/AxisRemoteCredentialRenewal.swift apps/axis_client/ios/Runner/AxisNativeVerifiedActorState.swift)
xcrun swiftc -parse-as-library -module-cache-path "$qa/cache" "${sources[@]}" tests/native-verified-actor-state-test.swift -o "$qa/probe"
"$qa/probe"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun swiftc -typecheck -target arm64-apple-ios15.0 -sdk "$sdk" -module-cache-path "$qa/cache-ios" "${sources[@]}"
echo 'PASS: actual iPhoneOS SDK typecheck (no device execution)'
