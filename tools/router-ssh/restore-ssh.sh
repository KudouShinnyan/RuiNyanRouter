#!/bin/sh
# SSH 自动恢复：/etc 重启不持久的机型，开机把公钥与主机密钥从
# /data/router-ssh/ 恢复回去。独立目录，一件事一个目录，
# 不与 tailscale / RuiNyanRouter 其他工具混放。
# 注意：开机时序（UCI include 运行时 dropbear 是否已启动、恢复的
# 主机密钥是否被认）未经重启验证，见 README 未验证项。
set -u

DIR="${ROUTER_SSH_DIR:-/data/router-ssh}"
AUTH_TARGET="${SSH_AUTHORIZED_KEYS_TARGET:-/etc/dropbear/authorized_keys}"
HOSTKEY_TARGET_DIR="${SSH_HOSTKEY_TARGET_DIR:-/etc/dropbear}"

mkdir -p "$(dirname "$AUTH_TARGET")" "$HOSTKEY_TARGET_DIR" 2>/dev/null || true

if [ -f "$DIR/authorized_keys" ]; then
    cp "$DIR/authorized_keys" "$AUTH_TARGET" && chmod 600 "$AUTH_TARGET"
    echo "router-ssh: authorized_keys restored"
else
    echo "router-ssh: no authorized_keys backup in $DIR" >&2
fi

for k in "$DIR"/dropbear_*_host_key; do
    [ -f "$k" ] || continue
    cp "$k" "$HOSTKEY_TARGET_DIR/$(basename "$k")" && \
        chmod 600 "$HOSTKEY_TARGET_DIR/$(basename "$k")"
    echo "router-ssh: host key restored: $(basename "$k")"
done
exit 0
