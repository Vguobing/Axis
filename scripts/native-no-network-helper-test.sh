#!/usr/bin/env bash
# Disposable ad-hoc signed command-line probe only. Never launch an unsigned
# fallback; never open an app, use actual model bytes or touch host/network settings.
set -euo pipefail
cd "$(dirname "$0")/.."
qa="$(mktemp -d /private/tmp/axis-offline-probe.XXXXXX)"
trap 'rm -rf "$qa"' EXIT
chmod 700 "$qa"
mode=app-sandbox
if [ "${1:-}" = "--additional-seatbelt" ] && [ "$#" = 1 ]; then
  mode=additional-seatbelt
elif [ "$#" != 0 ]; then
  echo "Usage: $0 [--additional-seatbelt]" >&2; exit 2
fi
cat > "$qa/entitlements.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
</dict></plist>
PLIST
if [ "$mode" = app-sandbox ]; then
  /usr/bin/clang -Wall -Wextra -Werror -O2 \
    -framework CoreFoundation -framework Security \
    services/host/native/no_network_helper_probe.c -o "$qa/probe"
  /usr/bin/codesign --force --sign - --identifier "com.axis.qa.offlineprobe" \
    --entitlements "$qa/entitlements.plist" "$qa/probe"
  /usr/bin/codesign --verify --strict "$qa/probe"
  # Read signed entitlement XML, not merely the source entitlement template.
  /usr/bin/codesign -d --xml --entitlements "$qa/effective.plist" "$qa/probe"
  /usr/bin/plutil -convert json -o "$qa/effective.json" "$qa/effective.plist"
else
  # Explicit separate deprecated Seatbelt fixture. No automatic fallback and
  # never run unsigned/unconfined: Node launches only /usr/bin/sandbox-exec.
  /usr/bin/clang -Wall -Wextra -Werror -O2 -DAXIS_ADDITIONAL_SEATBELT_FIXTURE=1 \
    services/host/native/no_network_helper_probe.c -o "$qa/probe"
  /usr/bin/codesign --force --sign - --identifier "com.axis.qa.offlineprobe.seatbelt" "$qa/probe"
  /usr/bin/codesign --verify --strict "$qa/probe"
  cp services/host/native/no_network_probe_fixture.sb "$qa/probe.sb"
fi
AXIS_OFFLINE_PROBE_MODE="$mode" AXIS_OFFLINE_PROBE_ROOT="$qa" node --test tests/native-no-network-helper.test.mjs
