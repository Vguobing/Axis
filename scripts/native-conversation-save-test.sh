#!/usr/bin/env bash
# Standalone synthetic selection; no real NSSavePanel or user files.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-conversation-save-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
xcrun swiftc -parse-as-library -module-cache-path "$qa/cache" \
  apps/axis_client/macos/Runner/AxisConversationExportSave.swift \
  tests/native-conversation-save-test.swift -o "$qa/test"
"$qa/test"
