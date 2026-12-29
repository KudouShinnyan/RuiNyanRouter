#!/bin/sh
# RuiNyanRouter 管理器入口（最小版）：工具列表与转发。
set -u
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"

usage() {
    cat <<'EOF'
用法: ruinyan-router.sh <命令>
  tools                 列工具与状态
  tailscale <参数...>   转发 Tailscale 卡片（status/install/update/...）
  ssh-restore           SSH 自动恢复安装说明入口（--dry-run 先看）
  web <参数...>         网页管理界面（默认关，enable/set-password/start）
  help                  本说明
EOF
}

case "${1:-help}" in
    tools)
        echo "tailscale-card  已实装（包装层，逻辑在 tailscale-start.sh）"
        echo "router-ssh      已实装（开机时序未重启验证）"
        echo "web-ui          已实装第一版（默认关，只绑局域网+tailnet）"
        echo "其余工具见 docs/tools-status.md 状态表，逐个实装。"
        ;;
    tailscale)
        shift
        exec sh "$SELF_DIR/tools/tailscale-card/tailscale-card.sh" "$@"
        ;;
    ssh-restore)
        shift
        exec sh "$SELF_DIR/tools/router-ssh/install-router-ssh.sh" "$@"
        ;;
    web)
        shift
        exec sh "$SELF_DIR/tools/web-ui/web-ui.sh" "$@"
        ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
