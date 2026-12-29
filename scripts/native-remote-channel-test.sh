#!/usr/bin/env bash
# Pure native MethodChannel schema/state test; no actual Flutter engine, app,
# network, user token, LAN, device, or Keychain.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-remote-channel-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
xcrun swiftc -D AXIS_REMOTE_CHANNEL_TEST -parse-as-library -module-cache-path "$qa/cache" \
  apps/axis_client/ios/Runner/AxisPinnedRemoteTransport.swift \
  apps/axis_client/ios/Runner/AxisRemoteTransportChannel.swift \
  tests/native-remote-channel-test.swift -o "$qa/test"
"$qa/test"
/usr/bin/plutil -lint apps/axis_client/ios/Runner.xcodeproj/project.pbxproj
