#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d /tmp/axis-siwc-id-token.XXXXXX)
trap 'rm -f -- "$tmp/check"; rmdir -- "$tmp"' EXIT
contract=services/host/native/AxisOpenAIPlanSignInContract.swift
verifier=services/host/native/AxisOpenAIPlanIDTokenVerifier.swift
xcrun --sdk macosx swiftc -warnings-as-errors -target arm64-apple-macos12.0 -typecheck "$contract" "$verifier"
xcrun --sdk macosx swiftc -warnings-as-errors -target arm64-apple-macos12.0 -D AXIS_OPENAI_PLAN_ID_TOKEN_TEST "$contract" "$verifier" tests/native-openai-plan-id-token-verifier-test.swift -o "$tmp/check"
"$tmp/check"
