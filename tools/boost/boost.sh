#!/bin/sh
# RuiNyanRouter boost：一键加速（复刻极路由同名插件思路，本地实现）
# 指定设备限时优先带宽：tc HTB 下行口，目标设备高优先级大带宽，
# 其余设备共享小带宽；到期 tick 自动撤下恢复。与 qos/device-control
# 共用 tc 根队列，三者选一（后落覆盖先落）。硬件加速可能绕过。
# 默认关；start/stop 改网络须 --confirm。
set -u
TOOL="boost"
ROOT="${RUINYAN_INSTALL_DIR:-/data/ruinyan-router}"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-$ROOT/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-$ROOT/state}"
CONF="$CONFIG_DIR/$TOOL.conf"; STATE="$STATE_DIR/$TOOL.state"
TC_BIN="${TC_BIN:-tc}"
kv_get(){ if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1"|tail -n1)"; [ -n "$v" ]&&{ printf '%s\n' "$v";return;};fi; printf '%s\n' "$3"; }
kv_set(){ mkdir -p "$(dirname "$1")"; t="$1.tmp.$$"; if [ -f "$1" ]; then grep -v "^$2=" "$1">"$t"||true; else :>"$t";fi; printf '%s=%s\n' "$2" "$3">>"$t"; chmod 600 "$t"; mv "$t" "$1"; chmod 600 "$1"; }
cfg(){ kv_get "$CONF" "$1" "$2"; }; st(){ kv_get "$STATE" "$1" "$2"; }
is_enabled(){ [ "$(cfg enabled 0)" = 1 ]; }
valid_ip(){ echo "$1"|awk -F. 'NF==4{for(i=1;i<=4;i++)if($i!~/^[0-9]+$/||$i>255)exit 1;exit 0}{exit 1}'; }
resolve_ip(){ # IP 直用；MAC 查邻居表
  if valid_ip "$1"; then printf '%s' "$1"; return 0; fi
  mac="$(printf '%s' "$1"|tr 'A-Z' 'a-z')"
  case "$mac" in [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) ;;
    *) echo "目标要设备 IP 或 MAC" >&2; return 1;; esac
  ip="$(ip neigh show 2>/dev/null|awk -v m="$mac" 'tolower($5)==m{print $1;exit}')"
  [ -n "$ip" ] || ip="$(awk -v m="$mac" 'tolower($4)==m{print $1;exit}' /proc/net/arp 2>/dev/null)"
  [ -n "$ip" ] || { echo "邻居表里没这个 MAC（设备先连上再试，或直接填 IP）" >&2; return 1; }
  printf '%s' "$ip"; }
need_confirm(){ for a in "$@"; do [ "$a" = --confirm ]&&return 0; done; echo "改网络须 --confirm" >&2; return 1; }
apply_tc(){ # $1=ip $2=dry
  lan="$(cfg lan_dev br-lan)"; total="$(cfg total_kbps 1000000)"; other="$(cfg other_kbps 20000)"
  cmds="$TC_BIN qdisc del dev $lan root 2>/dev/null; $TC_BIN qdisc add dev $lan root handle 1: htb default 999
$TC_BIN class add dev $lan parent 1: classid 1:10 htb rate ${total}kbit ceil ${total}kbit prio 0
$TC_BIN class add dev $lan parent 1: classid 1:999 htb rate ${other}kbit ceil ${other}kbit prio 7
$TC_BIN filter add dev $lan parent 1: protocol ip prio 1 u32 match ip dst $1/32 flowid 1:10"
  if [ "$2" = 1 ]; then echo "[dry-run] 将执行："; printf '%s\n' "$cmds"; return 0; fi
  command -v "$TC_BIN" >/dev/null 2>&1 || { echo "本机没 tc，一键加速用不了" >&2; return 1; }
  printf '%s\n' "$cmds"|sh; }
clear_tc(){ lan="$(cfg lan_dev br-lan)"; command -v "$TC_BIN" >/dev/null 2>&1 && "$TC_BIN" qdisc del dev "$lan" root 2>/dev/null; kv_set "$STATE" active_ip ""; kv_set "$STATE" expires 0; }
usage(){ cat <<'EOF'
用法: boost.sh <命令>（默认关）
  status                      状态
  enable|disable              开关（disable 撤下加速）
  start <IP|MAC> [分钟] --confirm   限时加速（默认60分钟，5-1440）
  start <IP|MAC> [分钟] --dry-run   只看将执行的 tc
  stop --confirm              提前结束恢复
  set total-kbps|other-kbps <n>     目标/其余带宽上限
  tick                        cron 每分钟查到期自动恢复
说明：与 qos/device-control 共用 tc 根队列选一；硬件加速可能绕过，
加速效果以真机为准，不打包票。
EOF
}
case "${1:-status}" in
  status) echo "tool=$TOOL"; echo "enabled=$(cfg enabled 0)"
    echo "active_ip=$(st active_ip '')"; echo "expires=$(st expires 0)"; _e=$(st expires 0); [ -n "$(st active_ip '')" ] && [ "$_e" -gt "$(date +%s)" ] 2>/dev/null && echo "active=1" || echo "active=0"
    echo "now=$(date +%s)"; echo "tc=$(command -v "$TC_BIN" >/dev/null 2>&1&&echo yes||echo no)"
    echo "total_kbps=$(cfg total_kbps 1000000) other_kbps=$(cfg other_kbps 20000)";;
  enable) kv_set "$CONF" enabled 1; echo "一键加速已启用（start 须确认）。";;
  disable) kv_set "$CONF" enabled 0; clear_tc; echo "一键加速已关闭并撤下。";;
  set) case "${2:-}" in total-kbps|other-kbps) case "${3:-}" in ''|*[!0-9]*) echo "要数字 kbps" >&2;exit 2;;esac
      kv_set "$CONF" "$(printf '%s' "$2"|tr - _)" "$3"; echo "已设 $2=$3";;
    *) echo "set 只认 total-kbps/other-kbps" >&2;exit 2;;esac;;
  start) target="${2:-}"; mins="${3:-60}"; case "$mins" in --*) mins=60;;esac
    case "$mins" in ''|*[!0-9]*) echo "分钟要数字" >&2;exit 2;;esac
    [ "$mins" -ge 5 ]&&[ "$mins" -le 1440 ]||{ echo "分钟范围 5-1440" >&2;exit 2; }
    ip="$(resolve_ip "$target")"||exit 1
    dry=0; for a in "$@"; do [ "$a" = --dry-run ]&&dry=1; done
    if [ "$dry" = 1 ]; then apply_tc "$ip" 1; exit 0; fi
    is_enabled||{ echo "默认关，先 enable" >&2;exit 1; }
    need_confirm "$@"||exit 1
    apply_tc "$ip" 0||exit 1
    kv_set "$STATE" active_ip "$ip"; kv_set "$STATE" expires $(( $(date +%s)+mins*60 ))
    echo "已加速 $ip，${mins} 分钟后自动恢复（其余设备限 $(cfg other_kbps 20000)kbps）。";;
  stop) need_confirm "$@"||exit 1; clear_tc; echo "加速已结束，带宽恢复。";;
  tick) is_enabled||exit 0; exp="$(st expires 0)"
    if [ "$exp" -gt 0 ] 2>/dev/null && [ "$(date +%s)" -ge "$exp" ]; then clear_tc; echo "加速到期，已自动恢复。"; fi;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
