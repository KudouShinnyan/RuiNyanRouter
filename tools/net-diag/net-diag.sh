#!/bin/sh
# RuiNyanRouter net-diag：网络诊断（纯手动工具，无启用开关、无常驻、无定时，
# 点按钮/敲命令当场跑）。纯 shell（busybox 兼容）：
#   dns-check    DNS 劫持/泄露：系统 DNS 与公共 DNS 解析同一域名对比、
#                不存在域名是否被劫持返回 IP、出口 DNS 提示
#   dns-speed    多个 DNS 顺序测速选最快（nslookup 计时）
#   multi-egress 多出口：多个 IP 查询接口对比出口 IP，接口可配置
#   dhcp-scan    DHCP 私接扫描：发 DISCOVER 广播 + tcpdump 抓 OFFER
#                （shell 拼包尽力实现，抓不到/没工具明说，不假装扫过）
#   ipv6-info    IPv6 地址与有效期（valid_lft/preferred_lft）
#   wifi-scan    WiFi 热点扫描与信道拥堵简析（iw/iwinfo，思路同 channel-scan）
#   nat|pppoe    NAT 类型 / PPPoE 探测要原始套接字，shell 做不了，
#                转调 Extras 的 net-diag 二进制，没装明说去软件包装
# 子网计算在网页前端纯 JS 算（不发请求），本脚本不重复实现。
# 灵感来源：Yumeyo23/NetInfoCheckerX（作者已允许复刻），见 README 灵感来源表。
set -u
TOOL="net-diag"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
RESOLV_CONF="${RESOLV_CONF:-/etc/resolv.conf}"
NET_DIR="${RUINYAN_NET_DIR:-/sys/class/net}"
NSLOOKUP_BIN="${NSLOOKUP_BIN:-nslookup}"
CURL_BIN="${CURL_BIN:-curl}"
WGET_BIN="${WGET_BIN:-wget}"
TCPDUMP_BIN="${TCPDUMP_BIN:-tcpdump}"
NC_BIN="${NC_BIN:-nc}"
UDHCPC_BIN="${UDHCPC_BIN:-udhcpc}"
IP_BIN="${IP_BIN:-ip}"
IW_BIN="${IW_BIN:-iw}"
IWINFO_BIN="${IWINFO_BIN:-iwinfo}"
PUBLIC_DNS="${NET_DIAG_PUBLIC_DNS:-223.5.5.5 119.29.29.29 8.8.8.8}"
SPEED_DNS_EXTRA="${NET_DIAG_SPEED_DNS:-114.114.114.114 1.1.1.1}"
DEFAULT_EGRESS_URLS="https://api.ipify.org,https://api.ip.sb/ip,https://ifconfig.me/ip,https://ipinfo.io/ip"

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

# busybox timeout 只认 -t 秒，GNU 只认位置参数（同 api.sh 实测口径）
TIMEOUT_MODE=""
with_timeout() { # with_timeout <秒> <命令...>
    _secs="$1"; shift
    if [ -z "$TIMEOUT_MODE" ]; then
        if ! command -v timeout >/dev/null 2>&1; then TIMEOUT_MODE=none
        elif timeout -t 1 true 2>/dev/null; then TIMEOUT_MODE=busybox
        else TIMEOUT_MODE=gnu; fi
    fi
    case "$TIMEOUT_MODE" in
        busybox) timeout -t "$_secs" "$@" ;;
        gnu) timeout "$_secs" "$@" ;;
        *) "$@" ;;
    esac
}
now_ms() {
    _n="$(date +%s%N 2>/dev/null)"
    case "$_n" in
        *[!0-9]*|'') ;;
        *) [ "${#_n}" -ge 13 ] && { printf '%s\n' "${_n%??????}"; return; } ;;
    esac
    # busybox date 没有 %N：/proc/uptime 百分秒兜底（10ms 粒度）
    awk '{printf "%d\n", $1 * 1000}' /proc/uptime 2>/dev/null || date +%s
}
have() { command -v "$1" >/dev/null 2>&1; }
valid_domain() {
    case "$1" in ''|-*|*[!A-Za-z0-9._-]*) return 1 ;; esac
    case "$1" in *.*) return 0 ;; *) return 1 ;; esac
}
valid_ipv4() {
    printf '%s' "$1" | awk -F. 'NF==4 { for (i=1;i<=4;i++) if ($i !~ /^[0-9]+$/ || $i > 255) exit 1; exit 0 } { exit 1 }'
}
is_private_ip() { # 私网/保留地址（判系统 DNS 是不是路由器/光猫转发）
    case "$1" in
        10.*|192.168.*|127.*|169.254.*) return 0 ;;
        172.*) _o2="${1#172.}"; _o2="${_o2%%.*}"
               case "$_o2" in ''|*[!0-9]*) return 1 ;; esac
               [ "$_o2" -ge 16 ] && [ "$_o2" -le 31 ] ;;
        fd*|fe80:*|::1) return 0 ;;
        *) return 1 ;;
    esac
}
system_dns() { # /etc/resolv.conf 里的 nameserver，一行一个
    [ -f "$RESOLV_CONF" ] || return 0
    awk '/^nameserver[ \t]/ { print $2 }' "$RESOLV_CONF" 2>/dev/null
}
egress_urls() { # 配置优先（逗号分隔），环境变量次之，最后默认
    _u="$(cfg_get egress_urls '')"
    [ -n "$_u" ] || _u="${NET_DIAG_EGRESS_URLS:-$DEFAULT_EGRESS_URLS}"
    printf '%s\n' "$_u"
}
netdiag_bin() { # Extras net-diag 二进制已装路径，找不到为空
    if [ -n "${NET_DIAG_BIN:-}" ] && [ -x "$NET_DIAG_BIN" ]; then
        printf '%s\n' "$NET_DIAG_BIN"; return
    fi
    _dir="$(kv_get "$CONFIG_DIR/extras.conf" dir_net-diag '')"
    for _cand in \
        ${_dir:+"$_dir/net-diag"} \
        "${EXTRAS_DIR:-/data/extras}/net-diag/net-diag" \
        "/data/extras/net-diag/net-diag" "/data/extras/net-diag" \
        "/tmp/extras/net-diag/net-diag" "/tmp/extras/net-diag"; do
        [ -f "$_cand" ] && [ -x "$_cand" ] && { printf '%s\n' "$_cand"; return; }
    done
}

usage() {
    cat <<'EOF'
用法: net-diag.sh <命令> [参数]
  status                  状态（系统 DNS、出口接口、net-diag 二进制在不在）
  dns-check [域名]        DNS 劫持/泄露检查：系统 DNS 与公共 DNS
                          (223.5.5.5/119.29.29.29/8.8.8.8) 解析同一域名对比，
                          不存在域名被返回 IP 即疑似劫持（默认查 www.baidu.com）
  dns-speed [域名] [DNS...]
                          多个 DNS 顺序测速选最快（默认系统 DNS+公共 DNS+114+1.1.1.1）
  multi-egress [URL...]   多出口对比：多个 IP 查询接口看出口 IP 是否一致
                          （接口可配置：set egress-urls <URL,URL,...>）
  set egress-urls <URL,URL,...>
                          保存出口查询接口（逗号分隔；不带参数恢复默认）
  dhcp-scan [秒] [接口]   DHCP 私接扫描：发 DISCOVER 广播听 OFFER，
                          需 tcpdump 抓包（软件包装）；没工具明说
  ipv6-info               IPv6 地址/作用域/有效期（valid_lft/preferred_lft）
  wifi-scan               WiFi 热点扫描：SSID/BSSID/信道/信号/加密+信道拥堵简析
  nat                     NAT 类型探测（转调 Extras net-diag 二进制）
  pppoe                   PPPoE 探测（转调 Extras net-diag 二进制）
纯手动工具：无启用开关、无常驻、无定时，敲命令当场跑。
子网计算在网页卡片里纯前端算，不发请求。
EOF
}

do_status() {
    echo "tool=$TOOL"
    echo "kind=manual"
    _dns="$(system_dns | tr '\n' ' ')"
    echo "system_dns=${_dns% }"
    echo "egress_urls=$(egress_urls)"
    _bin="$(netdiag_bin)"
    echo "netdiag_bin=${_bin:-none}"
    for _c in "$NSLOOKUP_BIN" "$CURL_BIN" "$WGET_BIN" "$TCPDUMP_BIN" "$IP_BIN" "$IW_BIN" "$IWINFO_BIN"; do
        if have "$_c"; then echo "have_$_c=1"; else echo "have_$_c=0"; fi
    done
}

# resolve_ips <域名> [DNS服务器]：打印解析到的 IP（一行一个），查不到为空
resolve_ips() {
    if [ -n "${2:-}" ]; then
        _out="$(with_timeout 4 "$NSLOOKUP_BIN" "$1" "$2" 2>/dev/null)"
    else
        _out="$(with_timeout 4 "$NSLOOKUP_BIN" "$1" 2>/dev/null)"
    fi
    # 只认 Name: 之后的 Address 行（前面的 Address 是 DNS 服务器自己）
    printf '%s\n' "$_out" | awk '
        /^Name:/ { seen=1; next }
        seen && /Address/ {
            line=$0; sub(/^[^:]*:[ \t]*/, "", line); sub(/#.*/, "", line)
            gsub(/[ \t]/, "", line)
            if (line ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ || line ~ /:/) print line
        }' | sort -u
}

do_dns_check() {
    _domain="${1:-www.baidu.com}"
    valid_domain "$_domain" || { echo "域名格式不对：$_domain" >&2; return 2; }
    have "$NSLOOKUP_BIN" || { echo "没有 nslookup，DNS 检查跑不了（固件一般自带 busybox nslookup）。" >&2; return 1; }
    _sys_dns="$(system_dns)"
    echo "== DNS 检查：$_domain =="
    if [ -n "$_sys_dns" ]; then
        echo "系统 DNS（$RESOLV_CONF）：$(printf '%s' "$_sys_dns" | tr '\n' ' ')"
        for _s in $_sys_dns; do
            if is_private_ip "$_s"; then
                echo "  $_s 是私网地址：查询先经路由器/光猫转发，真正出口 DNS 是它上游配的那个，本机看不到。"
            fi
        done
    else
        echo "系统 DNS：$RESOLV_CONF 里没有 nameserver，系统解析多半直接失败。"
    fi
    _sys_ips="$(resolve_ips "$_domain")"
    echo "系统 DNS 解析：${_sys_ips:-（无结果/超时）}" | tr '\n' ' '; echo
    _pub_all=""
    for _s in $PUBLIC_DNS; do
        _ips="$(resolve_ips "$_domain" "$_s")"
        echo "公共 DNS $_s 解析：${_ips:-（无结果/超时）}" | tr '\n' ' '; echo
        _pub_all="$_pub_all $_ips"
    done
    # 对比：系统结果与公共结果有交集算一致；完全没交集疑似劫持/污染，
    # 但 CDN 就近调度本来就会给不同 IP，所以只报疑似不下死结论。
    if [ -z "$_sys_ips" ]; then
        echo "结论：系统 DNS 没解析出来，公共 DNS 有结果就是系统 DNS 坏了/被拦；都无结果先查网络通不通。"
    elif [ -z "$(printf '%s' "$_pub_all" | tr -d ' ')" ]; then
        echo "结论：公共 DNS 全无结果（53 端口可能被拦或网络不通），没法对比，不下结论。"
    else
        _hit=0
        for _ip in $_sys_ips; do
            case " $_pub_all " in *" $_ip "*) _hit=1 ;; esac
        done
        if [ "$_hit" = "1" ]; then
            echo "结论：系统 DNS 与公共 DNS 结果有交集，没看出劫持。"
        else
            echo "结论：疑似劫持/污染——系统 DNS 给的 IP 公共 DNS 一个都没给。"
            echo "      但 CDN 就近调度也会给不同 IP，换个非 CDN 域名再测一次更准。"
        fi
    fi
    # 不存在域名：.invalid 是保留顶级域，正常应 NXDOMAIN 无 IP；
    # 返回 IP 说明有人把不存在域名改成了纠错页/广告页（典型劫持）。
    _ghost="ruinyan-check-$$-$(date +%s).invalid"
    _ghost_sys="$(resolve_ips "$_ghost")"
    _ghost_pub="$(resolve_ips "$_ghost" "${PUBLIC_DNS%% *}")"
    echo "不存在域名 $_ghost："
    echo "  系统 DNS：${_ghost_sys:-（无 IP，正常 NXDOMAIN）}" | tr '\n' ' '; echo
    echo "  公共 DNS ${PUBLIC_DNS%% *}：${_ghost_pub:-（无 IP，正常）}" | tr '\n' ' '; echo
    if [ -n "$_ghost_sys" ]; then
        echo "结论：不存在域名被系统 DNS 返回了 IP——没开代理就是劫持（常见于运营商纠错页），换公共 DNS 或加密 DNS 可绕；开了代理 fake-ip 也会这样，那是代理在接管解析，不算劫持。"
    else
        echo "结论：不存在域名没被劫持。"
    fi
    echo "出口 DNS 提示：上面是本机直接查询的结果；若开了代理的远程解析/fake-ip，"
    echo "实际出口 DNS 在代理上游，本工具看不到——那时 DNS 泄露与否要看代理配置。"
}

do_dns_speed() {
    _domain="${1:-www.baidu.com}"
    [ $# -gt 0 ] && shift
    valid_domain "$_domain" || { echo "域名格式不对：$_domain" >&2; return 2; }
    have "$NSLOOKUP_BIN" || { echo "没有 nslookup，DNS 测速跑不了。" >&2; return 1; }
    if [ $# -gt 0 ]; then _servers="$*"
    else
        _servers="$(system_dns | tr '\n' ' ') $PUBLIC_DNS $SPEED_DNS_EXTRA"
    fi
    # 去重保序
    _uniq=""; for _s in $_servers; do
        case " $_uniq " in *" $_s "*) ;; *) _uniq="$_uniq $_s" ;; esac
    done
    echo "== DNS 测速：$_domain（顺序测，每个最多等 4 秒）=="
    _results=""
    for _s in $_uniq; do
        _t0="$(now_ms)"
        _ips="$(resolve_ips "$_domain" "$_s")"
        _t1="$(now_ms)"
        _ms=$((_t1 - _t0)); [ "$_ms" -lt 0 ] && _ms=0
        if [ -n "$_ips" ]; then
            _first="$(printf '%s\n' "$_ips" | head -n 1)"
            _results="$_results
$_ms $_s $_first"
            echo "  $_s  ${_ms}ms  -> $_first"
        else
            echo "  $_s  无结果/超时（${_ms}ms）"
        fi
    done
    _best="$(printf '%s\n' "$_results" | awk 'NF' | sort -n | head -n 1)"
    if [ -n "$(printf '%s' "$_best" | tr -d ' ')" ]; then
        set -- $_best
        echo "最快：$2（${1}ms）。只测一轮，差距小的时候多测两轮再定。"
    else
        echo "全部无结果：53 端口可能被拦或网络不通。" >&2
        return 1
    fi
}

fetch_ip() { # fetch_ip <URL>：打印接口返回的第一个 IP，失败为空
    _body=""
    if have "$CURL_BIN"; then
        _body="$("$CURL_BIN" -fsS -m 8 -A "RuiNyanRouter net-diag" "$1" 2>/dev/null)"
    fi
    if [ -z "$_body" ] && have "$WGET_BIN"; then
        _body="$(with_timeout 10 "$WGET_BIN" -q -T 8 -O - "$1" 2>/dev/null)"
    fi
    printf '%s' "$_body" | grep -Eo '([0-9]{1,3}\.){3}[0-9]{1,3}|[0-9a-fA-F]{0,4}(:[0-9a-fA-F]{0,4}){2,}' | head -n 1
}

do_multi_egress() {
    if [ $# -gt 0 ]; then _urls="$(printf '%s' "$*" | tr ' ,' '\n\n')"
    else _urls="$(egress_urls | tr ',' '\n')"; fi
    if ! have "$CURL_BIN" && ! have "$WGET_BIN"; then
        echo "没有 curl 也没有 wget，多出口检查跑不了。" >&2; return 1
    fi
    echo "== 多出口对比（每个接口最多等 8 秒）=="
    _seen=""; _ok=0; _fail=0
    for _u in $_urls; do
        [ -n "$_u" ] || continue
        case "$_u" in
            http://*|https://*) ;;
            *) echo "  跳过不认的接口（只认 http/https）：$_u"; continue ;;
        esac
        _ip="$(fetch_ip "$_u")"
        if [ -n "$_ip" ]; then
            echo "  $_u -> $_ip"
            _ok=$((_ok + 1))
            case " $_seen " in *" $_ip "*) ;; *) _seen="$_seen $_ip" ;; esac
        else
            echo "  $_u -> 失败（连不上/超时/返回里没有 IP）"
            _fail=$((_fail + 1))
        fi
    done
    if [ "$_ok" = "0" ]; then
        echo "结论：全部接口失败，网络可能不通或接口被拦，不下结论。" >&2
        return 1
    fi
    _n=0; for _ip in $_seen; do _n=$((_n + 1)); done
    if [ "$_n" = "1" ]; then
        echo "结论：$_ok 个接口看到的出口一致：$_seen（失败 $_fail 个）。"
    else
        echo "结论：看到 $_n 个不同出口：$_seen"
        echo "      可能是分流代理、双栈（IPv4/IPv6 各一个）或多线负载，按预期对一下。"
    fi
}

do_set() { # set egress-urls <URL,URL,...>
    case "${1:-}" in
        egress-urls)
            shift
            _val="$(printf '%s' "$*" | tr ' ' ',')"
            if [ -z "$_val" ]; then
                kv_set "$CONF" egress_urls ""
                echo "出口接口已恢复默认：$DEFAULT_EGRESS_URLS"
                return 0
            fi
            for _u in $(printf '%s' "$_val" | tr ',' ' '); do
                case "$_u" in
                    http://*|https://*) ;;
                    *) echo "不认的接口（只认 http/https）：$_u，没保存。" >&2; return 2 ;;
                esac
            done
            kv_set "$CONF" egress_urls "$_val"
            echo "出口接口已保存：$_val" ;;
        *) echo "set 只认 egress-urls。" >&2; return 2 ;;
    esac
}

# --- DHCP 私接扫描 ---
# shell 拼 BOOTP/DHCP DISCOVER 包（printf 八进制）+ nc 发广播 + tcpdump 抓
# OFFER，尽力实现：nc 不支持广播时退 udhcpc 发包；没 tcpdump 就明说装
# tcpdump（软件包）或 Extras net-diag 二进制，不假装扫过。
dhcp_packet() { # dhcp_packet <MAC>：DISCOVER 包写 stdout（二进制）
    _mac="$(printf '%s' "$1" | tr 'A-F' 'a-f')"
    _esc='\001\001\006\000'                       # op=BOOTREQUEST htype=以太 hlen=6 hops=0
    _xid=$$; _esc="$_esc$(printf '\\%03o\\%03o\\%03o\\%03o' \
        $((_xid / 16777216 % 256)) $((_xid / 65536 % 256)) \
        $((_xid / 256 % 256)) $((_xid % 256)))"   # xid
    _esc="$_esc\\000\\000\\200\\000"               # secs=0 flags=广播(0x8000)
    _i=0; while [ $_i -lt 16 ]; do _esc="$_esc\\000"; _i=$((_i + 1)); done # ci/yi/si/giaddr
    _old_ifs="$IFS"; IFS=:
    for _b in $_mac; do
        _esc="$_esc$(printf '\\%03o' "0x$_b" 2>/dev/null || printf '\\000')"
    done
    IFS="$_old_ifs"
    _i=0; while [ $_i -lt 202 ]; do _esc="$_esc\\000"; _i=$((_i + 1)); done # chaddr 余10+sname64+file128
    _esc="$_esc\\143\\202\\123\\143"               # magic cookie 99.130.83.99
    _esc="$_esc\\065\\001\\001"                    # option53=DISCOVER
    _esc="$_esc\\067\\004\\001\\003\\006\\017"      # option55 请求 1/3/6/15
    _esc="$_esc\\377"                              # option255 结束
    printf "$_esc"
}
dhcp_pick_iface() {
    if [ -n "${DHCP_IFACE:-}" ]; then printf '%s\n' "$DHCP_IFACE"; return; fi
    [ -d "$NET_DIR/br-lan" ] && { echo br-lan; return; }
    for _p in "$NET_DIR"/br-* "$NET_DIR"/eth0 "$NET_DIR"/*; do
        [ -d "$_p" ] || continue
        _n="$(basename "$_p")"
        [ "$_n" = "lo" ] && continue
        printf '%s\n' "$_n"; return
    done
}
# parse_dhcp_offers <抓包文本文件>：输出 "服务器IP 分配IP" 一行一个（去重）
parse_dhcp_offers() {
    awk '
        /^IP / { src=$2; sub(/\.[a-z]+$/, "", src); sub(/\.bootps$/, "", src);
                 your=""; server=""; next }
        /Your-IP/ { your=$2; next }
        /Server-ID Option 54/ { server=$NF; next }
        /DHCP-Message Option 53.*Offer/ {
            s = (server != "" ? server : src)
            if (s != "") print s, (your == "" ? "-" : your)
            next }
        /DHCP Offer|DHCPOFFER/ {
            # 精简格式兜底：行里第一个 IPv4 当服务器
            if (match($0, /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/))
                print substr($0, RSTART, RLENGTH), "-"
            next }
    ' "$1" 2>/dev/null | sort -u
}
do_dhcp_scan() {
    _secs="${1:-5}"; _iface="${2:-}"
    case "$_secs" in ''|*[!0-9]*) echo "秒数要填数字：$_secs" >&2; return 2 ;; esac
    [ "$_secs" -lt 2 ] && _secs=2
    [ "$_secs" -gt 30 ] && _secs=30
    # 有 Extras 二进制就用它（原始套接字收发，比 shell 拼包可靠）
    _bin="$(netdiag_bin)"
    if [ -n "$_bin" ]; then
        echo "用 Extras net-diag 二进制扫（$_bin dhcp-scan）。"
        with_timeout 60 "$_bin" dhcp-scan "$_secs" $_iface
        return $?
    fi
    if [ -n "${DHCP_CAPTURE_FILE:-}" ]; then
        _cap="$DHCP_CAPTURE_FILE"  # 测试钩子：直接解析现成抓包文本
    else
        if ! have "$TCPDUMP_BIN"; then
            echo "没装 tcpdump，shell 版抓不到 DHCP OFFER（拼包能发、收不到回复等于没扫）。" >&2
            echo "去软件包装 tcpdump，或装 Extras 的 net-diag 二进制再扫。" >&2
            return 1
        fi
        [ -n "$_iface" ] || _iface="$(dhcp_pick_iface)"
        [ -n "$_iface" ] || { echo "找不到局域网接口，dhcp-scan <秒> <接口> 手动指定。" >&2; return 1; }
        _mac="$(cat "$NET_DIR/$_iface/address" 2>/dev/null)"
        _cap="$(mktemp /tmp/net-diag-dhcp.XXXXXX 2>/dev/null || echo /tmp/net-diag-dhcp.$$)"
        echo "== DHCP 私接扫描：接口 $_iface，听 ${_secs} 秒 =="
        with_timeout $((_secs + 4)) "$TCPDUMP_BIN" -i "$_iface" -n -l -v \
            'udp port 67 or udp port 68' > "$_cap" 2>&1 &
        _tcp_pid=$!
        sleep 1
        _sent=0
        if have "$NC_BIN" && [ -n "$_mac" ]; then
            if dhcp_packet "$_mac" | with_timeout 2 "$NC_BIN" -u -b -w 1 255.255.255.255 67 >/dev/null 2>&1 \
               || dhcp_packet "$_mac" | with_timeout 2 "$NC_BIN" -u -w 1 255.255.255.255 67 >/dev/null 2>&1; then
                _sent=1; echo "已发 DHCP DISCOVER 广播（shell 拼包 + nc）。"
            fi
        fi
        if [ "$_sent" = "0" ] && have "$UDHCPC_BIN"; then
            # -s /bin/true：拿到租约也不改本机 IP（改 IP 是脚本干的活）
            with_timeout 6 "$UDHCPC_BIN" -i "$_iface" -n -q -f -t 2 -T 2 \
                -s /bin/true >/dev/null 2>&1 || true
            _sent=1; echo "已发 DHCP DISCOVER 广播（udhcpc，不改本机 IP）。"
        fi
        [ "$_sent" = "0" ] && echo "发不出 DISCOVER（nc/udhcpc 都不可用），只被动听现成广播，可能漏检。"
        sleep "$_secs"
        kill "$_tcp_pid" 2>/dev/null
        wait "$_tcp_pid" 2>/dev/null
    fi
    _offers="$(parse_dhcp_offers "$_cap")"
    [ -z "${DHCP_CAPTURE_FILE:-}" ] && rm -f "$_cap"
    if [ -z "$_offers" ]; then
        echo "没抓到 DHCP OFFER：可能接口不对、服务器不回广播、或被防火墙挡。"
        echo "这不等于没有私接——换接口再扫，或装 Extras net-diag 二进制扫。"
        return 0
    fi
    echo "抓到的 DHCP 服务器（服务器IP -> 分配的IP）："
    printf '%s\n' "$_offers" | while read -r _srv _your; do
        echo "  $_srv -> $_your"
    done
    _n="$(printf '%s\n' "$_offers" | awk '{print $1}' | sort -u | wc -l)"
    _n="$(printf '%s' "$_n" | tr -d ' ')"
    if [ "$_n" -gt 1 ]; then
        echo "结论：看到 $_n 个 DHCP 服务器，疑似有私接路由在发地址（也可能是主备/中继，核对 IP 是不是自家的）。"
    else
        echo "结论：只看到 1 个 DHCP 服务器，没看出私接。"
    fi
}

# --- IPv6 ---
do_ipv6_info() {
    echo "== IPv6 地址与有效期 =="
    if have "$IP_BIN"; then
        _out="$("$IP_BIN" -6 addr show 2>/dev/null)"
        if [ -n "$_out" ]; then
            printf '%s\n' "$_out" | awk '
                function kind(a) {
                    if (a ~ /^::1\//) return "回环"
                    if (a ~ /^fe80:/) return "链路本地"
                    if (a ~ /^f[cd]/) return "ULA 私网"
                    if (a ~ /^ff/) return "组播"
                    return "全球单播"
                }
                /^[0-9]+:/ { iface=$2; sub(/:$/, "", iface); next }
                /inet6 / {
                    addr=$2; scope="?"
                    for (i=1;i<=NF;i++) if ($i=="scope") scope=$(i+1)
                    dep = ($0 ~ /deprecated/) ? " 已弃用(deprecated)" : ""
                    tmp = ($0 ~ /temporary/) ? " 临时地址" : ""
                    printf "  %s  %s  %s scope=%s%s%s\n", iface, addr, kind(addr), scope, dep, tmp
                    pending=1; next }
                /valid_lft/ && pending {
                    v="?"; p="?"
                    for (i=1;i<=NF;i++) {
                        if ($i=="valid_lft") v=$(i+1)
                        if ($i=="preferred_lft") p=$(i+1)
                    }
                    printf "      有效期 valid_lft=%s  首选期 preferred_lft=%s%s\n", v, p, \
                        (p=="0sec" ? "（首选期已过，新连接不再用这个地址）" : "")
                    pending=0; next }
            '
            _route="$("$IP_BIN" -6 route show default 2>/dev/null | head -n 3)"
            if [ -n "$_route" ]; then
                echo "IPv6 默认路由："
                printf '%s\n' "$_route" | sed 's/^/  /'
            else
                echo "IPv6 默认路由：没有（只有局域网 IPv6，出不了公网）。"
            fi
            echo "说明：valid_lft 是地址还能用多久，preferred_lft 过了新连接就换新地址；forever=不过期。"
            return 0
        fi
    fi
    if [ -r /proc/net/if_inet6 ]; then
        echo "没有 ip 命令，读 /proc/net/if_inet6（这个文件没有有效期信息）："
        awk '{ a=$1; printf "  %s  %s:%s:%s:%s:%s:%s:%s:%s/%d\n", $6, \
            substr(a,1,4), substr(a,5,4), substr(a,9,4), substr(a,13,4), \
            substr(a,17,4), substr(a,21,4), substr(a,25,4), substr(a,29,4), \
            strtonum("0x" $3) }' /proc/net/if_inet6 2>/dev/null \
        || awk '{ print "  " $6 "  " $1 }' /proc/net/if_inet6
        return 0
    fi
    echo "没有 ip 命令也读不到 /proc/net/if_inet6，这台机器可能没开 IPv6。" >&2
    return 1
}

# --- WiFi 扫描（探测思路同 channel-scan：iw 优先，iwinfo 兜底）---
probe_wlan_ifaces() {
    if [ -n "${WLAN_IFACE:-}" ]; then echo "$WLAN_IFACE"; return; fi
    _ifs="$("$IW_BIN" dev 2>/dev/null | awk '/Interface/{print $2}')"
    if [ -n "$_ifs" ]; then printf '%s\n' "$_ifs"; return; fi
    _picked24=""; _picked5=""; _fb24=""; _fb5=""
    for _path in "$NET_DIR"/*; do
        _ifname="$(basename "$_path")"
        case "$_ifname" in wl*|wlan*|ath*|ra*) ;; *) continue ;; esac
        _info="$("$IWINFO_BIN" "$_ifname" info 2>/dev/null)" || continue
        _ch="$(printf '%s\n' "$_info" | sed -n 's/.*Channel: \([0-9]*\).*/\1/p' | head -n 1)"
        [ -n "$_ch" ] || continue
        _essid="$(printf '%s\n' "$_info" | sed -n 's/.*ESSID: //p' | head -n 1)"
        _real=1; case "$_essid" in ''|unknown|MiMesh*) _real=0 ;; esac
        if [ "$_ch" -le 14 ]; then
            [ -n "$_fb24" ] || _fb24="$_ifname"
            [ "$_real" = "1" ] && [ -z "$_picked24" ] && _picked24="$_ifname"
        else
            [ -n "$_fb5" ] || _fb5="$_ifname"
            [ "$_real" = "1" ] && [ -z "$_picked5" ] && _picked5="$_ifname"
        fi
    done
    [ -n "$_picked24" ] || _picked24="$_fb24"
    [ -n "$_picked5" ] || _picked5="$_fb5"
    [ -n "$_picked24" ] && echo "$_picked24"
    [ -n "$_picked5" ] && echo "$_picked5"
}
# wifi_records：输出 bssid|信道|信号|加密|SSID（SSID 可含空格，放最后）
wifi_records() {
    if [ -n "${IW_SCAN_FILE:-}" ]; then _raw_iw="$(cat "$IW_SCAN_FILE")"; _raw_iwinfo=""
    elif [ -n "${IWINFO_SCAN_FILE:-}" ]; then _raw_iw=""; _raw_iwinfo="$(cat "$IWINFO_SCAN_FILE")"
    else
        _raw_iw=""; _raw_iwinfo=""
        for _ifname in $(probe_wlan_ifaces); do
            _out="$("$IW_BIN" dev "$_ifname" scan 2>/dev/null)"
            if [ -n "$_out" ]; then _raw_iw="$_raw_iw
$_out"
            else
                _out="$("$IWINFO_BIN" "$_ifname" scan 2>/dev/null)"
                [ -n "$_out" ] && _raw_iwinfo="$_raw_iwinfo
$_out"
            fi
        done
    fi
    [ -n "$_raw_iw$_raw_iwinfo" ] || return 1
    if [ -n "$_raw_iw" ]; then
        printf '%s\n' "$_raw_iw" | awk '
            function flush() {
                if (bssid == "") return
                enc = "开放"
                if (wpa3 && wpa2) enc = "WPA2/WPA3"
                else if (wpa3) enc = "WPA3"
                else if (wpa2) enc = "WPA2"
                else if (wpa1) enc = "WPA"
                else if (privacy) enc = "WEP/未知加密"
                printf "%s|%s|%d|%s|%s\n", bssid, (ch==""?"?":ch), sig, enc, ssid
            }
            /^BSS / { flush(); bssid=$2; sub(/\(.*/, "", bssid)
                      ch=""; sig=-100; ssid="(隐藏)"; privacy=0; wpa1=0; wpa2=0; wpa3=0; next }
            /freq:/ { f=$2; if (f>=2412 && f<=2484) ch=int((f-2407)/5)
                      else if (f>=5000) ch=int((f-5000)/5); next }
            /signal:/ { sig=int($2); next }
            /SSID:/ { sub(/.*SSID: /, ""); if ($0 != "") ssid=$0; next }
            /DS Parameter set: channel/ { ch=$NF; next }
            /capability:.*Privacy/ { privacy=1; next }
            /RSN:/ { wpa2=1; next }
            /WPA:/ { wpa1=1; next }
            /Authentication suites:.*SAE/ { wpa3=1; next }
            END { flush() }
        '
    fi
    if [ -n "$_raw_iwinfo" ]; then
        printf '%s\n' "$_raw_iwinfo" | awk '
            function flush() {
                if (bssid == "") return
                printf "%s|%s|%d|%s|%s\n", bssid, (ch==""?"?":ch), sig, enc, ssid
            }
            /Cell .*Address:/ { flush(); bssid=$NF; ch=""; sig=-100; ssid="(隐藏)"; enc="未知"; next }
            /ESSID:/ { sub(/.*ESSID: ?/, ""); gsub(/"/, "")
                       if ($0 != "" && $0 != "unknown") ssid=$0; next }
            /Channel:/ { ch=$NF; next }
            /Signal:/ { sig=int($2); next }
            /Encryption:/ { sub(/.*Encryption: /, ""); enc=($0==""?"未知":$0); next }
            END { flush() }
        '
    fi
}
do_wifi_scan() {
    _records="$(wifi_records)" || {
        echo "扫不到：iw/iwinfo 都不可用或没探测到无线接口（WLAN_IFACE 可指定）。" >&2
        return 1; }
    [ -n "$_records" ] || { echo "没扫到周边热点。" >&2; return 1; }
    echo "== WiFi 热点扫描（按信号强弱）=="
    printf '  %-17s %-4s %-7s %-12s %s\n' "BSSID" "信道" "信号" "加密" "SSID"
    # busybox sort 不认负号，信号加 200 偏移再排
    printf '%s\n' "$_records" | awk -F'|' '{print $3+200 "|" $0}' | sort -t'|' -k1 -nr \
        | cut -d'|' -f2- | head -n 30 | while IFS='|' read -r _bssid _ch _sig _enc _ssid; do
            printf '  %-17s %-4s %-7s %-12s %s\n' "$_bssid" "$_ch" "${_sig}dBm" "$_enc" "$_ssid"
        done
    # 信道拥堵简析：权重=max(0,信号+95)，2.4G 相邻信道按重叠摊
    _scores="$(printf '%s\n' "$_records" | awk -F'|' '
        { ch=$2; w=$3+95; if (w<0) w=0
          if (ch>=1 && ch<=13) { cnt24[ch]++
              for (d=-4;d<=4;d++) { c=ch+d; if (c>=1&&c<=13) s24[c]+=w*(5-(d<0?-d:d))/5 } }
          else if (ch>13) { cnt5[ch]++; s5[ch]+=w } }
        END {
          for (c=1;c<=13;c++) printf "24 %d %d %d\n", c, s24[c], cnt24[c]
          for (c in s5) printf "5 %d %d %d\n", c, s5[c], cnt5[c]
        }')"
    echo "2.4G 信道拥堵（分越低越空，1/6/11 不重叠优先看）："
    printf '%s\n' "$_scores" | awk '$1=="24" && ($2==1||$2==6||$2==11) {
        printf "  ch%-3s 拥堵分 %-5s 本信道热点 %s 个\n", $2, $3, $4 }'
    _best24="$(printf '%s\n' "$_scores" | awk '$1=="24" && ($2==1||$2==6||$2==11) {
        if (best=="" || $3<bs) { best=$2; bs=$3 } } END { print best, bs }')"
    _crowd5="$(printf '%s\n' "$_scores" | awk '$1=="5"' | sort -k3 -nr | head -n 3)"
    if [ -n "$_crowd5" ]; then
        echo "5G 最挤的信道：$(printf '%s\n' "$_crowd5" | awk '{printf "ch%s(分%s,%s个) ", $2, $3, $4}')"
    fi
    echo "建议：2.4G 用信道 ${_best24% *}（拥堵分 ${_best24#* }）；只建议不自动改，改信道会断开已连设备。"
}

# --- NAT / PPPoE：转调 Extras 二进制 ---
do_binary() { # do_binary <nat|pppoe> [参数...]
    _cmd="$1"; shift
    _bin="$(netdiag_bin)"
    if [ -z "$_bin" ]; then
        echo "$_cmd 探测要原始套接字（STUN/PPPoE discovery），shell 版做不了。" >&2
        echo "去软件包装 Extras 的 net-diag 二进制（闪存/RAM 都行），装好回来点这个按钮。" >&2
        echo "找过：/data/extras/net-diag、/tmp/extras/net-diag，都没有。" >&2
        return 1
    fi
    with_timeout 90 "$_bin" "$_cmd" "$@"
}

case "${1:-status}" in
    status) do_status ;;
    dns-check) shift; do_dns_check "$@" ;;
    dns-speed) shift; do_dns_speed "$@" ;;
    multi-egress) shift; do_multi_egress "$@" ;;
    set) shift; do_set "$@" ;;
    dhcp-scan) shift; do_dhcp_scan "$@" ;;
    ipv6-info) do_ipv6_info ;;
    wifi-scan) do_wifi_scan ;;
    nat|pppoe) _c="$1"; shift; do_binary "$_c" "$@" ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1（纯手动工具，没有 enable/disable 开关）" >&2; usage >&2; exit 2 ;;
esac
