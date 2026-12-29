#!/bin/sh
# 安装 SSH 自动恢复：备份当前公钥与主机密钥到 /data/router-ssh/，
# 并（有 UCI 时）登记 firewall include 开机恢复。
# --dry-run 只打印将做什么，不写任何文件。
set -u

DIR="${ROUTER_SSH_DIR:-/data/router-ssh}"
AUTH_SRC="${SSH_AUTHORIZED_KEYS_TARGET:-/etc/dropbear/authorized_keys}"
HOSTKEY_DIR="${SSH_HOSTKEY_TARGET_DIR:-/etc/dropbear}"
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

run() {
    if [ "$DRY" = "1" ]; then echo "[dry-run] $*"; else "$@"; fi
}

echo "目录：$DIR"
run mkdir -p "$DIR"
if [ -f "$AUTH_SRC" ]; then
    run cp "$AUTH_SRC" "$DIR/authorized_keys"
    run chmod 600 "$DIR/authorized_keys"
    echo "已备份公钥：$AUTH_SRC -> $DIR/authorized_keys"
else
    echo "没找到 $AUTH_SRC：先把你的公钥放进去再跑本脚本。" >&2
    [ "$DRY" = "1" ] || exit 1
fi
for k in "$HOSTKEY_DIR"/dropbear_*_host_key; do
    [ -f "$k" ] || continue
    run cp "$k" "$DIR/$(basename "$k")"
    run chmod 600 "$DIR/$(basename "$k")"
    echo "已备份主机密钥：$(basename "$k")"
done
run cp "$SELF_DIR/restore-ssh.sh" "$DIR/restore-ssh.sh"
run chmod 600 "$DIR/restore-ssh.sh"

if command -v uci >/dev/null 2>&1; then
    run uci set firewall.router_ssh=include
    run uci set firewall.router_ssh.path="$DIR/restore-ssh.sh"
    run uci set firewall.router_ssh.enabled=1
    run uci commit firewall
    echo "已登记 UCI include firewall.router_ssh 开机恢复。"
else
    echo "本机没有 uci：请把 $DIR/restore-ssh.sh 加到你的开机钩子。"
fi
echo "注意：开机时序未经重启验证，装完请重启一次确认 SSH 还能连、主机密钥没变。"
