#!/usr/bin/env bash
# Build only; never opens app, invokes NSSavePanel or writes user data.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$(mktemp -d /private/tmp/axis-export-directory-qa.XXXXXX)"
app="$root/AxisDirectorySandboxQA.app"
bundle="com.axis.qa.directorysandbox.$(uuidgen | tr '[:upper:]' '[:lower:]')"
mkdir -p "$app/Contents/MacOS" "$root/directory" "$root/file-diagnostic" "$root/compiler-cache"
chmod 700 "$root" "$root/directory" "$root/file-diagnostic"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bundle</string>
<key>CFBundleExecutable</key><string>AxisDirectorySandboxQA</string>
<key>CFBundleName</key><string>Axis Directory Sandbox QA</string>
<key>CFBundleDisplayName</key><string>Axis Directory Sandbox QA</string>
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
  apps/axis_client/macos/Runner/AxisConversationExportDirectorySave.swift \
  tests/native-conversation-directory-save-sandbox-harness.swift \
  -o "$app/Contents/MacOS/AxisDirectorySandboxQA"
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
  "DIRECTORY=$root/directory" "DESTINATION=$root/directory/axis-conversation-synthetic.json" \
  "FILE_PROBE=$root/file-diagnostic/synthetic-file-target-probe.json" \
  "EXPECTED=$root/expected.json"
shasum -a 256 "$root/expected.json"
wc -c < "$root/expected.json"
codesign -d --entitlements :- "$app" 2>/dev/null
