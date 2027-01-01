#!/usr/bin/env bash
# Build actual embedded native XPC executables. The default (zero) trust anchor
# fails before XPC activation or ledger; independent direct adapter test uses
# fake authority and only a private synthetic SQLite/temp directory.
set -euo pipefail
cd "$(dirname "$0")/.."
qa=$(bash scripts/build-native-local-chat-xpc-fixture.sh)
[[ "$qa" =~ ^/tmp/axis-native-signed-xpc-build\.[A-Za-z0-9]{6}$ ]]
unit=$(mktemp -d /tmp/axis-native-manifest-store.XXXXXX)
[[ "$unit" =~ ^/tmp/axis-native-manifest-store\.[A-Za-z0-9]{6}$ ]]
trap 'rm -rf "$qa" "$unit"' EXIT
xcrun --sdk macosx clang -std=c11 -Wall -Wextra -Werror -mmacosx-version-min=12.0 tests/native-local-chat-xpc-manifest-store-test.c -o "$unit/test"
"$unit/test" "$unit"
app="$qa/AxisLocalChatXPCQA.app"
for executable in "$app/Contents/MacOS/AxisLocalChatXPCQA" "$app/Contents/XPCServices/com.axis.local.chatXPCQA.receiver.xpc/Contents/MacOS/receiver"; do
  code=0; result=$("$executable") || code=$?
  [[ $code == 77 && "$result" == 'QA signed XPC authority unavailable; no ledger or peer dispatch' ]]
  code=0; result=$("$executable" --provision-public-manifest-hex "$(printf '%0130d' 0)") || code=$?
  [[ $code == 77 && "$result" == 'QA own manifest provisioning refused; communication not started' ]]
done
printf '%s\n' 'PASS: actual two linked endpoints default deny before XPC peer activation and ledger'
mkdir -m 700 "$qa/storage"
base=services/host/native
xcrun swiftc -warnings-as-errors -parse-as-library -D AXIS_LOCAL_CHAT_XPC_SIGNED_FIXTURE -D AXIS_LOCAL_CHAT_XPC_FIXTURE_TEST -module-cache-path "$qa/cache" "$base/AxisLocalChatXPCManifest.swift" "$base/AxisLocalChatReceiverLedger.swift" "$base/AxisLocalChatXPCFixtureLedger.swift" tests/native-local-chat-xpc-fixture-test.swift -o "$qa/adapter-test"
canonical=$(cd "$qa/storage" && pwd -P)
AXIS_TEST_FIXTURE_ROOT="$canonical" TMPDIR="$canonical" "$qa/adapter-test"
