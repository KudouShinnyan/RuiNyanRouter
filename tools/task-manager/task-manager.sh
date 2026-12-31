#!/bin/sh
# RuiNyanRouter 任务管理器：进程列表/搜索/排序/结束进程。
# 默认关；结束进程须 --confirm，系统关键进程拦下明说。
# 与自启管理互链：list 末尾提示 autostart 入口。
set -u
TOOL="task-manager"
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="${RUINYAN_INSTALL_DIR:-$(cd "$SELF_DIR/../.." && pwd)}"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-$ROOT/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
PROC="${PROC_DIR:-/proc}"
kv_get() { if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"; [ -n "$v" ] && { printf '%s\n' "$v"; return; }; fi; printf '%s\n' "$3"; }
kv_set() { mkdir -p "$(dirname "$1")"; tmp="$1.tmp.$$"; if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi; printf '%s=%s\n' "$2" "$3" >> "$tmp"; chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"; }
is_enabled() { [ "$(kv_get "$CONF" enabled 0)" = "1" ]; }
# 关键进程：杀了断网/锁门外/系统崩，一律拦
critical() { # critical <pid> <comm>
    [ "$1" = "1" ] && { echo "init（PID 1），杀了系统就没了"; return 0; }
    [ "$1" = "$$" ] && { echo "任务管理器自己"; return 0; }
    case "$2" in
        init|procd|ubusd|netifd|dnsmasq|dropbear|sshd|uhttpd|hostapd|wpa_supplicant|tailscaled|tailscale-small|miio*|syslogd|klogd|crond|watchdog*|odhcpd|pppd)
            echo "$2 是系统关键进程（网络/SSH/无线/DHCP），杀了可能断网锁门外"; return 0 ;;
    esac
    # 内核线程：cmdline 为空且父进程 0/2
    if [ ! -s "$PROC/$1/cmdline" ]; then echo "内核线程，杀不了也不该杀"; return 0; fi
    return 1
}
proc_rows() { # pid comm cpu_ticks rss_kb elapsed_s cmdline
    up="$(cut -d' ' -f1 "$PROC/uptime" 2>/dev/null | cut -d. -f1)"; up="${up:-0}"
    hz=100
    for d in "$PROC"/[0-9]*; do
        [ -f "$d/stat" ] || continue
        pid="${d##*/}"
        comm="$(sed -n 's/^[0-9]* (\([^)]*\)).*/\1/p' "$d/stat")"
        # stat 字段：utime14 stime15 starttime22 rss24（comm 含空格时近似）
        set -- $(sed 's/^[0-9]* ([^)]*) //' "$d/stat")
        utime="${12:-0}"; stime="${13:-0}"; start="${20:-0}"; rss_pages="${22:-0}"
        case "$utime$stime$start$rss_pages" in *[!0-9-]*) continue;; esac
        ticks=$((utime+stime)); rss_kb=$((rss_pages*4))
        elapsed=$((up - start/hz)); [ "$elapsed" -lt 0 ] && elapsed=0
        cmd="$(tr '\0' ' ' < "$d/cmdline" 2>/dev/null | sed 's/ *$//')"
        [ -n "$cmd" ] || cmd="[$comm]"
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$pid" "$comm" "$ticks" "$rss_kb" "$elapsed" "$cmd"
    done
}
fmt_dur() { s="$1"; if [ "$s" -ge 86400 ]; then echo "$((s/86400))d$((s%86400/3600))h"; elif [ "$s" -ge 3600 ]; then echo "$((s/3600))h$((s%3600/60))m"; elif [ "$s" -ge 60 ]; then echo "$((s/60))m$((s%60))s"; else echo "${s}s"; fi; }
do_list() { # list [搜索词] [cpu|mem|pid|time]
    kw="${1:-}"; sortkey="${2:-cpu}"
    rows="$(proc_rows)"
    total_ticks="$(printf '%s\n' "$rows" | awk -F'\t' '{s+=$3} END{print s+0}')"
    [ "$total_ticks" -gt 0 ] || total_ticks=1
    echo "PID	进程	CPU%	内存MB	运行时长	命令"
    printf '%s\n' "$rows" | awk -F'\t' -v kw="$kw" -v tot="$total_ticks" '
        kw=="" || index(tolower($2" "$6), tolower(kw)) {
            printf "%s\t%s\t%.1f\t%.1f\t%s\t%s\t%s\n", $1,$2,$3*100/tot,$4/1024,$5,$6,$3 }' \
    | case "$sortkey" in
        mem) sort -t"$(printf '\t')" -k4 -rn ;;
        pid) sort -t"$(printf '\t')" -k1 -n ;;
        time) sort -t"$(printf '\t')" -k5 -rn ;;
        *) sort -t"$(printf '\t')" -k7 -rn ;;
      esac | head -60 | while IFS="$(printf '\t')" read -r pid comm cpu mem elapsed cmd _t; do
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$pid" "$comm" "$cpu" "$mem" "$(fmt_dur "$elapsed")" "$cmd"
      done
    echo "--- 开机自启在「统一自启管理」卡（autostart.sh list），进程与自启互链 ---"
}
do_kill() {
    pid="${1:-}"; case "$pid" in ''|*[!0-9]*) echo "PID 要数字" >&2; return 2;; esac
    [ -d "$PROC/$pid" ] || { echo "PID $pid 不存在（可能刚退出）" >&2; return 1; }
    comm="$(sed -n 's/^[0-9]* (\([^)]*\)).*/\1/p' "$PROC/$pid/stat")"
    if reason="$(critical "$pid" "$comm")"; then
        echo "拦下：$reason。要停相关服务去「统一自启管理」逐项停用。" >&2; return 1
    fi
    [ "${2:-}" = "--confirm" ] || { echo "结束进程要二次确认：kill $pid --confirm（进程 $comm）" >&2; return 1; }
    kill "$pid" 2>/dev/null || { echo "结束失败（权限/已退出）" >&2; return 1; }
    sleep 1
    if kill -0 "$pid" 2>/dev/null; then echo "$pid $comm 还在（可能忽略 SIGTERM），不强杀 -9，确认要强杀手动 kill -9 $pid"; return 1; fi
    echo "$pid $comm 已结束"
}
case "${1:-status}" in
    status) echo "tool=$TOOL"; echo "enabled=$(kv_get "$CONF" enabled 0)"; echo "processes=$(ls -d "$PROC"/[0-9]* 2>/dev/null | wc -l)" ;;
    enable) kv_set "$CONF" enabled 1; echo "enabled=1" ;;
    disable) kv_set "$CONF" enabled 0; echo "enabled=0" ;;
    list) is_enabled || { echo "任务管理器默认关，先 enable。" >&2; exit 1; }; do_list "${2:-}" "${3:-cpu}" ;;
    search) is_enabled || { echo "任务管理器默认关，先 enable。" >&2; exit 1; }; do_list "${2:?用法: search <词>}" "${3:-cpu}" ;;
    kill) is_enabled || { echo "任务管理器默认关，先 enable。" >&2; exit 1; }; do_kill "${2:-}" "${3:-}" ;;
    *) echo "用法: task-manager.sh status|enable|disable|list [词] [cpu|mem|pid|time]|search <词>|kill <PID> --confirm" >&2; exit 2 ;;
esac
