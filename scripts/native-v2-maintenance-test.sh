#!/usr/bin/env bash
# Fake item API, fake key and network; actual isolated temp selector and
# writer lock. Never executes system Keychain delete or physical device.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-v2-maintenance-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
sources=(apps/axis_client/ios/Runner/AxisPinnedRemoteTransport.swift apps/axis_client/ios/Runner/AxisRemoteInstallationProof.swift apps/axis_client/ios/Runner/AxisNativeEnrollmentTransport.swift apps/axis_client/ios/Runner/AxisSecureInstallationKeyStorage.swift apps/axis_client/ios/Runner/AxisRemoteCredentialsV2.swift apps/axis_client/ios/Runner/AxisRemoteCredentialRenewal.swift apps/axis_client/ios/Runner/AxisV2SelectedLocator.swift apps/axis_client/ios/Runner/AxisNativeVerifiedActorState.swift apps/axis_client/ios/Runner/AxisV2ReconnectCoordinator.swift apps/axis_client/ios/Runner/AxisV2EnrollmentCoordinator.swift apps/axis_client/ios/Runner/AxisV2WorkbenchReadCoordinator.swift apps/axis_client/ios/Runner/AxisRemoteEnrollmentV2Channel.swift)
xcrun swiftc -D AXIS_ENROLLMENT_V2_CHANNEL_TEST -D AXIS_V2_SELECTION_TEST -D AXIS_V2_MAINTENANCE_TEST -parse-as-library -module-cache-path "$qa/cache" "${sources[@]}" tests/native-v2-maintenance-test.swift -o "$qa/probe"
"$qa/probe"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun swiftc -D AXIS_ENROLLMENT_V2_CHANNEL_TEST -typecheck -target arm64-apple-ios15.0 -sdk "$sdk" -module-cache-path "$qa/cache-ios" "${sources[@]}"
echo 'PASS: actual iPhoneOS SDK typecheck (no device execution)'
