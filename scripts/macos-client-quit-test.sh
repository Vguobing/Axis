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
# Cmd+F must be a direct workspace action rather than the native Find panel.
# Keep native Find commands clickable and preserve Cmd+Shift/Option/Ctrl variants.
search_item = root.find(".//menuItem[@title='Search Workspace…']")
assert search_item is not None and search_item.get("keyEquivalent") == "f", "Missing native workspace Cmd+F menu action"
assert search_item.find("modifierMask").attrib == {"key": "keyEquivalentModifierMask", "command": "YES"}
search_action = search_item.find("connections/action")
assert search_action.get("selector") == "focusWorkspaceSearch:"
assert root.find(".//customObject[@id='" + search_action.get("target") + "']").get("customClass") == "AppDelegate"
native_find = root.find(".//menuItem[@title='Find…']")
assert not native_find.get("keyEquivalent") and native_find.find("connections/action").get("selector") == "performFindPanelAction:"
find_replace = root.find(".//menuItem[@title='Find and Replace…']")
assert find_replace.get("keyEquivalent") == "f" and find_replace.find("modifierMask").get("option") == "YES"
fullscreen = root.find(".//menuItem[@title='Enter Full Screen']")
assert fullscreen.get("keyEquivalent") == "f" and fullscreen.find("modifierMask").get("control") == "YES"
settings = root.find(".//menuItem[@title='Settings…']")
assert settings.get("keyEquivalent") == "," and settings.find("connections/action").get("selector") == "openPreferences:"
print("Native workspace search owns plain Cmd+F, other Find, fullscreen, Settings and Edit commands preserved: PASS")
PY
