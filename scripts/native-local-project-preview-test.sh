#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /private/tmp/axis-project-preview-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
src=apps/axis_client/macos/Runner/AxisLocalProjectPreview.swift
xcrun swiftc -target arm64-apple-macos12.0 -warnings-as-errors -D AXIS_LOCAL_PROJECT_PREVIEW_TEST "$src" tests/native-local-project-preview-test.swift -o "$qa/test"
"$qa/test"
