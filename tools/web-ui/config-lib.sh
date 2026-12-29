#!/bin/sh
# 配置页共享逻辑：改密码/hosts 编辑/提醒通道。api.sh（网页）与
# web-ui.sh（SSH）共用一份，不各写一套。只做固定动作，不拼自由命令。
# 私有配置都在 $CONFIG_DIR（默认 /data/ruinyan-router/config，持久），
# 含密钥的文件 600，不入仓。

CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
WEB_CONF="$CONFIG_DIR/web-ui.conf"
NOTIFY_CONF="$CONFIG_DIR/notify.conf"
HOSTS_FILE="${HOSTS_FILE:-$CONFIG_DIR/hosts}"
# 米家/固件自带 hosts（小米 custom_hosts）：只读展示+保存去重基准，
# 不改它（米家再保存会整份覆盖、入口长度受限）。没有这个文件的
# 路由器自动隐藏该区、不报错。SYSTEM_HOSTS_FILE 可显式指定（测试用）。
if [ "${SYSTEM_HOSTS_FILE+x}" = "x" ]; then
    SYSTEM_HOSTS_EXPLICIT=1
else
    SYSTEM_HOSTS_EXPLICIT=""
    SYSTEM_HOSTS_FILE="/data/etc/custom_hosts"
fi
UCI_BIN="${UCI_BIN:-uci}"
DNSMASQ_INIT="${DNSMASQ_INIT:-/etc/init.d/dnsmasq}"
CURL_BIN="${CURL_BIN:-curl}"
HOSTS_MAX_BYTES=65536
HOSTS_MAX_LINES=2000
HOSTS_KEEP_BACKUPS=5

cfg_get_from() { # cfg_get_from <文件> <键> <默认>
    if [ -f "$1" ]; then
        v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"
        [ -n "$v" ] && { printf '%s\n' "$v"; return; }
    fi
    printf '%s\n' "$3"
}
cfg_set_in() { # cfg_set_in <文件> <键> <值>，原子写、600
    mkdir -p "$CONFIG_DIR" || return 1
    tmp="$1.tmp.$$"
    if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi
    printf '%s=%s\n' "$2" "$3" >> "$tmp"
    chmod 600 "$tmp" && mv "$tmp" "$1" && chmod 600 "$1"
}
sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then printf '%s' "$1" | sha256sum | awk '{print $1}';
    elif command -v openssl >/dev/null 2>&1; then printf '%s' "$1" | openssl dgst -sha256 | awk '{print $NF}';
    else printf ''; fi
}
file_sha256() { # 文件不存在回 none
    [ -f "$1" ] || { printf 'none\n'; return; }
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}';
    elif command -v openssl >/dev/null 2>&1; then openssl dgst -sha256 "$1" | awk '{print $NF}';
    else printf 'unknown\n'; fi
}
# JSON 字符串转义（保留换行为 \n，hosts 内容/差异回前端靠它）
json_escape() {
    printf '%s' "$1" | awk 'BEGIN{ORS=""}
        { if (NR>1) printf "\\n";
          gsub(/\\/,"\\\\"); gsub(/"/,"\\\""); gsub(/\t/,"\\t"); gsub(/\r/,"");
          printf "%s", $0 }'
}
mask_secret() { # 只露末 4 位，短的全遮
    [ -n "$1" ] || { printf ''; return; }
    if [ "${#1}" -le 4 ]; then printf '••••'; else printf '••••%s' "$(printf '%s' "$1" | tail -c 4)"; fi
}

# ---------- 密码 ----------
# change_password <旧> <新>：成功 rc=0；失败打印原因 rc=1
change_password() {
    want="$(cfg_get_from "$WEB_CONF" password_sha256 '')"
    [ -n "$want" ] || { echo "还没设登录密码"; return 1; }
    [ "$(sha256_of "$1")" = "$want" ] || { echo "旧密码不对"; return 1; }
    [ "${#2}" -ge 6 ] || { echo "新密码至少 6 位"; return 1; }
    [ "$1" != "$2" ] || { echo "新密码和旧密码一样"; return 1; }
    cfg_set_in "$WEB_CONF" password_sha256 "$(sha256_of "$2")" \
        || { echo "写入配置失败（权限？）"; return 1; }
    echo "密码已修改"
}
password_is_default() {
    [ "$(cfg_get_from "$WEB_CONF" password_sha256 '')" = "$(sha256_of ruinyan)" ]
}

# ---------- 端口 ----------
# 只许 1024-65535：避开官方界面/系统服务占的低端口
valid_web_port() {
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    [ "$1" -ge 1024 ] && [ "$1" -le 65535 ]
}
# set_web_port <端口>：只改配置，下次 start/重启后生效；
# 启动时被占会自动顺延，实际端口以 start 输出/status 为准
set_web_port() {
    valid_web_port "$1" || { echo "端口须是 1024-65535 的数字"; return 1; }
    cfg_set_in "$WEB_CONF" port "$1" || { echo "写入配置失败（权限？）"; return 1; }
    echo "端口已改成 $1，重启网页界面后生效（SSH 里 web-ui.sh stop 再 start）"
}

# ---------- hosts ----------
# 关键域名保护：路由器后台/系统名被 hosts 劫持会进不了后台或解析错乱，
# 直接拒绝保存（小米后台名来自固件 /tmp/hosts 实测同类）。
hosts_validate_file() { # 打印逐行错误，rc=1 有错
    f="$1"
    [ -f "$f" ] || { echo "hosts 文件不存在"; return 1; }
    bytes="$(wc -c < "$f" | tr -d ' ')"
    [ "$bytes" -le "$HOSTS_MAX_BYTES" ] || { echo "hosts 太大（>${HOSTS_MAX_BYTES} 字节）"; return 1; }
    lines="$(wc -l < "$f" | tr -d ' ')"
    [ "$lines" -le "$HOSTS_MAX_LINES" ] || { echo "hosts 行数太多（>${HOSTS_MAX_LINES}）"; return 1; }
    awk '
        function is_ipv4(ip,   n,a,i) {
            n=split(ip,a,"."); if (n!=4) return 0
            for (i=1;i<=4;i++) { if (a[i] !~ /^[0-9]+$/ || a[i]+0>255) return 0
                if (length(a[i])>1 && substr(a[i],1,1)=="0") return 0 }
            return 1 }
        function is_ipv6(ip) {
            return (ip ~ /^[0-9A-Fa-f:.]+$/ && ip ~ /:/ && ip !~ /:::/ && ip !~ /^\./) }
        function is_host(h,   n,a,i) {
            if (length(h)>253 || h ~ /^\./ || h ~ /\.$/ || h ~ /\.\./) return 0
            n=split(h,a,".")
            for (i=1;i<=n;i++) if (a[i] !~ /^[A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?$/) return 0
            return 1 }
        function protected(h) {
            return (h=="localhost" || h=="broadcasthost" || h ~ /\.localhost$/ \
                || h=="ip6-localhost" || h=="ip6-loopback" || h=="ip6-allnodes" \
                || h=="ip6-allrouters" || h=="miwifi.com" || h ~ /\.miwifi\.com$/ \
                || h=="wifi.cmcc" || h=="cmcc.wifi" || h=="router.ctc" \
                || h=="wowifi.smartont.net") }
        { line=$0; sub(/#.*/, "", line)
          n=split(line, f, /[ \t]+/)
          if (n==0) next
          # split 带前导空白时 f[1] 为空，整体后移
          if (f[1]=="") { for (i=1;i<n;i++) f[i]=f[i+1]; n-- }
          if (n==0) next
          if (n<2) { printf "第 %d 行：只有 IP 没域名\n", NR; err=1; next }
          ip=f[1]
          if (!is_ipv4(ip) && !is_ipv6(ip)) {
              printf "第 %d 行：IP 不合法：%s\n", NR, ip; err=1; next }
          if (is_ipv4(ip)) { split(ip,o,".")
              if (o[1]+0>=224 && o[1]+0<=239) {
                  printf "第 %d 行：组播地址不能写 hosts：%s\n", NR, ip; err=1 }
              if (ip=="255.255.255.255") {
                  printf "第 %d 行：广播地址不能写 hosts\n", NR; err=1 } }
          for (i=2;i<=n;i++) { h=tolower(f[i])
              if (!is_host(f[i])) { printf "第 %d 行：域名不合法：%s\n", NR, f[i]; err=1; continue }
              if (protected(h)) { printf "第 %d 行：关键域名受保护，不能改：%s\n", NR, f[i]; err=1; continue }
              if (h in seen) { printf "第 %d 行：域名重复（第 %d 行已有）：%s\n", NR, seen[h], f[i]; err=1 }
              else seen[h]=NR } }
        END { exit err }' "$f"
}
# 规范化条目（去注释/空行/多余空白）后比差异，输出 +/- 行
hosts_normalize() {
    [ -f "$1" ] || return 0
    sed 's/#.*//; s/[[:space:]][[:space:]]*/ /g; s/^ //; s/ $//' "$1" | grep -v '^$' | sort -u
}
hosts_diff() { # hosts_diff <旧文件> <新文件>
    old_n="$(hosts_normalize "$1")"; new_n="$(hosts_normalize "$2")"
    printf '%s\n' "$new_n" | while IFS= read -r l; do
        [ -n "$l" ] || continue
        printf '%s\n' "$old_n" | grep -Fxq "$l" || printf '+ %s\n' "$l"
    done
    printf '%s\n' "$old_n" | while IFS= read -r l; do
        [ -n "$l" ] || continue
        printf '%s\n' "$new_n" | grep -Fxq "$l" || printf -- '- %s\n' "$l"
    done
}
# 米家 hosts 路径：优先持久文件，/etc/custom_hosts 是指向它的软链接兜底；
# 不存在打印空（界面隐藏该区）。与我们文件同路径时不当基准，防自删。
system_hosts_path() {
    if [ -n "$SYSTEM_HOSTS_FILE" ] && [ -f "$SYSTEM_HOSTS_FILE" ]; then
        [ "$SYSTEM_HOSTS_FILE" = "$HOSTS_FILE" ] || printf '%s\n' "$SYSTEM_HOSTS_FILE"
        return
    fi
    if [ -z "$SYSTEM_HOSTS_EXPLICIT" ] && [ -f /etc/custom_hosts ] \
        && [ "/etc/custom_hosts" != "$HOSTS_FILE" ]; then
        printf '%s\n' "/etc/custom_hosts"
    fi
}
hosts_entry_count() { # 有效条目行数（IP+域名）
    [ -f "$1" ] || { printf '0\n'; return; }
    awk '{ line=$0; sub(/#.*/, "", line); n=split(line, f, /[ \t]+/)
           if (f[1]=="") n--; if (n>=2) c++ } END { print c+0 }' "$1"
}
# 米家 hosts 只读搜索：固定字符串、不分大小写，最多回 100 行；
# 第一行回总数（匹配行数），其后是匹配行原文。无文件/空查询回 0。
hosts_system_search() { # hosts_system_search <关键词>
    sys="$(system_hosts_path)"
    q="$1"
    if [ -z "$sys" ] || [ -z "$q" ]; then printf '0\n'; return; fi
    # 关键词只当固定字符串查，截断防超长；换行已由参数解析去掉大半
    q="$(printf '%s' "$q" | tr -d '\r\n' | cut -c 1-100)"
    [ -n "$q" ] || { printf '0\n'; return; }
    grep -i -F -- "$q" "$sys" 2>/dev/null | awk '
        { total++; if (total<=100) lines[total]=$0 }
        END { print total+0; for (i=1;i<=total && i<=100;i++) print lines[i] }'
}
# 以米家为基准比对新内容并生成实际保存版：
# hosts_prepare_save <新文件> <输出文件> <冲突选择 keep|drop|空>
# 同域名同 IP 的重复条目自动去掉（不重复存）；同域名不同 IP 是冲突，
# choice=drop 去掉我们的冲突条目（用米家的），keep/空保留（空时调用方
# 须先让用户选，不许直接保存）。stdout 逐行报告：
#   dup<TAB>域名<TAB>IP / conflict<TAB>域名<TAB>我们的IP<TAB>米家IP
# 无米家文件时原样复制、无报告（不带米家 hosts 的路由器不受影响）。
hosts_prepare_save() {
    sys="$(system_hosts_path)"
    if [ -z "$sys" ]; then cp "$1" "$2"; return 0; fi
    awk -v sys="$sys" -v out="$2" -v choice="$3" '
        function parse(line, f,   n,i) {
            sub(/#.*/, "", line)
            n=split(line, f, /[ \t]+/)
            if (f[1]=="") { for (i=1;i<n;i++) f[i]=f[i+1]; n-- }
            return n }
        BEGIN {
            printf "" > out
            while ((getline line < sys) > 0) {
                n=parse(line, f); if (n<2) continue
                ip=tolower(f[1])
                for (i=2;i<=n;i++) { h=tolower(f[i])
                    sysip[h SUBSEP ip]=1
                    if (!(h in sysfirst)) sysfirst[h]=f[1] } }
            close(sys) }
        { orig=$0
          comment=""; hash=index(orig, "#")
          if (hash>0) comment=substr(orig, hash)
          n=parse(orig, f)
          if (n<2) { print orig > out; next }
          ip=f[1]; kept=""; changed=0
          for (i=2;i<=n;i++) { h=tolower(f[i])
              if ((h SUBSEP tolower(ip)) in sysip) {
                  if (!(h in reported)) { printf "dup\t%s\t%s\n", f[i], ip; reported[h]=1 }
                  changed=1; continue }
              if (h in sysfirst) {
                  if (!(h in reported)) {
                      printf "conflict\t%s\t%s\t%s\n", f[i], ip, sysfirst[h]
                      reported[h]=1 }
                  if (choice=="drop") { changed=1; continue } }
              kept=kept " " f[i] }
          if (!changed) { print orig > out; next }
          if (kept=="") { if (comment!="") print comment > out; next }
          line=ip kept
          if (comment!="") line=line " " comment
          print line > out }' "$1"
}
hosts_applied() { # UCI addnhosts 里已有我们的文件？
    command -v "$UCI_BIN" >/dev/null 2>&1 || return 1
    cur="$("$UCI_BIN" -q get 'dhcp.@dnsmasq[0].addnhosts' 2>/dev/null || true)"
    case " $cur " in *" $HOSTS_FILE "*) return 0 ;; *) return 1 ;; esac
}
# 挂到 dnsmasq：UCI addnhosts 是追加列表，不顶掉固件默认 /tmp/hosts 目录。
# rc=0 已生效；rc=2 本机没法自动挂（无 uci/init 或权限不足），文件已存待 SSH；
# rc=1 重启失败，调用方回滚。
hosts_apply() {
    if ! command -v "$UCI_BIN" >/dev/null 2>&1 || [ ! -x "$DNSMASQ_INIT" ]; then
        echo "没找到 uci/dnsmasq 启动脚本，hosts 已保存但没挂载；SSH 里跑 web-ui.sh hosts-apply"
        return 2
    fi
    if ! hosts_applied; then
        if ! "$UCI_BIN" add_list "dhcp.@dnsmasq[0].addnhosts=$HOSTS_FILE" 2>/dev/null \
            || ! "$UCI_BIN" commit dhcp 2>/dev/null; then
            echo "UCI 写入失败（权限不足？），hosts 已保存但没挂载；SSH 里以 root 跑 web-ui.sh hosts-apply"
            return 2
        fi
    fi
    if "$DNSMASQ_INIT" restart >/dev/null 2>&1; then
        echo "已挂载到 dnsmasq 并重启生效"
        return 0
    fi
    echo "dnsmasq 重启失败"
    return 1
}
# 网页「挂载」按钮/SSH hosts-apply 共用：文件还没有就先建空文件
# （只有注释，挂上不影响解析，之后编辑保存直接生效），校验后挂载，
# 挂完回读 UCI 验证真的挂上了才报成功。rc 同 hosts_apply。
hosts_mount() {
    home_host_state_clear
    if [ ! -f "$HOSTS_FILE" ]; then
        mkdir -p "$CONFIG_DIR" || { echo "建配置目录失败（权限？），没挂载"; return 2; }
        printf '# RuiNyanRouter hosts，一行一条：IP 域名\n' > "$HOSTS_FILE" \
            && chmod 644 "$HOSTS_FILE" \
            || { echo "建 hosts 文件失败（权限？），没挂载"; return 2; }
    fi
    errs="$(hosts_validate_file "$HOSTS_FILE")" || { printf '%s\n' "$errs"; return 1; }
    out="$(hosts_apply)"; rc=$?
    if [ "$rc" = "0" ] && ! hosts_applied; then
        echo "dnsmasq 已重启，但回读 UCI 没看到挂载，没挂上；SSH 里以 root 跑 web-ui.sh hosts-apply 看报错"
        return 2
    fi
    echo "$out"
    return "$rc"
}
hosts_backup_current() { # 打印备份路径；无现文件打印空
    [ -f "$HOSTS_FILE" ] || return 0
    mkdir -p "$CONFIG_DIR" || return 1
    ts="$(date +%Y%m%d%H%M%S 2>/dev/null || echo manual)"
    bak="$HOSTS_FILE.bak-$ts"
    [ -e "$bak" ] && bak="$bak-$$"
    cp "$HOSTS_FILE" "$bak" || return 1
    # 只留最近几份，护闪存
    ls -t "$HOSTS_FILE".bak-* 2>/dev/null | tail -n "+$((HOSTS_KEEP_BACKUPS + 1))" \
        | while IFS= read -r old; do rm -f "$old"; done
    printf '%s\n' "$bak"
}
hosts_latest_backup() { ls -t "$HOSTS_FILE".bak-* 2>/dev/null | head -n 1; }
hosts_install_file() { # 原子装入 $1 为正式 hosts
    mkdir -p "$CONFIG_DIR" || return 1
    tmp="$HOSTS_FILE.tmp.$$"
    cp "$1" "$tmp" && chmod 644 "$tmp" && mv "$tmp" "$HOSTS_FILE"
}
# hosts_save <新文件>：校验→米家基准去重/冲突→备份→装入→挂载；
# 挂载失败自动回滚旧版再重启。冲突选择走 HOSTS_CONFLICT_CHOICE
# （keep 保留我们的/drop 用米家的）；有冲突没选 rc=3 不保存。
# 其余 rc 同 hosts_apply（0 生效/2 已存未挂/1 失败已回滚），消息打 stdout。
hosts_save() {
    home_host_state_clear
    errs="$(hosts_validate_file "$1")" || { printf '%s\n' "$errs"; return 1; }
    mkdir -p "$CONFIG_DIR" || { echo "配置目录建不了，没保存"; return 1; }
    cleaned="$CONFIG_DIR/.hosts-cleaned.$$"
    report="$(hosts_prepare_save "$1" "$cleaned" "${HOSTS_CONFLICT_CHOICE:-}")" \
        || { rm -f "$cleaned"; echo "去重处理失败，没保存"; return 1; }
    conflicts="$(printf '%s\n' "$report" | grep -c '^conflict' || true)"
    dups="$(printf '%s\n' "$report" | grep -c '^dup' || true)"
    if [ "${conflicts:-0}" -gt 0 ]; then
        case "${HOSTS_CONFLICT_CHOICE:-}" in
            keep|drop) ;;
            *) rm -f "$cleaned"
               echo "与米家 hosts 有 $conflicts 条同域名不同 IP 的冲突，先选保留我们的还是用米家的，没保存"
               printf '%s\n' "$report" | awk -F '\t' \
                   '$1=="conflict" { printf "冲突：%s 我们 %s / 米家 %s\n", $2, $3, $4 }'
               return 3 ;;
        esac
    fi
    bak="$(hosts_backup_current)" || { rm -f "$cleaned"; echo "备份旧 hosts 失败，没保存"; return 1; }
    hosts_install_file "$cleaned" || { rm -f "$cleaned"; echo "写入 hosts 失败（权限？），没保存"; return 1; }
    rm -f "$cleaned"
    out="$(hosts_apply)"; rc=$?
    if [ "$rc" = "1" ]; then
        if [ -n "$bak" ] && [ -f "$bak" ]; then hosts_install_file "$bak"; else rm -f "$HOSTS_FILE"; fi
        "$DNSMASQ_INIT" restart >/dev/null 2>&1 || true
        echo "$out，已自动回滚到上一版"
        return 1
    fi
    [ -n "$bak" ] && echo "旧版已备份：$(basename "$bak")"
    [ "${dups:-0}" -gt 0 ] && echo "与米家 hosts 重复的 $dups 条已自动去掉（同域名同 IP）"
    if [ "${conflicts:-0}" -gt 0 ]; then
        if [ "${HOSTS_CONFLICT_CHOICE:-}" = "drop" ]; then
            echo "冲突的 $conflicts 条已去掉，用米家的"
        else
            echo "冲突的 $conflicts 条保留我们的（两边都有，以 dnsmasq 解析为准）"
        fi
    fi
    echo "$out"
    return "$rc"
}
hosts_rollback() { # 回到最近一份备份；回滚前先把当前版也备份一份
    home_host_state_clear
    bak="$(hosts_latest_backup)"
    [ -n "$bak" ] && [ -f "$bak" ] || { echo "没有可回滚的备份"; return 1; }
    cur_bak="$(hosts_backup_current)" || { echo "备份当前版失败，没回滚"; return 1; }
    hosts_install_file "$bak" || { echo "回滚写入失败"; return 1; }
    out="$(hosts_apply)"; rc=$?
    if [ "$rc" = "1" ]; then
        [ -n "$cur_bak" ] && [ -f "$cur_bak" ] && hosts_install_file "$cur_bak"
        "$DNSMASQ_INIT" restart >/dev/null 2>&1 || true
        echo "$out，回滚失败已恢复回滚前版本"
        return 1
    fi
    echo "已回滚到 $(basename "$bak")"
    echo "$out"
    return "$rc"
}

# ---------- ruinyan.home 映射 ----------
# 启用/启动网页界面时把 ruinyan.home 写进我们自己的增量 hosts 指向
# 路由器局域网 IP，挂 dnsmasq，局域网设备用 http://ruinyan.home:<端口>/
# 打开。条目带标记注释，局域网 IP 变了只更新带标记那条；用户自己写的
# 同名不同 IP 不覆盖、报冲突。米家那份同名同 IP 去重不重复写，同名
# 不同 IP 报冲突不改米家那份。Tailscale 侧：MagicDNS 名/tailnet IP
# 同端口打开（界面明说）；ruinyan.home 经 tailnet 打开需在 Tailscale
# 后台给 home 域配 Split DNS 指向路由器 + 子网路由，本地改不了后台。
HOME_HOST="ruinyan.home"
HOME_HOST_MARK="# RuiNyanRouter"
is_lan_ipv4() { # 私网 IPv4（不含 tailnet 100.64/10）
    case "$1" in
        10.*.*.*|192.168.*.*) ;;
        172.1[6-9].*.*|172.2[0-9].*.*|172.3[01].*.*) ;;
        *) return 1 ;;
    esac
    printf '%s' "$1" | awk -F. 'NF==4 { for(i=1;i<=4;i++) if($i!~/^[0-9]+$/||$i>255) exit 1; exit 0 } {exit 1}'
}
home_host_lan_ip() {
    for cand in "${WEB_UI_LAN_IP:-}" "${RUINYAN_LAN_IP:-}"; do
        if [ -n "$cand" ] && is_lan_ipv4 "$cand"; then printf '%s\n' "$cand"; return; fi
    done
    if command -v "$UCI_BIN" >/dev/null 2>&1; then
        ip="$("$UCI_BIN" -q get network.lan.ipaddr 2>/dev/null || true)"
        if [ -n "$ip" ] && is_lan_ipv4 "$ip"; then printf '%s\n' "$ip"; return; fi
    fi
    # 无 UCI 时从接口地址里挑私网 IPv4（跳过 tailnet 段），br-lan 优先
    ip -4 addr 2>/dev/null | awk '
        /^[0-9]+:/ { iface=$2; sub(/:$/,"",iface) }
        /inet / { a=$2; sub(/\/.*/,"",a)
            if (a ~ /^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)/) {
                if (iface=="br-lan") { print a; found=1; exit }
                if (!first) first=a } }
        END { if (!found && first) print first }'
}
# 查某 hosts 文件里 ruinyan.home 的 IP（多个逐行），没有打印空
home_host_ips_in() { # home_host_ips_in <文件>
    [ -f "$1" ] || return 0
    awk -v h="$HOME_HOST" '
        { line=$0; sub(/#.*/, "", line); n=split(line, f, /[ \t]+/)
          if (f[1]=="") { for (i=1;i<n;i++) f[i]=f[i+1]; n-- }
          for (i=2;i<=n;i++) if (tolower(f[i])==h) print f[1] }' "$1" | sort -u
}
home_host_managed_ip() { # 我们文件里带标记条目的 IP
    [ -f "$HOSTS_FILE" ] || return 0
    awk -v h="$HOME_HOST" -v mark="$HOME_HOST_MARK" '
        index($0, mark) { line=$0; sub(/#.*/, "", line); n=split(line, f, /[ \t]+/)
          if (f[1]=="") { for (i=1;i<n;i++) f[i]=f[i+1]; n-- }
          for (i=2;i<=n;i++) if (tolower(f[i])==h) print f[1] }' "$HOSTS_FILE" | head -n 1
}
# 状态一行：state<TAB>lan_ip<TAB>our_ip<TAB>system_ip
# state=active|system|conflict-ours|conflict-system|stale|missing|no-lan
home_host_state() {
    lan="$(home_host_lan_ip)"
    our="$(home_host_ips_in "$HOSTS_FILE" | head -n 1)"
    sys=""; sysf="$(system_hosts_path)"
    [ -n "$sysf" ] && sys="$(home_host_ips_in "$sysf" | head -n 1)"
    managed="$(home_host_managed_ip)"
    if [ -z "$lan" ]; then st="no-lan"
    elif [ -n "$sys" ] && [ "$sys" != "$lan" ]; then st="conflict-system"
    elif [ -n "$our" ] && [ "$our" = "$lan" ]; then st="active"
    elif [ -n "$sys" ] && [ "$sys" = "$lan" ]; then st="system"
    elif [ -n "$managed" ]; then st="stale"
    elif [ -n "$our" ]; then st="conflict-ours"
    else st="missing"; fi
    printf '%s\t%s\t%s\t%s\n' "$st" "$lan" "$our" "$sys"
}
# 生成去掉 ruinyan.home token 的 hosts 内容到 $2（保留同行其他别名/注释）
home_host_strip() { # home_host_strip <源> <目标>
    if [ ! -f "$1" ]; then
        printf '# RuiNyanRouter hosts，一行一条：IP 域名\n' > "$2"; return
    fi
    awk -v h="$HOME_HOST" '
        { orig=$0; comment=""; hash=index(orig, "#")
          if (hash>0) comment=substr(orig, hash)
          line=orig; sub(/#.*/, "", line); n=split(line, f, /[ \t]+/)
          if (f[1]=="") { for (i=1;i<n;i++) f[i]=f[i+1]; n-- }
          if (n<2) { print orig; next }
          kept=""; removed=0
          for (i=2;i<=n;i++) {
              if (f[i]=="") continue
              if (tolower(f[i])==h) { removed=1; continue }
              kept=kept " " f[i] }
          if (!removed) { print orig; next }
          if (kept=="") { if (comment!="") print comment; next }
          out=f[1] kept
          if (comment!="") out=out " " comment
          print out }' "$1" > "$2"
}
# ensure：写入/更新映射并挂 dnsmasq。rc=0 生效或已生效（米家同 IP
# 去重也算）；rc=2 已存未挂；rc=3 冲突没改；rc=1 失败。
home_host_ensure_inner() {
    st_line="$(home_host_state)"
    st="$(printf '%s' "$st_line" | cut -f1)"
    lan="$(printf '%s' "$st_line" | cut -f2)"
    our="$(printf '%s' "$st_line" | cut -f3)"
    sys="$(printf '%s' "$st_line" | cut -f4)"
    case "$st" in
        no-lan)
            echo "没检测到局域网 IP，$HOME_HOST 映射没写（网页仍可用 IP 打开）"
            return 2 ;;
        conflict-system)
            echo "$HOME_HOST 冲突：米家 hosts 里是 $sys，局域网 IP 是 $lan；不改米家那份，映射没写，先在米家改掉或删掉那条"
            return 3 ;;
        conflict-ours)
            echo "$HOME_HOST 冲突：我们的 hosts 里已有 $our（不是自动写入的条目），局域网 IP 是 $lan；不覆盖，配置页 hosts 里改掉再启用"
            return 3 ;;
        active)
            # 已有映射不重复补：已挂载就什么都不动（不重写文件、
            # 不重启 dnsmasq）；没挂载才补挂。IP 变了走 stale 更新。
            if hosts_applied; then
                echo "$HOME_HOST 已指向 $lan 并已挂载，不重复补"
                return 0
            fi
            out="$(hosts_mount)"; rc=$?
            echo "$HOME_HOST 已指向 $lan。$out"
            return "$rc" ;;
        system)
            # 米家已有同 IP：去重不重复写，只确保我们的文件挂载状态
            # 不影响解析；没有我们的条目也照常生效
            echo "$HOME_HOST 已在米家 hosts 里指向 $lan，去重不重复写"
            return 0 ;;
    esac
    # missing/stale：去掉旧 token 后追加带标记条目，走 hosts_save
    # 全流程（校验/米家基准去重/备份/挂载/失败回滚）
    mkdir -p "$CONFIG_DIR" || { echo "配置目录建不了，$HOME_HOST 映射没写"; return 1; }
    tmp="$CONFIG_DIR/.home-host.$$"
    home_host_strip "$HOSTS_FILE" "$tmp" || { rm -f "$tmp"; echo "生成 hosts 失败，映射没写"; return 1; }
    printf '%s %s %s\n' "$lan" "$HOME_HOST" "$HOME_HOST_MARK" >> "$tmp"
    out="$(hosts_save "$tmp")"; rc=$?
    rm -f "$tmp"
    if [ "$rc" = "0" ] || [ "$rc" = "2" ]; then
        echo "$HOME_HOST 已写入我们的 hosts 指向 $lan。$out"
    else
        echo "$HOME_HOST 映射没写成：$out"
    fi
    return "$rc"
}
home_host_ensure() { # home_host_ensure [实际端口]
    home_host_ensure_inner; rc=$?
    # 安装/启用动作允许复查：清状态后探测补齐并写状态文件记
    # complete（没装 Tailscale 时 complete=0，刷新仍探测）
    if [ "$rc" = "0" ]; then
        home_host_state_clear
        home_host_info "${1:-}" >/dev/null
    fi
    return "$rc"
}
# remove：去掉我们 hosts 里的 ruinyan.home（停用/卸载可选移除）。
# 米家那份不动并明说。rc 同 hosts_save；本来没有 rc=0。
home_host_remove() {
    home_host_state_clear
    our="$(home_host_ips_in "$HOSTS_FILE" | head -n 1)"
    sys=""; sysf="$(system_hosts_path)"
    [ -n "$sysf" ] && sys="$(home_host_ips_in "$sysf" | head -n 1)"
    if [ -z "$our" ]; then
        if [ -n "$sys" ]; then
            echo "我们的 hosts 里没有 $HOME_HOST；米家 hosts 里还有 $sys，那份不改"
        else
            echo "我们的 hosts 里没有 $HOME_HOST，不用移除"
        fi
        return 0
    fi
    mkdir -p "$CONFIG_DIR" || { echo "配置目录建不了，没移除"; return 1; }
    tmp="$CONFIG_DIR/.home-host.$$"
    home_host_strip "$HOSTS_FILE" "$tmp" || { rm -f "$tmp"; echo "生成 hosts 失败，没移除"; return 1; }
    out="$(hosts_save "$tmp")"; rc=$?
    rm -f "$tmp"
    if [ "$rc" = "0" ] || [ "$rc" = "2" ]; then
        echo "$HOME_HOST 已从我们的 hosts 移除。$out"
        [ -n "$sys" ] && echo "米家 hosts 里还有 $HOME_HOST -> $sys，那份不改，仍会解析到那里"
    else
        echo "$HOME_HOST 没移除成：$out"
    fi
    return "$rc"
}
# 单一状态文件 home-host.state：lan_ip/tailnet_ip/magicdns/port/
# mapped/state/our_ip/system_ip/subnet_route/complete 一份记全。
# 映射生效且 tailnet 地址已知 complete=1；之后打开界面走状态文件
# 缓存、不再每次查 hosts/Tailscale，只有局域网 IP 变化（便宜地比
# 一下 UCI）、安装/卸载动作、hosts 改动才复查。没装 Tailscale 时
# complete=0 只展示局域网，刷新仍探测，事后装上（卡片/外部装都
# 算）自动补齐再记 complete。已有映射不重复补，IP 变了才更新。
HOME_STATE="$CONFIG_DIR/home-host.state"
home_host_state_clear() { rm -f "$HOME_STATE" "$CONFIG_DIR/home-host.done"; }
home_host_state_write() { # <state> <lan> <our> <sys> <dns> <tip> <subnet> <port>
    mapped=0; case "$1" in active|system) mapped=1 ;; esac
    complete=0
    [ "$mapped" = "1" ] && { [ -n "$6" ] || [ -n "$5" ]; } && complete=1
    mkdir -p "$CONFIG_DIR" || return 0
    tmp="$HOME_STATE.tmp.$$"
    {
        printf 'lan_ip=%s\n' "$2"; printf 'tailnet_ip=%s\n' "$6"
        printf 'magicdns=%s\n' "$5"; printf 'port=%s\n' "${8:-}"
        printf 'mapped=%s\n' "$mapped"; printf 'complete=%s\n' "$complete"
        printf 'state=%s\n' "$1"; printf 'our_ip=%s\n' "$3"
        printf 'system_ip=%s\n' "$4"; printf 'subnet_route=%s\n' "$7"
    } > "$tmp" && chmod 644 "$tmp" && mv "$tmp" "$HOME_STATE"
    rm -f "$CONFIG_DIR/home-host.done"
}
# 一行信息：state lan our sys applied magicdns tailnet subnet
# complete=1 且局域网 IP 没变直接回状态文件缓存，不探测；
# port 变了只更新状态文件 port 字段，同样不探测。
home_host_info() { # home_host_info [port]
    want_port="${1:-}"
    if [ -f "$HOME_STATE" ] && [ "$(cfg_get_from "$HOME_STATE" complete 0)" = "1" ]; then
        m_lan="$(cfg_get_from "$HOME_STATE" lan_ip '')"
        cur_lan="$(home_host_lan_ip)"
        if [ -n "$m_lan" ] && [ "$m_lan" = "$cur_lan" ]; then
            if [ -n "$want_port" ] && [ "$(cfg_get_from "$HOME_STATE" port '')" != "$want_port" ]; then
                home_host_state_write "$(cfg_get_from "$HOME_STATE" state '')" "$m_lan" \
                    "$(cfg_get_from "$HOME_STATE" our_ip '')" \
                    "$(cfg_get_from "$HOME_STATE" system_ip '')" \
                    "$(cfg_get_from "$HOME_STATE" magicdns '')" \
                    "$(cfg_get_from "$HOME_STATE" tailnet_ip '')" \
                    "$(cfg_get_from "$HOME_STATE" subnet_route '')" "$want_port"
            fi
            printf '%s\t%s\t%s\t%s\ttrue\t%s\t%s\t%s\n' \
                "$(cfg_get_from "$HOME_STATE" state '')" "$m_lan" \
                "$(cfg_get_from "$HOME_STATE" our_ip '')" \
                "$(cfg_get_from "$HOME_STATE" system_ip '')" \
                "$(cfg_get_from "$HOME_STATE" magicdns '')" \
                "$(cfg_get_from "$HOME_STATE" tailnet_ip '')" \
                "$(cfg_get_from "$HOME_STATE" subnet_route '')"
            return
        fi
        home_host_state_clear
    fi
    hh="$(home_host_state)"; ts="$(home_host_tailnet_info)"
    st="$(printf '%s' "$hh" | cut -f1)"; lan="$(printf '%s' "$hh" | cut -f2)"
    our="$(printf '%s' "$hh" | cut -f3)"; sys="$(printf '%s' "$hh" | cut -f4)"
    dns="$(printf '%s' "$ts" | cut -f1)"; tip="$(printf '%s' "$ts" | cut -f2)"
    subnet="$(printf '%s' "$ts" | cut -f3)"
    applied=false; hosts_applied && applied=true
    # 状态文件始终记最新探测结果；complete 由 mapped+tailnet 决定
    if [ "$applied" = "true" ] || [ "$st" = "system" ] || [ "$st" = "missing" ] \
        || [ "$st" = "stale" ]; then
        home_host_state_write "$st" "$lan" "$our" "$sys" "$dns" "$tip" "$subnet" "$want_port"
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$st" "$lan" "$our" "$sys" "$applied" "$dns" "$tip" "$subnet"
}
# Tailscale 侧信息：magicdns<TAB>tailnet_ip<TAB>subnet_route(yes|no|空)
# 读本机 tailscale CLI status --json 的 Self；找不到/没登录回空字段，
# 界面退回只显示局域网方式并明说。
home_host_tailnet_info() {
    bin=""
    for cand in "${TAILSCALE_BIN:-}" /data/tailscale-bin/tailscale \
        /tmp/tailscale-bin/tailscale "$(command -v tailscale 2>/dev/null)"; do
        [ -n "$cand" ] && [ -x "$cand" ] && { bin="$cand"; break; }
    done
    if [ -z "$bin" ]; then
        # 不是经 RuiNyanRouter 装的（官方包/Docker 等）CLI 可能不在
        # 已知路径：从接口地址里探 tailnet IP 补展示，不硬凑 MagicDNS
        tip="$(ip -4 addr 2>/dev/null | awk '/inet 100\./{a=$2; sub(/\/.*/,"",a); print a; exit}')"
        case "$tip" in 100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) ;;
            *) tip="" ;; esac
        printf '\t%s\t\n' "$tip"; return
    fi
    sock=""
    for cand in "${TAILSCALE_SOCKET:-}" /tmp/tailscaled.sock \
        /var/run/tailscale/tailscaled.sock; do
        [ -S "$cand" ] && { sock="--socket=$cand"; break; }
    done
    # shellcheck disable=SC2086
    json="$("$bin" $sock status --json 2>/dev/null || true)"
    if [ -z "$json" ]; then
        tip="$(ip -4 addr 2>/dev/null | awk '/inet 100\./{a=$2; sub(/\/.*/,"",a); print a; exit}')"
        case "$tip" in 100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) ;;
            *) tip="" ;; esac
        printf '\t%s\t\n' "$tip"; return
    fi
    # 真机 status --json 是多行 pretty JSON，数组跨行：先压成一行；
    # 只取 Self 段（Peer 在后面，贪婪匹配会误取别的节点的
    # MagicDNS/tailnet IP，真机实测误取手机节点）
    flat="$(printf '%s' "$json" | tr '\n' ' ' | awk '{ i=index($0, "\"Peer\""); if (i>0) $0=substr($0,1,i-1); print }')"
    dns="$(printf '%s' "$flat" | sed -n 's/.*"DNSName"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | sed 's/\.$//')"
    tip="$(printf '%s' "$flat" | sed -n 's/.*"TailscaleIPs"[[:space:]]*:[[:space:]]*\[[[:space:]]*"\([^"]*\)".*/\1/p')"
    case "$tip" in 100.*) ;; *) tip="" ;; esac
    # 子网路由是否在广播：Self.PrimaryRoutes 或 AdvertiseRoutes 含 /24 等
    routes="$(printf '%s' "$flat" | sed -n 's/.*"PrimaryRoutes"[[:space:]]*:[[:space:]]*\[\([^]]*\)\].*/\1/p')"
    subnet=""
    if [ -n "$dns" ] || [ -n "$tip" ]; then
        case "$routes" in */*) subnet="yes" ;; *) subnet="no" ;; esac
    fi
    printf '%s\t%s\t%s\n' "$dns" "$tip" "$subnet"
}

# ---------- 提醒通道 ----------
# 配置 notify.conf（600），三通道默认关。密钥只存本地、接口只回掩码。
notify_get() { cfg_get_from "$NOTIFY_CONF" "$1" "$2"; }
# notify_save：读环境变量 N_*（api.sh 解析参数后传入），校验后整表落盘。
# 密钥字段空=保留旧值，N_*_CLEAR=1 清除。失败打印原因 rc=1。
notify_save() {
    wh_en="${N_WEBHOOK_ENABLED:-0}"; wh_url="${N_WEBHOOK_URL:-}"
    tg_en="${N_TELEGRAM_ENABLED:-0}"; tg_cred="${N_TELEGRAM_BOT_TOKEN:-}"
    tg_chat="${N_TELEGRAM_CHAT_ID:-}"
    pp_en="${N_PUSHPLUS_ENABLED:-0}"; pp_cred="${N_PUSHPLUS_TOKEN:-}"
    [ -n "$tg_cred" ] || tg_cred="$(notify_get telegram_bot_token '')"
    [ "${N_TELEGRAM_BOT_TOKEN_CLEAR:-0}" = "1" ] && tg_cred=""
    [ -n "$pp_cred" ] || pp_cred="$(notify_get pushplus_token '')"
    [ "${N_PUSHPLUS_TOKEN_CLEAR:-0}" = "1" ] && pp_cred=""
    for v in "$wh_en" "$tg_en" "$pp_en"; do
        case "$v" in 0|1) ;; *) echo "开关只能是 0/1"; return 1 ;; esac
    done
    if [ -n "$wh_url" ]; then
        case "$wh_url" in
            http://*|https://*) ;;
            *) echo "Webhook 地址要以 http:// 或 https:// 开头"; return 1 ;;
        esac
        case "$wh_url" in *[[:space:]\'\"\<\>]*) echo "Webhook 地址含非法字符"; return 1 ;; esac
    fi
    [ "$wh_en" = "0" ] || [ -n "$wh_url" ] || { echo "开 Webhook 前先填地址"; return 1; }
    if [ -n "$tg_cred" ]; then
        case "$tg_cred" in
            *[!A-Za-z0-9:_-]*) echo "Telegram Bot Token 格式不对"; return 1 ;;
            *:*) ;;
            *) echo "Telegram Bot Token 格式不对（应含冒号）"; return 1 ;;
        esac
    fi
    if [ -n "$tg_chat" ]; then
        case "$tg_chat" in
            @*) case "$tg_chat" in *[!A-Za-z0-9_@]*) echo "Telegram Chat ID 格式不对"; return 1 ;; esac ;;
            -*) case "${tg_chat#-}" in ''|*[!0-9]*) echo "Telegram Chat ID 格式不对"; return 1 ;; esac ;;
            *[!0-9]*) echo "Telegram Chat ID 格式不对"; return 1 ;;
        esac
    fi
    if [ "$tg_en" = "1" ]; then
        [ -n "$tg_cred" ] || { echo "开 Telegram 前先填 Bot Token"; return 1; }
        [ -n "$tg_chat" ] || { echo "开 Telegram 前先填 Chat ID"; return 1; }
    fi
    if [ -n "$pp_cred" ]; then
        case "$pp_cred" in *[!A-Za-z0-9_-]*) echo "PushPlus Token 格式不对"; return 1 ;; esac
    fi
    [ "$pp_en" = "0" ] || [ -n "$pp_cred" ] || { echo "开 PushPlus 前先填 Token"; return 1; }
    mkdir -p "$CONFIG_DIR" || { echo "配置目录建不了"; return 1; }
    tmp="$NOTIFY_CONF.tmp.$$"
    {
        printf 'webhook_enabled=%s\n' "$wh_en"
        printf 'webhook_url=%s\n' "$wh_url"
        printf 'telegram_enabled=%s\n' "$tg_en"
        printf 'telegram_bot_token=%s\n' "$tg_cred"
        printf 'telegram_chat_id=%s\n' "$tg_chat"
        printf 'pushplus_enabled=%s\n' "$pp_en"
        printf 'pushplus_token=%s\n' "$pp_cred"
    } > "$tmp" || { rm -f "$tmp"; echo "写入失败"; return 1; }
    chmod 600 "$tmp" && mv "$tmp" "$NOTIFY_CONF" && chmod 600 "$NOTIFY_CONF" \
        || { echo "写入失败（权限？）"; return 1; }
    echo "提醒通道已保存"
}
notify_configured() { # notify_configured <webhook|telegram|pushplus>
    case "$1" in
        webhook) [ -n "$(notify_get webhook_url '')" ] ;;
        telegram) [ -n "$(notify_get telegram_bot_token '')" ] \
            && [ -n "$(notify_get telegram_chat_id '')" ] ;;
        pushplus) [ -n "$(notify_get pushplus_token '')" ] ;;
        *) return 1 ;;
    esac
}
# notify_send <通道> <标题> <内容>：curl 发送，密钥不进进程参数
#（JSON 走 stdin、Telegram 地址走 curl -K stdin）。打印结果，rc=0 成功。
# 测试发送不看开关（配好先测、测通再开），正式提醒由调用方查开关。
notify_send() {
    ch="$1"; title="$2"; content="$3"
    command -v "$CURL_BIN" >/dev/null 2>&1 || { echo "缺 curl，没法发送"; return 1; }
    notify_configured "$ch" || { echo "这个通道还没配好"; return 1; }
    secret=""
    case "$ch" in
        webhook)
            url="$(notify_get webhook_url '')"
            payload="{\"title\":\"$(json_escape "$title")\",\"content\":\"$(json_escape "$content")\",\"source\":\"RuiNyanRouter\"}"
            out="$(printf '%s' "$payload" | "$CURL_BIN" -sS -m 10 \
                -H 'Content-Type: application/json' --data-binary @- \
                -w '\n%{http_code}' "$url" 2>&1)"; rc=$?
            ;;
        telegram)
            secret="$(notify_get telegram_bot_token '')"
            out="$(printf 'url = "https://api.telegram.org/bot%s/sendMessage"\n' "$secret" \
                | "$CURL_BIN" -sS -m 10 -K - \
                --data-urlencode "chat_id=$(notify_get telegram_chat_id '')" \
                --data-urlencode "text=$title
$content" -w '\n%{http_code}' 2>&1)"; rc=$?
            ;;
        pushplus)
            secret="$(notify_get pushplus_token '')"
            payload="{\"token\":\"$(json_escape "$secret")\",\"title\":\"$(json_escape "$title")\",\"content\":\"$(json_escape "$content")\"}"
            out="$(printf '%s' "$payload" | "$CURL_BIN" -sS -m 10 \
                -H 'Content-Type: application/json' --data-binary @- \
                -w '\n%{http_code}' "https://www.pushplus.plus/send" 2>&1)"; rc=$?
            ;;
        *) echo "未知通道：$ch"; return 1 ;;
    esac
    code="$(printf '%s' "$out" | tail -n 1)"
    body="$(printf '%s' "$out" | sed '$d' | head -c 200)"
    # 回显里若带密钥（服务端报错可能回带），打码再出
    if [ -n "$secret" ]; then
        body="$(printf '%s' "$body" | awk -v s="$secret" '
            { while ((i=index($0,s))>0) $0=substr($0,1,i-1) "***" substr($0,i+length(s)); print }')"
    fi
    if [ "$rc" != "0" ]; then echo "发送失败（curl 退出码 $rc）：$body"; return 1; fi
    case "$code" in 2*) ;; *) echo "发送失败（HTTP $code）：$body"; return 1 ;; esac
    case "$ch" in
        telegram) case "$body" in *'"ok":true'*|*'"ok": true'*) ;; \
            *) echo "Telegram 返回异常：$body"; return 1 ;; esac ;;
        pushplus) case "$body" in *'"code":200'*|*'"code": 200'*) ;; \
            *) echo "PushPlus 返回异常：$body"; return 1 ;; esac ;;
    esac
    echo "已发送（HTTP $code）"
}
