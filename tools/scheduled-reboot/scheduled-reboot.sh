#!/bin/sh
# RuiNyanRouter scheduled-reboot：定时重启路由器
# 纯 shell，默认关：enable 后 cron 每分钟 tick，到点才重启。
# 护栏：开机不满 10 分钟不重启（防时钟错乱连环重启）、同一天只重启
# 一次（state 记日期）、重启前写日志。手动 reboot-now 须 --confirm。
set -u
TOOL="scheduled-reboot"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
LOG_DIR="${RUINYAN_ROUTER_LOG:-/tmp/ruinyan-router}"
CONF="$CONFIG_DIR/$TOOL.conf"
STATE="$STATE_DIR/$TOOL.state"
kv_get() {
    if [ -f "$1" ]; then
        v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"
        [ -n "$v" ] && { printf '%s\n' "$v"; return; }
    fi
    printf '%s\n' "$3"
}
kv_set() {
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
now_str() { date '+%Y-%m-%d %H:%M:%S'; }
log_msg() {
    mkdir -p "$LOG_DIR" 2>/dev/null || return 0
    f="$LOG_DIR/$TOOL.log"
    [ -f "$f" ] && [ "$(wc -c < "$f" 2>/dev/null || echo 0)" -gt 65536 ] && mv "$f" "$f.1" 2>/dev/null
    printf '%s %s\n' "$(now_str)" "$1" >> "$f" 2>/dev/null || true
}

REBOOT_CMD="${REBOOT_CMD:-reboot}"
valid_hm() { case "$1" in [0-9][0-9]:[0-9][0-9])
    h="$(printf '%s' "${1%:*}" | sed 's/^0//')"; m="$(printf '%s' "${1#*:}" | sed 's/^0//')"
    [ "${h:-0}" -le 23 ] && [ "${m:-0}" -le 59 ] ;; *) return 1 ;; esac; }
valid_days() { case "$1" in daily) return 0 ;; esac
    oldifs="$IFS"; IFS=','; set -- $1; IFS="$oldifs"
    [ $# -ge 1 ] || return 1
    for d in "$@"; do case "$d" in [1-7]) ;; *) return 1 ;; esac; done; }
uptime_s() { [ -n "${REBOOT_UPTIME_S:-}" ] && { echo "$REBOOT_UPTIME_S"; return; }; awk '{print int($1)}' /proc/uptime 2>/dev/null || echo 999999; }
do_reboot() { # do_reboot <原因>
    state_set last_reboot "$(date '+%Y-%m-%d')"
    state_set last_result "rebooted-$(now_str)"
    log_msg "reboot: $1"
    echo "路由器重启中（$1），约一两分钟后恢复。"
    sync 2>/dev/null || true
    # 延迟 2 秒让网页响应先回去
    ( sleep 2; "$REBOOT_CMD" ) >/dev/null 2>&1 &
}
usage() {
    cat <<'EOF'
用法: scheduled-reboot.sh <命令>
  status              状态：开关/定时/星期/上次重启
  enable|disable      开关定时重启（默认关）
  set time <HH:MM>    每天几点重启（默认 04:30）
  set days <1-7逗号|daily>  哪几天（1=周一…7=周日，默认 daily）
  reboot-now --confirm  立刻重启（须确认）
  tick                cron 用（每分钟）：已 enable 且到点才重启
开机不满 10 分钟不重启，同一天只重启一次，防连环重启。
EOF
}
case "${1:-status}" in
    status)
        echo "tool=$TOOL"
        echo "enabled=$(cfg_get enabled 0)"
        echo "time=$(cfg_get time 04:30)"
        echo "days=$(cfg_get days daily)"
        echo "last_reboot=$(state_get last_reboot never)"
        echo "uptime_s=$(uptime_s)"
        ;;
    enable) cfg_set enabled 1; echo "定时重启已启用（$(cfg_get days daily) $(cfg_get time 04:30)）。" ;;
    disable) cfg_set enabled 0; echo "定时重启已关闭。" ;;
    set)
        case "${2:-}" in
            time) valid_hm "${3:-}" || { echo "时间须 HH:MM。" >&2; exit 2; }
                cfg_set time "$3"; echo "重启时间已设 $3。" ;;
            days) valid_days "${3:-}" || { echo "星期须 daily 或 1-7 逗号分隔。" >&2; exit 2; }
                cfg_set days "$3"; echo "重启星期已设 $3。" ;;
            *) echo "用法: set time|days <值>" >&2; exit 2 ;;
        esac ;;
    reboot-now)
        [ "${2:-}" = "--confirm" ] || { echo "立刻重启须 --confirm 确认。" >&2; exit 2; }
        do_reboot "手动重启" ;;
    tick)
        is_enabled || { echo "scheduled-reboot 默认关，tick 不执行。"; exit 0; }
        now_hm="${REBOOT_NOW_HM:-$(date '+%H:%M')}"
        now_dow="${REBOOT_NOW_DOW:-$(date '+%u')}"
        [ "$now_hm" = "$(cfg_get time 04:30)" ] || exit 0
        days="$(cfg_get days daily)"
        if [ "$days" != "daily" ]; then
            case ",$days," in *",$now_dow,"*) ;; *) exit 0 ;; esac
        fi
        [ "$(state_get last_reboot '')" = "$(date '+%Y-%m-%d')" ] && exit 0
        if [ "$(uptime_s)" -lt 600 ]; then
            log_msg "tick: 到点但开机不满10分钟，跳过"
            echo "到点但开机不满 10 分钟，跳过防连环重启。"
            state_set last_reboot "$(date '+%Y-%m-%d')"
            exit 0
        fi
        do_reboot "定时重启 $(cfg_get time 04:30)" ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
