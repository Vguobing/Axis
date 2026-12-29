#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../apps/axis_client"
export CI=true FLUTTER_SUPPRESS_ANALYTICS=true
flutter --no-version-check pub get --offline
exec flutter --no-version-check run -d macos --no-pub
