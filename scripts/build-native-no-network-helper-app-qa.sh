#!/usr/bin/env bash
# Build/sign/verify only. Never opens or executes an app, touches a real model,
# accesses user data or changes system permissions.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$(mktemp -d /private/tmp/axis-offline-app-qa.XXXXXX)"
chmod 700 "$root"
app="$root/AxisOfflineHelperQA.app"
bundle="com.axis.qa.offlinehelper.$(uuidgen | tr '[:upper:]' '[:lower:]')"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bundle</string>
<key>CFBundleExecutable</key><string>AxisOfflineHelperQA</string>
<key>CFBundleName</key><string>Axis Offline Helper QA</string>
<key>CFBundleDisplayName</key><string>Axis Offline Helper QA</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>12.0</string>
</dict></plist>
PLIST
cat > "$root/entitlements.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
</dict></plist>
PLIST
printf 'AXIS_SYNTHETIC_MODEL_V1\n' > "$app/Contents/Resources/synthetic-model.txt"
printf 'AXIS_SYNTHETIC_PROMPT_V1\n' > "$app/Contents/Resources/synthetic-prompt.txt"
/usr/bin/clang -fobjc-arc -Wall -Wextra -Werror -Wno-deprecated-declarations -O2 \
  -framework AppKit -framework Foundation -framework CoreFoundation -framework Security \
  services/host/native/no_network_helper_app.m -o "$app/Contents/MacOS/AxisOfflineHelperQA"
codesign --force --sign - --entitlements "$root/entitlements.plist" "$app"
codesign --verify --strict --deep "$app"
codesign -d --xml --entitlements "$root/actual-entitlements.plist" "$app"
plutil -convert json -o "$root/actual-entitlements.json" "$root/actual-entitlements.plist"
node -e 'const x=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")); if(Object.keys(x).length!==1||x["com.apple.security.app-sandbox"]!==true) process.exit(1);' "$root/actual-entitlements.json"
printf '%s\n' "APP=$app" "BUNDLE=$bundle" "ROOT=$root"
shasum -a 256 "$app/Contents/MacOS/AxisOfflineHelperQA" "$app/Contents/Resources/synthetic-model.txt" "$app/Contents/Resources/synthetic-prompt.txt"
printf '%s\n' 'BUILD_AND_SIGNATURE_ONLY; NOT LAUNCHED; EGRESS NOT VERIFIED'
