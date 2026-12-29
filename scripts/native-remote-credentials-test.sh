#!/usr/bin/env bash
# Fake Keychain API only: the real SecItem* adapter is excluded from this
# standalone test binary, and no device/app/user data is accessed.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-remote-credentials-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
xcrun swiftc -D AXIS_REMOTE_CREDENTIAL_TEST -parse-as-library -module-cache-path "$qa/cache" \
  apps/axis_client/ios/Runner/AxisPinnedRemoteTransport.swift \
  apps/axis_client/ios/Runner/AxisRemoteCredentials.swift \
  tests/native-remote-credentials-test.swift -o "$qa/test"
"$qa/test"
