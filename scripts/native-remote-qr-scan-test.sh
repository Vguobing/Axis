#!/usr/bin/env bash
# Pure QR operation gate/payload checks: no actual camera, Flutter, or UIKit.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-remote-qr-scan-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
xcrun swiftc -D AXIS_REMOTE_QR_SCAN_TEST -parse-as-library -module-cache-path "$qa/cache" \
  apps/axis_client/ios/Runner/AxisRemoteQRScan.swift \
  tests/native-remote-qr-scan-test.swift -o "$qa/test"
"$qa/test"
/usr/bin/plutil -lint apps/axis_client/ios/Runner.xcodeproj/project.pbxproj \
  apps/axis_client/ios/Runner/Info.plist \
  apps/axis_client/ios/Runner/en.lproj/InfoPlist.strings \
  apps/axis_client/ios/Runner/zh-Hans.lproj/InfoPlist.strings
