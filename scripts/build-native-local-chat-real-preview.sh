#!/usr/bin/env bash
# Build-only (no codesign, no launch, no model file). Independent real preview
# with new exact IDs; no previous synthetic package or OS container touched.
set -euo pipefail
cd "$(dirname "$0")/.."
pub=0000000000000000000000000000000000000000000000000000000000000000
if [[ $# == 2 && $1 == --public-key-hex && $2 =~ ^[0-9a-f]{64}$ ]]; then pub="$2"; elif [[ $# != 0 ]]; then echo 'usage: build-native-local-chat-real-preview.sh [--public-key-hex PUBLIC_PUBLISHER_KEY]' >&2; exit 64; fi
[[ $(uname -m) == arm64 ]] || { echo 'Fixed M1 baseline runtime currently requires arm64' >&2; exit 65; }
qa=$(mktemp -d /tmp/axis-native-real-chat-build.XXXXXX);trap 'rc=$?; if [[ $rc != 0 ]]; then rm -rf "$qa"; fi' EXIT
chmod 700 "$qa";app="$qa/AxisLocalChatGuidedResourcePreview.app";service="$app/Contents/XPCServices/com.axis.local.chatRealPreview.guided.resource.receiver.xpc"
frameworks="$app/Contents/Frameworks";plugin="$app/Contents/Resources/CPU/libggml-cpu-apple_m1.so"
mkdir -p "$app/Contents/MacOS" "$service/Contents/MacOS" "$frameworks" "$(dirname "$plugin")"
llama=/opt/homebrew/Cellar/llama.cpp/1.0.0;ggml=/opt/homebrew/opt/ggml;omp=/opt/homebrew/opt/libomp;base=services/host/native
# Only runtime binary dependencies, explicitly never weights or model catalog.
cp -L "$llama/lib/libllama.1.dylib" "$frameworks/libllama.1.dylib"
cp -L "$ggml/lib/libggml.1.dylib" "$frameworks/libggml.1.dylib"
cp -L "$ggml/lib/libggml-base.1.dylib" "$frameworks/libggml-base.1.dylib"
cp -L "$omp/lib/libomp.dylib" "$frameworks/libomp.dylib"
cp -L "$ggml/libexec/libggml-cpu-apple_m1.so" "$plugin"
chmod u+w "$frameworks/"*.dylib "$plugin"
for f in "$frameworks/"*.dylib; do /usr/bin/install_name_tool -id "@rpath/$(basename "$f")" "$f" 2>/dev/null; done
/usr/bin/install_name_tool -change /opt/homebrew/opt/ggml/lib/libggml.1.dylib @loader_path/libggml.1.dylib -change /opt/homebrew/opt/ggml/lib/libggml-base.1.dylib @loader_path/libggml-base.1.dylib "$frameworks/libllama.1.dylib" 2>/dev/null
/usr/bin/install_name_tool -change @rpath/libggml-base.1.dylib @loader_path/libggml-base.1.dylib "$frameworks/libggml.1.dylib" 2>/dev/null
/usr/bin/install_name_tool -change /opt/homebrew/opt/libomp/lib/libomp.dylib @loader_path/libomp.dylib "$frameworks/libggml-base.1.dylib" 2>/dev/null
/usr/bin/install_name_tool -change @rpath/libggml-base.1.dylib @loader_path/../../Frameworks/libggml-base.1.dylib -change /opt/homebrew/opt/libomp/lib/libomp.dylib @loader_path/../../Frameworks/libomp.dylib "$plugin" 2>/dev/null
# Remove installed Homebrew RPATH values; no fallback lookup outside the
# fixed signed resource graph. All dependency edges are explicit loader paths.
for f in "$frameworks/"*.dylib "$plugin"; do
  if /usr/bin/otool -l "$f" | awk '/cmd LC_RPATH/{x=1} x&&/path /{print $2;x=0}' | grep -Fxq '@loader_path/../lib'; then /usr/bin/install_name_tool -delete_rpath @loader_path/../lib "$f" 2>/dev/null; fi
done
minos=27.2 # observed staged local Homebrew runtime floors; not the product deployment floor
common=(-Wall -Wextra -Werror -Wno-unused-function -Wno-deprecated-declarations "-mmacosx-version-min=$minos" -DAXIS_LOCAL_MODEL_PROFILE_LIGHT=1 -I"$llama/include" -I"$ggml/include" "-DAXIS_REAL_PREVIEW_PUBLIC_KEY_HEX=\"$pub\"")
xcrun clang "${common[@]}" -fobjc-arc -c "$base/local_chat_real_helper.m" -o "$qa/helper.o"
xcrun clang "${common[@]}" -fobjc-arc -c "$base/local_chat_real_receiver.m" -o "$qa/receiver.o"
xcrun clang "${common[@]}" -c "$base/local_chat_inference.c" -o "$qa/inference.o"
xcrun clang "${common[@]}" -c "$base/local_model_inference.c" -o "$qa/model.o"
xcrun clang "${common[@]}" -c "$base/local_chat_contract.c" -o "$qa/contract.o"
swift=(-warnings-as-errors -target "arm64-apple-macos$minos" -parse-as-library -module-cache-path "$qa/cache")
# Thin helper dynamically loads only this fixed signed code AFTER its actual
# hardened/manifest/resource gate and isolation checks; no llama pre-main.
xcrun clang -dynamiclib "-mmacosx-version-min=$minos" "$qa/inference.o" "$qa/model.o" "$qa/contract.o" -framework Foundation -framework Security -framework CoreFoundation "$frameworks/libllama.1.dylib" "$frameworks/libggml.1.dylib" "$frameworks/libggml-base.1.dylib" -Wl,-install_name,@rpath/libAxisLocalLightInference.dylib -o "$frameworks/libAxisLocalLightInference.dylib"
/usr/bin/install_name_tool -change @rpath/libllama.1.dylib @loader_path/libllama.1.dylib -change @rpath/libggml.1.dylib @loader_path/libggml.1.dylib -change @rpath/libggml-base.1.dylib @loader_path/libggml-base.1.dylib "$frameworks/libAxisLocalLightInference.dylib" 2>/dev/null
xcrun swiftc "${swift[@]}" "$base/AxisLocalChatXPCManifest.swift" "$qa/helper.o" "$qa/contract.o" -framework AppKit -framework Foundation -framework Security -framework CoreFoundation -o "$app/Contents/MacOS/AxisLocalChatGuidedResourcePreview"
xcrun swiftc "${swift[@]}" "$base/AxisLocalChatXPCManifest.swift" "$base/AxisLocalChatRealReceiverLedger.swift" "$qa/receiver.o" "$qa/contract.o" -framework Foundation -framework Security -framework CoreFoundation -o "$service/Contents/MacOS/receiver"
python3 - "$app" "$service" "$qa" <<'PY'
import plistlib,sys,pathlib
app,service,root=map(pathlib.Path,sys.argv[1:])
for p,values in ((app,dict(CFBundleIdentifier='com.axis.local.chatRealPreview.guided.resource',CFBundleExecutable='AxisLocalChatGuidedResourcePreview',CFBundlePackageType='APPL',CFBundleName='天枢模型验证',CFBundleDisplayName='天枢 · 模型验证')),(service,dict(CFBundleIdentifier='com.axis.local.chatRealPreview.guided.resource.receiver',CFBundleExecutable='receiver',CFBundlePackageType='XPC!',CFBundleName='天枢独立验证接收器',XPCService=dict(ServiceType='Application')))):
    values.update(CFBundleVersion='1',CFBundleShortVersionString='1.0',LSMinimumSystemVersion='27.2');(p/'Contents/Info.plist').write_bytes(plistlib.dumps(values))
(root/'helper.entitlements').write_bytes(plistlib.dumps({'com.apple.security.app-sandbox':True,'com.apple.security.files.user-selected.read-only':True}))
(root/'receiver.entitlements').write_bytes(plistlib.dumps({'com.apple.security.app-sandbox':True}))
PY
/usr/bin/plutil -lint "$app/Contents/Info.plist" "$service/Contents/Info.plist" "$qa/helper.entitlements" "$qa/receiver.entitlements" >&2
for f in "$app/Contents/MacOS/AxisLocalChatGuidedResourcePreview" "$service/Contents/MacOS/receiver" "$frameworks/"*.dylib "$plugin"; do
  deps=$(/usr/bin/otool -L "$f" | awk 'NR>1{print $1}')
  case "$f" in "$app/Contents/MacOS/AxisLocalChatGuidedResourcePreview"|"$service/Contents/MacOS/receiver")
    if grep -qvE '^(/usr/lib/|/System/Library/)' <<<"$deps"; then echo 'Thin executable loads a non-system dependency before trust gate' >&2; exit 1; fi;;
    *) if grep -qvE '^(/usr/lib/|/System/Library/|@rpath/lib(AxisLocalLightInference|llama\.1|ggml\.1|ggml-base\.1|omp)\.dylib$|@loader_path/(\.\./\.\./Frameworks/)?lib(llama\.1|ggml\.1|ggml-base\.1|omp)\.dylib$)' <<<"$deps"; then echo 'Unapproved staged dependency' >&2; exit 1; fi;;
  esac
  if /usr/bin/otool -l "$f" | awk '/cmd LC_RPATH/{x=1} x&&/path /{print $2;x=0}' | grep -q .; then echo 'Unexpected runtime search path' >&2; exit 1; fi
  floor=$(/usr/bin/otool -l "$f" | awk '/cmd LC_BUILD_VERSION/{x=1} x&&/minos/{print $2;x=0}')
  python3 - "$floor" "$minos" <<'PYCODE'
import sys
version=lambda x:tuple((list(map(int,x.split('.')))+[0,0,0])[:3])
if not sys.argv[1] or any(version(x)>version(sys.argv[2]) for x in sys.argv[1].splitlines()): raise SystemExit('Staged dependency target exceeds explicit independent preview minimum OS')
PYCODE
done
# Next separately authorized milestone signs every staged dylib/plugin with
# exact IDs in seal-native-local-chat-real-runtime.py; run that generator BEFORE
# outer signing so the exact resource bytes are also sealed by Apple. Then sign
# nested service + outer helper; publisher v2 manifest pins actual two CDHashes
# AND SHA256 of Resources/axis-real-runtime-seal-v1.txt as its final field.
printf '%s\n' "$qa"
