#!/bin/sh
# RuiNyanRouter power-notify：停电/重启来电提醒
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 power-notify.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"power-notify","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="power-notify"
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

BOOT_ID_FILE="${BOOT_ID_FILE:-/proc/sys/kernel/random/boot_id}"
PROC_UPTIME="${PROC_UPTIME:-/proc/uptime}"

usage() {
    cat <<'EOF'
用法: power-notify.sh <命令>
  status            状态（上次开机标识/上次在线）
  enable|disable    开关来电通知（默认关）
  check             当场核对：boot_id 变了就是重启/来电过
  tick              cron 用（建议每 5 分钟）：已 enable 才核对+记心跳
原理：boot_id 每次开机都变；心跳记上次在线时刻，重启后能估停机时长。
EOF
}

do_check() {
    boot_id=""
    [ -f "$BOOT_ID_FILE" ] && boot_id="$(cat "$BOOT_ID_FILE" 2>/dev/null)"
    [ -n "$boot_id" ] || boot_id="uptime-$(awk '{print int($1)}' "$PROC_UPTIME" 2>/dev/null)"
    uptime_s="$(awk '{print int($1)}' "$PROC_UPTIME" 2>/dev/null || echo 0)"
    last_boot="$(state_get boot_id '')"
    last_seen="$(state_get last_seen_epoch 0)"
    now="$(now_epoch)"
    state_set last_check "$(now_str)"
    if [ -z "$last_boot" ]; then
        state_set boot_id "$boot_id"; state_set last_seen_epoch "$now"
        state_set last_result baseline
        echo "首次记录开机标识，不通知（已开机 ${uptime_s} 秒）。"
        return 0
    fi
    if [ "$boot_id" != "$last_boot" ]; then
        boot_epoch=$((now - uptime_s))
        downtime=$((boot_epoch - last_seen))
        [ "$downtime" -lt 0 ] && downtime=0
        state_set boot_id "$boot_id"; state_set last_seen_epoch "$now"
        state_set last_result rebooted
        msg="路由器重启/来电恢复：本次开机约 $(date -d "@$boot_epoch" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "$boot_epoch")，上次在线到开机约停了 $((downtime/60)) 分钟。"
        log_msg "reboot detected downtime=${downtime}s"
        echo "$msg"
        is_enabled && notify "$msg"
        return 0
    fi
    # 同一次开机：更新心跳（间隔太短不写，护闪存）
    if [ $((now - last_seen)) -ge 60 ]; then state_set last_seen_epoch "$now"; fi
    state_set last_result same-boot
    echo "没重启（已开机 ${uptime_s} 秒）。"
}

case "${1:-status}" in
    status) base_status; echo "boot_id=$(state_get boot_id unknown)"; echo "last_seen_epoch=$(state_get last_seen_epoch 0)" ;;
    enable|disable) base_cmd "$1" ;;
    check) do_check ;;
    tick) tick_gate && do_check ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
