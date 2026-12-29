#!/usr/bin/env bash
# Isolated synthetic file tests; no production container or token access.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-credential-swift-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
/usr/bin/xcrun swiftc -D AXIS_CREDENTIAL_TEST -parse-as-library -module-cache-path "$qa/cache" \
  apps/axis_client/macos/Runner/MainFlutterWindow.swift tests/macos-credential-scope-test.swift -o "$qa/test"
"$qa/test"
