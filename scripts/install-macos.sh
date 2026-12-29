#!/usr/bin/env bash
# Install a verified local debug build at a stable path for the Dock.
set -euo pipefail
cd "$(dirname "$0")/.."
source_app="$PWD/apps/axis_client/build/macos/Build/Products/Debug/Axis.app"
target="$PWD/dist/Axis.app"
bundle_id=com.axis.local.axisClient
read_id(){ /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist"; }
[[ -d "$source_app" && "$(read_id "$source_app")" == "$bundle_id" ]] || { echo "请先构建正常的 Axis Mac 应用。"; exit 1; }
ensure_axis_not_running() {
  local status=0
  # Check both process name and bundle path, including a launch with args.
  for query in name path; do
    status=0
    if [[ "$query" == name ]]; then
      /usr/bin/pgrep -x Axis >/dev/null || status=$?
    else
      /usr/bin/pgrep -f '/Axis.app/Contents/MacOS/Axis($| )' >/dev/null || status=$?
    fi
    case "$status" in
      0) echo "请先正常退出 Axis 应用，再安装新版本。"; exit 1 ;;
      1) ;; # not found
      *) echo "无法可靠检查 Axis 运行状态；不覆盖现有应用。"; exit 1 ;;
    esac
  done
}
ensure_axis_not_running
mkdir -p dist
stage="$(mktemp -d "$PWD/dist/.stage.XXXXXX")"
staged="$stage/Axis.app"
/usr/bin/ditto "$source_app" "$staged"
./scripts/package-host-helper.sh "$staged" "$PWD/.axis-runtime" 8788 com.axis.local.hostHelper
/usr/bin/codesign --verify --deep --strict "$staged"
ensure_axis_not_running
backup=""
if [[ -e "$target" ]]; then
  [[ -d "$target" && ! -L "$target" && "$(read_id "$target")" == "$bundle_id" ]] || { echo "现有路径不是 Axis 应用，不覆盖。"; exit 1; }
  backup="$PWD/dist/Axis.previous.$(date +%Y%m%d-%H%M%S).app"
  [[ ! -e "$backup" ]] || { echo "备份路径已存在，请稍后重试。"; exit 1; }
  mv "$target" "$backup"
fi
if ! mv "$staged" "$target"; then
  [[ -z "$backup" ]] || mv "$backup" "$target"
  exit 1
fi
rmdir "$stage"
echo "Installed: $target"
[[ -z "$backup" ]] || echo "Previous generated build retained: $backup"
