#!/bin/sh
# RuiNyanRouter net-monitor：断网/延迟监测
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 net-monitor.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"net-monitor","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="net-monitor"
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

PING_BIN="${PING_BIN:-ping}"

usage() {
    cat <<'EOF'
用法: net-monitor.sh <命令>
  status            状态（启用/上次结果）
  enable|disable    开关自动监测与通知（默认关）
  check             当场测一轮（目标/延迟/丢包）
  tick              cron 用：已 enable 才测，断网/恢复/高延迟边沿提醒
  set targets <IP...>       设监测目标（空格分隔）
  set threshold_ms <毫秒>   高延迟阈值（默认 200）
  set webhook <URL>         设通知 webhook（通用 JSON POST）
EOF
}

ping_one() { # ping_one <目标> 输出 "avg_ms loss_pct" 或 "fail"
    out="$("$PING_BIN" -c 3 -W 2 "$1" 2>/dev/null)" || true
    [ -n "$out" ] || { echo fail; return; }
    loss="$(printf '%s\n' "$out" | sed -n 's/.* \([0-9][0-9]*\)% packet loss.*/\1/p' | tail -n 1)"
    avg="$(printf '%s\n' "$out" | sed -n 's#.*[= ]\([0-9.]*\)/\([0-9.]*\)/\([0-9.]*\).*ms.*#\2#p' | tail -n 1)"
    [ -n "$loss" ] || loss=100
    if [ "$loss" = "100" ] || [ -z "$avg" ]; then echo fail; return; fi
    printf '%s %s\n' "$avg" "$loss"
}

do_check() {
    targets="$(cfg_get targets '223.5.5.5 119.29.29.29')"
    threshold="$(cfg_get threshold_ms 200)"
    ok_count=0; total=0; worst=0; detail=""
    for t in $targets; do
        total=$((total+1))
        r="$(ping_one "$t")"
        if [ "$r" = "fail" ]; then
            detail="$detail $t=不通"
        else
            avg="${r% *}"; loss="${r#* }"
            ok_count=$((ok_count+1))
            detail="$detail $t=${avg}ms/丢${loss}%"
            # 整数比较（去掉小数）
            avg_int="${avg%%.*}"; [ -n "$avg_int" ] || avg_int=0
            [ "$avg_int" -gt "$worst" ] && worst="$avg_int"
        fi
    done
    if [ "$ok_count" = "0" ]; then result=down
    elif [ "$worst" -gt "$threshold" ] || [ "$ok_count" -lt "$total" ]; then result=degraded
    else result=ok; fi
    state_set last_check "$(now_str)"
    state_set last_result "$result"
    log_msg "check result=$result worst=${worst}ms detail:$detail"
    echo "result=$result"
    echo "targets:$detail"
    case "$result" in
        down) msg="断网了：监测目标全部不通（$detail ）" ;;
        degraded) msg="网络变差：最差延迟 ${worst}ms（阈值 ${threshold}ms，$detail ）" ;;
        ok) msg="网络恢复正常（$detail ）" ;;
    esac
    edge_alert alert_state "$result" "$msg"
    [ "$result" != "down" ]
}

case "${1:-status}" in
    status) base_status; echo "targets=$(cfg_get targets '223.5.5.5 119.29.29.29')"; echo "threshold_ms=$(cfg_get threshold_ms 200)" ;;
    enable|disable) base_cmd "$1" ;;
    check) do_check ;;
    tick) tick_gate && do_check ;;
    set)
        case "${2:-}" in
            targets) shift 2; [ $# -ge 1 ] || { echo "用法: set targets <IP...>" >&2; exit 2; }; cfg_set targets "$*"; echo "targets=$*" ;;
            threshold_ms) case "${3:-}" in ''|*[!0-9]*) echo "阈值要正整数毫秒" >&2; exit 2 ;; esac; cfg_set threshold_ms "$3"; echo "threshold_ms=$3" ;;
            webhook) [ -n "${3:-}" ] || { echo "用法: set webhook <URL>" >&2; exit 2; }; cfg_set webhook_url "$3"; echo "webhook 已保存（配置 600）。" ;;
            *) usage >&2; exit 2 ;;
        esac ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
