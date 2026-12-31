#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d /tmp/axis-native-model-grant.XXXXXX)"
# Only this invocation's own empty fixture directory is ever populated.
trap 'rm -rf -- "$tmp"' EXIT
chmod 700 "$tmp"
xcrun --sdk macosx swiftc -warnings-as-errors -target arm64-apple-macos12.0 -typecheck apps/axis_client/macos/Runner/AxisLocalModelFileGrant.swift
xcrun --sdk macosx swiftc -warnings-as-errors -target arm64-apple-macos12.0 -D AXIS_LOCAL_MODEL_FILE_GRANT_TEST apps/axis_client/macos/Runner/AxisLocalModelFileGrant.swift tests/native-local-model-file-grant-test.swift -o "$tmp/check"
mkdir -m 700 "$tmp/data"
"$tmp/check" "$tmp/data"
