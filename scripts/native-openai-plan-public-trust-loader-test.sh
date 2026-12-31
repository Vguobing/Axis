#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d /tmp/axis-siwc-public-trust.XXXXXX)
trap 'rm -f -- "$tmp/check"; rmdir -- "$tmp"' EXIT
src=(services/host/native/AxisOpenAIPlanSignInContract.swift services/host/native/AxisOpenAIPlanIDTokenVerifier.swift services/host/native/AxisOpenAIPlanPublicTrustLoader.swift)
xcrun --sdk macosx swiftc -warnings-as-errors -target arm64-apple-macos12.0 -typecheck "${src[@]}"
xcrun --sdk macosx swiftc -warnings-as-errors -target arm64-apple-macos12.0 -D AXIS_OPENAI_PUBLIC_TRUST_TEST "${src[@]}" tests/native-openai-plan-public-trust-loader-test.swift -o "$tmp/check"
"$tmp/check"
