#!/usr/bin/env bash
# Standalone disposable fixture; no real panel/Axis user files.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-conversation-directory-save-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
xcrun swiftc -D AXIS_DIRECTORY_EXPORT_TEST -swift-version 6 -parse-as-library -module-cache-path "$qa/cache" \
  apps/axis_client/macos/Runner/AxisConversationExportSave.swift \
  apps/axis_client/macos/Runner/AxisConversationExportDirectorySave.swift \
  tests/native-conversation-directory-save-test.swift -o "$qa/test"
"$qa/test"
