#!/usr/bin/env bash
# Pure helper regression; clear child environment and test only synthetic
# proxy names. No app launch, network, credentials, model, or host mutation.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /private/tmp/axis-proxy-env-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
/usr/bin/clang -Wall -Wextra -Werror -O2 tests/native-no-network-proxy-env-test.c -o "$qa/probe"
# Explicit synthetic parent marker in a private subshell, no inherited user
# values are read or modified. Child and parent's environment are independent.
(
  export HTTPS_PROXY=AXIS_SYNTHETIC_PARENT_ONLY
  env -i PATH=/usr/bin:/bin HTTPS_PROXY=AXIS_SYNTHETIC_CHILD_ONLY "$qa/probe"
  [[ "$HTTPS_PROXY" == AXIS_SYNTHETIC_PARENT_ONLY ]]
  printf '%s\n' 'PASS (parent synthetic environment unchanged)'
)
