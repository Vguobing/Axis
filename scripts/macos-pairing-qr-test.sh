#!/usr/bin/env bash
# Pure local CoreImage/Vision: synthetic expired invite, zero real credential, file, or network I/O.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-qr-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
/usr/bin/xcrun swiftc -D AXIS_CREDENTIAL_TEST -parse-as-library -module-cache-path "$qa/cache" \
  apps/axis_client/macos/Runner/MainFlutterWindow.swift tests/macos-pairing-qr-test.swift -o "$qa/test"
"$qa/test"
