#!/bin/sh
# RuiNyanRouter ddns：DDNS（IPv4/IPv6）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 device-watch.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"device-watch","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="ddns"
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


usage(){ cat <<'EOF'
用法: ddns.sh <命令>
  status                 状态（默认关，不回显 token）
  enable|disable         开关定时更新（默认关）
  set url <模板>         更新地址模板，{ip}/{ipv6}/{host} 占位
                         例 DuckDNS: https://www.duckdns.org/update?domains={host}&token=你的token&ip={ip}
  set host <域名>        域名（模板 {host}）
  set wan_dev <接口>     取 IP 的接口（默认自动探测默认路由）
  check                  当场查当前公网 IP（不更新）
  update [--force]       IP 变了才更新（--force 强制）
  tick                   cron 用：已 enable 才 update
token 只存配置 600、状态/日志不回显。没公网 IP（CGNAT）更新了也连不进来。
EOF
}
wan_ip(){ dev="$(cfg_get wan_dev '')"
  if [ -n "${DDNS_IP_FILE:-}" ]; then cat "$DDNS_IP_FILE"; return; fi
  [ -n "$dev" ] || dev="$(ip route 2>/dev/null | awk '/^default/{print $5; exit}')"
  [ -n "$dev" ] && ip -4 addr show dev "$dev" 2>/dev/null | awk '/inet /{sub(/\/.*/,"",$2); print $2; exit}'; }
wan_ip6(){ if [ -n "${DDNS_IP6_FILE:-}" ]; then cat "$DDNS_IP6_FILE"; return; fi
  dev="$(cfg_get wan_dev '')"; [ -n "$dev" ] || dev="$(ip route 2>/dev/null | awk '/^default/{print $5; exit}')"
  [ -n "$dev" ] && ip -6 addr show dev "$dev" scope global 2>/dev/null | awk '/inet6/{sub(/\/.*/,"",$2); print $2; exit}'; }
is_private(){ case "$1" in 10.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*|100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) return 0;; *) return 1;; esac; }
do_check(){ ip4="$(wan_ip)"; ip6="$(wan_ip6)"
  echo "ipv4=${ip4:-none}$(is_private "${ip4:-}" && echo '（私网/CGNAT，外面连不进来）')"
  echo "ipv6=${ip6:-none}"; }
do_update(){ force=0; [ "${1:-}" = "--force" ] && force=1
  url_t="$(cfg_get url '')"; [ -n "$url_t" ] || { echo "没配更新地址：set url <模板>" >&2; return 1; }
  ip4="$(wan_ip)"; ip6="$(wan_ip6)"; host="$(cfg_get host '')"
  [ -n "$ip4$ip6" ] || { echo "取不到 WAN IP，没更新。" >&2; state_set last_result no-ip; return 1; }
  last="$(state_get last_ip '')"
  if [ "$force" = 0 ] && [ "$last" = "$ip4/$ip6" ]; then echo "IP 没变（$ip4），不重复更新。"; return 0; fi
  url="$(printf '%s' "$url_t" | sed "s|{ip}|$ip4|g; s|{ipv6}|$ip6|g; s|{host}|$host|g")"
  if [ -n "${DDNS_FETCH_CMD:-}" ]; then resp="$("$DDNS_FETCH_CMD" "$url" 2>&1)" && rc=0 || rc=$?
  elif command -v curl >/dev/null 2>&1; then resp="$(curl -fsS -m 10 "$url" 2>&1)" && rc=0 || rc=$?
  else resp="$(wget -q -T 10 -O - "$url" 2>&1)" && rc=0 || rc=$?; fi
  state_set last_check "$(now_str)"
  if [ "$rc" = 0 ]; then state_set last_ip "$ip4/$ip6"; state_set last_result ok
    echo "DDNS 已更新 $host -> $ip4${ip6:+ / $ip6}（服务商回：$(printf '%s' "$resp"|head -c 80)）"
    is_enabled && notify "DDNS 已更新 $host -> $ip4"
  else state_set last_result fail; echo "DDNS 更新失败（rc=$rc），稍后 tick 会重试。" >&2; return 1; fi; }
case "${1:-status}" in
  status) base_status; echo "host=$(cfg_get host '')"; echo "url=$(cfg_get url '')"; echo "url_set=$([ -n "$(cfg_get url '')" ] && echo 1 || echo 0)"; echo "last_ip=$(state_get last_ip '')";;
  enable|disable) base_cmd "$1";;
  set) case "${2:-}" in url|host|wan_dev) cfg_set "$2" "${3:-}"; echo "已设 $2（配置 600）。";; *) echo "set 只认 url/host/wan_dev" >&2; exit 2;; esac;;
  check) do_check;;
  update) shift; do_update "$@";;
  tick) tick_gate && do_update;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
