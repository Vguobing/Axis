#!/usr/bin/env bash
# Build (do not sign, run, install, notarize or register) an independent
# native synthetic XPC app and embedded receiver. Output is owner-private.
set -euo pipefail
cd "$(dirname "$0")/.."
pub="0000000000000000000000000000000000000000000000000000000000000000"
if [[ $# == 2 && $1 == --public-key-hex && $2 =~ ^[0-9a-f]{64}$ ]]; then pub="$2"; elif [[ $# != 0 ]]; then echo 'usage: build-native-local-chat-xpc-fixture.sh [--public-key-hex PUBLIC_TEST_TRUST_KEY]' >&2; exit 64; fi
qa="$(mktemp -d /tmp/axis-native-signed-xpc-build.XXXXXX)"
trap 'rc=$?; if [[ $rc != 0 ]]; then rm -rf "$qa"; fi' EXIT
chmod 700 "$qa"
app="$qa/AxisLocalChatXPCQA.app"
service="$app/Contents/XPCServices/com.axis.local.chatXPCQA.receiver.xpc"
mkdir -p "$app/Contents/MacOS" "$service/Contents/MacOS"
base=services/host/native
flags=(-fobjc-arc -Wall -Wextra -Werror -Wno-deprecated-declarations -Wno-unused-function -mmacosx-version-min=12.0 "-DAXIS_XPC_FIXTURE_PUBLIC_KEY_HEX=\"$pub\"")
xcrun --sdk macosx clang "${flags[@]}" -DAXIS_XPC_FIXTURE_RECEIVER=1 -c "$base/local_chat_xpc_fixture.m" -o "$qa/receiver.o"
xcrun --sdk macosx clang "${flags[@]}" -DAXIS_XPC_FIXTURE_RECEIVER=0 -c "$base/local_chat_xpc_fixture.m" -o "$qa/helper.o"
xcrun --sdk macosx clang -std=c11 -Wall -Wextra -Werror -mmacosx-version-min=12.0 -c "$base/local_chat_contract.c" -o "$qa/contract.o"
arch=$(uname -m); [[ "$arch" == arm64 || "$arch" == x86_64 ]]
common=(-warnings-as-errors -target "$arch-apple-macos12.0" -parse-as-library -module-cache-path "$qa/cache")
frameworks=(-framework Foundation -framework Security -framework CoreFoundation)
xcrun swiftc "${common[@]}" "$base/AxisLocalChatXPCManifest.swift" "$qa/helper.o" "$qa/contract.o" "${frameworks[@]}" -o "$app/Contents/MacOS/AxisLocalChatXPCQA"
xcrun swiftc "${common[@]}" -D AXIS_LOCAL_CHAT_XPC_SIGNED_FIXTURE "$base/AxisLocalChatXPCManifest.swift" "$base/AxisLocalChatReceiverLedger.swift" "$base/AxisLocalChatXPCFixtureLedger.swift" "$qa/receiver.o" "$qa/contract.o" "${frameworks[@]}" -o "$service/Contents/MacOS/receiver"
python3 - "$app" "$service" "$qa" <<'PY'
import plistlib,sys,pathlib
app,service,root=map(pathlib.Path,sys.argv[1:])
for p,values in ((app,dict(CFBundleIdentifier='com.axis.local.chatXPCQA',CFBundleExecutable='AxisLocalChatXPCQA',CFBundlePackageType='APPL',CFBundleName='Axis Local Chat XPC QA',LSBackgroundOnly=True)),(service,dict(CFBundleIdentifier='com.axis.local.chatXPCQA.receiver',CFBundleExecutable='receiver',CFBundlePackageType='XPC!',CFBundleName='Axis Synthetic Receiver',XPCService=dict(ServiceType='Application')))):
    values.update(CFBundleVersion='1',CFBundleShortVersionString='1.0',LSMinimumSystemVersion='12.0')
    (p/'Contents/Info.plist').write_bytes(plistlib.dumps(values))
(root/'fixture.entitlements').write_bytes(plistlib.dumps({'com.apple.security.app-sandbox':True}))
PY
/usr/bin/plutil -lint "$app/Contents/Info.plist" "$service/Contents/Info.plist" "$qa/fixture.entitlements" >&2
# A real positive signed journey requires *separate* approval and signing of
# these exact nested IDs, then a detached publisher-authenticated manifest
# separately provisioned in both exact OS-managed QA sandbox containers.
# Build does not discover or use any installed Apple signing identity.
printf '%s\n' "$qa"
