#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d /tmp/axis-model-import-wire.XXXXXX)
trap 'rm -rf -- "$tmp"' EXIT
chmod 700 "$tmp"
grant=apps/axis_client/macos/Runner/AxisLocalModelFileGrant.swift
wire=apps/axis_client/macos/Runner/AxisLocalModelImportWire.swift
xcrun --sdk macosx swiftc -warnings-as-errors -target arm64-apple-macos12.0 -typecheck "$grant" "$wire"
xcrun --sdk macosx swiftc -warnings-as-errors -target arm64-apple-macos12.0 -D AXIS_LOCAL_MODEL_IMPORT_WIRE_TEST "$grant" "$wire" tests/native-local-model-import-wire-test.swift -o "$tmp/check"
mkdir -m 700 "$tmp/data"
"$tmp/check" "$tmp/data"
