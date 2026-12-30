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
channel=(services/host/native/AxisNativeLocalProviderPreflight.swift services/host/native/AxisNativeLocalProviderChannel.swift services/host/native/AxisNativeLocalProviderSheet.swift)
xcrun swiftc -warnings-as-errors -parse-as-library -module-cache-path "$qa/cache" services/host/native/AxisNativeLocalProviderPreflight.swift tests/native-local-provider-preflight-test.swift -o "$qa/preflight"
"$qa/preflight"
# CLI test executable in an unprovisioned disposable bundle only (no signing
# command, GUI or profile). Exercises actual self SecCode denial, never keychain.
mkdir -p "$qa/Preflight.app/Contents/MacOS"
cp "$qa/preflight" "$qa/Preflight.app/Contents/MacOS/Preflight"
cat > "$qa/Preflight.app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.axis.local.axisClient</string>
<key>CFBundleExecutable</key><string>Preflight</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>AxisNativeLocalProviderEnabled</key><true/>
<key>AxisNativeLocalProviderTeamID</key><string>FAKETEAM01</string>
</dict></plist>
PLIST
"$qa/Preflight.app/Contents/MacOS/Preflight" --self
xcrun swiftc -warnings-as-errors -parse-as-library -module-cache-path "$qa/cache" "${sources[@]}" "${controller[@]}" "${channel[@]}" tests/native-local-provider-channel-test.swift -o "$qa/channel"
"$qa/channel"
