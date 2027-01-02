#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /private/tmp/axis-preview-qa-manifest-test.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
src=apps/axis_client/macos/Runner
# Stamp a single synthetic exact identity into this disposable source copy,
# not the ordinary template. The test supplies its own ephemeral key.
sed 's/com\.axis\.qa\.localProjectPreview\.unconfigured/com.axis.qa.localProjectPreview.12345678-1234-4123-8123-123456789012/' "$src/AxisLocalProjectPreviewQAPublisher.swift" > "$qa/AxisLocalProjectPreviewQAPublisher.swift"
xcrun swiftc -target arm64-apple-macos12.0 -warnings-as-errors -D AXIS_LOCAL_PROJECT_PREVIEW_TEST -D AXIS_LOCAL_PROJECT_PREVIEW_QA_TEST "$src/AxisLocalProjectPreview.swift" "$src/AxisLocalProjectPreviewQA.swift" "$qa/AxisLocalProjectPreviewQAPublisher.swift" tests/native-local-project-preview-qa-manifest-test.swift -o "$qa/test"
"$qa/test"
