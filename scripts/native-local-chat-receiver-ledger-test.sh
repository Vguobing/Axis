#!/usr/bin/env bash
# Native SDK and actual *temporary synthetic* SQLite only. No XPC, actual user
# data, account, model, credentials, signing, installed App or host database.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-native-chat-ledger-build.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
source=services/host/native/AxisLocalChatReceiverLedger.swift
xcrun swiftc -warnings-as-errors -typecheck -module-cache-path "$qa/cache" "$source"
xcrun swiftc -warnings-as-errors -parse-as-library -D AXIS_LOCAL_CHAT_RECEIVER_LEDGER_TEST -module-cache-path "$qa/cache" "$source" tests/native-local-chat-receiver-ledger-test.swift -o "$qa/ledger"
"$qa/ledger"
