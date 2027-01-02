#!/usr/bin/env bash
# Test only fake SecItem adapter and disposable marker files. Candidate macro
# is typechecked, not compiled to an executable, signed, installed or launched.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -B tests/prepare-provider-signing-qa-source.test.py
qa=$(mktemp -d /tmp/axis-provider-signing-qa-test.XXXXXX)
trap 'rm -rf "$qa"' EXIT
sources=(services/host/native/AxisProviderSigningQA.swift services/host/native/AxisProviderSigningQACandidate.swift)
xcrun swiftc -warnings-as-errors -module-cache-path "$qa/cache" -parse-as-library "${sources[@]}" tests/native-provider-signing-qa-test.swift -o "$qa/fake"
"$qa/fake"
xcrun swiftc -warnings-as-errors -module-cache-path "$qa/cache" -parse-as-library -typecheck -D AXIS_PROVIDER_SIGNING_QA_CANDIDATE -target arm64-apple-macos12.0 "${sources[@]}"
