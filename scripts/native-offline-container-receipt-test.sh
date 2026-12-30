#!/usr/bin/env bash
# Synthetic fixture only: no AppKit launch, model, or user container.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /private/tmp/axis-container-unit-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
/usr/bin/clang -Wall -Wextra -Werror -O2 tests/native-offline-container-receipt-test.c -o "$qa/probe"
env -i PATH=/usr/bin:/bin "$qa/probe"
node --test tests/native-offline-container-receipt.test.mjs tests/native-local-model-qa-protocol.test.mjs
