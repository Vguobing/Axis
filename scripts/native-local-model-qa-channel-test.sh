#!/usr/bin/env bash
# Synthetic cooperative receipt transport only; no AppKit launch, network, or model.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /private/tmp/axis-model-qa-channel.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
/usr/bin/clang -Wall -Wextra -Werror -O2 tests/native-local-model-qa-channel-test.c -o "$qa/probe"
env -i PATH=/usr/bin:/bin "$qa/probe"
node --test tests/native-local-model-qa-protocol.test.mjs
