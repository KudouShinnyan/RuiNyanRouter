#!/bin/sh
# RuiNyanRouter speedtest：定时宽带测速
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 device-watch.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"device-watch","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="speedtest"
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


HISTORY="$STATE_DIR/speedtest.history"
usage(){ cat <<'EOF'
用法: speedtest.sh <命令>
  status                 状态（默认关）
  enable|disable         开关定时测速（默认关，cron 挂 tick）
  set url <URL>          测速文件地址（大文件直链，默认空须自配）
  set seconds <秒>       单次下载时长上限（默认 10）
  run                    当场测一轮（延迟+下载速率）
  history [条数]         历史记录
  tick                   cron 用：已 enable 才 run
只测下载+延迟，不测上传（纯 shell 无可靠上传源）；测速吃带宽，
定时别太密。iperf3 自备时 set url iperf3://服务器 走 iperf3。
EOF
}
do_run(){ url="$(cfg_get url '')"; secs="$(cfg_get seconds 10)"
  [ -n "$url" ] || { echo "没配测速地址：set url <大文件直链>" >&2; return 1; }
  mkdir -p "$STATE_DIR"
  # 延迟：ping 网关外目标
  lat="-"; out="$(ping -c 3 -W 2 223.5.5.5 2>/dev/null || true)"
  lat="$(printf '%s' "$out"|sed -n 's#.*[= ]\([0-9.]*\)/\([0-9.]*\)/.*ms.*#\2#p'|tail -n1)"; [ -n "$lat" ] || lat="-"
  case "$url" in iperf3://*)
    command -v iperf3 >/dev/null 2>&1 || { echo "没装 iperf3，装了再测或换 http 直链。" >&2; return 1; }
    srv="${url#iperf3://}"; res="$(iperf3 -c "$srv" -t "$secs" -f m 2>/dev/null | awk '/receiver/{print $7}')"
    mbps="${res:-0}"; bytes=0;;
  *)
    start="$(date +%s)"
    if [ -n "${SPEEDTEST_FETCH_CMD:-}" ]; then bytes="$("$SPEEDTEST_FETCH_CMD" "$url" "$secs")"
    elif command -v curl >/dev/null 2>&1; then bytes="$(curl -fsS -m "$secs" -o /dev/null -w '%{size_download}' "$url" 2>/dev/null || echo 0)"
    else bytes=0; fi
    dur=$(( $(date +%s)-start )); [ "$dur" -lt 1 ] && dur=1
    mbps="$(awk -v b="${bytes:-0}" -v d="$dur" 'BEGIN{printf "%.2f", b*8/d/1000000}')";;
  esac
  line="$(now_str) down_mbps=$mbps latency_ms=$lat bytes=${bytes:-0}"
  echo "$line" >> "$HISTORY"; tail -n 200 "$HISTORY" > "$HISTORY.tmp"; mv "$HISTORY.tmp" "$HISTORY"; chmod 600 "$HISTORY"
  state_set last_check "$(now_str)"; state_set last_result "down=${mbps}Mbps"
  echo "测速：下载 ${mbps} Mbps，延迟 ${lat} ms（只测下载，源站限速会影响结果）"
  is_enabled && notify "测速 下载 ${mbps} Mbps 延迟 ${lat}ms"; }
case "${1:-status}" in
  status) base_status; echo "url=$(cfg_get url '')"; echo "seconds=$(cfg_get seconds 10)"; echo "url_set=$([ -n "$(cfg_get url '')" ] && echo 1 || echo 0)";;
  enable|disable) base_cmd "$1";;
  set) case "${2:-}" in url|seconds) cfg_set "$2" "${3:-}"; echo "已设 $2。";; *) echo "set 只认 url/seconds" >&2; exit 2;; esac;;
  run) do_run;;
  history) [ -f "$HISTORY" ] && tail -n "${2:-10}" "$HISTORY" || echo "还没记录";;
  tick) tick_gate && do_run;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
