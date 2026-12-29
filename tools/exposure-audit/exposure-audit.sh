#!/bin/sh
# RuiNyanRouter exposure-audit：UPnP/端口暴露审计（只查不改）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 exposure-audit.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"exposure-audit","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="exposure-audit"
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

# NETSTAT_FILE/IPTABLES_FILE：离线样本注入（自测/排查用）
WAN_IP="${WAN_IP:-}"

usage() {
    cat <<'EOF'
用法: exposure-audit.sh <命令>
  status            状态
  enable|disable    开关定期审计通知（默认关）
  check             当场审计：全网监听的敏感端口、UPnP 转发
  tick              cron 用：已 enable 才查，有新暴露才通知
只查不改：发现问题给清单，关不关由主人决定（官方界面/对应服务里关）。
EOF
}

listen_lines() {
    if [ -n "${NETSTAT_FILE:-}" ]; then cat "$NETSTAT_FILE"
    else netstat -tuln 2>/dev/null || ss -tuln 2>/dev/null || true; fi
}
upnp_lines() {
    if [ -n "${IPTABLES_FILE:-}" ]; then cat "$IPTABLES_FILE"
    elif command -v iptables >/dev/null 2>&1; then
        iptables -t nat -S 2>/dev/null | grep -i upnp || true
    fi
}

do_check() {
    findings=""
    # 敏感端口表：端口=说明
    risky="21=FTP 22=SSH 23=Telnet 53=DNS 80=HTTP管理 161=SNMP 443=HTTPS管理 1900=UPnP 3389=远程桌面 5900=VNC 7547=TR-069 8080=HTTP-alt 8443=HTTPS-alt"
    lines="$(listen_lines)"
    for item in $risky; do
        port="${item%%=*}"; label="${item#*=}"
        # 全网监听 0.0.0.0:port / [::]:port / :::port，或绑在 WAN IP 上
        hit="$(printf '%s\n' "$lines" | grep -E "(0\.0\.0\.0|\[::\]|::):$port[[:space:]]" || true)"
        if [ -n "$WAN_IP" ]; then
            hit_wan="$(printf '%s\n' "$lines" | grep -F "$WAN_IP:$port " || true)"
            [ -n "$hit_wan" ] && hit="$hit
$hit_wan"
        fi
        if [ -n "$hit" ]; then
            findings="${findings}敏感端口全网监听: $port ($label)
"
        fi
    done
    upnp="$(upnp_lines)"
    if [ -n "$upnp" ]; then
        n="$(printf '%s\n' "$upnp" | grep -c .)"
        findings="${findings}UPnP 自动转发规则 $n 条（内网设备自己开的洞，逐条核对）:
$upnp
"
    fi
    # miniupnpd 在跑但没规则也提示 UPnP 开着
    if [ -z "$upnp" ] && ps 2>/dev/null | grep -q '[m]iniupnpd'; then
        findings="${findings}UPnP 服务在运行（当前无转发规则），不用就关掉。
"
    fi
    state_set last_check "$(now_str)"
    if [ -z "$findings" ]; then
        state_set last_result clean
        echo "审计通过：没发现敏感端口全网监听，没 UPnP 转发。"
        edge_alert alert_state clean "暴露审计恢复干净。"
        return 0
    fi
    state_set last_result findings
    log_msg "check findings: $(printf '%s' "$findings" | head -n 3 | tr '\n' ';')"
    echo "发现暴露面（只查不改，关不关主人定）："
    printf '%s' "$findings"
    # 同一批发现不重复通知：按内容哈希边沿
    hash="$(printf '%s' "$findings" | md5sum 2>/dev/null | awk '{print $1}')"
    [ -n "$hash" ] || hash="$(printf '%s' "$findings" | wc -c)"
    edge_alert alert_state "findings-$hash" "端口暴露审计有新发现：$(printf '%s' "$findings" | head -n 2 | tr '\n' ' ')"
    return 1
}

case "${1:-status}" in
    status) base_status ;;
    enable|disable) base_cmd "$1" ;;
    check) do_check ;;
    tick) tick_gate && do_check ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
