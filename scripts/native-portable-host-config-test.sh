#!/usr/bin/env bash
# Pure synthetic metadata only; no real package, signer, runtime, or model.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-portable-host-config.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
source=scripts/AxisPortableHostConfig.swift
xcrun swiftc -warnings-as-errors -typecheck -module-cache-path "$qa/cache" "$source"
xcrun swiftc -warnings-as-errors -parse-as-library -D AXIS_PORTABLE_HOST_CONFIG_TEST -module-cache-path "$qa/cache" "$source" tests/native-portable-host-config-test.swift -o "$qa/check"
"$qa/check"
