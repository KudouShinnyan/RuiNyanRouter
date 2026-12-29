#!/bin/sh
# RuiNyanRouter parental-control：家长控制（按设备时段断网/限速）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 parental-control.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"parental-control","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="parental-control"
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

IPTABLES_BIN="${IPTABLES_BIN:-iptables}"
RULES="$CONFIG_DIR/parental-control.rules"
usage(){ cat <<'EOF'
用法: parental-control.sh <命令>（默认关）
  status                 状态与规则数
  enable|disable         开关（默认关；disable 撤下全部断网规则）
  add <MAC|IP> <断网起HH:MM> <止HH:MM> [days] [block|limit:kbps]
                         例 add aa:bb:cc:dd:ee:ff 22:00 07:00 daily block
                            add 192.168.1.50 20:00 21:30 1,2,3,4,5 limit:512
  remove <MAC|IP>        删该设备规则
  list                   列规则
  apply [--dry-run]      按现在时段落规则（断网走自有 iptables 链；
                         limit 转交 device-control，须它也 enable）
  tick                   cron 用（每分钟）：已 enable 才 apply
时段支持跨午夜。断网只拦转发（上网），局域网内互访不受影响；
硬件加速可能绕过 iptables，禁了还通先关硬件加速再测。
EOF
}

valid_hm(){ case "$1" in [0-9][0-9]:[0-9][0-9]) h="${1%:*}"; m="${1#*:}"
  h="$(printf '%s' "$h"|sed 's/^0//')"; m="$(printf '%s' "$m"|sed 's/^0//')"
  [ "${h:-0}" -le 23 ] && [ "${m:-0}" -le 59 ];; *) return 1;; esac; }
hm_min(){ h="${1%:*}"; m="${1#*:}"; h="$(printf '%s' "$h"|sed 's/^0//')"; m="$(printf '%s' "$m"|sed 's/^0//')"
  echo $(( ${h:-0}*60 + ${m:-0} )); }
valid_days(){ case "$1" in daily) return 0;; esac
  oldifs="$IFS"; IFS=','; set -- $1; IFS="$oldifs"
  [ $# -ge 1 ] || return 1
  for d in "$@"; do case "$d" in [1-7]) ;; *) return 1;; esac; done; }
day_ok(){ days="$(cfg_get days daily)"; [ "$days" = daily ] && return 0
  case ",$days," in *",$1,"*) return 0;; *) return 1;; esac; }
# window_on <开HH:MM> <关HH:MM> <现在HH:MM> <星期1-7>：窗口内 echo 1 否则 0（跨午夜）
window_on(){ a="$(hm_min "$1")"; b="$(hm_min "$2")"; t="$(hm_min "$3")"; dow="$4"
  if [ "$a" -lt "$b" ]; then
    if [ "$t" -ge "$a" ] && [ "$t" -lt "$b" ] && day_ok "$dow"; then echo 1; else echo 0; fi
  elif [ "$a" -gt "$b" ]; then
    prev=$((dow-1)); [ "$prev" -lt 1 ] && prev=7
    if [ "$t" -ge "$a" ] && day_ok "$dow"; then echo 1
    elif [ "$t" -lt "$b" ] && day_ok "$prev"; then echo 1; else echo 0; fi
  else echo 0; fi; }

valid_ip(){ echo "$1" | awk -F. 'NF==4{for(i=1;i<=4;i++){if($i!~/^[0-9]+$/||$i<0||$i>255)exit 1}exit 0}{exit 1}'; }
valid_mac(){ case "$(printf '%s' "$1"|tr 'A-Z' 'a-z')" in [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) return 0;; *) return 1;; esac; }
need_confirm(){ for a in "$@"; do [ "$a" = "--confirm" ] && return 0; done
  echo "这是改网络的危险操作，须加 --confirm（网页里会弹确认）。" >&2; return 1; }
need_enabled(){ is_enabled || { echo "$TOOL 默认关，先 enable（启用本身也要确认）。" >&2; return 1; }; }

rules_touch(){ mkdir -p "$CONFIG_DIR"; [ -f "$RULES" ]||:>"$RULES"; chmod 600 "$RULES"; }
now_hm(){ if [ -n "${PARENTAL_NOW_HM:-}" ]; then echo "$PARENTAL_NOW_HM"; else date '+%H:%M'; fi; }
now_dow(){ if [ -n "${PARENTAL_NOW_DOW:-}" ]; then echo "$PARENTAL_NOW_DOW"; else date '+%u'; fi; }
# day_ok 用全局 days 变量，逐条规则时临时设
rule_active(){ # rule_active <起> <止> <days>
  days="$3"; window_on "$1" "$2" "$(now_hm)" "$(now_dow)"; }
dc_script(){ for c in "${DEVICE_CONTROL_SCRIPT:-}" \
    "$(dirname "$0")/../device-control/device-control.sh" \
    /data/ruinyan-router/tools/device-control/device-control.sh; do
    [ -n "$c" ] && [ -f "$c" ] && { printf '%s' "$c"; return; }; done; }
do_apply(){ dry=0; [ "${1:-}" = "--dry-run" ] && dry=1
  if [ "$dry" = 0 ] && ! is_enabled; then echo "默认关，先 enable（或 apply --dry-run 只看）。" >&2; return 1; fi
  rules_touch
  cmds="$IPTABLES_BIN -N RUINYAN_PARENT 2>/dev/null; $IPTABLES_BIN -F RUINYAN_PARENT"
  limit_notes=""
  while read -r target start end rdays mode; do
    [ -n "${target:-}" ] || continue
    active="$(rule_active "$start" "$end" "$rdays")"
    case "$mode" in
      block)
        if [ "$active" = "1" ]; then
          case "$target" in *:*) rule="-m mac --mac-source $target";; *) rule="-s $target";; esac
          cmds="$cmds
$IPTABLES_BIN -A RUINYAN_PARENT $rule -j DROP"
        fi;;
      limit:*)
        kbps="${mode#limit:}"
        [ "$active" = "1" ] || kbps=0
        limit_notes="$limit_notes
limit $target ${kbps}kbps active=$active";;
    esac
  done < "$RULES"
  cmds="$cmds
$IPTABLES_BIN -C FORWARD -j RUINYAN_PARENT 2>/dev/null || $IPTABLES_BIN -I FORWARD 1 -j RUINYAN_PARENT"
  if [ "$dry" = 1 ]; then echo "[dry-run] 将执行："; printf '%s\n' "$cmds"
    [ -n "$limit_notes" ] && echo "限速转交 device-control：$limit_notes"; return 0; fi
  printf '%s\n' "$cmds" | sh
  # limit 规则：状态变化才转交，避免每分钟刷 device-control
  dc="$(dc_script)"
  while read -r target start end rdays mode; do
    case "$mode" in limit:*) ;; *) continue;; esac
    active="$(rule_active "$start" "$end" "$rdays")"
    key="limit.$target"
    [ "$(state_get "$key" '')" = "$active" ] && continue
    kbps="${mode#limit:}"; [ "$active" = "1" ] || kbps=0
    if [ -n "$dc" ]; then
      out="$(sh "$dc" limit "$target" "$kbps" 2>&1)"
      case "$out" in *"默认关"*) echo "限速没生效：device-control 还没 enable（$target ${kbps}kbps）。" >&2;;
        *) state_set "$key" "$active";; esac
    else echo "找不到 device-control，限速规则跳过（断网规则照常）。" >&2; fi
  done < "$RULES"
  state_set last_check "$(now_str)"; state_set last_result applied
  echo "家长控制已按时段落规则（硬件加速机型可能绕过，实测为准）。"; }
do_clear(){ "$IPTABLES_BIN" -D FORWARD -j RUINYAN_PARENT 2>/dev/null
  "$IPTABLES_BIN" -F RUINYAN_PARENT 2>/dev/null
  echo "断网规则已撤（限速的去 device-control 里解除，名单保留）。"; }
case "${1:-status}" in
  status) base_status; rules_touch; echo "rules=$(grep -c . "$RULES" || true)";;
  enable) base_cmd enable; do_apply;;
  disable) base_cmd disable; do_clear;;
  add) target="$(printf '%s' "${2:-}" | tr 'A-Z' 'a-z')"; start="${3:-}"; end="${4:-}"
    rdays="${5:-daily}"; mode="${6:-block}"
    valid_mac "$target" || valid_ip "$target" || { echo "目标要 MAC 或 IPv4" >&2; exit 2; }
    valid_hm "$start" && valid_hm "$end" || { echo "时段要 HH:MM HH:MM" >&2; exit 2; }
    valid_days "$rdays" || { echo "days 要 daily 或 1-7 逗号" >&2; exit 2; }
    case "$mode" in block) ;; limit:*) kbps="${mode#limit:}"
        case "$kbps" in ''|*[!0-9]*) echo "limit:kbps 要数字" >&2; exit 2;; esac
        valid_ip "$target" || { echo "限速只认 IPv4 目标" >&2; exit 2; };;
      *) echo "模式只认 block 或 limit:kbps" >&2; exit 2;; esac
    rules_touch; grep -v "^$target " "$RULES" > "$RULES.tmp" || true; mv "$RULES.tmp" "$RULES"
    echo "$target $start $end $rdays $mode" >> "$RULES"; chmod 600 "$RULES"
    echo "已登记 $target $start-$end $rdays $mode。$(is_enabled && echo '正在 apply…' || echo '默认关，enable 后生效。')"
    is_enabled && do_apply;;
  remove) target="$(printf '%s' "${2:-}" | tr 'A-Z' 'a-z')"; rules_touch
    grep -v "^$target " "$RULES" > "$RULES.tmp" || true; mv "$RULES.tmp" "$RULES"; chmod 600 "$RULES"
    echo "已删 $target 的规则。"; is_enabled && do_apply;;
  list) rules_touch; cat "$RULES";;
  apply) shift; do_apply "$@";; 
  tick) tick_gate || exit 1; do_apply;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
