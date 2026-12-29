#!/bin/sh
# RuiNyanRouter temp-alert：温度过热告警
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 temp-alert.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"temp-alert","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="temp-alert"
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

THERMAL_DIR="${THERMAL_DIR:-/sys/class/thermal}"

usage() {
    cat <<'EOF'
用法: temp-alert.sh <命令>
  status            状态
  enable|disable    开关过热通知（默认关）
  check             当场读温度（thermal_zone，毫度换算）
  tick              cron 用：已 enable 才测，过阈/恢复边沿提醒
  set threshold_c <摄氏度>  告警阈值（默认 85，恢复滞回 5 度）
没温度传感器的机型报 unknown，不假装有数。
EOF
}

read_temps() { # 输出 "zone名 摄氏度(一位小数)" 每行一个
    for z in "$THERMAL_DIR"/thermal_zone*; do
        [ -f "$z/temp" ] || continue
        raw="$(cat "$z/temp" 2>/dev/null)"
        case "$raw" in ''|*[!0-9-]*) continue ;; esac
        name="$(cat "$z/type" 2>/dev/null || basename "$z")"
        # 毫度 -> 摄氏一位小数；个别固件直接给度（<1000 当度）
        if [ "$raw" -gt 1000 ] || [ "$raw" -lt -1000 ]; then
            printf '%s %s.%s\n' "$name" $((raw/1000)) $(( (raw%1000)/100 ))
        else
            printf '%s %s.0\n' "$name" "$raw"
        fi
    done
}

do_check() {
    temps="$(read_temps)"
    threshold="$(cfg_get threshold_c 85)"
    state_set last_check "$(now_str)"
    if [ -z "$temps" ]; then
        state_set last_result unknown
        echo "result=unknown（$THERMAL_DIR 下没温度传感器）"
        return 3
    fi
    printf '%s\n' "$temps" | while read -r name c; do echo "$name ${c}°C"; done
    max_int="$(printf '%s\n' "$temps" | awk '{v=int($2); if(v>m)m=v} END{print m+0}')"
    # 滞回：过阈进 hot，降到阈-5 以下才回 ok，中间保持原状态防抖
    prev="$(state_get alert_state ok)"
    if [ "$max_int" -ge "$threshold" ]; then result=hot
    elif [ "$max_int" -lt $((threshold-5)) ]; then result=ok
    else result="$prev"; fi
    state_set last_result "${max_int}C-$result"
    log_msg "check max=${max_int}C threshold=${threshold}C result=$result"
    echo "max=${max_int}°C threshold=${threshold}°C result=$result"
    case "$result" in
        hot) msg="路由器过热：最高 ${max_int}°C（阈值 ${threshold}°C），看看通风/负载。" ;;
        *) msg="路由器温度恢复：最高 ${max_int}°C。" ;;
    esac
    edge_alert alert_state "$result" "$msg"
    [ "$result" != "hot" ]
}

case "${1:-status}" in
    status) base_status; echo "threshold_c=$(cfg_get threshold_c 85)" ;;
    enable|disable) base_cmd "$1" ;;
    check) do_check ;;
    tick) tick_gate && do_check ;;
    set)
        [ "${2:-}" = "threshold_c" ] || { usage >&2; exit 2; }
        case "${3:-}" in ''|*[!0-9]*) echo "阈值要正整数摄氏度" >&2; exit 2 ;; esac
        cfg_set threshold_c "$3"; echo "threshold_c=$3" ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
