#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /private/tmp/axis-preview-qa-manifest-test.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
src=apps/axis_client/macos/Runner
xcrun swiftc -target arm64-apple-macos12.0 -warnings-as-errors -D AXIS_LOCAL_PROJECT_PREVIEW_TEST -D AXIS_LOCAL_PROJECT_PREVIEW_QA_TEST "$src/AxisLocalProjectPreview.swift" "$src/AxisLocalProjectPreviewQA.swift" "$src/AxisLocalProjectPreviewQAPublisher.swift" tests/native-local-project-preview-qa-manifest-test.swift -o "$qa/test"
"$qa/test"
