#!/usr/bin/env bash
# Static/isolated Swift native quit checks; no actual user UI or host access.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /tmp/axis-quit-swift-qa.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
/usr/bin/xcrun swiftc -D AXIS_QUIT_TEST -parse-as-library -module-cache-path "$qa/cache" \
  apps/axis_client/macos/Runner/AppDelegate.swift tests/macos-client-quit-test.swift -o "$qa/test"
"$qa/test"
/usr/bin/xcrun ibtool --errors --warnings --notices --compile "$qa/MainMenu.nib" apps/axis_client/macos/Runner/Base.lproj/MainMenu.xib
python3 - <<'PY'
import xml.etree.ElementTree as ET
root = ET.parse("apps/axis_client/macos/Runner/Base.lproj/MainMenu.xib")
quit_item = root.find(".//menuItem[@title='Quit APP_NAME']")
assert quit_item is not None and quit_item.attrib["keyEquivalent"] == "q"
assert quit_item.find("modifierMask").attrib["command"] == "YES"
action = quit_item.find("connections/action")
assert action.attrib["selector"] == "quitAxisClient:"
assert root.find(".//customObject[@id='" + action.attrib["target"] + "']").attrib["customClass"] == "AppDelegate"
for title,selector in [("Copy","copy:"),("Paste","paste:"),("Cut","cut:"),("Undo","undo:")]:
    assert root.find(".//menuItem[@title='" + title + "']/connections/action").attrib["selector"] == selector
print("Real native MainMenu XIB: explicit Axis Cmd+Q target, existing Edit menu intact: PASS")
PY
