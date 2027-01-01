#!/usr/bin/env bash
# Isolated private temporary filesystem and actual competing/crashing
# child processes; fake file protection/status, no Keychain/network/device.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-v2-workspace-outbox-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
sources=(apps/axis_client/ios/Runner/AxisPinnedRemoteTransport.swift apps/axis_client/ios/Runner/AxisRemoteInstallationProof.swift apps/axis_client/ios/Runner/AxisNativeEnrollmentTransport.swift apps/axis_client/ios/Runner/AxisSecureInstallationKeyStorage.swift apps/axis_client/ios/Runner/AxisRemoteCredentialsV2.swift apps/axis_client/ios/Runner/AxisRemoteCredentialRenewal.swift apps/axis_client/ios/Runner/AxisV2WorkspaceOutbox.swift)
node --test tests/remote_workspace_outbox_digest_vectors.test.mjs
xcrun swiftc -D AXIS_V2_WORKSPACE_OUTBOX_TEST -parse-as-library -module-cache-path "$qa/cache" "${sources[@]}" tests/native-v2-workspace-outbox-test.swift -o "$qa/probe"
"$qa/probe"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun swiftc -typecheck -target arm64-apple-ios15.0 -sdk "$sdk" -module-cache-path "$qa/cache-ios" "${sources[@]}"
echo 'PASS: actual iPhoneOS SDK typecheck (no device execution)'
