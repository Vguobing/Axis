#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/axis-build-info.XXXXXX")"
trap 'rm -rf "$work"' EXIT
swiftc -D AXIS_BUILD_INFO_TEST -parse-as-library apps/axis_client/native/AxisBuildInfo.swift tests/native-build-info-test.swift -o "$work/test"
"$work/test"
