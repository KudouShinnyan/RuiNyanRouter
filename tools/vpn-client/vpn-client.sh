#!/bin/sh
# RuiNyanRouter vpn-client：VPN 客户端（WireGuard/OpenVPN 已有配置启停）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 vpn-client.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"vpn-client","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="vpn-client"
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
用法: vpn-client.sh <命令>（默认关）
  status                 WireGuard/OpenVPN 客户端现状（接口/UCI 段/服务）
  enable|disable         开关本工具（默认关；disable 不断现有 VPN）
  up <接口名> --confirm    拉起已有 UCI VPN 接口（ifup）
  down <接口名> --confirm  停下该接口（ifdown）
  openvpn start|stop --confirm  启停固件 OpenVPN 服务（没装明说）
说明：只管已配好的客户端，密钥/配置走 SSH/UCI 自己放，
网页不收 VPN 凭证。Tailscale 是另一套（tailscale-card）。
全流量走 VPN 前先想好：配错全家断网，留有线/SSH 退路。
EOF
}

valid_ip(){ echo "$1" | awk -F. 'NF==4{for(i=1;i<=4;i++){if($i!~/^[0-9]+$/||$i<0||$i>255)exit 1}exit 0}{exit 1}'; }
valid_mac(){ case "$(printf '%s' "$1"|tr 'A-Z' 'a-z')" in [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) return 0;; *) return 1;; esac; }
need_confirm(){ for a in "$@"; do [ "$a" = "--confirm" ] && return 0; done
  echo "这是改网络的危险操作，须加 --confirm（网页里会弹确认）。" >&2; return 1; }
need_enabled(){ is_enabled || { echo "$TOOL 默认关，先 enable（启用本身也要确认）。" >&2; return 1; }; }

case "${1:-status}" in
  status) base_status
    wg_if="$(ip -o link show type wireguard 2>/dev/null | awk -F': ' '{print $2}' | tr '\n' ' ')"
    echo "wireguard_ifaces=${wg_if:-none}"
    if command -v "$UCI_BIN" >/dev/null 2>&1; then
      "$UCI_BIN" show network 2>/dev/null | sed -n "s/^network\.\([^.=]*\)\.proto='\(wireguard\|openvpn\)'.*/vpn_iface \1 proto=\2/p"
    fi
    echo "openvpn=$([ -x "${OPENVPN_INIT:-/etc/init.d/openvpn}" ] && echo installed || echo not-installed)"
    echo "note=凭证走 SSH/UCI 自备，网页不收";;
  enable|disable) base_cmd "$1";;
  up|down) need_enabled || exit 1; need_confirm "$@" || exit 1; iface="$2"
    case "$iface" in ''|*[!A-Za-z0-9_-]*) echo "接口名不合法" >&2; exit 2;; esac
    cmd=ifup; [ "$1" = "down" ] && cmd=ifdown
    command -v "$cmd" >/dev/null 2>&1 || { echo "没找到 $cmd，这台固件用不了。" >&2; exit 1; }
    "$cmd" "$iface" && echo "接口 $iface 已$([ "$1" = up ] && echo 拉起 || echo 停下)。"
    state_set last_check "$(now_str)"; state_set last_result "$1-$iface";;
  openvpn) need_enabled || exit 1; need_confirm "$@" || exit 1
    [ -x "${OPENVPN_INIT:-/etc/init.d/openvpn}" ] || { echo "固件没装 OpenVPN 服务。" >&2; exit 1; }
    case "$2" in start|stop) "${OPENVPN_INIT:-/etc/init.d/openvpn}" "$2" && echo "OpenVPN 已$2。";;
      *) echo "只认 start/stop" >&2; exit 2;; esac;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
