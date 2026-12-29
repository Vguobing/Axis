#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="dist/Axis.app"
if [[ ! -d "$app" ]]; then
  app="apps/axis_client/build/macos/Build/Products/Debug/Axis.app"
fi
if [[ ! -d "$app" ]]; then
  echo "尚未发现构建完成的 Mac 应用；请按 README 编译并安装。"
  read -r -p "按回车关闭..."
  exit 1
fi
# Compatibility entry: independent manager owns no unrelated process and
# authenticates host identity before reusing or stopping an instance.
if ! node services/host/host-manager.mjs ensure; then
  echo "本地主机启动失败或被未知/旧服务占用。天枢不会接管其他进程。"
  read -r -p "按回车关闭..."
  exit 1
fi
open "$app"
echo "天枢已请求打开客户端。新版也可直接从程序坞启动主机。"
echo "连接时可选择本安装目录的本机令牌文件，或在本终端输入 c 回车复制私密令牌（只粘贴到天枢安全输入框，随后清理剪贴板）。"
echo "输入 q 回车关闭本启动器，主机继续运行；如确需停止，经验证后输入 s 并确认。"
while IFS= read -r -p "[c/s/q] " reply; do
  case "$reply" in
    c) if node services/host/host-manager.mjs status | grep -q '"state":"ready"'; then ./scripts/copy-admin-token.sh; else echo "主机身份未确认，不复制令牌。"; fi;;
    s)
      read -r -p "确认停止当前已验证的天枢本地主机？输入 yes 确认: " decision
      if [[ "$decision" == yes ]]; then node services/host/host-manager.mjs stop || true; break; fi;;
    q) break;;
    *) echo "输入 c、s 或 q。";;
  esac
done
