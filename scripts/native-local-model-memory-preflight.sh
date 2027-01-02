#!/usr/bin/env bash
# Only read current system memory with the same Mach sampler and fixed LIGHT
# policy used by inference. No model, app, credentials, network or signing.
# Result: 0 ready snapshot; 2 insufficient; 3 observation unknown; 64 bad args.
# The actual signed process must still independently re-check every gate.
set -euo pipefail
if [[ $# != 0 ]]; then echo 'Usage: native-local-model-memory-preflight.sh (no arguments)' >&2; exit 64; fi
cd "$(dirname "$0")/.."
qa=$(mktemp -d /private/tmp/axis-model-memory-preflight.XXXXXX)
trap 'rm -rf "$qa"' EXIT
/usr/bin/clang -Wall -Wextra -Werror -O2 -DAXIS_LOCAL_MODEL_PROFILE_LIGHT=1 services/host/native/local_model_memory_preflight.c -o "$qa/probe"
env -i PATH=/usr/bin:/bin "$qa/probe"
