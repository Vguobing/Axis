#!/usr/bin/env bash
# Fake item/network adapters only; native production code typechecked/linked.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-deepseek-vault-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
sources=(services/host/native/AxisDeepSeekPrivateBalance.swift services/host/native/AxisDeepSeekCredentialVault.swift)
xcrun swiftc -warnings-as-errors -parse-as-library -module-cache-path "$qa/cache" "${sources[@]}" tests/native-deepseek-credential-vault-test.swift -o "$qa/probe"
"$qa/probe"
