#!/bin/sh
# RuiNyanRouter qos：QoS 总带宽封顶（实验）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 qos.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"qos","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="qos"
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

TC_BIN="${TC_BIN:-tc}"
usage(){ cat <<'EOF'
用法: qos.sh <命令>（默认关，实验）
  status                 状态：tc/SQM 是否装了、当前总限速
  enable|disable         开关（默认关；disable 撤下限速）
  set down <kbps>        下行总上限（0=不限）
  set up <kbps>          上行总上限（0=不限，落在 WAN 口）
  set lan-dev <口>       下行口（默认 br-lan）
  set wan-dev <口>       上行口（默认自动认默认路由口）
  apply [--dry-run]      落 tc HTB 总限速
  tick                   cron 用（每 5 分钟重落，重启后恢复）
说明：这是粗粒度总带宽封顶，不是智能 QoS（按应用/游戏优先
要 SQM/fq_codel 固件支持，装了 sqm 的机型 status 会标出来，
建议直接用 SQM）。与 device-control 限速共用 tc 根队列，
两个都开会互相覆盖，二选一。硬件加速可能绕过。
EOF
}

valid_ip(){ echo "$1" | awk -F. 'NF==4{for(i=1;i<=4;i++){if($i!~/^[0-9]+$/||$i<0||$i>255)exit 1}exit 0}{exit 1}'; }
valid_mac(){ case "$(printf '%s' "$1"|tr 'A-Z' 'a-z')" in [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) return 0;; *) return 1;; esac; }
need_confirm(){ for a in "$@"; do [ "$a" = "--confirm" ] && return 0; done
  echo "这是改网络的危险操作，须加 --confirm（网页里会弹确认）。" >&2; return 1; }
need_enabled(){ is_enabled || { echo "$TOOL 默认关，先 enable（启用本身也要确认）。" >&2; return 1; }; }

wan_dev(){ d="$(cfg_get wan_dev '')"; [ -n "$d" ] && { printf '%s' "$d"; return; }
  ip route 2>/dev/null | awk '/^default/{print $5; exit}'; }
do_apply(){ dry=0; [ "${1:-}" = "--dry-run" ] && dry=1
  if [ "$dry" = 0 ] && ! is_enabled; then echo "默认关，先 enable（或 apply --dry-run 只看）。" >&2; return 1; fi
  down="$(cfg_get down 0)"; up="$(cfg_get up 0)"; lan="$(cfg_get lan_dev br-lan)"; wan="$(wan_dev)"
  cmds=""
  if [ "$down" -gt 0 ] 2>/dev/null; then
    cmds="$cmds
$TC_BIN qdisc del dev $lan root 2>/dev/null; $TC_BIN qdisc add dev $lan root handle 1: htb default 999
$TC_BIN class add dev $lan parent 1: classid 1:999 htb rate ${down}kbit ceil ${down}kbit"
  fi
  if [ "$up" -gt 0 ] 2>/dev/null && [ -n "$wan" ]; then
    cmds="$cmds
$TC_BIN qdisc del dev $wan root 2>/dev/null; $TC_BIN qdisc add dev $wan root handle 1: htb default 999
$TC_BIN class add dev $wan parent 1: classid 1:999 htb rate ${up}kbit ceil ${up}kbit"
  fi
  if [ -z "$cmds" ]; then echo "down/up 都是 0，没什么可落（set down/up 先设）。"; return 0; fi
  if [ "$dry" = 0 ] && ! command -v "$TC_BIN" >/dev/null 2>&1; then
    echo "本机没 tc，QoS 用不了（固件没带流量控制工具）。" >&2; return 1; fi
  if [ "$dry" = 1 ]; then echo "[dry-run] 将执行："; printf '%s\n' "$cmds" | sed '/^$/d'; return 0; fi
  printf '%s\n' "$cmds" | sh
  state_set last_check "$(now_str)"; state_set last_result applied
  echo "总限速已落（下行 ${down}kbps 上行 ${up}kbps；与 device-control 限速二选一）。"; }
do_clear(){ lan="$(cfg_get lan_dev br-lan)"; wan="$(wan_dev)"
  command -v "$TC_BIN" >/dev/null 2>&1 || return 0
  "$TC_BIN" qdisc del dev "$lan" root 2>/dev/null
  [ -n "$wan" ] && "$TC_BIN" qdisc del dev "$wan" root 2>/dev/null
  echo "总限速已撤。"; }
case "${1:-status}" in
  status) base_status
    echo "tc=$(command -v "$TC_BIN" >/dev/null 2>&1 && echo yes || echo no)"
    echo "sqm=$([ -e "${SQM_INIT:-/etc/init.d/sqm}" ] && echo installed || echo no)"
    echo "down_kbps=$(cfg_get down 0) up_kbps=$(cfg_get up 0)"
    echo "lan_dev=$(cfg_get lan_dev br-lan) wan_dev=$(wan_dev)";;
  enable) base_cmd enable; do_apply;;
  disable) base_cmd disable; do_clear;;
  set) case "${2:-}" in
      down|up) case "${3:-}" in ''|*[!0-9]*) echo "kbps 要数字（0=不限）" >&2; exit 2;; esac
        cfg_set "$2" "$3"; echo "已设 $2=${3}kbps（enable/apply 生效）";;
      lan-dev|wan-dev) case "${3:-}" in ''|*[!A-Za-z0-9_.-]*) echo "口名不合法" >&2; exit 2;; esac
        cfg_set "$(printf '%s' "$2"|tr '-' '_')" "$3"; echo "已设 $2=$3";;
      *) echo "set 只认 down/up/lan-dev/wan-dev" >&2; exit 2;; esac;;
  apply) shift; do_apply "$@";; 
  tick) tick_gate || exit 1; do_apply;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
