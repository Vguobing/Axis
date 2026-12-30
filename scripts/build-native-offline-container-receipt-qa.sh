#!/usr/bin/env bash
# Only build and verify a minimal synthetic container receipt bundle. No
# model libraries, model files, app launch, user data or system changes.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$(mktemp -d /private/tmp/axis-offline-receipt-qa.XXXXXX)"
chmod 700 "$root"
app="$root/AxisOfflineReceiptQA.app"
bundle="com.axis.qa.offlinereceipt.$(uuidgen | tr '[:upper:]' '[:lower:]')"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bundle</string>
<key>CFBundleExecutable</key><string>AxisOfflineReceiptQA</string>
<key>CFBundleName</key><string>Axis Offline Receipt QA</string>
<key>CFBundleDisplayName</key><string>Axis Offline Receipt QA</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>AxisQAReceiptProtocol</key><string>container-smoke-v1</string>
<key>LSMinimumSystemVersion</key><string>12.0</string>
</dict></plist>
PLIST
cat > "$root/entitlements.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>
PLIST
/usr/bin/clang -fobjc-arc -Wall -Wextra -Werror -Wno-deprecated-declarations -O2 \
  -framework AppKit -framework Foundation -framework CoreFoundation -framework Security \
  services/host/native/offline_container_receipt_app.m -o "$app/Contents/MacOS/AxisOfflineReceiptQA"
codesign --force --sign - --entitlements "$root/entitlements.plist" "$app"
codesign --verify --strict --deep "$app"
codesign -d --xml --entitlements "$root/actual-entitlements.plist" "$app"
plutil -convert json -o "$root/actual-entitlements.json" "$root/actual-entitlements.plist"
node -e 'const x=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")); if(Object.keys(x).length!==1||x["com.apple.security.app-sandbox"]!==true) process.exit(1);' "$root/actual-entitlements.json"
printf '%s\n' "APP=$app" "BUNDLE=$bundle" "ROOT=$root"
shasum -a 256 "$app/Contents/MacOS/AxisOfflineReceiptQA"
printf '%s\n' 'BUILD_AND_SIGNATURE_ONLY; NOT LAUNCHED; CONTAINER RUNTIME NOT VERIFIED; NO MODEL'
