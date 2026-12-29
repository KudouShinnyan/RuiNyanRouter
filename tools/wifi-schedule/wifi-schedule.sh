#!/bin/sh
# RuiNyanRouter wifi-schedule：主 WiFi 定时开关
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 wifi-schedule.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"wifi-schedule","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="wifi-schedule"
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

UCI_BIN="${UCI_BIN:-uci}"
usage(){ cat <<'EOF'
用法: wifi-schedule.sh <命令>
  status                 状态：主 WiFi 段/定时/现在应开应关
  enable|disable         开关定时（默认关；disable 只停定时，不改当前 WiFi 状态）
  set on <HH:MM>         每天几点开主 WiFi
  set off <HH:MM>        每天几点关（off<=on 表示跨午夜，如 07:00 开 23:00 关；
                         夜间关 WiFi 就设 on=07:00 off=23:00）
  set days <1-7逗号|daily>  哪几天按定时开（1=周一…7=周日，默认 daily）
  set sections <a,b>     指定 UCI 段（默认自动认 network=lan 的 wifi-iface 段）
  apply [--dry-run]      按定时调到应开/应关（只在要变时改 UCI+重载 WiFi）
  on [分钟]              手动开，默认临时覆盖定时 60 分钟
  off [分钟]             手动关，默认临时覆盖定时 60 分钟
  auto                   取消手动覆盖，回到定时
  tick                   cron 用（每分钟）：已 enable 才 apply
护栏：关 WiFi 后无线设备全部断开，有线和 tailnet 仍可进管理界面；
启用前先确认有有线/远程入口，别把自己锁在门外。重载 WiFi 时已连
设备可能短暂断开，所以只在状态要变时才重载。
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

sections(){ s="$(cfg_get sections '')"
  if [ -n "$s" ]; then printf '%s' "$s" | tr ',' ' '; return; fi
  # 排除 Mesh 回程段（bh_* / MiMesh SSID），关主 WiFi 不该断回程
  "$UCI_BIN" show wireless 2>/dev/null | awk '
    /\.network='\''lan'\''/ { sec=$0; sub(/^wireless\./,"",sec); sub(/\.network=.*/,"",sec);
      if (sec !~ /^bh_/) cand[sec]=1 }
    /\.ssid=/ { sec=$0; sub(/^wireless\./,"",sec); sub(/\.ssid=.*/,"",sec);
      if ($0 ~ /MiMesh/) delete cand[sec] }
    END { for (k in cand) printf "%s ", k }'; }
sec_get(){ "$UCI_BIN" -q get "wireless.$1.$2" 2>/dev/null; }
now_hm(){ if [ -n "${WIFI_SCHED_NOW_HM:-}" ]; then echo "$WIFI_SCHED_NOW_HM"; else date '+%H:%M'; fi; }
now_dow(){ if [ -n "${WIFI_SCHED_NOW_DOW:-}" ]; then echo "$WIFI_SCHED_NOW_DOW"; else date '+%u'; fi; }
desired(){
  on_t="$(cfg_get on '')"; off_t="$(cfg_get off '')"
  [ -n "$on_t" ] && [ -n "$off_t" ] || { echo ''; return; }
  ov_until="$(state_get override_until 0)"; ov_state="$(state_get override_state '')"
  if [ -n "$ov_state" ] && [ "$(now_epoch)" -lt "$ov_until" ]; then echo "$ov_state"; return; fi
  window_on "$on_t" "$off_t" "$(now_hm)" "$(now_dow)"; }
wifi_reload(){
  if [ -n "${WIFI_RELOAD_CMD:-}" ]; then "$WIFI_RELOAD_CMD"
  elif command -v wifi >/dev/null 2>&1; then wifi reload >/dev/null 2>&1 || wifi >/dev/null 2>&1
  else echo "找不到 wifi 命令，已改 UCI 但没重载，重启 WiFi 后生效。" >&2; return 1; fi; }
apply_state(){ want="$1"; dry="$2"; secs="$(sections)"
  [ -n "$(printf '%s' "$secs"|tr -d ' ')" ] || { echo "没找到主 WiFi 段（network=lan）。先 set sections 指定段。" >&2; return 1; }
  changed=0; cmds=""
  for sec in $secs; do
    cur_disabled="$(sec_get "$sec" disabled)"
    cur_on=1; [ "$cur_disabled" = "1" ] && cur_on=0
    if [ "$cur_on" != "$want" ]; then
      changed=1; dis=1; [ "$want" = "1" ] && dis=0
      cmds="$cmds
$UCI_BIN set wireless.$sec.disabled='$dis'"
    fi
  done
  if [ "$changed" = "0" ]; then echo "主 WiFi 已是$([ "$want" = 1 ] && echo 开 || echo 关)状态，不重复改、不重载。"; return 0; fi
  cmds="$cmds
$UCI_BIN commit wireless"
  if [ "$dry" = "1" ]; then echo "[dry-run] 将执行（之后重载 WiFi，已连设备可能短暂断开）："; printf '%s\n' "$cmds" | sed '/^$/d'; return 0; fi
  printf '%s\n' "$cmds" | sh || { echo "改 UCI 失败。" >&2; return 1; }
  wifi_reload || true
  state_set last_check "$(now_str)"; state_set last_result "wifi=$want"
  echo "主 WiFi 已$([ "$want" = 1 ] && echo 开 || echo 关)（段：$secs）。"
  if is_enabled; then notify "主 WiFi 已$([ "$want" = 1 ] && echo 开 || echo 关)"; fi
  return 0; }
do_apply(){ dry=0; [ "${1:-}" = "--dry-run" ] && dry=1
  want="$(desired)"
  [ -n "$want" ] || { echo "没设定时：set on <HH:MM> 和 set off <HH:MM> 先设好。" >&2; return 1; }
  apply_state "$want" "$dry"; }
do_manual(){ want="$1"; mins="${2:-60}"
  case "$mins" in ''|*[!0-9]*) echo "分钟要数字" >&2; return 2;; esac
  apply_state "$want" 0 || return 1
  state_set override_state "$want"; state_set override_until $(( $(now_epoch)+mins*60 ))
  echo "手动覆盖定时 $mins 分钟，之后回到定时（auto 可提前取消）。"; }
case "${1:-status}" in
  status) base_status; secs="$(sections)"
    echo "sections=${secs:-none}"
    for sec in $secs; do echo "section.$sec ssid=$(sec_get "$sec" ssid) disabled=$(sec_get "$sec" disabled)"; done
    echo "schedule_on=$(cfg_get on '')"; echo "schedule_off=$(cfg_get off '')"; echo "days=$(cfg_get days daily)"
    echo "desired_now=$(desired)"
    ov_until="$(state_get override_until 0)"
    if [ "$(now_epoch)" -lt "$ov_until" ]; then echo "override=$(state_get override_state '') until_epoch=$ov_until"; else echo "override=none"; fi;;
  enable) base_cmd enable
    echo "提醒：关 WiFi 后无线全断，有线/tailnet 仍可进；先确认有有线或远程入口。"
    [ -n "$(cfg_get on '')" ] && [ -n "$(cfg_get off '')" ] || echo "提醒：还没设定时，set on/off 设好 tick 才有事做。";;
  disable) base_cmd disable; state_set override_until 0; echo "当前 WiFi 状态不动，只停定时。";;
  set) case "${2:-}" in
      on|off) valid_hm "${3:-}" || { echo "时间要 HH:MM（如 07:00）" >&2; exit 2; }; cfg_set "$2" "$3"; echo "已设 $2=$3";;
      days) valid_days "${3:-}" || { echo "days 要 daily 或 1-7 逗号分隔" >&2; exit 2; }; cfg_set days "$3"; echo "已设 days=$3";;
      sections) case "${3:-}" in *[!A-Za-z0-9_,@\[\]-]*) echo "段名不合法" >&2; exit 2;; esac; cfg_set sections "${3:-}"; echo "已设 sections=${3:-（自动认 lan）}";;
      *) echo "set 只认 on/off/days/sections" >&2; exit 2;; esac;;
  apply) shift; do_apply "$@";; 
  on) shift; do_manual 1 "$@";; 
  off) shift; do_manual 0 "$@";; 
  auto) state_set override_until 0; echo "已取消手动覆盖，回到定时。"; do_apply;;
  tick) tick_gate || exit 1; do_apply;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
