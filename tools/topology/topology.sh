#!/bin/sh
# RuiNyanRouter topology：网络拓扑图
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 device-watch.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"device-watch","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="topology"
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


DHCP_LEASES="${DHCP_LEASES:-/tmp/dhcp.leases}"
PROC_NET_ARP="${PROC_NET_ARP:-/proc/net/arp}"
usage(){ cat <<'EOF'
用法: topology.sh <命令>
  status                 状态
  text                   文本拓扑（路由器->设备）
  html                   生成 HTML/SVG 拓扑页到 state 目录
  json                   JSON 输出（给网页界面/脚本）
数据来自 DHCP 租约+ARP，只看得见本机局域网一层；
交换机/AP 下挂的设备显示为直连，不编造层级。
EOF
}
devices(){ arp_online=""
  [ -f "$PROC_NET_ARP" ] && arp_online="$(awk 'NR>1 && $3!="0x0" && $4!="00:00:00:00:00:00"{print tolower($4)}' "$PROC_NET_ARP"|sort -u)"
  [ -f "$DHCP_LEASES" ] && while read -r _e mac ip host _r; do
    [ -n "${mac:-}" ] || continue; mac="$(printf '%s' "$mac"|tr 'A-Z' 'a-z')"
    online=0; printf '%s\n' "$arp_online"|grep -qx "$mac" && online=1
    [ -n "${host:-}" ] && [ "$host" != "*" ] || host="-"
    printf '%s %s %s %s\n' "$mac" "$ip" "$host" "$online"; done < "$DHCP_LEASES" | sort -u; }
gw="$(ip route 2>/dev/null | awk '/^default/{print $3; exit}')"; [ -n "$gw" ] || gw="-"
lan_ip="$(ip -4 addr show dev br-lan 2>/dev/null | awk '/inet /{sub(/\/.*/,"",$2);print $2;exit}')"; [ -n "$lan_ip" ] || lan_ip="${TOPOLOGY_LAN_IP:-192.168.1.1}"
case "${1:-text}" in
  status) base_status; echo "devices=$(devices|grep -c . || true)";;
  text) echo "互联网"; echo "  └─ 网关 $gw"; echo "       └─ 路由器 $lan_ip"
    devices | while read -r mac ip host online; do
      [ "$online" = 1 ] && st=在线 || st=离线; echo "            ├─ $host $ip $mac [$st]"; done;;
  json) printf '{"router":"%s","gateway":"%s","devices":[' "$lan_ip" "$gw"; first=1
    devices | while read -r mac ip host online; do
      [ "$first" = 1 ] || printf ','; first=0
      printf '{"mac":"%s","ip":"%s","host":"%s","online":%s}' "$mac" "$ip" "$host" "$online"; done
    echo ']}';;
  html) mkdir -p "$STATE_DIR"; f="$STATE_DIR/topology.html"
    { echo '<!DOCTYPE html><html><head><meta charset="utf-8"><title>网络拓扑</title></head><body>'
      echo "<h1>网络拓扑</h1><p>路由器 $lan_ip · 网关 $gw · $(now_str)</p><ul>"
      devices | while read -r mac ip host online; do
        [ "$online" = 1 ] && st=在线 || st=离线
        echo "<li>$host — $ip — $mac [$st]</li>"; done
      echo '</ul><p>只显示本机局域网一层，交换机/AP 下挂设备按直连显示。</p></body></html>'
    } > "$f"; chmod 600 "$f"; echo "拓扑页已生成 $f";;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
