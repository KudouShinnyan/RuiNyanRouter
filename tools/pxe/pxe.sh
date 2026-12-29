#!/bin/sh
# RuiNyanRouter pxe：PXE 网络启动
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 device-watch.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"device-watch","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="pxe"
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
TFTP_DIR="${RUINYAN_TFTP_DIR:-/data/ruinyan-router/tftp}"
usage(){ cat <<'EOF'
用法: pxe.sh <命令>
  status                 状态（默认关，实验）
  enable|disable         开关（默认关；disable 撤 DHCP 选项）
  set boot_file <文件名> 启动文件（放 TFTP 目录，如 pxelinux.0 / ipxe.efi）
  set server_ip <IP>     TFTP 服务器 IP（默认路由器局域网 IP）
  check                  检查：启动文件在不在、dnsmasq 支不支持 TFTP
  apply [--dry-run]      写 dnsmasq DHCP boot 选项（需 enable）
实验：改 DHCP 选项影响全网 PXE 客户端；启动文件自己备
（iPXE/pxelinux），本工具不分发。UEFI 用 ipxe.efi，BIOS 用 pxelinux.0。
EOF
}
lan_ip(){ ip -4 addr show dev br-lan 2>/dev/null | awk '/inet /{sub(/\/.*/,"",$2);print $2;exit}'; }
do_check(){ bf="$(cfg_get boot_file '')"; echo "boot_file=${bf:-未设}"
  [ -n "$bf" ] && { [ -f "$TFTP_DIR/$bf" ] && echo "tftp_file=present" || echo "tftp_file=missing（放 $TFTP_DIR/$bf）"; }
  dnsmasq --version 2>/dev/null | head -n1 | grep -qi tftp && echo "dnsmasq_tftp=yes" || echo "dnsmasq_tftp=unknown（--version 没写 tftp 字样，实测为准）"
  echo "server_ip=$(cfg_get server_ip "$(lan_ip)")"; }
do_apply(){ dry=0; [ "${1:-}" = "--dry-run" ] && dry=1
  bf="$(cfg_get boot_file '')"; [ -n "$bf" ] || { echo "先 set boot_file" >&2; return 1; }
  srv="$(cfg_get server_ip "$(lan_ip)")"; [ -n "$srv" ] || srv="${PXE_SERVER_IP:-}"; [ -n "$srv" ] || { echo "取不到服务器 IP" >&2; return 1; }
  mkdir -p "$TFTP_DIR"
  cmds="$UCI_BIN set dhcp.@dnsmasq[0].enable_tftp=1
$UCI_BIN set dhcp.@dnsmasq[0].tftp_root=$TFTP_DIR
$UCI_BIN add_list dhcp.lan.dhcp_option=66,$srv
$UCI_BIN add_list dhcp.lan.dhcp_option=67,$bf
$UCI_BIN commit dhcp
/etc/init.d/dnsmasq restart"
  if [ "$dry" = 1 ]; then echo "[dry-run] 将执行："; printf '%s\n' "$cmds"; return 0; fi
  is_enabled || { echo "默认关，先 enable（或 --dry-run）。" >&2; return 1; }
  printf '%s\n' "$cmds" | sh && echo "PXE DHCP 选项已落，客户端选网络启动试。"; }
do_clear(){ "$UCI_BIN" del dhcp.@dnsmasq[0].enable_tftp 2>/dev/null; "$UCI_BIN" del dhcp.@dnsmasq[0].tftp_root 2>/dev/null
  "$UCI_BIN" commit dhcp 2>/dev/null; /etc/init.d/dnsmasq restart >/dev/null 2>&1 || true; echo "PXE 选项已撤（dhcp_option 66/67 如需手动清）。"; }
case "${1:-status}" in
  status) base_status; do_check;;
  enable) base_cmd enable;;
  disable) base_cmd disable; do_clear;;
  set) case "${2:-}" in boot_file|server_ip) cfg_set "$2" "${3:-}"; echo "已设 $2。";; *) echo "set 只认 boot_file/server_ip" >&2; exit 2;; esac;;
  check) do_check;;
  apply) shift; do_apply "$@";;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
