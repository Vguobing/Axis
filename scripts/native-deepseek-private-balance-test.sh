#!/usr/bin/env bash
# Fake resolver/transport only; production delegate typechecked/linked.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-deepseek-native-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
xcrun swiftc -parse-as-library -module-cache-path "$qa/cache" services/host/native/AxisDeepSeekPrivateBalance.swift tests/native-deepseek-private-balance-test.swift -o "$qa/probe"
"$qa/probe"
