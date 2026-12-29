#!/usr/bin/env bash
# Synthetic unique appearance preferences only; no production app domain.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-appearance-swift-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
/usr/bin/xcrun swiftc -D AXIS_CREDENTIAL_TEST -parse-as-library -module-cache-path "$qa/cache" \
  apps/axis_client/macos/Runner/MainFlutterWindow.swift tests/macos-appearance-test.swift -o "$qa/test"
"$qa/test"
