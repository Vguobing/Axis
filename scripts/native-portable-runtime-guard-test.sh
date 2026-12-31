#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d /tmp/axis-portable-runtime-guard.XXXXXX)
trap 'rm -f -- "$tmp/check"; rmdir -- "$tmp"' EXIT
src=(scripts/AxisPortableHostConfig.swift scripts/AxisPortableHostResolver.swift scripts/AxisPortableRuntimeGuard.swift)
xcrun --sdk macosx swiftc -warnings-as-errors -target arm64-apple-macos12.0 -typecheck "${src[@]}"
xcrun --sdk macosx swiftc -warnings-as-errors -target arm64-apple-macos12.0 -D AXIS_PORTABLE_RUNTIME_GUARD_TEST "${src[@]}" tests/native-portable-runtime-guard-test.swift -o "$tmp/check"
"$tmp/check"
