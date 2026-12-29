#!/bin/sh
# RuiNyanRouter wol：远程唤醒电脑（Wake-on-LAN 魔术包）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 wol.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"wol","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="wol"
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

NC_BIN="${NC_BIN:-nc}"

usage() {
    cat <<'EOF'
用法: wol.sh <命令>
  status                  状态（已存设备数）
  add <名字> <MAC>        存一台设备
  remove <名字>           删存的设备
  list                    列存的设备
  wake <名字|MAC> [广播地址] [端口]
                          发魔术包（默认广播 255.255.255.255 端口 9；
                          跨网段用目标网段广播，如 192.168.1.255）
无常驻/定时，默认不自动运行；目标电脑需在 BIOS/网卡里开 Wake-on-LAN。
EOF
}

valid_mac() {
    printf '%s' "$1" | grep -Eq '^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$'
}
norm_mac() { printf '%s' "$1" | tr 'A-Z-' 'a-z:'; }

send_magic() { # send_magic <mac> <broadcast> <port>
    mac="$(norm_mac "$1")"
    # 6 字节 0xFF + MAC 重复 16 次 = 102 字节，printf 八进制拼二进制
    bytes="$(printf '%s' "$mac" | tr ':' ' ')"
    pkt=""
    i=0; while [ $i -lt 6 ]; do pkt="${pkt}\\377"; i=$((i+1)); done
    i=0
    while [ $i -lt 16 ]; do
        for b in $bytes; do
            pkt="${pkt}\\$(printf '%03o' "0x$b")"
        done
        i=$((i+1))
    done
    tmp="${TMPDIR:-/tmp}/wol-packet.$$"
    printf '%b' "$pkt" > "$tmp"
    # busybox nc 广播需 -b；不支持 -b 的版本退回普通 -u
    if ! "$NC_BIN" -u -b -w 1 "$2" "$3" < "$tmp" >/dev/null 2>&1; then
        "$NC_BIN" -u -w 1 "$2" "$3" < "$tmp" >/dev/null 2>&1 || {
            rm -f "$tmp"; echo "发送失败：nc 不可用或广播被拒" >&2; return 1; }
    fi
    rm -f "$tmp"
    log_msg "wake mac=$mac broadcast=$2 port=$3"
    echo "魔术包已发：$mac -> $2:$3（目标开没开 Wake-on-LAN 要看它自己）"
}

case "${1:-status}" in
    status)
        base_status
        n=0; [ -f "$CONF" ] && n="$(grep -c '^device\.' "$CONF" || true)"
        echo "devices=$n" ;;
    enable|disable) base_cmd "$1" ;;
    add)
        [ -n "${2:-}" ] && [ -n "${3:-}" ] || { echo "用法: add <名字> <MAC>" >&2; exit 2; }
        valid_mac "$3" || { echo "MAC 格式不对：$3（例 aa:bb:cc:dd:ee:ff）" >&2; exit 2; }
        case "$2" in *[!A-Za-z0-9_-]*) echo "名字只用字母数字_-" >&2; exit 2 ;; esac
        cfg_set "device.$2" "$(norm_mac "$3")"
        echo "已存 $2 = $(norm_mac "$3")" ;;
    remove)
        [ -n "${2:-}" ] || { echo "用法: remove <名字>" >&2; exit 2; }
        [ -f "$CONF" ] && { grep -v "^device\.$2=" "$CONF" > "$CONF.tmp.$$" || true; chmod 600 "$CONF.tmp.$$"; mv "$CONF.tmp.$$" "$CONF"; }
        echo "已删 $2" ;;
    list)
        if [ -f "$CONF" ]; then sed -n 's/^device\.\([^=]*\)=\(.*\)/\1 \2/p' "$CONF"; fi ;;
    wake)
        [ -n "${2:-}" ] || { echo "用法: wake <名字|MAC> [广播地址] [端口]" >&2; exit 2; }
        if valid_mac "$2"; then mac="$2"
        else
            mac="$(cfg_get "device.$2" '')"
            [ -n "$mac" ] || { echo "没存过设备 $2，先 add 或直接给 MAC" >&2; exit 1; }
        fi
        send_magic "$mac" "${3:-255.255.255.255}" "${4:-9}" ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
