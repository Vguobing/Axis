#!/usr/bin/env bash
# No-weight C denial test; requires the same existing local native runtime SDK
# as the independent preview build. No model file, app launch, sign, or install.
set -euo pipefail
cd "$(dirname "$0")/.."
qa=$(mktemp -d /tmp/axis-native-runtime-deny.XXXXXX);trap 'rm -rf "$qa"' EXIT
base=services/host/native;llama=/opt/homebrew/Cellar/llama.cpp/1.0.0;ggml=/opt/homebrew/opt/ggml
flags=(-Wall -Wextra -Werror -Wno-deprecated-declarations -mmacosx-version-min=27.2 -DAXIS_LOCAL_MODEL_PROFILE_LIGHT=1 -I"$llama/include" -I"$ggml/include")
xcrun clang "${flags[@]}" tests/native-local-chat-runtime-gate-test.c "$base/local_chat_inference.c" "$base/local_model_inference.c" "$base/local_chat_contract.c" -framework Foundation -framework Security -framework CoreFoundation "$llama/lib/libllama.1.dylib" "$ggml/lib/libggml.1.dylib" "$ggml/lib/libggml-base.1.dylib" -Wl,-rpath,"$llama/lib" -Wl,-rpath,"$ggml/lib" -o "$qa/test"
"$qa/test"
