#!/usr/bin/env bash
# Fake workers/item API only. Compile/link real AppKit source without opening
# any native window or NSApplication, accessing Keychain or calling provider.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-deepseek-entry-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
sources=(services/host/native/AxisDeepSeekPrivateBalance.swift services/host/native/AxisDeepSeekCredentialVault.swift services/host/native/AxisDeepSeekSecureEntry.swift)
xcrun swiftc -warnings-as-errors -parse-as-library -module-cache-path "$qa/cache" "${sources[@]}" tests/native-deepseek-secure-entry-test.swift -o "$qa/probe"
"$qa/probe"
