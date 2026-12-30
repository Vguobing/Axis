#!/usr/bin/env bash
# Explicit availability-only QA staging. No open/launch/install, no model,
# no live runtime. Bootstrap from a reviewed exact commit, not dirty source.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# -eq 1 && "$1" =~ ^[0-9a-f]{40}$ ]] || { echo 'Usage: stage-native-qa-availability.sh <reviewed full git commit SHA>' >&2; exit 2; }
commit="$1"
[[ "$(git rev-parse "$commit^{commit}")" == "$commit" ]] || { echo 'Not an exact commit' >&2; exit 2; }
# Refuse tracked symlinks/submodules before extracting any file.
tree="$(git ls-tree -r "$commit")"
if grep -E '^(120000|160000) ' <<<"$tree" >/dev/null; then echo 'Archive contains unsupported link/submodule' >&2; exit 2; fi
stage="$(mktemp -d /private/tmp/axis-native-client-qa-stage.XXXXXX)"
chmod 700 "$stage"
identity="$(stat -f '%d:%i' "$stage")"
cleanup(){
  if [[ -d "$stage" && ! -L "$stage" && "$(stat -f '%d:%i' "$stage")" == "$identity" ]]; then rm -rf -- "$stage"; fi
}
trap cleanup EXIT
mkdir -m 700 "$stage/source"
git archive --format=tar "$commit" | tar -xf - -C "$stage/source"
printf '%s\n' "$commit" > "$stage/.stage-commit"
chmod 600 "$stage/.stage-commit"
[[ -f "$stage/source/scripts/stage-native-qa-availability.mjs" ]] || { echo 'Reviewed commit lacks QA staging source' >&2; exit 2; }
# Scoped environment only; never change global TMPDIR or Flutter settings.
# Transfer lifecycle to the staged orchestrator, which owns its own roots.
trap - EXIT
exec env TMPDIR=/private/tmp CI=true FLUTTER_SUPPRESS_ANALYTICS=true /opt/homebrew/bin/node "$stage/source/scripts/stage-native-qa-availability.mjs" "$commit" "$identity"
