#!/bin/bash
# Prepare a fresh isolated unsigned Flutter QA package from an exact commit.
# No codesign, application launch, fixture host launch, or existing container access.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
revision="${1:-}"
[[ "$revision" =~ ^[0-9a-f]{40}$ ]] && [[ "$(git rev-parse "$revision^{commit}")" == "$revision" ]] || { echo "Exact source commit required" >&2; exit 77; }
stage="$(mktemp -d /private/tmp/axis-local-preview-unsigned.XXXXXX)"
echo "QA_STAGE=$stage"
mkdir "$stage/source"
git archive "$revision" apps/axis_client services/host/native | tar -x -C "$stage/source"
openssl_bin=/opt/homebrew/opt/openssl@3/bin/openssl
[[ -x "$openssl_bin" ]] || { echo "OpenSSL required" >&2; exit 77; }
"$openssl_bin" genpkey -algorithm ED25519 -out "$stage/publisher-private.pem"
chmod 600 "$stage/publisher-private.pem"
"$openssl_bin" pkey -in "$stage/publisher-private.pem" -pubout -outform DER -out "$stage/publisher-public.der"
python3 - "$stage" "$revision" <<'PY'
import pathlib,sys,plistlib
stage=pathlib.Path(sys.argv[1]);rev=sys.argv[2];source=stage/'source'/'apps'/'axis_client'
der=(stage/'publisher-public.der').read_bytes()
assert der[:12].hex()=='302a300506032b6570032100' and len(der)==44
pub=der[12:].hex();assert pub!='0'*64
(stage/'publisher-public.hex').write_text(pub+'\n')
(stage/'source-revision').write_text(rev+'\n')
key=source/'macos/Runner/AxisLocalProjectPreviewQAPublisher.swift'
text=key.read_text();assert text.count('0'*64)==1;key.write_text(text.replace('0'*64,pub))
config=source/'macos/Runner/Configs/AppInfo.xcconfig'
c=config.read_text().replace('PRODUCT_NAME = Axis','PRODUCT_NAME = AxisLocalPreviewQA').replace('PRODUCT_BUNDLE_IDENTIFIER = com.axis.local.axisClient','PRODUCT_BUNDLE_IDENTIFIER = com.axis.qa.localProjectPreview.20270101.v1')
assert 'PRODUCT_BUNDLE_IDENTIFIER = com.axis.qa.localProjectPreview.20270101.v1' in c
config.write_text(c)
info=source/'macos/Runner/Info.plist'
p=plistlib.loads(info.read_bytes());p['AxisLocalProjectPreviewQAEnabled']=True;p['AxisSourceRevision']=rev;p['AxisLocalProjectPreviewEnabled']=False;p['CFBundleDisplayName']='天枢 · 独立文件预览验证'
info.write_bytes(plistlib.dumps(p))
ent=source/'macos/Runner/LocalProjectPreviewQA.entitlements'
ent.write_bytes(plistlib.dumps({'com.apple.security.app-sandbox':True,'com.apple.security.files.user-selected.read-only':True,'com.apple.security.network.client':True}))
PY
cd "$stage/source/apps/axis_client"
# Only the isolated source/build paths are modified. Use installed packages.
flutter pub get --offline > "$stage/pub.log" 2>&1
flutter build macos --config-only --release --no-pub --target=lib/local_project_preview_qa_main.dart > "$stage/config.log" 2>&1
cd macos
xcodebuild -workspace Runner.xcworkspace -scheme Runner -configuration Release -derivedDataPath "$stage/derived" -disableAutomaticPackageResolution CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= DEVELOPMENT_TEAM= ARCHS=arm64 ONLY_ACTIVE_ARCH=YES 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) AXIS_LOCAL_PROJECT_PREVIEW_QA' CODE_SIGN_ENTITLEMENTS=Runner/LocalProjectPreviewQA.entitlements build > "$stage/build.log" 2>&1
app="$stage/derived/Build/Products/Release/AxisLocalPreviewQA.app"
[[ -d "$app" ]]
[[ "$(xcrun lipo -archs "$app/Contents/MacOS/AxisLocalPreviewQA")" == arm64 ]] || { echo "QA must be arm64-only" >&2; exit 77; }
/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" | grep -Fx 'com.axis.qa.localProjectPreview.20270101.v1'
/usr/libexec/PlistBuddy -c 'Print :AxisSourceRevision' "$app/Contents/Info.plist" | grep -Fx "$revision"
# An arm64 linker may emit ad-hoc Mach-O metadata; never Apple-sign this bundle.
/usr/bin/codesign -dv --verbose=4 "$app" > "$stage/unsigned-check.txt" 2>&1 || true
if grep -Eq '^Authority=|^TeamIdentifier=[A-Z0-9]{10}$' "$stage/unsigned-check.txt"; then
  echo "Unexpected signing authority; stop" >&2; exit 77
fi
echo "QA_UNSIGNED_APP=$app"
