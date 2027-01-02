#!/usr/bin/env bash
# Real C runtime resource guards against synthetic short/invalid Mach replies.
# No model file, inference, actual app, signing, credentials or network.
set -euo pipefail
cd "$(dirname "$0")/.."
qa=$(mktemp -d /private/tmp/axis-runtime-footprint.XXXXXX);trap 'rm -rf "$qa"' EXIT
base=services/host/native;llama=/opt/homebrew/Cellar/llama.cpp/1.0.0;ggml=/opt/homebrew/opt/ggml
flags=(-Wall -Wextra -Werror -Wno-deprecated-declarations -mmacosx-version-min=27.2 -DAXIS_LOCAL_MODEL_PROFILE_LIGHT=1 -I"$llama/include" -I"$ggml/include")
libs=(-framework Foundation -framework Security -framework CoreFoundation "$llama/lib/libllama.1.dylib" "$ggml/lib/libggml.1.dylib" "$ggml/lib/libggml-base.1.dylib" -Wl,-rpath,"$llama/lib" -Wl,-rpath,"$ggml/lib")
xcrun clang "${flags[@]}" tests/native-local-runtime-footprint-test.c "${libs[@]}" -o "$qa/fixed"
xcrun clang "${flags[@]}" -DAXIS_TEST_CHAT_RUNTIME=1 tests/native-local-runtime-footprint-test.c "$base/local_model_inference.c" "$base/local_chat_contract.c" "${libs[@]}" -o "$qa/chat"
set +e
"$qa/fixed";fixed=$?
"$qa/chat";chat=$?
set -e
[[ $fixed == 0 && $chat == 0 ]]
