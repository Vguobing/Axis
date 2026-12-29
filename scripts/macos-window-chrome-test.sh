#!/usr/bin/env bash
# Pure AppKit isolated never-visible test window; does not open the Axis app.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-chrome-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
/usr/bin/xcrun swiftc -D AXIS_CREDENTIAL_TEST -parse-as-library -module-cache-path "$qa/cache" \
  apps/axis_client/macos/Runner/MainFlutterWindow.swift tests/macos-window-chrome-test.swift -o "$qa/test"
"$qa/test"
