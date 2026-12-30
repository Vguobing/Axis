#!/usr/bin/env bash
# Pure fake-channel tests: no real panel, user directory or task entitlement.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-export-channel-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
xcrun swiftc -D AXIS_EXPORT_CHANNEL_TEST -swift-version 6 -parse-as-library -module-cache-path "$qa/cache" \
  apps/axis_client/macos/Runner/AxisConversationExportSave.swift \
  apps/axis_client/macos/Runner/AxisConversationExportDirectorySave.swift \
  apps/axis_client/macos/Runner/AxisConversationExportChannel.swift \
  tests/native-conversation-export-channel-test.swift -o "$qa/test"
"$qa/test"
