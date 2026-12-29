#!/usr/bin/env bash
# Pure native scope schema test. No socket, no runtime, no user data.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-native-scope-test.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
xcrun swiftc -parse-as-library -module-cache-path "$qa/cache" \
  apps/axis_client/ios/Runner/AxisPinnedRemoteTransport.swift tests/native-remote-scope-test.swift -o "$qa/test"
"$qa/test"
