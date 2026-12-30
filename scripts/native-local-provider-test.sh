#!/usr/bin/env bash
# Actual SDK native-local ledger/controller tests using only temporary fixture
# files and fake items/transport. No real account, Keychain, UI or network.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-native-local-provider-test.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
sources=(services/host/native/AxisDeepSeekPrivateBalance.swift services/host/native/AxisDeepSeekCredentialVault.swift services/host/native/AxisNativeLocalProviderLedger.swift)
xcrun swiftc -warnings-as-errors -parse-as-library -module-cache-path "$qa/cache" "${sources[@]}" tests/native-local-provider-ledger-test.swift -o "$qa/ledger"
"$qa/ledger"
controller=(services/host/native/AxisDeepSeekSecureEntry.swift services/host/native/AxisNativeLocalProviderBalanceProjection.swift services/host/native/AxisNativeLocalProviderController.swift)
xcrun swiftc -warnings-as-errors -parse-as-library -module-cache-path "$qa/cache" "${sources[@]}" "${controller[@]}" tests/native-local-provider-controller-test.swift -o "$qa/controller"
"$qa/controller"
