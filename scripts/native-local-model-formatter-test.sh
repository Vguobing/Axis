#!/usr/bin/env bash
# Unit-only test of the installed pinned C formatter. No backend init or model.
set -euo pipefail
cd "$(dirname "$0")/.."
llama=/opt/homebrew/Cellar/llama.cpp/1.0.0
qa="$(mktemp -d /private/tmp/axis-model-formatter-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
/usr/bin/clang -Wall -Wextra -Werror -O2 -I"$llama/include" -I/opt/homebrew/opt/ggml/include tests/native-local-model-formatter-test.c "$llama/lib/libllama.1.dylib" -Wl,-rpath,"$llama/lib" -o "$qa/formatter"
env -i PATH=/usr/bin:/bin "$qa/formatter"
