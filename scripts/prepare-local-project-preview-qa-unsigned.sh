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
git archive "$revision" apps/axis_client services/host/native scripts/prepare-local-project-preview-qa-source.py | tar -x -C "$stage/source"
openssl_bin=/opt/homebrew/opt/openssl@3/bin/openssl
[[ -x "$openssl_bin" ]] || { echo "OpenSSL required" >&2; exit 77; }
"$openssl_bin" genpkey -algorithm ED25519 -out "$stage/publisher-private.pem"
chmod 600 "$stage/publisher-private.pem"
"$openssl_bin" pkey -in "$stage/publisher-private.pem" -pubout -outform DER -out "$stage/publisher-public.der"
python3 "$stage/source/scripts/prepare-local-project-preview-qa-source.py" "$stage" "$revision"
qa_id="$(cat "$stage/qa-bundle-id")"
[[ "$qa_id" =~ ^com\.axis\.qa\.localProjectPreview\.[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$ ]] || exit 77
cd "$stage/source/apps/axis_client"
# Only the isolated source/build paths are modified. Use installed packages.
flutter pub get --offline > "$stage/pub.log" 2>&1
flutter build macos --config-only --release --no-pub --target=lib/local_project_preview_qa_main.dart > "$stage/config.log" 2>&1
cd macos
xcodebuild -workspace Runner.xcworkspace -scheme Runner -configuration Release -derivedDataPath "$stage/derived" -disableAutomaticPackageResolution CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= DEVELOPMENT_TEAM= ARCHS=arm64 ONLY_ACTIVE_ARCH=YES 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) AXIS_LOCAL_PROJECT_PREVIEW_QA' CODE_SIGN_ENTITLEMENTS=Runner/LocalProjectPreviewQA.entitlements build > "$stage/build.log" 2>&1
app="$stage/derived/Build/Products/Release/AxisLocalPreviewQA.app"
[[ -d "$app" ]]
[[ "$(xcrun lipo -archs "$app/Contents/MacOS/AxisLocalPreviewQA")" == arm64 ]] || { echo "QA must be arm64-only" >&2; exit 77; }
/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" | grep -Fx "$qa_id"
/usr/libexec/PlistBuddy -c 'Print :AxisSourceRevision' "$app/Contents/Info.plist" | grep -Fx "$revision"
# An arm64 linker may emit ad-hoc Mach-O metadata; never Apple-sign this bundle.
/usr/bin/codesign -dv --verbose=4 "$app" > "$stage/unsigned-check.txt" 2>&1 || true
if grep -Eq '^Authority=|^TeamIdentifier=[A-Z0-9]{10}$' "$stage/unsigned-check.txt"; then
  echo "Unexpected signing authority; stop" >&2; exit 77
fi
echo "QA_BUNDLE_ID=$qa_id"
echo "QA_UNSIGNED_APP=$app"
