#!/bin/sh
# RuiNyanRouter firmware-ssh-check：固件更新与 SSH 固化失效检测
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 firmware-ssh-check.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"firmware-ssh-check","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="firmware-ssh-check"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
LOG_DIR="${RUINYAN_ROUTER_LOG:-/tmp/ruinyan-router}"
CONF="$CONFIG_DIR/$TOOL.conf"
STATE="$STATE_DIR/$TOOL.state"

kv_get() { # kv_get <文件> <键> <默认>
    if [ -f "$1" ]; then
        v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"
        [ -n "$v" ] && { printf '%s\n' "$v"; return; }
    fi
    printf '%s\n' "$3"
}
kv_set() { # kv_set <文件> <键> <值>
    mkdir -p "$(dirname "$1")" || return 1
    tmp="$1.tmp.$$"
    if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi
    printf '%s=%s\n' "$2" "$3" >> "$tmp"
    chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"
}
cfg_get() { kv_get "$CONF" "$1" "$2"; }
cfg_set() { kv_set "$CONF" "$1" "$2"; }
state_get() { kv_get "$STATE" "$1" "$2"; }
state_set() { kv_set "$STATE" "$1" "$2"; }
is_enabled() { [ "$(cfg_get enabled 0)" = "1" ]; }
now_epoch() { date +%s; }
now_str() { date '+%Y-%m-%d %H:%M:%S'; }
log_msg() {
    mkdir -p "$LOG_DIR" 2>/dev/null || return 0
    f="$LOG_DIR/$TOOL.log"
    [ -f "$f" ] && [ "$(wc -c < "$f" 2>/dev/null || echo 0)" -gt 65536 ] && mv "$f" "$f.1" 2>/dev/null
    printf '%s %s\n' "$(now_str)" "$1" >> "$f" 2>/dev/null || true
}
notify() { # notify <文本>；只在已 enable 时由调用方触发
    log_msg "notify: $1"
    if [ -n "${RUINYAN_NOTIFY_CMD:-}" ] && [ -x "$RUINYAN_NOTIFY_CMD" ]; then
        "$RUINYAN_NOTIFY_CMD" "$TOOL" "$1" >/dev/null 2>&1 || true
        return 0
    fi
    url="$(cfg_get webhook_url '')"
    [ -n "$url" ] || return 0
    esc="$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\n' ' ')"
    body="{\"tool\":\"$TOOL\",\"text\":\"$esc\"}"
    if command -v curl >/dev/null 2>&1; then
        curl -fsS -m 5 -H 'Content-Type: application/json' -d "$body" "$url" >/dev/null 2>&1 || true
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 5 --header='Content-Type: application/json' --post-data="$body" -O /dev/null "$url" 2>/dev/null || true
    fi
}
# 状态变化才提醒（边沿触发防刷屏）；未 enable 只记状态不发
edge_alert() { # edge_alert <键> <新状态> <提醒文本>
    old="$(state_get "$1" '')"
    state_set "$1" "$2"
    # 首次就异常要报；首次正常不报"恢复"（没坏过）
    if [ "$old" != "$2" ] && is_enabled; then
        if [ -n "$old" ]; then notify "$3"
        else case "$2" in ok|clean) ;; *) notify "$3" ;; esac; fi
    fi
}
tick_gate() {
    if ! is_enabled; then
        echo "$TOOL 默认关，tick 不执行。先 enable 再挂 cron。"
        return 1
    fi
    return 0
}
base_status() {
    echo "tool=$TOOL"
    echo "enabled=$(cfg_get enabled 0)"
    echo "last_check=$(state_get last_check never)"
    echo "last_result=$(state_get last_result unknown)"
}
base_cmd() { # 处理 enable/disable，命中返回 0
    case "$1" in
        enable) cfg_set enabled 1; echo "$TOOL 已启用（tick/通知生效）。" ;;
        disable) cfg_set enabled 0; echo "$TOOL 已关闭（手动命令仍可当场跑）。" ;;
        *) return 1 ;;
    esac
    return 0
}

FIRMWARE_FILE="${FIRMWARE_FILE:-/etc/openwrt_release}"
AUTHORIZED_KEYS="${AUTHORIZED_KEYS:-/etc/dropbear/authorized_keys}"
ROUTER_SSH_DIR="${ROUTER_SSH_DIR:-/data/router-ssh}"

usage() {
    cat <<'EOF'
用法: firmware-ssh-check.sh <命令>
  status            状态（含已记录固件版本）
  enable|disable    开关固件变化通知（默认关）
  check             当场核对：固件版本/SSH 在听/公钥/开机恢复件
  tick              cron 用：已 enable 才查，固件变了提醒复查固化
  record            把当前固件版本记为基线
检测通过不等于重启后 SSH 必在：固化是否真生效只能重启验证，
本工具只在固件更新后第一时间提醒复查，别等要用才发现进不去。
EOF
}

firmware_version() {
    if [ -n "${FIRMWARE_VERSION:-}" ]; then printf '%s\n' "$FIRMWARE_VERSION"; return; fi
    if [ -f "$FIRMWARE_FILE" ]; then
        v="$(sed -n 's/^DISTRIB_RELEASE=//p; s/^DISTRIB_DESCRIPTION=//p' "$FIRMWARE_FILE" | tr -d "\"'" | head -n 1)"
        [ -n "$v" ] && { printf '%s\n' "$v"; return; }
    fi
    if command -v uci >/dev/null 2>&1; then
        v="$(uci -q get system.@system[0].hostname 2>/dev/null)"
        [ -n "$v" ] && { printf 'uci-host:%s\n' "$v"; return; }
    fi
    printf 'unknown\n'
}

do_check() {
    fw="$(firmware_version)"
    base="$(state_get firmware_baseline '')"
    problems=""
    echo "firmware=$fw"
    echo "baseline=${base:-未记录}"
    # SSH 在听 22？
    if [ -n "${NETSTAT_FILE:-}" ]; then lines="$(cat "$NETSTAT_FILE")"
    else lines="$(netstat -tln 2>/dev/null || true)"; fi
    if printf '%s\n' "$lines" | grep -Eq ':22[[:space:]]'; then
        echo "ssh_listening=yes"
    else
        echo "ssh_listening=no"; problems="$problems SSH没在听22端口;"
    fi
    if [ -f "$AUTHORIZED_KEYS" ]; then
        n="$(grep -c . "$AUTHORIZED_KEYS" || true)"
        echo "authorized_keys=$n"
        [ "$n" = "0" ] && problems="$problems 公钥文件是空的;"
    else
        echo "authorized_keys=missing"; problems="$problems 公钥文件不存在;"
    fi
    if [ -f "$ROUTER_SSH_DIR/restore-ssh.sh" ]; then
        echo "ssh_restore=installed"
    else
        echo "ssh_restore=missing"
        problems="$problems 开机恢复件没装(/etc重启不持久的机型公钥会被冲);"
    fi
    state_set last_check "$(now_str)"
    if [ -n "$base" ] && [ "$fw" != "$base" ]; then
        state_set last_result firmware-changed
        msg="固件版本变了：$base -> $fw。SSH 固化可能失效，尽快核对 SSH/公钥/开机恢复，确认没问题后跑 record 更新基线。"
        log_msg "firmware changed $base -> $fw"
        echo "$msg"
        is_enabled && notify "$msg"
        return 1
    fi
    if [ -n "$problems" ]; then
        state_set last_result problems
        echo "发现问题:$problems"
        return 1
    fi
    state_set last_result ok
    echo "核对通过（固化真生效与否仍以重启验证为准）。"
    return 0
}

case "${1:-status}" in
    status) base_status; echo "firmware_baseline=$(state_get firmware_baseline 未记录)" ;;
    enable|disable) base_cmd "$1" ;;
    check) do_check ;;
    tick) tick_gate && do_check ;;
    record)
        fw="$(firmware_version)"
        state_set firmware_baseline "$fw"
        echo "基线已记录：$fw" ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
