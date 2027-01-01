#!/usr/bin/env bash
# Fake item API and ephemeral fixture P256 only; never reads/writes real store.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-credentials-v2-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
sources=(apps/axis_client/ios/Runner/AxisPinnedRemoteTransport.swift apps/axis_client/ios/Runner/AxisRemoteInstallationProof.swift apps/axis_client/ios/Runner/AxisNativeEnrollmentTransport.swift apps/axis_client/ios/Runner/AxisSecureInstallationKeyStorage.swift apps/axis_client/ios/Runner/AxisRemoteCredentialsV2.swift apps/axis_client/ios/Runner/AxisRemoteCredentialRenewal.swift)
xcrun swiftc -parse-as-library -module-cache-path "$qa/cache" "${sources[@]}" tests/native-remote-credentials-v2-test.swift -o "$qa/probe"
"$qa/probe"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun swiftc -typecheck -target arm64-apple-ios15.0 -sdk "$sdk" -module-cache-path "$qa/cache-ios" "${sources[@]}"
echo 'PASS: actual iPhoneOS SDK typecheck (no device execution)'
