#!/bin/sh
# RuiNyanRouter device-watch：设备在线检测（DHCP 租约 + ARP）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 device-watch.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"device-watch","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="device-watch"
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
    # 统一提醒通道（网页配置页 notify.conf）：优先走 web-ui/notify.sh
    # （全部通道），找不到才走下面内联的三通道兜底
    for _ns in "$(dirname "$0")/../web-ui/notify.sh" /data/ruinyan-router/web-ui/notify.sh; do
        if [ -f "$_ns" ]; then
            sh "$_ns" "设备上下线" "$1" >/dev/null 2>&1 || true
            break
        fi
    done
    [ -f "$(dirname "$0")/../web-ui/notify.sh" ] && _have_ns=1 || _have_ns=0
    [ -f /data/ruinyan-router/web-ui/notify.sh ] && _have_ns=1
    notify_conf="$CONFIG_DIR/notify.conf"
    if [ "$_have_ns" = "0" ] && [ -f "$notify_conf" ] && command -v curl >/dev/null 2>&1; then
        esc2="$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\n' ' ')"
        if [ "$(kv_get "$notify_conf" webhook_enabled 0)" = "1" ]; then
            wurl="$(kv_get "$notify_conf" webhook_url '')"
            [ -n "$wurl" ] && curl -fsS -m 5 -H 'Content-Type: application/json' \
                -d "{\"title\":\"设备上下线\",\"content\":\"$esc2\",\"source\":\"RuiNyanRouter\"}" \
                "$wurl" >/dev/null 2>&1 || true
        fi
        if [ "$(kv_get "$notify_conf" telegram_enabled 0)" = "1" ]; then
            tg_tok="$(kv_get "$notify_conf" telegram_bot_token '')"
            tg_chat="$(kv_get "$notify_conf" telegram_chat_id '')"
            if [ -n "$tg_tok" ] && [ -n "$tg_chat" ]; then
                printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$tg_tok" \
                    | curl -fsS -m 5 -K - --data-urlencode "chat_id=$tg_chat" \
                      --data-urlencode "text=设备上下线
$1" >/dev/null 2>&1 || true
            fi
        fi
        if [ "$(kv_get "$notify_conf" pushplus_enabled 0)" = "1" ]; then
            pp_tok="$(kv_get "$notify_conf" pushplus_token '')"
            [ -n "$pp_tok" ] && curl -fsS -m 5 -H 'Content-Type: application/json' \
                -d "{\"token\":\"$pp_tok\",\"title\":\"设备上下线\",\"content\":\"$esc2\"}" \
                "https://www.pushplus.plus/send" >/dev/null 2>&1 || true
        fi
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
ETHERS_FILE="${ETHERS_FILE:-/etc/ethers}"
UCI_BIN="${UCI_BIN:-uci}"
# 设备名优先级（参考米家设备列表呈现，通用来源自研）：
# 用户别名 config/device-names.conf > UCI 静态租约名 > /etc/ethers > DHCP 主机名
resolve_name() { # resolve_name <mac小写> <租约主机名>
    _n="$(kv_get "$CONFIG_DIR/device-names.conf" "$1" '')"
    [ -n "$_n" ] && { printf '%s' "$_n"; return; }
    if command -v "$UCI_BIN" >/dev/null 2>&1; then
        _n="$("$UCI_BIN" -q show dhcp 2>/dev/null | awk -v mac="$1" '
            function unq(v){ gsub(/^'\''|'\''$/,"",v); return v }
            /\.mac=/ { sec=$0; sub(/\.mac=.*/,"",sec); m[sec]=tolower(unq(substr($0,index($0,"=")+1))) }
            /\.name=/ { sec=$0; sub(/\.name=.*/,"",sec); nm[sec]=unq(substr($0,index($0,"=")+1)) }
            END { for (k in m) if (m[k]==mac && nm[k]!="") { print nm[k]; exit } }')"
        [ -n "$_n" ] && { printf '%s' "$_n"; return; }
    fi
    if [ -f "$ETHERS_FILE" ]; then
        _n="$(awk -v mac="$1" 'tolower($1)==mac && $2!="" {print $2; exit}' "$ETHERS_FILE")"
        [ -n "$_n" ] && { printf '%s' "$_n"; return; }
    fi
    if [ -n "${2:-}" ] && [ "$2" != "*" ]; then printf '%s' "$2"; else printf '-'; fi
}

usage() {
    cat <<'EOF'
用法: device-watch.sh <命令>
  status            状态
  enable|disable    开关上下线通知（默认关）
  list              列已知设备（MAC IP 主机名 在线/离线）
  check             对比上次快照，报新上线/离线（已 enable 才通知）
  known             列已知设备注册表（首次/最近在线，离线历史）
  set new-device-notify on|off  新设备接入单独提醒开关（默认开，
                    但工具本身默认关；首次建注册表不报）
  tick              cron 用：已 enable 才 check
EOF
}

# 输出每行: mac<TAB>ip<TAB>设备名<TAB>online(1/0)（名字可带空格故用 tab）；
# 以 DHCP 租约为主，ARP 判在线，ARP 里有但没租约的也列
snapshot() {
    arp_online=""
    if [ -f "$PROC_NET_ARP" ]; then
        arp_online="$(awk 'NR>1 && $3!="0x0" && $4!="00:00:00:00:00:00" {print tolower($4)}' "$PROC_NET_ARP" | sort -u)"
    fi
    seen=""
    if [ -f "$DHCP_LEASES" ]; then
        while read -r _exp mac ip host _rest; do
            [ -n "${mac:-}" ] || continue
            mac="$(printf '%s' "$mac" | tr 'A-Z' 'a-z')"
            case " $seen " in *" $mac "*) continue ;; esac
            seen="$seen $mac"
            online=0
            printf '%s\n' "$arp_online" | grep -qx "$mac" && online=1
            host="$(resolve_name "$mac" "${host:-}")"
            printf '%s\t%s\t%s\t%s\n' "$mac" "$ip" "$host" "$online"
        done < "$DHCP_LEASES"
    fi
    if [ -f "$PROC_NET_ARP" ]; then
        awk 'NR>1 && $3!="0x0" && $4!="00:00:00:00:00:00" {print tolower($4), $1}' "$PROC_NET_ARP" |
        while read -r mac ip; do
            case " $seen " in *" $mac "*) continue ;; esac
            printf '%s\t%s\t%s\t1\n' "$mac" "$ip" "$(resolve_name "$mac" -)"
        done
    fi
}

REGISTRY="$STATE_DIR/device-watch.registry"
# 已知设备注册表：mac<TAB>ip<TAB>名<TAB>首次epoch<TAB>最近在线epoch（600）。
# update_registry <cur快照>：更新在线设备，打印首次见到的在线 MAC（每行一个）；
# 注册表文件原先不存在=首次建表，打印空（基线不报新设备）。
update_registry() {
    mkdir -p "$STATE_DIR"
    _existed=0; [ -f "$REGISTRY" ] && _existed=1
    _now="$(now_epoch)"
    _tmp="$REGISTRY.tmp.$$"
    awk -F'\t' -v now="$_now" -v existed="$_existed" -v reg="$REGISTRY" '
        BEGIN { while ((getline line < reg) > 0) {
            n=split(line, f, "\t"); if (n>=5) { ip[f[1]]=f[2]; nm[f[1]]=f[3];
                first[f[1]]=f[4]; last[f[1]]=f[5]; order[++cnt]=f[1] } } }
        $4==1 { if (!($1 in first)) { first[$1]=now; order[++cnt]=$1;
                    if (existed) print "NEW\t" $1 > "/dev/stderr" }
                ip[$1]=$2; if ($3!="-" && $3!="") nm[$1]=$3; last[$1]=now }
        END { for (i=1;i<=cnt;i++) { m=order[i];
            printf "%s\t%s\t%s\t%s\t%s\n", m, ip[m], (nm[m]==""?"-":nm[m]), first[m], last[m] } }
    ' > "$_tmp" 2>"$_tmp.new" <<EOF
$1
EOF
    chmod 600 "$_tmp"; mv "$_tmp" "$REGISTRY"; chmod 600 "$REGISTRY"
    sed -n 's/^NEW\t//p' "$_tmp.new" 2>/dev/null; rm -f "$_tmp.new"
}
new_notify_on() { [ "$(cfg_get new_device_notify 1)" != "0" ]; }

do_check() {
    mkdir -p "$STATE_DIR"
    snap_file="$STATE_DIR/device-watch.snapshot"
    cur="$(snapshot | sort)"
    online_macs="$(printf '%s\n' "$cur" | awk -F'\t' '$4==1 {print $1}' | sort -u)"
    state_set last_check "$(now_str)"
    new_macs="$(update_registry "$cur")"
    if [ ! -f "$snap_file" ]; then
        printf '%s\n' "$cur" > "$snap_file"; chmod 600 "$snap_file"
        state_set last_result baseline
        echo "首次快照已建（在线 $(printf '%s' "$online_macs" | grep -c . || true) 台），不通知。"
        return 0
    fi
    prev_online="$(awk -F'\t' '$4==1 {print $1}' "$snap_file" | sort -u)"
    joined=""; left=""
    for m in $online_macs; do
        printf '%s\n' "$prev_online" | grep -qx "$m" || joined="$joined $m"
    done
    for m in $prev_online; do
        printf '%s\n' "$online_macs" | grep -qx "$m" || left="$left $m"
    done
    prev_snap="$(cat "$snap_file" 2>/dev/null)"
    printf '%s\n' "$cur" > "$snap_file"; chmod 600 "$snap_file"
    if [ -n "$new_macs" ]; then
        nmsg=""
        for m in $new_macs; do
            line="$(printf '%s\n' "$cur" | awk -F'\t' -v m="$m" '$1==m {print; exit}')"
            nmsg="${nmsg} $(printf '%s' "$line" | cut -f3)($(printf '%s' "$line" | cut -f2) $m)"
        done
        log_msg "new-device$nmsg"
        echo "新设备接入:$nmsg"
        if is_enabled && new_notify_on; then notify "新设备接入（防蹭网）:$nmsg"; fi
    fi
    if [ -z "$joined$left" ]; then
        state_set last_result no-change
        echo "无变化（在线 $(printf '%s' "$online_macs" | grep -c . || true) 台）。"
        return 0
    fi
    state_set last_result changed
    # 提醒带主机名/IP，不只 MAC（从本次/上次快照查）
    describe() { # describe <mac> <快照文本>
        line="$(printf '%s\n' "$2" | awk -F'\t' -v m="$1" '$1==m {print; exit}')"
        if [ -n "$line" ]; then
            _ip="$(printf '%s' "$line" | cut -f2)"
            _nm="$(printf '%s' "$line" | cut -f3)"
            if [ "$_nm" != "-" ] && [ -n "$_nm" ]; then printf '%s(%s %s)' "$_nm" "$_ip" "$1"
            else printf '%s(%s)' "$_ip" "$1"; fi
        else printf '%s' "$1"; fi
    }
    msg=""
    for m in $joined; do msg="${msg} 新上线:$(describe "$m" "$cur")"; done
    for m in $left; do msg="${msg} 已离线:$(describe "$m" "$prev_snap")"; done
    log_msg "check$msg"
    echo "变化:$msg"
    is_enabled && notify "设备上下线:$msg"
    return 0
}

case "${1:-status}" in
    status) base_status; echo "new_device_notify=$(cfg_get new_device_notify 1)"
        echo "known_devices=$([ -f "$STATE_DIR/device-watch.registry" ] && grep -c . "$STATE_DIR/device-watch.registry" || echo 0)" ;;
    enable|disable) base_cmd "$1" ;;
    list)
        printf '%-18s %-16s %-20s %s\n' MAC IP 主机名 状态
        snapshot | sort | while IFS="$(printf '\t')" read -r mac ip host online; do
            [ "$online" = "1" ] && st=在线 || st=离线
            printf '%-18s %-16s %-20s %s\n' "$mac" "$ip" "$host" "$st"
        done ;;
    known)
        if [ -f "$STATE_DIR/device-watch.registry" ]; then
            printf '%-18s %-16s %-20s %s %s\n' MAC IP 主机名 首次 最近在线
            sort -t "$(printf '\t')" -k5 -nr "$STATE_DIR/device-watch.registry" |
            while IFS="$(printf '\t')" read -r mac ip host first last; do
                printf '%-18s %-16s %-20s %s %s\n' "$mac" "$ip" "$host" \
                    "$(date -d "@$first" '+%m-%d %H:%M' 2>/dev/null || echo "$first")" \
                    "$(date -d "@$last" '+%m-%d %H:%M' 2>/dev/null || echo "$last")"
            done
        else echo "注册表还没建：先 check/tick 跑一轮（首次建表不通知）。"; fi ;;
    set)
        case "${2:-}" in
            new-device-notify)
                case "${3:-}" in
                    on) cfg_set new_device_notify 1; echo "新设备接入提醒已开（工具 enable 后生效）。" ;;
                    off) cfg_set new_device_notify 0; echo "新设备接入提醒已关（上下线提醒不受影响）。" ;;
                    *) echo "用法: set new-device-notify on|off" >&2; exit 2 ;;
                esac ;;
            *) echo "set 只认 new-device-notify" >&2; exit 2 ;;
        esac ;;
    check) do_check ;;
    tick) tick_gate && do_check ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
