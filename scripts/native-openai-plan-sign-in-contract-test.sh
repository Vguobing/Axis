#!/usr/bin/env bash
# Offline Swift protocol only, no provider authorization/network or real token.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-native-siwc-contract-test.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
xcrun swiftc -warnings-as-errors -parse-as-library -module-cache-path "$qa/cache" \
  services/host/native/AxisOpenAIPlanSignInContract.swift \
  tests/native-openai-plan-sign-in-contract-test.swift -o "$qa/contract"
"$qa/contract"
