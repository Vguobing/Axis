#!/usr/bin/env bash
# Metadata-only private temporary filesystem and fake protection. No actual
# app container or Keychain; child process crashes are not power-loss tests.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-v2-selection-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
sources=(apps/axis_client/ios/Runner/AxisPinnedRemoteTransport.swift apps/axis_client/ios/Runner/AxisRemoteInstallationProof.swift apps/axis_client/ios/Runner/AxisNativeEnrollmentTransport.swift apps/axis_client/ios/Runner/AxisSecureInstallationKeyStorage.swift apps/axis_client/ios/Runner/AxisRemoteCredentialsV2.swift apps/axis_client/ios/Runner/AxisRemoteCredentialRenewal.swift apps/axis_client/ios/Runner/AxisV2SelectedLocator.swift)
xcrun swiftc -D AXIS_V2_SELECTION_TEST -parse-as-library -module-cache-path "$qa/cache" "${sources[@]}" tests/native-v2-selection-test.swift -o "$qa/probe"
"$qa/probe"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun swiftc -typecheck -target arm64-apple-ios15.0 -sdk "$sdk" -module-cache-path "$qa/cache-ios" "${sources[@]}"
echo 'PASS: actual iPhoneOS SDK typecheck (no device execution)'
