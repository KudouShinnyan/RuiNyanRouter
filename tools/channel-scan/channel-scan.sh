#!/bin/sh
# RuiNyanRouter channel-scan：WiFi 信道扫描与优化建议（只建议不自动改）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 channel-scan.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"channel-scan","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="channel-scan"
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

IW_BIN="${IW_BIN:-iw}"
IWINFO_BIN="${IWINFO_BIN:-iwinfo}"
WLAN_IFACE="${WLAN_IFACE:-}"
NET_DIR="${RUINYAN_NET_DIR:-/sys/class/net}"

usage() {
    cat <<'EOF'
用法: channel-scan.sh <命令>
  status            状态
  enable|disable    开关拥堵提醒（默认关）
  scan              扫周边 AP，按信道拥堵打分给建议（不自动改信道）
  tick              cron 用：已 enable 且当前信道太挤才提醒（每天至多一次）
改信道会断开已连设备，所以只建议、主人自己在官方界面改。
EOF
}

probe_ifaces() { # 探测无线接口：显式 WLAN_IFACE > iw(nl80211) > iwinfo(wl/wlan，博通/小米)
    if [ -n "$WLAN_IFACE" ]; then echo "$WLAN_IFACE"; return; fi
    ifs="$("$IW_BIN" dev 2>/dev/null | awk '/Interface/{print $2}')"
    if [ -n "$ifs" ]; then printf '%s\n' "$ifs"; return; fi
    # iwinfo 路线：每频段挑一个接口（优先有真实 ESSID 的，避开 mesh/未知 VAP）
    picked24=""; picked5=""; fallback24=""; fallback5=""
    for path in "$NET_DIR"/*; do
        ifname="$(basename "$path")"
        case "$ifname" in wl*|wlan*|ath*|ra*) ;; *) continue ;; esac
        info="$("$IWINFO_BIN" "$ifname" info 2>/dev/null)" || continue
        ch="$(printf '%s\n' "$info" | sed -n 's/.*Channel: \([0-9]*\).*/\1/p' | head -n 1)"
        [ -n "$ch" ] || continue
        essid="$(printf '%s\n' "$info" | sed -n 's/.*ESSID: //p' | head -n 1)"
        real=1; case "$essid" in ''|unknown|MiMesh*) real=0 ;; esac
        if [ "$ch" -le 14 ]; then
            [ -n "$fallback24" ] || fallback24="$ifname"
            [ "$real" = "1" ] && [ -z "$picked24" ] && picked24="$ifname"
        else
            [ -n "$fallback5" ] || fallback5="$ifname"
            [ "$real" = "1" ] && [ -z "$picked5" ] && picked5="$ifname"
        fi
    done
    [ -n "$picked24" ] || picked24="$fallback24"
    [ -n "$picked5" ] || picked5="$fallback5"
    [ -n "$picked24" ] && echo "$picked24"
    [ -n "$picked5" ] && echo "$picked5"
}

scan_records() { # 输出: channel signal ssid
    if [ -n "${IW_SCAN_FILE:-}" ]; then raw="$(cat "$IW_SCAN_FILE")"
    else
        raw=""
        for ifname in $(probe_ifaces); do
            out="$("$IW_BIN" dev "$ifname" scan 2>/dev/null)"
            [ -n "$out" ] || out="$("$IWINFO_BIN" "$ifname" scan 2>/dev/null)"
            [ -n "$out" ] && raw="${raw}
${out}"
        done
    fi
    [ -n "$raw" ] || return 1
    printf '%s\n' "$raw" | awk '
        /^BSS / { if (ch!="") print ch, sig, ssid; ch=""; sig=-100; ssid="-"; next }
        /freq:/ { f=$2; if (f>=2412 && f<=2484) ch=int((f-2407)/5); else if (f>=5000) ch=int((f-5000)/5); next }
        /signal:/ { sig=int($2); next }
        /SSID:/ { sub(/.*SSID: /,""); ssid=($0==""?"-":$0); next }
        /DS Parameter set: channel/ { ch=$NF; next }
        /Cell .*Address/ { if (ch!="") print ch, sig, ssid; ch=""; sig=-100; ssid="-"; next }
        /ESSID:/ { sub(/.*ESSID: ?/,""); gsub(/"/,""); ssid=($0==""||$0=="unknown"?"-":$0); next }
        /Signal:/ { sig=int($2); next }
        /Channel:/ { ch=$NF; next }
        /Signal level/ { for(i=1;i<=NF;i++) if ($i ~ /dBm/) sig=int($(i-1)); next }
        END { if (ch!="") print ch, sig, ssid }
    '
}

current_channel() {
    if [ -n "${CURRENT_CHANNEL:-}" ]; then printf '%s\n' "$CURRENT_CHANNEL"; return; fi
    first=""
    for ifname in $(probe_ifaces); do
        c="$("$IW_BIN" dev "$ifname" info 2>/dev/null | sed -n 's/.*channel \([0-9]*\).*/\1/p' | head -n 1)"
        [ -n "$c" ] || c="$("$IWINFO_BIN" "$ifname" info 2>/dev/null | sed -n 's/.*Channel: \([0-9]*\).*/\1/p' | head -n 1)"
        [ -n "$c" ] || continue
        [ -n "$first" ] || first="$c"
        if [ "$c" -le 14 ]; then printf '%s\n' "$c"; return; fi
    done
    [ -n "$first" ] && { printf '%s\n' "$first"; return; }
    printf 'unknown\n'
}

do_scan() {
    records="$(scan_records)" || { echo "扫不到：iw/iwinfo 都不可用或没探测到无线接口（WLAN_IFACE 可指定）" >&2; return 1; }
    [ -n "$records" ] || { echo "没扫到周边 AP。" >&2; return 1; }
    echo "周边 AP（信道 信号 SSID）："
    # busybox sort 不认负号（-87 排 -52 前），信号加 200 偏移再排
    printf '%s\n' "$records" | awk '{print $2+200, $0}' | sort -k1 -nr | cut -d' ' -f2- | head -n 20 |
    while read -r ch sig ssid; do printf '  ch%-4s %sdBm %s\n' "$ch" "$sig" "$ssid"; done
    # 打分：权重=max(0,信号+95)；2.4G 相邻信道按重叠 (5-|d|)/5 摊
    scores="$(printf '%s\n' "$records" | awk '
        { ch=$1; w=$2+95; if (w<0) w=0
          if (ch>=1 && ch<=13) { for (d=-4;d<=4;d++) { c=ch+d; if (c>=1&&c<=13) s24[c]+=w*(5-(d<0?-d:d))/5 } }
          else s5[ch]+=w }
        END {
          for (c=1;c<=13;c++) printf "24 %d %d\n", c, s24[c]
          split("36 40 44 48 52 56 60 64 149 153 157 161 165", cand, " ")
          for (i in cand) printf "5 %d %d\n", cand[i], s5[cand[i]]
        }')"
    echo "2.4G 信道拥堵分（越低越空，1/6/11 不重叠优先看）："
    printf '%s\n' "$scores" | awk '$1=="24" {printf "  ch%-3s %s%s\n", $2, $3, ($2==1||$2==6||$2==11)?" *":""}'
    best24="$(printf '%s\n' "$scores" | awk '$1=="24" && ($2==1||$2==6||$2==11) {if(best==""||$3<bs){best=$2;bs=$3}} END{print best, bs}')"
    best5="$(printf '%s\n' "$scores" | awk '$1=="5" {if(best==""||$3<bs){best=$2;bs=$3}} END{print best, bs}')"
    cur="$(current_channel)"
    echo "建议：2.4G 用信道 ${best24% *}（拥堵分 ${best24#* }）；5G 用信道 ${best5% *}（拥堵分 ${best5#* }，DFS 信道 52-64 雷达避让可能跳变）。"
    echo "当前信道：$cur（只建议不自动改，改信道会断开已连设备）"
    state_set last_check "$(now_str)"
    state_set last_result "best24=${best24% *} best5=${best5% *} current=$cur"
    # tick 提醒条件：当前 2.4G 信道拥堵分超阈且建议不同
    if is_enabled && [ "$cur" != "unknown" ]; then
        cur_score="$(printf '%s\n' "$scores" | awk -v c="$cur" '$1=="24" && $2==c {print $3}')"
        threshold="$(cfg_get congestion_threshold 100)"
        today="$(date '+%Y-%m-%d')"
        if [ -n "$cur_score" ] && [ "$cur_score" -gt "$threshold" ] && [ "${best24% *}" != "$cur" ] \
           && [ "$(state_get last_notify_date '')" != "$today" ]; then
            state_set last_notify_date "$today"
            notify "WiFi 信道拥堵：当前信道 $cur 拥堵分 $cur_score，建议改到 ${best24% *}（官方界面里改，会短暂断开设备）。"
        fi
    fi
    return 0
}

case "${1:-status}" in
    status) base_status ;;
    enable|disable) base_cmd "$1" ;;
    scan|check) do_scan ;;
    tick) tick_gate && do_scan >/dev/null ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
