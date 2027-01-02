#!/usr/bin/env bash
# Regression of the sign-before-PowerBox readiness command. No model, signing,
# account, app, network, or user files. Production CLI has no argument override.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ! -f scripts/native-local-model-memory-preflight.sh ]]; then
  echo 'FAIL: no read-only resource preflight entry before signing' >&2
  exit 1
fi
qa=$(mktemp -d /private/tmp/axis-model-memory-regression.XXXXXX)
trap 'rm -rf "$qa"' EXIT
/usr/bin/clang -Wall -Wextra -Werror -O2 -DAXIS_LOCAL_MODEL_PROFILE_LIGHT=1 tests/native-local-model-memory-test.c -o "$qa/memory-test"
env -i PATH=/usr/bin:/bin "$qa/memory-test"
set +e
out=$(bash scripts/native-local-model-memory-preflight.sh)
rc=$?
set -e
python3 - "$rc" "$out" <<'PYCHECK'
import re,sys
rc=int(sys.argv[1]); out=sys.argv[2]
m=re.fullmatch(r'AXIS_LIGHT_MEMORY (READY|INSUFFICIENT|UNKNOWN) total_bytes=(\d+) available_bytes=(\d+) required_bytes=(\d+)',out)
assert m,repr(out)
state,total,available,required=m.groups();total,available,required=map(int,(total,available,required))
assert required==4249496448
assert rc=={'READY':0,'INSUFFICIENT':2,'UNKNOWN':3}[state]
if state=='READY': assert total>=required and required<=available<=total
elif state=='INSUFFICIENT': assert total>0 and 0<=available<=total and (total<required or available<required)
else: assert (total,available)==(0,0)
PYCHECK
set +e
extra=$(bash scripts/native-local-model-memory-preflight.sh --required=1 2>&1)
extra_rc=$?
set -e
[[ "$extra_rc" == 64 && "$extra" != *AXIS_LIGHT_MEMORY* ]]
printf '%s\n' 'PASS real read-only LIGHT readiness CLI with exact threshold, state/exit consistency, no argument override'
