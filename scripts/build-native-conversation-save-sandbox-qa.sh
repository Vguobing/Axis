#!/usr/bin/env bash
# Build only; never opens app, invokes NSSavePanel or writes user data.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$(mktemp -d /private/tmp/axis-export-sandbox-qa.XXXXXX)"
app="$root/AxisExportSandboxQA.app"
bundle="com.axis.qa.exportsandbox.$(uuidgen | tr '[:upper:]' '[:lower:]')"
mkdir -p "$app/Contents/MacOS" "$root/destination" "$root/compiler-cache"
chmod 700 "$root" "$root/destination"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bundle</string>
<key>CFBundleExecutable</key><string>AxisExportSandboxQA</string>
<key>CFBundleName</key><string>Axis Export Sandbox QA</string>
<key>CFBundleDisplayName</key><string>Axis Export Sandbox QA</string>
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
<key>com.apple.security.files.user-selected.read-write</key><true/>
</dict></plist>
PLIST
xcrun swiftc -swift-version 6 -parse-as-library -module-cache-path "$root/compiler-cache" \
  apps/axis_client/macos/Runner/AxisConversationExportSave.swift \
  tests/native-conversation-save-sandbox-harness.swift \
  -o "$app/Contents/MacOS/AxisExportSandboxQA"
codesign --force --sign - --entitlements "$root/entitlements.plist" "$app"
codesign --verify --strict "$app"
cat > "$root/expected.json" <<'JSON'
{
  "format": "axis-conversation",
  "version": 1,
  "title": "Disposable QA only",
  "messageCount": 1,
  "messages": [{"role":"user","body":"Synthetic sandbox export fixture","createdAtMillis":1700000000000}]
}
JSON
printf '%s\n' "APP=$app" "BUNDLE=$bundle" \
  "DESTINATION=$root/destination/axis-conversation-synthetic.json" \
  "EXPECTED=$root/expected.json"
shasum -a 256 "$root/expected.json"
wc -c < "$root/expected.json"
codesign -d --entitlements :- "$app" 2>/dev/null
