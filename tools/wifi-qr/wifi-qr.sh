#!/bin/sh
# RuiNyanRouter wifi-qr：WiFi 二维码分享页（纯 shell+awk 生成 QR）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 wifi-qr.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"wifi-qr","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="wifi-qr"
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

# QR 编码在 awk 里实现（字节模式、纠错 M 优先装不下退 L、版本 1-6、
# 固定掩码 2），不依赖 qrencode/联网 JS，密码不出路由器。
UCI_BIN="${UCI_BIN:-uci}"

usage() {
    cat <<'EOF'
用法: wifi-qr.sh <命令> [--band 2.4|5] [--ssid <名>] [--password <密码>]
                [--security WPA|WEP|nopass] [--hidden]
  payload           只打印 WIFI: 载荷文本
  matrix            打印 0/1 矩阵（调试/校验用）
  text              终端里画二维码（半块字符）
  svg [文件]        输出 SVG（无文件打到 stdout）
  html [文件]       生成分享页（默认 state/wifi-qr.html，600）
  bands             列双频 SSID（2.4G/5G 各一行）
  status            状态
不给 --ssid/--password 时读 WIFI_SSID/WIFI_PASSWORD 环境变量
（5G 读 WIFI_SSID_5G/WIFI_PASSWORD_5G），再不行读 uci wireless：
按 wifi-device 的 band 认 2.4G/5G 对应 iface（跳过访客/mesh/关掉的）。
html 分享页双频都在，页面上可切换；svg/text 默认 2.4G，--band 5 给 5G。
分享页含密码，只给客人看别公开挂。
载荷超 134 字节（SSID/密码太长）装不进版本 6，会报错明说。
EOF
}

qr_escape() { printf '%s' "$1" | sed 's/\([\\;,:"]\)/\\\1/g'; }
html_escape() { printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g'; }

# 双频发现：输出每行 band<TAB>ssid<TAB>key<TAB>encryption<TAB>hidden
# 环境变量优先（WIFI_SSID=2.4G，WIFI_SSID_5G=5G），否则读 UCI：
# wifi-iface 按 device 映射 wifi-device.band，跳过 disabled/非 lan/
# 非 ap/没 SSID 的段（访客、mesh、miot 等不进二维码）。
norm_band() {
    case "$1" in
        2G|2g|2.4|2.4G|2.4g) echo 2.4 ;;
        5G|5g|5) echo 5 ;;
        6G|6g|6) echo 6 ;;
        *) echo "$1" ;;
    esac
}
discover_bands() {
    if [ -n "${WIFI_SSID:-}" ]; then
        printf '2.4\t%s\t%s\tpsk2\t0\n' "$WIFI_SSID" "${WIFI_PASSWORD:-}"
    fi
    if [ -n "${WIFI_SSID_5G:-}" ]; then
        printf '5\t%s\t%s\tpsk2\t0\n' "$WIFI_SSID_5G" "${WIFI_PASSWORD_5G:-${WIFI_PASSWORD:-}}"
    fi
    [ -n "${WIFI_SSID:-}${WIFI_SSID_5G:-}" ] && return 0
    command -v "$UCI_BIN" >/dev/null 2>&1 || return 0
    "$UCI_BIN" show wireless 2>/dev/null | awk '
        function unq(v) { gsub(/^'"'"'|'"'"'$/, "", v); return v }
        {
            line=$0
            eq=index(line, "="); if (!eq) next
            lhs=substr(line, 1, eq-1); val=unq(substr(line, eq+1))
            n=split(lhs, parts, ".")
            if (n==2) { sectype[parts[2]]=val; order[++cnt]=parts[2]; next }
            if (n>=3) {
                sec=parts[2]; key=parts[3]
                for (i=4;i<=n;i++) key=key "." parts[i]
                data[sec SUBSEP key]=val
            }
        }
        END {
            for (i=1;i<=cnt;i++) {
                sec=order[i]
                if (sectype[sec]!="wifi-iface") continue
                if (data[sec SUBSEP "disabled"]=="1") continue
                if (data[sec SUBSEP "backhaul"]=="1") continue
                net=data[sec SUBSEP "network"]
                if (net!="" && net!="lan") continue
                mode=data[sec SUBSEP "mode"]
                if (mode!="" && mode!="ap") continue
                ssid=data[sec SUBSEP "ssid"]
                if (ssid=="") continue
                dev=data[sec SUBSEP "device"]
                band=data[dev SUBSEP "band"]
                if (band=="2G" || band=="2g") band="2.4"
                else if (band=="5G" || band=="5g") band="5"
                else if (band=="6G" || band=="6g") band="6"
                else if (sec ~ /_5G$/) band="5"
                else if (sec ~ /_2G$/) band="2.4"
                else band="2.4"
                printf "%s\t%s\t%s\t%s\t%s\n", band, ssid, \
                    data[sec SUBSEP "key"], data[sec SUBSEP "encryption"], \
                    (data[sec SUBSEP "hidden"]=="1" ? 1 : 0)
            }
        }' | sort -u
}
# build_payload [band]：OPT_SSID 显式给时忽略 band
build_payload() {
    want_band="$(norm_band "${1:-${OPT_BAND:-2.4}}")"
    ssid="${OPT_SSID:-}"; pass="${OPT_PASS:-}"; enc=""; hid="${OPT_HIDDEN:-0}"
    BAND_USED="$want_band"
    if [ -z "$ssid" ]; then
        bands="$(discover_bands)"
        line="$(printf '%s\n' "$bands" | awk -F'\t' -v b="$want_band" '$1==b {print; exit}')"
        [ -n "$line" ] || line="$(printf '%s\n' "$bands" | head -n 1)"
        if [ -n "$line" ]; then
            BAND_USED="$(printf '%s' "$line" | cut -f1)"
            ssid="$(printf '%s' "$line" | cut -f2)"
            [ -n "$pass" ] || pass="$(printf '%s' "$line" | cut -f3)"
            enc="$(printf '%s' "$line" | cut -f4)"
            [ "$hid" = "1" ] || hid="$(printf '%s' "$line" | cut -f5)"
        fi
    fi
    [ -n "$ssid" ] || { echo "没拿到 SSID：给 --ssid 或设 WIFI_SSID" >&2; return 1; }
    sec="${OPT_SEC:-}"
    if [ -z "$sec" ]; then
        case "$enc" in
            none|open|"") [ -n "$pass" ] && sec=WPA || sec=nopass ;;
            wep*) sec=WEP ;;
            *) sec=WPA ;;
        esac
    fi
    case "$sec" in WPA|WEP|nopass) ;; *) echo "--security 只认 WPA/WEP/nopass" >&2; return 2 ;; esac
    p="WIFI:T:$sec;S:$(qr_escape "$ssid");"
    [ "$sec" = "nopass" ] || p="${p}P:$(qr_escape "$pass");"
    [ "$hid" = "1" ] && p="${p}H:true;"
    p="${p};"
    PAYLOAD="$p"; SSID_USED="$ssid"
}

run_qr() { # run_qr <svg|text|matrix>
    QR_PAYLOAD="$PAYLOAD" QR_FORMAT="$1" LC_ALL=C awk '
function bxor(a,b,  r,p) { r=0; p=1; while (a>0 || b>0) { if ((a%2)!=(b%2)) r+=p; a=int(a/2); b=int(b/2); p*=2 } return r }
function gf_mul(a,b) { if (a==0 || b==0) return 0; return gexp[(glog[a]+glog[b])%255] }
function append_bits(val,len,  i) { for (i=len-1;i>=0;i--) bits=bits "" (int(val/(2^i))%2) }
function setfunc(x,y,v) { if (x>=0 && x<size && y>=0 && y<size) { mod[x","y]=v; isfunc[x","y]=1 } }
function finder(cx,cy,  dx,dy,xx,yy,d) {
    for (dy=-4;dy<=4;dy++) for (dx=-4;dx<=4;dx++) {
        xx=cx+dx; yy=cy+dy
        d=(dx<0?-dx:dx); if ((dy<0?-dy:dy)>d) d=(dy<0?-dy:dy)
        if (xx>=0 && xx<size && yy>=0 && yy<size) setfunc(xx,yy,(d!=2 && d!=4)?1:0)
    }
}
function alignment(cx,cy,  dx,dy,d) {
    for (dy=-2;dy<=2;dy++) for (dx=-2;dx<=2;dx++) {
        d=(dx<0?-dx:dx); if ((dy<0?-dy:dy)>d) d=(dy<0?-dy:dy)
        setfunc(cx+dx,cy+dy,(d!=1)?1:0)
    }
}
function format_bits(mask,  data,d,i) {
    data=(ecc_ind*8)+mask; d=data*1024
    for (i=14;i>=10;i--) if (int(d/(2^i))%2) d=bxor(d, 1335*(2^(i-10)))
    return bxor(data*1024+d, 21522)
}
function draw_format(mask,  fb,i) {
    fb=format_bits(mask)
    for (i=0;i<=5;i++) setfunc(8,i,int(fb/(2^i))%2)
    setfunc(8,7,int(fb/64)%2); setfunc(8,8,int(fb/128)%2); setfunc(7,8,int(fb/256)%2)
    for (i=9;i<15;i++) setfunc(14-i,8,int(fb/(2^i))%2)
    for (i=0;i<8;i++) setfunc(size-1-i,8,int(fb/(2^i))%2)
    for (i=8;i<15;i++) setfunc(8,size-15+i,int(fb/(2^i))%2)
    setfunc(8,size-8,1)
}
BEGIN {
    payload=ENVIRON["QR_PAYLOAD"]; fmt=ENVIRON["QR_FORMAT"]; DQ=sprintf("%c",34)
    # 字节值表（LC_ALL=C 下按字节）
    chars=""; for (i=1;i<256;i++) chars=chars sprintf("%c",i)
    n=length(payload)
    for (i=1;i<=n;i++) byte[i]=index(chars, substr(payload,i,1))
    split("14 26 42 62 84 106", capM, " "); split("17 32 53 78 106 134", capL, " ")
    split("16 28 44 64 86 108", dcM, " ");  split("19 34 55 80 108 136", dcL, " ")
    split("10 16 26 18 24 16", ecM, " ");   split("7 10 15 20 26 18", ecL, " ")
    split("1 1 1 2 2 4", nbM, " ");        split("1 1 1 1 1 2", nbL, " ")
    split("0 7 7 7 7 7", remb, " ")
    split("0 18 22 26 30 34", alignc, " ")
    ver=0; ecc="M"
    for (v=1;v<=6;v++) if (n<=capM[v]) { ver=v; break }
    if (!ver) { ecc="L"; for (v=1;v<=6;v++) if (n<=capL[v]) { ver=v; break } }
    if (!ver) { print "载荷 " n " 字节超过版本6上限134，SSID/密码太长" > "/dev/stderr"; exit 1 }
    if (ecc=="M") { ndata=dcM[ver]; ec=ecM[ver]; nb=nbM[ver]; ecc_ind=0 }
    else { ndata=dcL[ver]; ec=ecL[ver]; nb=nbL[ver]; ecc_ind=1 }
    # 数据码字
    bits=""; append_bits(4,4); append_bits(n,8)
    for (i=1;i<=n;i++) append_bits(byte[i],8)
    capbits=ndata*8
    term=capbits-length(bits); if (term>4) term=4
    for (i=0;i<term;i++) bits=bits "0"
    while (length(bits)%8) bits=bits "0"
    pad=236
    while (length(bits)<capbits) { append_bits(pad,8); pad=(pad==236)?17:236 }
    for (i=1;i<=ndata;i++) {
        val=0; for (j=0;j<8;j++) val=val*2+substr(bits,(i-1)*8+j+1,1)
        dcw[i]=val
    }
    # GF(256)
    gexp[0]=1; for (i=1;i<255;i++) { x=gexp[i-1]*2; if (x>=256) x=bxor(x,285); gexp[i]=x }
    for (i=0;i<255;i++) glog[gexp[i]]=i
    # 生成多项式 prod (x + alpha^i)
    gen[0]=1; gdeg=0
    for (i=0;i<ec;i++) {
        for (j=gdeg+1;j>=0;j--) {
            val=0
            if (j<=gdeg) val=bxor(val, gen[j])
            if (j>0) val=bxor(val, gf_mul(gen[j-1], gexp[i]))
            ngen[j]=val
        }
        gdeg++; for (j=0;j<=gdeg;j++) gen[j]=ngen[j]
    }
    # 分块算纠错（本表各版本块等长）
    per=int(ndata/nb)
    for (b=0;b<nb;b++) {
        for (i=0;i<per+ec;i++) msg[i]=(i<per)?dcw[b*per+i+1]:0
        for (i=0;i<per;i++) {
            coef=msg[i]
            if (coef) for (j=0;j<=ec;j++) msg[i+j]=bxor(msg[i+j], gf_mul(gen[j],coef))
        }
        for (i=0;i<ec;i++) ecw[b","i]=msg[per+i]
    }
    # 交织
    final=""
    for (i=0;i<per;i++) for (b=0;b<nb;b++) { v=dcw[b*per+i+1]; for (j=7;j>=0;j--) final=final "" (int(v/(2^j))%2) }
    for (i=0;i<ec;i++) for (b=0;b<nb;b++) { v=ecw[b","i]; for (j=7;j>=0;j--) final=final "" (int(v/(2^j))%2) }
    for (i=0;i<remb[ver];i++) final=final "0"
    # 矩阵
    size=17+4*ver
    for (i=0;i<size;i++) { setfunc(6,i,(i%2==0)?1:0); setfunc(i,6,(i%2==0)?1:0) }
    finder(3,3); finder(size-4,3); finder(3,size-4)
    if (ver>=2) alignment(alignc[ver],alignc[ver])
    draw_format(0)
    # 放数据（掩码2: 列%3==0 翻转）
    idx=1; right=size-1
    while (right>=1) {
        if (right==6) right=5
        upward=(int((right+1)/2)%2==0)
        for (vert=0;vert<size;vert++) {
            for (j=0;j<2;j++) {
                x=right-j; y=upward?(size-1-vert):vert
                if (!isfunc[x","y]) {
                    bit=(idx<=length(final))?substr(final,idx,1)+0:0; idx++
                    if (x%3==0) bit=1-bit
                    mod[x","y]=bit
                }
            }
        }
        right-=2
    }
    draw_format(2)
    if (fmt=="matrix") {
        for (y=0;y<size;y++) { line=""; for (x=0;x<size;x++) line=line "" (mod[x","y]?1:0); print line }
    } else if (fmt=="text") {
        q=4
        for (y=-q;y<size+q;y+=2) {
            line=""
            for (x=-q;x<size+q;x++) {
                top=(x>=0&&x<size&&y>=0&&y<size&&mod[x","y])?1:0
                bot=(x>=0&&x<size&&y+1>=0&&y+1<size&&mod[x","(y+1)])?1:0
                line=line "" ((top&&bot)?"█":(top?"▀":(bot?"▄":" ")))
            }
            print line
        }
    } else {
        q=4; total=size+2*q
        printf "<svg xmlns=" DQ "http://www.w3.org/2000/svg" DQ " viewBox=" DQ "0 0 %d %d" DQ " width=" DQ "320" DQ " height=" DQ "320" DQ ">", total, total
        printf "<rect width=" DQ "%d" DQ " height=" DQ "%d" DQ " fill=" DQ "#ffffff" DQ "/><path fill=" DQ "#000000" DQ " d=" DQ, total, total
        for (y=0;y<size;y++) for (x=0;x<size;x++) if (mod[x","y]) printf "M%d %dh1v1h-1z", x+q, y+q
        printf DQ "/></svg>\n"
    }
}'
}

OPT_SSID=""; OPT_PASS=""; OPT_SEC=""; OPT_HIDDEN=0; OPT_BAND=""
cmd="${1:-status}"; [ $# -gt 0 ] && shift
outfile=""
while [ $# -gt 0 ]; do
    case "$1" in
        --ssid) OPT_SSID="${2:-}"; shift 2 ;;
        --password) OPT_PASS="${2:-}"; shift 2 ;;
        --security) OPT_SEC="${2:-}"; shift 2 ;;
        --hidden) OPT_HIDDEN=1; shift ;;
        --band) OPT_BAND="${2:-}"; shift 2 ;;
        *) outfile="$1"; shift ;;
    esac
done

case "$cmd" in
    bands)
        discover_bands | while IFS="$(printf '\t')" read -r b ssid _k _e _h; do
            echo "${b}G $ssid"
        done ;;
    status) base_status; echo "mode=manual-only（无常驻/定时，默认不自动运行）"
        discover_bands | while IFS="$(printf '\t')" read -r b ssid _k _e _h; do
            echo "band_${b}=$ssid"
        done ;;
    enable|disable) base_cmd "$cmd" ;;
    payload) build_payload && printf '%s\n' "$PAYLOAD" ;;
    text) build_payload && run_qr text ;;
    matrix) build_payload && run_qr matrix ;;
    svg)
        build_payload || exit 1
        if [ -n "$outfile" ]; then run_qr svg > "$outfile" && chmod 600 "$outfile" && echo "已写 $outfile"
        else run_qr svg; fi ;;
    html)
        [ -n "$outfile" ] || { mkdir -p "$STATE_DIR"; outfile="$STATE_DIR/wifi-qr.html"; }
        # 双频都在时生成可切换分享页；显式 --ssid/--band 时单频页
        bands_list="$(discover_bands)"
        band_count="$(printf '%s\n' "$bands_list" | grep -c . || true)"
        if [ -z "$OPT_SSID" ] && [ -z "$OPT_BAND" ] && [ "$band_count" -ge 2 ]; then
            sections=""; tabs=""; first=1
            for b in 2.4 5 6; do
                printf '%s\n' "$bands_list" | awk -F'\t' -v b="$b" '$1==b {f=1} END{exit !f}' || continue
                build_payload "$b" || continue
                svg_b="$(run_qr svg)" || continue
                label="${b}G"
                tabs="${tabs}<button type=\"button\" data-band=\"$b\" onclick=\"showBand('$b')\">$label</button>"
                disp="none"; [ "$first" = "1" ] && disp="block"
                sections="${sections}<section id=\"band-$b\" style=\"display:$disp\"><h2>扫码连 WiFi（$label）</h2><p>$(html_escape "$SSID_USED")</p>$svg_b</section>"
                first=0
            done
            [ "$first" = "0" ] || { echo "二维码生成失败" >&2; exit 1; }
            {
                printf '<!DOCTYPE html><html lang="zh"><head><meta charset="utf-8">'
                printf '<meta name="viewport" content="width=device-width,initial-scale=1">'
                printf '<title>WiFi 连接</title><style>body{font-family:sans-serif;text-align:center;padding:24px;background:#fff8f0;color:#333}svg{max-width:80vw;height:auto}button{font-size:18px;padding:8px 22px;margin:0 6px 14px;border-radius:999px;border:2px solid #e07b39;background:#fff;color:#b45309;cursor:pointer}button.on{background:#e07b39;color:#fff}</style></head><body>'
                printf '<nav>%s</nav>%s<p>用手机相机扫一扫即可连接，2.4G 穿墙好、5G 速度快</p>' "$tabs" "$sections"
                printf '<script>function showBand(b){document.querySelectorAll("section").forEach(function(s){s.style.display=s.id==="band-"+b?"block":"none"});document.querySelectorAll("button[data-band]").forEach(function(x){x.className=x.dataset.band===b?"on":""})}showBand(document.querySelector("button[data-band]").dataset.band)</script>'
                printf '</body></html>\n'
            } > "$outfile"
        else
            build_payload || exit 1
            svg="$(run_qr svg)" || exit 1
            {
                printf '<!DOCTYPE html><html lang="zh"><head><meta charset="utf-8">'
                printf '<meta name="viewport" content="width=device-width,initial-scale=1">'
                printf '<title>WiFi 连接</title><style>body{font-family:sans-serif;text-align:center;padding:24px;background:#fff8f0;color:#333}svg{max-width:80vw;height:auto}</style></head><body>'
                printf '<h2>扫码连 WiFi（%sG）</h2><p>%s</p>%s<p>用手机相机扫一扫即可连接</p></body></html>\n' \
                    "$BAND_USED" "$(html_escape "$SSID_USED")" "$svg"
            } > "$outfile"
        fi
        chmod 600 "$outfile"
        state_set last_check "$(now_str)"; state_set last_result "$outfile"
        echo "分享页已生成：$outfile（含密码，只给客人看）" ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$cmd" >&2; usage >&2; exit 2 ;;
esac
