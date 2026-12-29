#!/bin/sh
# RuiNyanRouter traffic-stats：流量统计基础（接口计数 + 可选每设备记账）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 traffic-stats.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"traffic-stats","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="traffic-stats"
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

PROC_NET_DEV="${PROC_NET_DEV:-/proc/net/dev}"
IPTABLES_BIN="${IPTABLES_BIN:-iptables}"
DHCP_LEASES="${DHCP_LEASES:-/tmp/dhcp.leases}"

usage() {
    cat <<'EOF'
用法: traffic-stats.sh <命令>
  status            状态
  enable|disable    开关定时采样（默认关；每设备记账 setup 也要先 enable）
  sample            采一轮：各接口累计/距上次增量与速率，记入日统计
  tick              cron 用（建议每 5 分钟）：已 enable 才采样
  daily             看日统计（每接口每天收/发）
  devices           每设备流量（需先 setup 记账链；硬件加速可能绕过计数）
  setup [--dry-run|--confirm]   建每设备记账链 RUINYAN_TRAFFIC（默认 dry-run）
  teardown --confirm            删记账链
接口计数是开机以来累计，重启清零（增量按重置处理并注明）。
EOF
}

human() { # human <字节>
    awk -v b="$1" 'BEGIN{
        split("B KB MB GB TB", u, " "); i=1
        while (b>=1024 && i<5) { b/=1024; i++ }
        printf "%.2f%s", b, u[i] }'
}

iface_counters() { # 输出: iface rx tx（跳 lo）
    awk -F'[: ]+' 'NR>2 && $2!="lo" && $2!="" {print $2, $3, $11}' "$PROC_NET_DEV" 2>/dev/null
}

do_sample() {
    mkdir -p "$STATE_DIR"
    prev_file="$STATE_DIR/traffic-stats.prev"
    daily_file="$STATE_DIR/traffic-stats.daily"
    now="$(now_epoch)"; today="$(date '+%Y-%m-%d')"
    cur="$(iface_counters)"
    [ -n "$cur" ] || { echo "读不到接口计数（$PROC_NET_DEV）" >&2; return 1; }
    printf '%-12s %-14s %-14s %s\n' 接口 累计收 累计发 距上次
    new_prev=""
    printf '%s\n' "$cur" | while read -r iface rx tx; do
        printf '%-12s %-14s %-14s ' "$iface" "$(human "$rx")" "$(human "$tx")"
        if [ -f "$prev_file" ]; then
            set -- $(awk -v i="$iface" '$1==i {print $2, $3, $4}' "$prev_file")
            if [ -n "${1:-}" ]; then
                prx="$1"; ptx="$2"; pepoch="$3"; dt=$((now-pepoch)); [ "$dt" -lt 1 ] && dt=1
                drx=$((rx-prx)); dtx=$((tx-ptx)); note=""
                [ "$drx" -lt 0 ] && { drx="$rx"; note="（计数重置）"; }
                [ "$dtx" -lt 0 ] && { dtx="$tx"; note="（计数重置）"; }
                printf '收+%s 发+%s（%s/s 收）%s\n' "$(human "$drx")" "$(human "$dtx")" "$(human $((drx/dt)))" "$note"
                # 日统计累加在子 shell 外做：写增量文件主流程合并
                printf '%s %s %s %s\n' "$today" "$iface" "$drx" "$dtx" >> "$daily_file.delta.$$"
            else echo "（新接口）"; fi
        else echo "（首次采样）"; fi
    done
    # 合并日增量
    if [ -f "$daily_file.delta.$$" ]; then
        touch "$daily_file"
        awk 'NR==FNR {rx[$1" "$2]+=$3; tx[$1" "$2]+=$4; next}
             {rx[$1" "$2]+=$3; tx[$1" "$2]+=$4}
             END {for (k in rx) print k, rx[k], tx[k]}' \
            "$daily_file" "$daily_file.delta.$$" | sort > "$daily_file.tmp"
        # 只留最近 30 天
        tail -n 300 "$daily_file.tmp" > "$daily_file"
        rm -f "$daily_file.tmp" "$daily_file.delta.$$"
        chmod 600 "$daily_file"
    fi
    printf '%s\n' "$cur" | awk -v now="$now" '{print $1, $2, $3, now}' > "$prev_file"
    chmod 600 "$prev_file"
    state_set last_check "$(now_str)"; state_set last_result sampled
}

do_devices() {
    if [ -n "${IPTABLES_FILE:-}" ]; then lines="$(cat "$IPTABLES_FILE")"
    else lines="$("$IPTABLES_BIN" -L RUINYAN_TRAFFIC -v -n -x 2>/dev/null)"; fi
    if [ -z "$lines" ]; then
        echo "还没记账链。先 enable 再 setup --dry-run 看命令、setup --confirm 建链。"
        echo "注意：原厂硬件加速可能绕过 iptables，计数可能一直 0，那是加速的锅不是没流量。"
        return 1
    fi
    printf '%s\n' "$lines" | awk '
        $2 ~ /^[0-9]+$/ && ($8!="0.0.0.0/0" || $9!="0.0.0.0/0") {
            if ($8!="0.0.0.0/0") up[$8]+=$2
            if ($9!="0.0.0.0/0") down[$9]+=$2
        }
        END { for (ip in up) print ip, up[ip], down[ip]+0
              for (ip in down) if (!(ip in up)) print ip, 0, down[ip] }' |
    sort | while read -r ip up down; do
        printf '%-16s 上传 %-12s 下载 %s\n' "$ip" "$(human "$up")" "$(human "$down")"
    done
}

setup_cmds() {
    echo "$IPTABLES_BIN -N RUINYAN_TRAFFIC 2>/dev/null || true"
    echo "$IPTABLES_BIN -C FORWARD -j RUINYAN_TRAFFIC 2>/dev/null || $IPTABLES_BIN -I FORWARD -j RUINYAN_TRAFFIC"
    if [ -f "$DHCP_LEASES" ]; then
        awk '{print $3}' "$DHCP_LEASES" | sort -u | while read -r ip; do
            echo "$IPTABLES_BIN -A RUINYAN_TRAFFIC -s $ip -j RETURN"
            echo "$IPTABLES_BIN -A RUINYAN_TRAFFIC -d $ip -j RETURN"
        done
    fi
}

case "${1:-status}" in
    status) base_status ;;
    enable|disable) base_cmd "$1" ;;
    sample|check) do_sample ;;
    tick) tick_gate && do_sample >/dev/null ;;
    daily)
        f="$STATE_DIR/traffic-stats.daily"
        if [ -f "$f" ]; then
            printf '%-12s %-12s %-14s %s\n' 日期 接口 收 发
            sort "$f" | while read -r d iface rx tx; do
                printf '%-12s %-12s %-14s %s\n' "$d" "$iface" "$(human "$rx")" "$(human "$tx")"
            done
        else echo "还没有日统计，先 sample 两轮。"; fi ;;
    devices) do_devices ;;
    setup)
        case "${2:---dry-run}" in
            --dry-run) echo "[dry-run] 将执行（没动防火墙）："; setup_cmds ;;
            --confirm)
                is_enabled || { echo "记账链默认关：先 enable 再 setup --confirm" >&2; exit 1; }
                setup_cmds | sh && echo "记账链已建。devices 看每设备计数（硬件加速可能绕过）。" ;;
            *) echo "setup 只认 --dry-run / --confirm" >&2; exit 2 ;;
        esac ;;
    teardown)
        [ "${2:-}" = "--confirm" ] || { echo "teardown 要 --confirm" >&2; exit 2; }
        "$IPTABLES_BIN" -D FORWARD -j RUINYAN_TRAFFIC 2>/dev/null || true
        "$IPTABLES_BIN" -F RUINYAN_TRAFFIC 2>/dev/null || true
        "$IPTABLES_BIN" -X RUINYAN_TRAFFIC 2>/dev/null || true
        echo "记账链已删。" ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
