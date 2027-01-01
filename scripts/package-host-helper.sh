#!/usr/bin/env bash
# Build a dedicated local AppKit helper, then re-seal the parent sandbox app.
# Invoked on a staged generated app only, never on the user's running app.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# -eq 4 ]] || { echo "Usage: package-host-helper.sh APP RUNTIME PORT HOST_BUNDLE_ID" >&2; exit 1; }
app="$1"; runtime="$2"; port="$3"; helper_id="$4"
[[ -d "$app/Contents" && "$app" == /* && "$runtime" == /* ]] || { echo "Expected absolute staged app/runtime paths" >&2; exit 1; }
node="$(command -v node)"
[[ "$node" == /* && -x "$node" ]] || { echo "Node is not available locally" >&2; exit 1; }
"$node" -e 'if(Number(process.versions.node.split(".")[0])<24)process.exit(1)'
helper="$app/Contents/Helpers/AxisHost.app"
[[ ! -e "$helper" ]] || { echo "Refuse to overwrite existing helper" >&2; exit 1; }
# Do not create or sign any helper until the staged parent and host source
# agree exactly. Optional metadata is copied only from a verified parent seal.
parent_metadata="$(python3 scripts/host-helper-version.py "$app" services/host/package.json)"
mkdir -p "$helper/Contents/MacOS" "$helper/Contents/Resources/host"
for f in host-manager.mjs lifecycle.mjs server.mjs store.mjs workbench.mjs directory_project_admin.mjs directory_project_registry.mjs local_model_inventory.mjs local_model_inventory_admin.mjs native_model_qa_admin.mjs provider_account_admin.mjs remote_pairing.mjs remote_control.mjs remote_certificate.mjs remote_listener.mjs remote_store_bridge.mjs remote_store_bridge_v2.mjs remote_device_identity_registry.mjs remote_device_list_v2.mjs remote_device_identity_contract.mjs remote_transport.mjs remote_workspace_guard_schema.mjs; do
  cp "services/host/$f" "$helper/Contents/Resources/host/$f"
done
/usr/bin/xcrun swiftc -parse-as-library -O scripts/AxisHostLauncher.swift -o "$helper/Contents/MacOS/AxisHost"
python3 - "$helper/Contents/Info.plist" "$node" "$runtime" "$port" "$helper_id" "$parent_metadata" <<'PY'
import json,plistlib,sys
dest,node,runtime,port,bundle,metadata=sys.argv[1:]
port=int(port)
assert 1024<=port<=65535 and bundle.startswith("com.axis.local.")
with open(dest,"wb") as f:
 plistlib.dump({"CFBundleExecutable":"AxisHost","CFBundleIdentifier":bundle,"CFBundleName":"Axis Host","CFBundlePackageType":"APPL",**json.loads(metadata),"LSUIElement":True,"AxisNodePath":node,"AxisRuntimePath":runtime,"AxisPort":port},f)
PY
/usr/bin/codesign --force --sign - "$helper"
# The generated Mac app is debug/ad hoc signed. Preserve its original sandbox
# entitlements; signing the added helper is not a sandbox escape or new GUI grants.
entitlements="$(mktemp)"
trap 'rm -f "$entitlements"' EXIT
/usr/bin/codesign -d --entitlements :- "$app" >"$entitlements" 2>/dev/null
/usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' "$entitlements" | grep -qx true
/usr/bin/codesign --force --sign - --entitlements "$entitlements" "$app"
/usr/bin/codesign --verify --deep --strict "$app"
echo "Independent local Axis Host helper packaged; GUI sandbox preserved."
