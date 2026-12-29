#!/usr/bin/env bash
# Compile and run isolated metadata fixtures on Mac; no iOS app data/container.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-ios-remote-outbox-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
/usr/bin/xcrun swiftc -D AXIS_REMOTE_OUTBOX_TEST -parse-as-library -module-cache-path "$qa/cache" \
  apps/axis_client/ios/Runner/AxisPinnedRemoteTransport.swift \
  apps/axis_client/ios/Runner/AxisRemoteOutbox.swift tests/ios-remote-outbox-test.swift -o "$qa/test"
"$qa/test"
# The same core is typechecked against the iOS 15 deployment target.
ios_sdk="$(/usr/bin/xcrun --sdk iphoneos --show-sdk-path)"
/usr/bin/xcrun --sdk iphoneos swiftc -D AXIS_REMOTE_OUTBOX_TEST -typecheck \
  -target arm64-apple-ios15.0 -sdk "$ios_sdk" -module-cache-path "$qa/ios-cache" \
  apps/axis_client/ios/Runner/AxisPinnedRemoteTransport.swift \
  apps/axis_client/ios/Runner/AxisRemoteOutbox.swift
