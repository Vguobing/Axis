#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d /tmp/axis-portable-host-resolver.XXXXXX)
trap 'rm -f -- "$tmp/check"; rmdir -- "$tmp"' EXIT
src=(scripts/AxisPortableHostConfig.swift scripts/AxisPortableHostResolver.swift)
xcrun --sdk macosx swiftc -warnings-as-errors -target arm64-apple-macos12.0 -typecheck "${src[@]}"
xcrun --sdk macosx swiftc -warnings-as-errors -target arm64-apple-macos12.0 -D AXIS_PORTABLE_HOST_RESOLVER_TEST "${src[@]}" tests/native-portable-host-resolver-test.swift -o "$tmp/check"
"$tmp/check"
