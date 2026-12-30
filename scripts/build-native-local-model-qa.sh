#!/usr/bin/env bash
# Build/link/sign a standalone candidate only. Never launches/loads weights,
# uses Ollama, downloads an artifact or modifies installed libraries/settings.
set -euo pipefail
cd "$(dirname "$0")/.."
profile=7b
profile_flags=()
if [[ $# -eq 1 && "$1" == --light-fixed ]]; then
  profile=light-fixed
  profile_flags=(-DAXIS_LOCAL_MODEL_PROFILE_LIGHT=1)
elif [[ $# -ne 0 ]]; then
  echo "Usage: $0 [--light-fixed]" >&2; exit 2
fi
llama=/opt/homebrew/Cellar/llama.cpp/1.0.0
ggml=/opt/homebrew/opt/ggml
omp=/opt/homebrew/opt/libomp
root="$(mktemp -d /private/tmp/axis-local-model-qa.XXXXXX)"
chmod 700 "$root"
app="$root/AxisLocalModelQA.app"
bundle="com.axis.qa.localmodel.$profile.$(uuidgen | tr '[:upper:]' '[:lower:]')"
frameworks="$app/Contents/Frameworks"
plugin="$app/Contents/Resources/CPU/libggml-cpu-apple_m1.so"
mkdir -p "$app/Contents/MacOS" "$frameworks" "$(dirname "$plugin")"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bundle</string>
<key>CFBundleExecutable</key><string>AxisLocalModelQA</string>
<key>CFBundleName</key><string>Axis Local Model QA</string>
<key>CFBundleDisplayName</key><string>Axis Local Model QA</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>AxisQAReceiptProtocol</key><string>container-model-v1</string>
<key>AxisQAProfile</key><string>$profile</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>12.0</string>
</dict></plist>
PLIST
cat > "$root/entitlements.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.files.user-selected.read-only</key><true/>
</dict></plist>
PLIST
# Copy ONLY the installed runtime binary libraries (not model bytes), into the
# disposable QA bundle. CPU plugin is portable Apple M1 baseline for arm64.
cp -L "$llama/lib/libllama.1.dylib" "$frameworks/libllama.1.dylib"
cp -L "$ggml/lib/libggml.1.dylib" "$frameworks/libggml.1.dylib"
cp -L "$ggml/lib/libggml-base.1.dylib" "$frameworks/libggml-base.1.dylib"
cp -L "$omp/lib/libomp.dylib" "$frameworks/libomp.dylib"
cp -L "$ggml/libexec/libggml-cpu-apple_m1.so" "$plugin"
chmod u+w "$frameworks/"*.dylib "$plugin"
for f in "$frameworks/"*.dylib; do
  /usr/bin/install_name_tool -id "@rpath/$(basename "$f")" "$f"
done
/usr/bin/install_name_tool -change /opt/homebrew/opt/ggml/lib/libggml.1.dylib @loader_path/libggml.1.dylib \
  -change /opt/homebrew/opt/ggml/lib/libggml-base.1.dylib @loader_path/libggml-base.1.dylib "$frameworks/libllama.1.dylib"
/usr/bin/install_name_tool -change @rpath/libggml-base.1.dylib @loader_path/libggml-base.1.dylib "$frameworks/libggml.1.dylib"
/usr/bin/install_name_tool -change /opt/homebrew/opt/libomp/lib/libomp.dylib @loader_path/libomp.dylib "$frameworks/libggml-base.1.dylib"
/usr/bin/install_name_tool -change @rpath/libggml-base.1.dylib @loader_path/../../Frameworks/libggml-base.1.dylib \
  -change /opt/homebrew/opt/libomp/lib/libomp.dylib @loader_path/../../Frameworks/libomp.dylib "$plugin"
# Compile/link with the precise installed headers/library versions. No CLI or
# server implementation linked. The only explicit CPU backend load is in the
# bounded invocation, after all runtime gates and manual choice.
common=(-Wall -Wextra -Werror -Wno-deprecated-declarations -O2 -I"$llama/include" -I"$ggml/include" "${profile_flags[@]}")
/usr/bin/clang "${common[@]}" -c services/host/native/local_model_inference.c -o "$root/inference.o"
/usr/bin/clang "${common[@]}" -fobjc-arc -c services/host/native/local_model_qa_app.m -o "$root/app.o"
/usr/bin/clang "$root/app.o" "$root/inference.o" -framework AppKit -framework Foundation -framework CoreFoundation -framework Security \
  "$frameworks/libllama.1.dylib" "$frameworks/libggml.1.dylib" "$frameworks/libggml-base.1.dylib" \
  -Wl,-rpath,@executable_path/../Frameworks -o "$app/Contents/MacOS/AxisLocalModelQA"
# Fail before signing if any staged runtime dependency points at mutable
# Homebrew directories. System libraries/frameworks remain OS-owned.
for f in "$app/Contents/MacOS/AxisLocalModelQA" "$frameworks/"*.dylib "$plugin"; do
  if /usr/bin/otool -L "$f" | tail -n +2 | grep -q '/opt/homebrew'; then echo 'Unpinned external library dependency; refusing build' >&2; exit 1; fi
done
for f in "$frameworks/"*.dylib "$plugin"; do codesign --force --sign - "$f"; codesign --verify --strict "$f"; done
codesign --force --sign - --entitlements "$root/entitlements.plist" "$app"
codesign --verify --strict --deep "$app"
codesign -d --xml --entitlements "$root/actual-entitlements.plist" "$app"
plutil -convert json -o "$root/actual-entitlements.json" "$root/actual-entitlements.plist"
node -e 'const x=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")); if(Object.keys(x).length!==2||x["com.apple.security.app-sandbox"]!==true||x["com.apple.security.files.user-selected.read-only"]!==true) process.exit(1);' "$root/actual-entitlements.json"
printf '%s\n' "PROFILE=$profile" "APP=$app" "BUNDLE=$bundle" "ROOT=$root"
shasum -a 256 "$app/Contents/MacOS/AxisLocalModelQA" "$frameworks/"*.dylib "$plugin"
printf '%s\n' 'BUILD_AND_SIGNATURE_ONLY; NOT LAUNCHED; ACTUAL MODEL NOT LOADED; RUNTIME EGRESS AND POWERBOX NOT VERIFIED'
