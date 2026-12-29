#!/bin/sh
# SSH 自动恢复：/etc 重启不持久的机型，开机把公钥与主机密钥从
# /data/router-ssh/ 恢复回去。独立目录，一件事一个目录，
# 不与 tailscale / RuiNyanRouter 其他工具混放。
# 注意：开机时序（UCI include 运行时 dropbear 是否已启动、恢复的
# 主机密钥是否被认）未经重启验证，见 README 未验证项。
# --dry-run 只打印将恢复什么，不建目录、不复制、不改权限。
set -u

DIR="${ROUTER_SSH_DIR:-/data/router-ssh}"
AUTH_TARGET="${SSH_AUTHORIZED_KEYS_TARGET:-/etc/dropbear/authorized_keys}"
HOSTKEY_TARGET_DIR="${SSH_HOSTKEY_TARGET_DIR:-/etc/dropbear}"
DRY=0
for a in "$@"; do
    case "$a" in
        --dry-run) DRY=1 ;;
        *) echo "用法: restore-ssh.sh [--dry-run]" >&2; exit 2 ;;
    esac
done

run() {
    if [ "$DRY" = "1" ]; then echo "[dry-run] $*"; else "$@"; fi
}

run mkdir -p "$(dirname "$AUTH_TARGET")" "$HOSTKEY_TARGET_DIR"

if [ -f "$DIR/authorized_keys" ]; then
    if run cp "$DIR/authorized_keys" "$AUTH_TARGET" && run chmod 600 "$AUTH_TARGET"; then
        [ "$DRY" = "1" ] && echo "[dry-run] would restore authorized_keys: $DIR/authorized_keys -> $AUTH_TARGET" \
            || echo "router-ssh: authorized_keys restored"
    fi
else
    echo "router-ssh: no authorized_keys backup in $DIR" >&2
fi

for k in "$DIR"/dropbear_*_host_key; do
    [ -f "$k" ] || continue
    if run cp "$k" "$HOSTKEY_TARGET_DIR/$(basename "$k")" && \
        run chmod 600 "$HOSTKEY_TARGET_DIR/$(basename "$k")"; then
        [ "$DRY" = "1" ] && echo "[dry-run] would restore host key: $k -> $HOSTKEY_TARGET_DIR/$(basename "$k")" \
            || echo "router-ssh: host key restored: $(basename "$k")"
    fi
done
exit 0
