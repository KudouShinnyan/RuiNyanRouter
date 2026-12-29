#!/bin/sh
# RuiNyanRouter led-control：指示灯夜间关灯
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 led-control.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"led-control","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="led-control"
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

LED_DIR="${LED_DIR:-/sys/class/leds}"
usage(){ cat <<'EOF'
用法: led-control.sh <命令>
  status                 状态：LED 列表/夜间时段/现在应亮应灭
  list                   列 /sys/class/leds 下的 LED 与亮度/触发器
  enable|disable         开关夜间关灯定时（默认关；disable 恢复亮灯）
  set off <HH:MM>        几点关灯（如 23:00）
  set on <HH:MM>         几点亮灯（如 07:00，跨午夜自动认）
  set days <1-7逗号|daily>  哪几天夜间关灯（默认 daily）
  apply [--dry-run]      按时段调亮/灭（只在要变时写 sysfs）
  on|off                 手动全亮/全灭（覆盖到下一次定时变化）
  tick                   cron 用（每分钟）：已 enable 才 apply
通用 sysfs 实现，不写死厂商路径；没有 LED 的机型明说无 LED。
关灯前记下原亮度/触发器，亮灯时恢复；系统自己改触发器不硬抢，
只在定时状态变化的那一分钟动手。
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

led_names(){ [ -d "$LED_DIR" ] || return 0
  for d in "$LED_DIR"/*; do [ -e "$d/brightness" ] && basename "$d"; done; }
now_hm(){ if [ -n "${LED_NOW_HM:-}" ]; then echo "$LED_NOW_HM"; else date '+%H:%M'; fi; }
now_dow(){ if [ -n "${LED_NOW_DOW:-}" ]; then echo "$LED_NOW_DOW"; else date '+%u'; fi; }
# desired: 1=应亮 0=应灭 空=没设时段。夜间窗口=off->on（关灯时段）
desired(){
  off_t="$(cfg_get off '')"; on_t="$(cfg_get on '')"
  [ -n "$off_t" ] && [ -n "$on_t" ] || { echo ''; return; }
  dark="$(window_on "$off_t" "$on_t" "$(now_hm)" "$(now_dow)")"
  [ "$dark" = "1" ] && echo 0 || echo 1; }
apply_state(){ want="$1"; dry="$2"; names="$(led_names)"
  [ -n "$names" ] || { echo "这台机器没有可控 LED（$LED_DIR 为空或不存在）。" >&2; return 1; }
  if [ "$dry" = "1" ]; then
    echo "[dry-run] 将把这些 LED 调成$([ "$want" = 1 ] && echo 亮 || echo 灭)：$(printf '%s' "$names" | tr '\n' ' ')"
    return 0; fi
  for n in $names; do
    d="$LED_DIR/$n"
    if [ "$want" = "0" ]; then
      # 记原亮度/触发器再灭，恢复时照原样
      cur="$(cat "$d/brightness" 2>/dev/null || echo 0)"
      trig="$(sed -n 's/.*\[\([^]]*\)\].*/\1/p' "$d/trigger" 2>/dev/null)"
      [ "$cur" != "0" ] && state_set "saved.$n.brightness" "$cur"
      [ -n "$trig" ] && [ "$trig" != "none" ] && state_set "saved.$n.trigger" "$trig"
      [ -w "$d/trigger" ] && echo none > "$d/trigger" 2>/dev/null
      echo 0 > "$d/brightness" 2>/dev/null || echo "LED $n 写不了（权限/驱动），跳过。" >&2
    else
      trig="$(state_get "saved.$n.trigger" '')"
      bri="$(state_get "saved.$n.brightness" '')"
      if [ -n "$trig" ] && [ -w "$d/trigger" ]; then echo "$trig" > "$d/trigger" 2>/dev/null
      else
        max="$(cat "$d/max_brightness" 2>/dev/null || echo 1)"
        [ -n "$bri" ] || bri="$max"
        echo "$bri" > "$d/brightness" 2>/dev/null || echo "LED $n 写不了，跳过。" >&2
      fi
    fi
  done
  state_set last_check "$(now_str)"; state_set last_result "led=$want"
  state_set applied "$want"
  echo "指示灯已$([ "$want" = 1 ] && echo 亮 || echo 灭)。"
  return 0; }
do_apply(){ dry=0; [ "${1:-}" = "--dry-run" ] && dry=1
  want="$(desired)"
  [ -n "$want" ] || { echo "没设时段：set off <HH:MM> 和 set on <HH:MM> 先设好。" >&2; return 1; }
  # 只在定时状态变化时动手，不每分钟跟系统抢触发器
  if [ "$dry" = "0" ] && [ "$(state_get applied '')" = "$want" ]; then
    echo "指示灯已是$([ "$want" = 1 ] && echo 亮 || echo 灭)状态（定时未变），不动。"; return 0; fi
  apply_state "$want" "$dry"; }
case "${1:-status}" in
  status) base_status; names="$(led_names)"
    echo "leds=$(printf '%s' "$names" | tr '\n' ' ' | sed 's/ $//')"
    [ -n "$names" ] || echo "leds_note=无可控 LED"
    echo "off_at=$(cfg_get off '')"; echo "on_at=$(cfg_get on '')"; echo "days=$(cfg_get days daily)"
    echo "desired_now=$(desired)";;
  list) names="$(led_names)"
    [ -n "$names" ] || { echo "没有可控 LED（$LED_DIR 为空或不存在）。"; exit 0; }
    for n in $names; do
      echo "$n brightness=$(cat "$LED_DIR/$n/brightness" 2>/dev/null) max=$(cat "$LED_DIR/$n/max_brightness" 2>/dev/null) trigger=$(cat "$LED_DIR/$n/trigger" 2>/dev/null)"
    done;;
  enable) base_cmd enable
    [ -n "$(cfg_get off '')" ] && [ -n "$(cfg_get on '')" ] || echo "提醒：还没设时段，set off/on 设好 tick 才有事做。";;
  disable) base_cmd disable
    [ -n "$(led_names)" ] && apply_state 1 0 || true;;
  set) case "${2:-}" in
      on|off) valid_hm "${3:-}" || { echo "时间要 HH:MM（如 23:00）" >&2; exit 2; }; cfg_set "$2" "$3"; echo "已设 $2=$3";;
      days) valid_days "${3:-}" || { echo "days 要 daily 或 1-7 逗号分隔" >&2; exit 2; }; cfg_set days "$3"; echo "已设 days=$3";;
      *) echo "set 只认 on/off/days" >&2; exit 2;; esac;;
  apply) shift; do_apply "$@";; 
  on) apply_state 1 0;;
  off) apply_state 0 0;;
  tick) tick_gate || exit 1; do_apply;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
