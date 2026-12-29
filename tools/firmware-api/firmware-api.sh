#!/bin/sh
# RuiNyanRouter firmware-api：固件 API / 兼容模式两种路子探测与切换
# 固件API路：ubus/UCI/iwinfo 等官方固件接口（小米/OpenWrt 原生）。
# 兼容模式路：/proc、/sys、DHCP 租约文件、iptables 等通用 shell 路子，
# 固件接口缺失/受限时兜底。模式可切换：auto（默认，跟固件探测自动
# 选，有固件 API 走 API、没有走兼容）| api（强制固件 API）|
# compat（强制兼容）。默认关：enable 后 check/tick 才跑，手动查当场跑。
set -u
TOOL="firmware-api"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
LOG_DIR="${RUINYAN_ROUTER_LOG:-/tmp/ruinyan-router}"
CONF="$CONFIG_DIR/$TOOL.conf"
STATE="$STATE_DIR/$TOOL.state"
kv_get() {
    if [ -f "$1" ]; then
        v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"
        [ -n "$v" ] && { printf '%s\n' "$v"; return; }
    fi
    printf '%s\n' "$3"
}
kv_set() {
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
now_str() { date '+%Y-%m-%d %H:%M:%S'; }
log_msg() {
    mkdir -p "$LOG_DIR" 2>/dev/null || return 0
    f="$LOG_DIR/$TOOL.log"
    [ -f "$f" ] && [ "$(wc -c < "$f" 2>/dev/null || echo 0)" -gt 65536 ] && mv "$f" "$f.1" 2>/dev/null
    printf '%s %s\n' "$(now_str)" "$1" >> "$f" 2>/dev/null || true
}

UBUS_BIN="${UBUS_BIN:-ubus}"
UCI_BIN="${UCI_BIN:-uci}"
has_cmd() { command -v "$1" >/dev/null 2>&1; }
ubus_has() { # ubus_has <对象>
    has_cmd "$UBUS_BIN" || return 1
    "$UBUS_BIN" list 2>/dev/null | grep -qx "$1"
}
# 每项功能两条路各自可用性：api_probe / compat_probe
probe() { # probe <功能> -> "api compat"（1/0）
    case "$1" in
        devices)  a=0; ubus_has dhcp && a=1
                  c=0; [ -f "${DHCP_LEASES:-/tmp/dhcp.leases}" ] && c=1 ;;
        wifi)     a=0; has_cmd "$UCI_BIN" && "$UCI_BIN" -q show wireless >/dev/null 2>&1 && a=1
                  c=0; has_cmd iwinfo && c=1 ;;
        network)  a=0; ubus_has network.interface && a=1
                  c=0; has_cmd ip && c=1 ;;
        firewall) a=0; has_cmd "$UCI_BIN" && "$UCI_BIN" -q show firewall >/dev/null 2>&1 && a=1
                  c=0; has_cmd iptables && c=1 ;;
        system)   a=0; ubus_has system && a=1
                  c=0; [ -r /proc/uptime ] && c=1 ;;
        logs)     a=0; has_cmd logread && a=1
                  c=0; has_cmd dmesg && c=1 ;;
        *) echo "0 0"; return ;;
    esac
    echo "$a $c"
}
FEATURES="devices wifi network firewall system logs"
mode() { cfg_get mode auto; }
effective_route() { # effective_route <功能> -> api|compat|none
    set -- $(probe "$1")
    case "$(mode)" in
        api)    [ "$1" = "1" ] && echo api || echo none ;;
        compat) [ "$2" = "1" ] && echo compat || echo none ;;
        *)      if [ "$1" = "1" ]; then echo api
                elif [ "$2" = "1" ]; then echo compat
                else echo none; fi ;;
    esac
}
route_label() { # route_label <api|compat|none> -> 中文标注
    case "$1" in
        api) echo "固件API" ;;
        compat) echo "兼容模式" ;;
        *) echo "都不可用" ;;
    esac
}
do_check() {
    echo "mode=$(mode)（auto=跟固件自动选，api=强制固件API，compat=强制兼容）"
    if [ -r /etc/openwrt_release ]; then
        . /etc/openwrt_release 2>/dev/null
        echo "firmware=${DISTRIB_ID:-?} ${DISTRIB_RELEASE:-?} ${DISTRIB_TARGET:-?}"
    else
        echo "firmware=unknown（没 /etc/openwrt_release）"
    fi
    for f in $FEATURES; do
        set -- $(probe "$f")
        _r="$(effective_route "$f")"
        echo "$f：$(route_label "$_r")（route=$_r，API路可用=$1，兼容路可用=$2）"
    done
    state_set last_check "$(now_str)"
    state_set last_result "mode-$(mode)"
    log_msg "check mode=$(mode)"
}
usage() {
    cat <<'EOF'
用法: firmware-api.sh <命令>
  status              状态：开关/模式
  enable|disable      开关（默认关）
  check               逐项查固件API路与兼容路，报当前模式下走哪条
  set mode auto|api|compat
                      切换模式（默认 auto：跟固件探测自动选，
                      有固件 API 走 API、没有走兼容；api/compat 强制）
  route <功能>        某功能当前走哪条（devices/wifi/network/
                      firewall/system/logs），供其他工具/脚本调用
  tick                cron 用：已 enable 才 check 记状态
EOF
}
case "${1:-status}" in
    status)
        echo "tool=$TOOL"
        echo "enabled=$(cfg_get enabled 0)"
        echo "mode=$(mode)"
        _routes=""
        for f in $FEATURES; do
            _routes="$_routes $f=$(route_label "$(effective_route "$f")")"
        done
        echo "routes:$_routes"
        echo "last_result=$(state_get last_result unknown)"
        ;;
    enable) cfg_set enabled 1; echo "firmware-api 已启用（模式 $(mode)）。" ;;
    disable) cfg_set enabled 0; echo "firmware-api 已关闭（模式保留 $(mode)）。" ;;
    check) do_check ;;
    set)
        [ "${2:-}" = "mode" ] || { echo "用法: set mode auto|api|compat" >&2; exit 2; }
        case "${3:-}" in
            auto|api|compat) cfg_set mode "$3"; echo "模式已切 $3。" ;;
            *) echo "模式只认 auto/api/compat。" >&2; exit 2 ;;
        esac ;;
    route)
        case " $FEATURES " in *" ${2:-} "*) effective_route "$2" ;;
            *) echo "功能只认：$FEATURES" >&2; exit 2 ;; esac ;;
    tick)
        is_enabled || { echo "firmware-api 默认关，tick 不执行。"; exit 0; }
        do_check >/dev/null; echo "已记录（模式 $(mode)）。" ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
