#!/usr/bin/env bash
# Isolated Swift/CryptoKit cross-language enrollment-v2 proof checks only.
# No app/device installation, no persistent Keychain, no real host listener.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-remote-installation-proof-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
xcrun swiftc -parse-as-library -module-cache-path "$qa/cache" \
  apps/axis_client/ios/Runner/AxisPinnedRemoteTransport.swift \
  apps/axis_client/ios/Runner/AxisRemoteInstallationProof.swift \
  tests/native-remote-installation-proof-test.swift -o "$qa/probe"
"$qa/probe"
AXIS_INSTALLATION_PROBE="$qa/probe" node --test tests/native-remote-installation-proof-crosscheck.mjs
