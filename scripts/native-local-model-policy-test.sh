#!/usr/bin/env bash
# Pure synthetic preflight and output-policy regression. No libllama linkage,
# actual model files, external network, app launch or production settings.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /private/tmp/axis-model-policy-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
/usr/bin/clang -Wall -Wextra -Werror -O2 tests/native-local-model-policy-test.c -o "$qa/probe"
env -i PATH=/usr/bin:/bin "$qa/probe"
/usr/bin/clang -Wall -Wextra -Werror -O2 -DAXIS_LOCAL_MODEL_PROFILE_LIGHT=1 tests/native-local-model-policy-test.c -o "$qa/probe-light"
env -i PATH=/usr/bin:/bin "$qa/probe-light"
printf '%s\n' 'PASS (separate fixed 7B and lightweight compile-time profiles)'
