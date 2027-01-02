#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CI=true FLUTTER_SUPPRESS_ANALYTICS=true
export DART_BIN="${DART_BIN:-dart}"
(cd apps/axis_client && flutter --no-version-check pub get --offline)
node --test tests/*.test.mjs
python3 -B tests/audit-release-artifact.test.py
python3 -B tests/source-dependency-inventory.test.py; python3 -B scripts/source-dependency-inventory.py | cmp - docs/SOURCE-DEPENDENCY-INVENTORY.json || { echo "Dependency inventory stale or refused; review evidence, regenerate with scripts/source-dependency-inventory.py, then commit the JSON." >&2; exit 1; }
(cd apps/axis_client && flutter --no-version-check analyze --no-pub && flutter --no-version-check test --no-pub --reporter expanded)

# Native Apple platform tests are isolated; QR fixtures never open the camera or real app.
if [[ "$(uname -s)" == Darwin ]]; then
  bash scripts/macos-credential-scope-test.sh
  bash scripts/macos-outbox-test.sh
  bash scripts/macos-workspace-layout-test.sh
  bash scripts/macos-appearance-test.sh
  bash scripts/macos-client-quit-test.sh
  bash scripts/macos-window-chrome-test.sh
  bash scripts/native-remote-scope-test.sh
  bash scripts/native-remote-channel-test.sh
  bash scripts/native-remote-credentials-test.sh
  bash scripts/native-remote-installation-proof-test.sh
  bash scripts/native-secure-installation-storage-test.sh
  bash scripts/native-remote-credentials-v2-test.sh
  bash scripts/native-verified-actor-state-test.sh
  bash scripts/native-v2-enrollment-coordinator-test.sh
  bash scripts/native-v2-selection-test.sh
  bash scripts/native-v2-maintenance-test.sh
  bash scripts/native-v2-workspace-outbox-test.sh
  bash scripts/native-conversation-save-test.sh
  bash scripts/native-conversation-directory-save-test.sh
  bash scripts/native-conversation-export-channel-test.sh
  bash scripts/native-local-project-preview-test.sh
  bash scripts/native-local-project-preview-qa-manifest-test.sh
  bash scripts/native-no-network-proxy-env-test.sh
  bash scripts/native-local-model-policy-test.sh
  bash scripts/native-local-model-memory-preflight-test.sh
  bash scripts/native-local-model-file-grant-test.sh
  bash scripts/native-local-model-import-wire-test.sh
  bash scripts/native-peer-seal-contract-test.sh
  bash scripts/native-openai-plan-sign-in-contract-test.sh
  bash scripts/native-openai-plan-id-token-verifier-test.sh
  bash scripts/native-openai-plan-public-trust-loader-test.sh
  bash scripts/native-local-model-qa-channel-test.sh
  bash scripts/native-offline-container-receipt-test.sh
  bash scripts/native-deepseek-private-balance-test.sh
  bash scripts/native-deepseek-credential-vault-test.sh
  bash scripts/native-deepseek-secure-entry-test.sh
  bash scripts/native-local-provider-test.sh
  bash scripts/native-provider-signing-qa-test.sh
  bash scripts/native-local-chat-receiver-ledger-test.sh
  bash scripts/native-local-chat-xpc-test.sh
  bash scripts/native-local-chat-xpc-fixture-test.sh
  bash scripts/native-local-chat-real-receiver-test.sh
  bash scripts/native-local-chat-runtime-gate-test.sh
  bash scripts/native-local-runtime-footprint-test.sh
  bash scripts/native-portable-host-config-test.sh
  bash scripts/native-portable-host-resolver-test.sh
  bash scripts/native-portable-runtime-guard-test.sh
  bash scripts/native-build-info-test.sh
  bash scripts/native-enrollment-transport-test.sh
  bash scripts/ios-remote-outbox-test.sh
  bash scripts/macos-pairing-qr-test.sh
  bash scripts/native-remote-qr-scan-test.sh
fi
