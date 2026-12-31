#!/usr/bin/env bash
# Type-check the default unavailable build, then compile the isolated
# ephemeral-key test variant. No code identity/Keychain/network/XPC/signing.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-native-peer-seal-test.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
source=services/host/native/AxisNativePeerSealContract.swift
xcrun swiftc -warnings-as-errors -parse-as-library -module-cache-path "$qa/cache" -typecheck "$source"
xcrun swiftc -warnings-as-errors -parse-as-library -module-cache-path "$qa/cache" -D AXIS_NATIVE_PEER_SEAL_TEST \
  "$source" tests/native-peer-seal-contract-test.swift -o "$qa/seal"
"$qa/seal"
