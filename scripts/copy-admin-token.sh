#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
test -f .axis-runtime/admin-token || { echo "请先启动本地主机 ./scripts/start-host.sh"; exit 1; }
command -v pbcopy >/dev/null || { echo "当前系统不支持 pbcopy；请在安全的本地界面读取令牌。"; exit 1; }
pbcopy < .axis-runtime/admin-token
echo "已复制本地管理员令牌（未打印）；只粘贴到 Axis 客户端。连接后请清理剪贴板。"
