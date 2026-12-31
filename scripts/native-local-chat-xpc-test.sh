#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d /tmp/axis-native-chat-xpc.XXXXXX)
trap 'rm -f "$tmp/check"; rmdir "$tmp"' EXIT
xcrun --sdk macosx clang -std=c11 -Wall -Wextra -Werror -Wno-deprecated-declarations -mmacosx-version-min=12.0 tests/native-local-chat-xpc-test.c services/host/native/local_chat_contract.c -framework Security -framework CoreFoundation -o "$tmp/check"
"$tmp/check"
