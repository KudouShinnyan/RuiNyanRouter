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
# 不同 IP 报冲突不改米家那份。注意这只是局域网 DNS 映射：tailnet
# 设备不走路由器 DNS，ruinyan.home 在 tailnet 里查不到；那边用
# MagicDNS 名/tailnet IP 同端口打开（仅地址展示，不是映射）。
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
home_host_ensure() {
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
            # 已是最新：已挂载就什么都不动（不重写、不重启
            # dnsmasq）；没挂载才挂。IP 变了走 stale 更新。
            if hosts_applied; then
                echo "$HOME_HOST 已指向 $lan 并已挂载，已是最新"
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
# remove：去掉我们 hosts 里的 ruinyan.home（停用/卸载可选移除）。
# 米家那份不动并明说。rc 同 hosts_save；本来没有 rc=0。
home_host_remove() {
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
# 地址展示信息（现算，不落状态文件）：state lan our sys applied
# magicdns tailnet subnet。tailnet 两项只是展示地址，不是映射；
# 打开配置页时现查，装没装 Tailscale 都如实显示。
home_host_info() {
    hh="$(home_host_state)"; ts="$(home_host_tailnet_info)"
    applied=false; hosts_applied && applied=true
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$(printf '%s' "$hh" | cut -f1)" "$(printf '%s' "$hh" | cut -f2)" \
        "$(printf '%s' "$hh" | cut -f3)" "$(printf '%s' "$hh" | cut -f4)" \
        "$applied" "$(printf '%s' "$ts" | cut -f1)" \
        "$(printf '%s' "$ts" | cut -f2)" "$(printf '%s' "$ts" | cut -f3)"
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
        # CLI 不在已知路径（官方包/Docker 等）：从接口地址里
        # 找 tailnet IP 展示，不硬凑 MagicDNS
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
# 配置 notify.conf（600），全部通道默认关。密钥只存本地、接口只回掩码。
# 通道：webhook telegram pushplus qq discord clawbot wecom dingtalk
#       feishu bark email。发送走 curl，密钥不进进程参数（JSON 走
# stdin，含密钥的 URL/请求头走 600 临时 curl 配置文件，用完即删）。
NOTIFY_CHANNELS="webhook telegram pushplus qq discord clawbot wecom dingtalk feishu bark email"
notify_get() { cfg_get_from "$NOTIFY_CONF" "$1" "$2"; }
# nv <环境变量名> <配置键> <默认>：环境变量已设置（可空）用它，
# 未设置读旧配置——旧页面/旧调用方只传部分通道时不把其余通道清掉。
nv() { eval "if [ \"\${$1+x}\" = x ]; then printf '%s' \"\$$1\"; else notify_get \"$2\" \"$3\"; fi"; }
# ns <环境变量名> <配置键> <清除标记变量名>：密钥空=保留旧值，清除标记=1 清除
ns() {
    eval "_v=\"\${$1:-}\"; _c=\"\${$3:-0}\""
    if [ "$_c" = "1" ]; then printf ''
    elif [ -n "$_v" ]; then printf '%s' "$_v"
    else notify_get "$2" ''; fi
}
notify_bad() { echo "$1"; return 1; }
# 通用校验：值里不许换行（配置文件一行一条，换行会串键）
nv_no_newline() { # nv_no_newline <值> <名称>
    _cr="$(printf '\r')"
    case "$1" in *"
"*|*"$_cr"*) notify_bad "$2 含非法字符" ;; *) return 0 ;; esac
}
nv_url() { # nv_url <值> <名称>：可空，填了须 http(s) 且无空白/引号/尖括号
    [ -n "$1" ] || return 0
    case "$1" in http://*|https://*) ;; *) notify_bad "$2 要以 http:// 或 https:// 开头"; return 1 ;; esac
    case "$1" in *[[:space:]\'\"\<\>]*) notify_bad "$2 含非法字符"; return 1 ;; esac
    return 0
}
nv_id() { # nv_id <值> <名称>：可空，字母数字下划线连字符（openid/channel id 等）
    [ -n "$1" ] || return 0
    case "$1" in *[!A-Za-z0-9_-]*) notify_bad "$2 格式不对"; return 1 ;; esac
    return 0
}
nv_email() { # nv_email <值> <名称>：可空，粗校验
    [ -n "$1" ] || return 0
    case "$1" in *[[:space:]\'\"\<\>]*|*@*@*) notify_bad "$2 格式不对"; return 1 ;; esac
    case "$1" in *@*.*) return 0 ;; *) notify_bad "$2 格式不对"; return 1 ;; esac
}
nv_need() { # nv_need <开关> <值> <提示>：开了开关就必须有值
    if [ "$1" = "1" ] && [ -z "$2" ]; then notify_bad "$3"; return 1; fi
    return 0
}
# notify_save：读环境变量 N_*（api.sh 解析参数后传入），校验后整表落盘。
# 密钥字段空=保留旧值，N_*_CLEAR=1 清除；未传的通道保留旧配置。
# 失败打印原因 rc=1。
notify_save() {
    wh_en="$(nv N_WEBHOOK_ENABLED webhook_enabled 0)"
    wh_url="$(nv N_WEBHOOK_URL webhook_url '')"
    tg_en="$(nv N_TELEGRAM_ENABLED telegram_enabled 0)"
    tg_cred="$(ns N_TELEGRAM_BOT_TOKEN telegram_bot_token N_TELEGRAM_BOT_TOKEN_CLEAR)"
    tg_chat="$(nv N_TELEGRAM_CHAT_ID telegram_chat_id '')"
    pp_en="$(nv N_PUSHPLUS_ENABLED pushplus_enabled 0)"
    pp_cred="$(ns N_PUSHPLUS_TOKEN pushplus_token N_PUSHPLUS_TOKEN_CLEAR)"
    qq_en="$(nv N_QQ_ENABLED qq_enabled 0)"
    qq_appid="$(nv N_QQ_APPID qq_appid '')"
    qq_cred="$(ns N_QQ_SECRET qq_secret N_QQ_SECRET_CLEAR)"
    qq_type="$(nv N_QQ_TARGET_TYPE qq_target_type group)"
    qq_target="$(nv N_QQ_TARGET qq_target '')"
    dc_en="$(nv N_DISCORD_ENABLED discord_enabled 0)"
    dc_hook="$(ns N_DISCORD_WEBHOOK_URL discord_webhook_url N_DISCORD_WEBHOOK_URL_CLEAR)"
    dc_cred="$(ns N_DISCORD_BOT_TOKEN discord_bot_token N_DISCORD_BOT_TOKEN_CLEAR)"
    dc_chan="$(nv N_DISCORD_CHANNEL_ID discord_channel_id '')"
    cb_en="$(nv N_CLAWBOT_ENABLED clawbot_enabled 0)"
    cb_cred="$(ns N_CLAWBOT_TOKEN clawbot_token N_CLAWBOT_TOKEN_CLEAR)"
    cb_target="$(nv N_CLAWBOT_TARGET clawbot_target '')"
    cb_ctx="$(ns N_CLAWBOT_CONTEXT_TOKEN clawbot_context_token N_CLAWBOT_CONTEXT_TOKEN_CLEAR)"
    wc_en="$(nv N_WECOM_ENABLED wecom_enabled 0)"
    wc_hook="$(ns N_WECOM_WEBHOOK_URL wecom_webhook_url N_WECOM_WEBHOOK_URL_CLEAR)"
    dt_en="$(nv N_DINGTALK_ENABLED dingtalk_enabled 0)"
    dt_hook="$(ns N_DINGTALK_WEBHOOK_URL dingtalk_webhook_url N_DINGTALK_WEBHOOK_URL_CLEAR)"
    dt_kw="$(nv N_DINGTALK_KEYWORD dingtalk_keyword '')"
    dt_cred="$(ns N_DINGTALK_SECRET dingtalk_secret N_DINGTALK_SECRET_CLEAR)"
    fs_en="$(nv N_FEISHU_ENABLED feishu_enabled 0)"
    fs_hook="$(ns N_FEISHU_WEBHOOK_URL feishu_webhook_url N_FEISHU_WEBHOOK_URL_CLEAR)"
    fs_cred="$(ns N_FEISHU_SECRET feishu_secret N_FEISHU_SECRET_CLEAR)"
    bk_en="$(nv N_BARK_ENABLED bark_enabled 0)"
    bk_cred="$(ns N_BARK_KEY bark_key N_BARK_KEY_CLEAR)"
    bk_server="$(nv N_BARK_SERVER bark_server '')"
    em_en="$(nv N_EMAIL_ENABLED email_enabled 0)"
    em_host="$(nv N_EMAIL_SMTP_HOST email_smtp_host '')"
    em_port="$(nv N_EMAIL_SMTP_PORT email_smtp_port '')"
    em_user="$(nv N_EMAIL_SMTP_USER email_smtp_user '')"
    em_cred="$(ns N_EMAIL_SMTP_PASS email_smtp_pass N_EMAIL_SMTP_PASS_CLEAR)"
    em_from="$(nv N_EMAIL_FROM email_from '')"
    em_to="$(nv N_EMAIL_TO email_to '')"
    em_sec="$(nv N_EMAIL_SMTP_SECURITY email_smtp_security auto)"
    for v in "$wh_en" "$tg_en" "$pp_en" "$qq_en" "$dc_en" "$cb_en" "$wc_en" \
             "$dt_en" "$fs_en" "$bk_en" "$em_en"; do
        case "$v" in 0|1) ;; *) echo "开关只能是 0/1"; return 1 ;; esac
    done
    # 每个值都不许换行（密钥也一样）
    for v in "$wh_url" "$tg_cred" "$tg_chat" "$pp_cred" "$qq_appid" "$qq_cred" \
             "$qq_target" "$dc_hook" "$dc_cred" "$dc_chan" "$cb_cred" \
             "$cb_target" "$cb_ctx" "$wc_hook" "$dt_hook" "$dt_kw" "$dt_cred" \
             "$fs_hook" "$fs_cred" "$bk_cred" "$bk_server" "$em_host" \
             "$em_user" "$em_cred" "$em_from" "$em_to"; do
        nv_no_newline "$v" "配置值" || return 1
    done
    nv_url "$wh_url" "Webhook 地址" || return 1
    nv_need "$wh_en" "$wh_url" "开 Webhook 前先填地址" || return 1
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
    nv_need "$tg_en" "$tg_cred" "开 Telegram 前先填 Bot Token" || return 1
    nv_need "$tg_en" "$tg_chat" "开 Telegram 前先填 Chat ID" || return 1
    if [ -n "$pp_cred" ]; then
        case "$pp_cred" in *[!A-Za-z0-9_-]*) echo "PushPlus Token 格式不对"; return 1 ;; esac
    fi
    nv_need "$pp_en" "$pp_cred" "开 PushPlus 前先填 Token" || return 1
    # QQ 官方 Bot
    nv_id "$qq_appid" "QQ AppID" || return 1
    case "$qq_type" in group|user) ;; *) echo "QQ 目标类型只能选群或用户"; return 1 ;; esac
    nv_id "$qq_target" "QQ 目标 openid" || return 1
    nv_need "$qq_en" "$qq_appid" "开 QQ 前先填 AppID" || return 1
    nv_need "$qq_en" "$qq_cred" "开 QQ 前先填 AppSecret" || return 1
    nv_need "$qq_en" "$qq_target" "开 QQ 前先填目标 openid" || return 1
    # Discord：webhook 或 bot token+channel，二选一配齐
    nv_url "$dc_hook" "Discord Webhook 地址" || return 1
    nv_id "$dc_chan" "Discord Channel ID" || return 1
    if [ "$dc_en" = "1" ] && [ -z "$dc_hook" ]; then
        [ -n "$dc_cred" ] || { echo "开 Discord 前先填 Webhook 地址，或 Bot Token + Channel ID"; return 1; }
        [ -n "$dc_chan" ] || { echo "Discord 用 Bot Token 时还要填 Channel ID"; return 1; }
    fi
    # 微信龙虾 ClawBot
    case "$cb_target" in *[[:space:]\'\"\<\>]*) echo "ClawBot 目标格式不对"; return 1 ;; esac
    nv_need "$cb_en" "$cb_cred" "开微信 ClawBot 前先填 Token" || return 1
    nv_need "$cb_en" "$cb_target" "开微信 ClawBot 前先填目标用户 ID" || return 1
    # 企业微信 / 钉钉 / 飞书 webhook
    nv_url "$wc_hook" "企业微信 Webhook 地址" || return 1
    nv_need "$wc_en" "$wc_hook" "开企业微信前先填 Webhook 地址" || return 1
    nv_url "$dt_hook" "钉钉 Webhook 地址" || return 1
    nv_need "$dt_en" "$dt_hook" "开钉钉前先填 Webhook 地址" || return 1
    nv_url "$fs_hook" "飞书 Webhook 地址" || return 1
    nv_need "$fs_en" "$fs_hook" "开飞书前先填 Webhook 地址" || return 1
    # Bark
    case "$bk_cred" in *[[:space:]\'\"\<\>/]*) echo "Bark Key 格式不对"; return 1 ;; esac
    nv_url "$bk_server" "Bark 服务器地址" || return 1
    nv_need "$bk_en" "$bk_cred" "开 Bark 前先填 Key" || return 1
    # 邮件 SMTP
    if [ -n "$em_host" ]; then
        case "$em_host" in *[!A-Za-z0-9.-]*|.*|*..*) echo "SMTP 服务器格式不对"; return 1 ;; esac
    fi
    if [ -n "$em_port" ]; then
        case "$em_port" in *[!0-9]*) echo "SMTP 端口要是数字"; return 1 ;; esac
        if [ "$em_port" -lt 1 ] || [ "$em_port" -gt 65535 ]; then
            echo "SMTP 端口要在 1-65535"; return 1
        fi
    fi
    case "$em_sec" in auto|ssl|starttls|none) ;; *) echo "SMTP 加密方式不对"; return 1 ;; esac
    case "$em_user" in *[[:space:]\'\"\<\>]*) echo "SMTP 用户名格式不对"; return 1 ;; esac
    nv_email "$em_from" "发件邮箱" || return 1
    if [ -n "$em_to" ]; then
        _rest="$em_to"
        while [ -n "$_rest" ]; do
            case "$_rest" in
                *,*) _one="${_rest%%,*}"; _rest="${_rest#*,}" ;;
                *) _one="$_rest"; _rest="" ;;
            esac
            _one="$(printf '%s' "$_one" | sed 's/^ *//; s/ *$//')"
            [ -n "$_one" ] || { echo "收件邮箱格式不对"; return 1; }
            nv_email "$_one" "收件邮箱" || return 1
        done
    fi
    nv_need "$em_en" "$em_host" "开邮件前先填 SMTP 服务器" || return 1
    nv_need "$em_en" "$em_from" "开邮件前先填发件邮箱" || return 1
    nv_need "$em_en" "$em_to" "开邮件前先填收件邮箱" || return 1
    if [ "$em_en" = "1" ] && [ -n "$em_user" ] && [ -z "$em_cred" ]; then
        echo "填了 SMTP 用户名还要填密码（或授权码）"; return 1
    fi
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
        printf 'qq_enabled=%s\n' "$qq_en"
        printf 'qq_appid=%s\n' "$qq_appid"
        printf 'qq_secret=%s\n' "$qq_cred"
        printf 'qq_target_type=%s\n' "$qq_type"
        printf 'qq_target=%s\n' "$qq_target"
        printf 'discord_enabled=%s\n' "$dc_en"
        printf 'discord_webhook_url=%s\n' "$dc_hook"
        printf 'discord_bot_token=%s\n' "$dc_cred"
        printf 'discord_channel_id=%s\n' "$dc_chan"
        printf 'clawbot_enabled=%s\n' "$cb_en"
        printf 'clawbot_token=%s\n' "$cb_cred"
        printf 'clawbot_target=%s\n' "$cb_target"
        printf 'clawbot_context_token=%s\n' "$cb_ctx"
        printf 'wecom_enabled=%s\n' "$wc_en"
        printf 'wecom_webhook_url=%s\n' "$wc_hook"
        printf 'dingtalk_enabled=%s\n' "$dt_en"
        printf 'dingtalk_webhook_url=%s\n' "$dt_hook"
        printf 'dingtalk_keyword=%s\n' "$dt_kw"
        printf 'dingtalk_secret=%s\n' "$dt_cred"
        printf 'feishu_enabled=%s\n' "$fs_en"
        printf 'feishu_webhook_url=%s\n' "$fs_hook"
        printf 'feishu_secret=%s\n' "$fs_cred"
        printf 'bark_enabled=%s\n' "$bk_en"
        printf 'bark_key=%s\n' "$bk_cred"
        printf 'bark_server=%s\n' "$bk_server"
        printf 'email_enabled=%s\n' "$em_en"
        printf 'email_smtp_host=%s\n' "$em_host"
        printf 'email_smtp_port=%s\n' "$em_port"
        printf 'email_smtp_user=%s\n' "$em_user"
        printf 'email_smtp_pass=%s\n' "$em_cred"
        printf 'email_from=%s\n' "$em_from"
        printf 'email_to=%s\n' "$em_to"
        printf 'email_smtp_security=%s\n' "$em_sec"
    } > "$tmp" || { rm -f "$tmp"; echo "写入失败"; return 1; }
    chmod 600 "$tmp" && mv "$tmp" "$NOTIFY_CONF" && chmod 600 "$NOTIFY_CONF" \
        || { echo "写入失败（权限？）"; return 1; }
    echo "提醒通道已保存"
}
notify_configured() { # notify_configured <通道>
    case "$1" in
        webhook) [ -n "$(notify_get webhook_url '')" ] ;;
        telegram) [ -n "$(notify_get telegram_bot_token '')" ] \
            && [ -n "$(notify_get telegram_chat_id '')" ] ;;
        pushplus) [ -n "$(notify_get pushplus_token '')" ] ;;
        qq) [ -n "$(notify_get qq_appid '')" ] \
            && [ -n "$(notify_get qq_secret '')" ] \
            && [ -n "$(notify_get qq_target '')" ] ;;
        discord) [ -n "$(notify_get discord_webhook_url '')" ] \
            || { [ -n "$(notify_get discord_bot_token '')" ] \
                 && [ -n "$(notify_get discord_channel_id '')" ]; } ;;
        clawbot) [ -n "$(notify_get clawbot_token '')" ] \
            && [ -n "$(notify_get clawbot_target '')" ] ;;
        wecom) [ -n "$(notify_get wecom_webhook_url '')" ] ;;
        dingtalk) [ -n "$(notify_get dingtalk_webhook_url '')" ] ;;
        feishu) [ -n "$(notify_get feishu_webhook_url '')" ] ;;
        bark) [ -n "$(notify_get bark_key '')" ] ;;
        email) [ -n "$(notify_get email_smtp_host '')" ] \
            && [ -n "$(notify_get email_from '')" ] \
            && [ -n "$(notify_get email_to '')" ] ;;
        *) return 1 ;;
    esac
}
# curl 配置文件里双引号字符串的转义
k_escape() { # 转义反斜杠/引号，换行变 \n（Telegram 文本进配置行靠它）
    printf '%s' "$1" | awk 'BEGIN{ORS=""}
        { if (NR>1) printf "\\n";
          gsub(/\\/,"\\\\"); gsub(/"/,"\\\""); gsub(/\t/,"\\t"); gsub(/\r/,"");
          printf "%s", $0 }'
}
# nfy_curl <curl配置文本> <请求体或空>：结果放全局 out/rc。
# 配置（含密钥）写 600 临时文件用完删，请求体走 stdin，密钥不进参数。
nfy_curl() {
    _cfg="$(mktemp "${TMPDIR:-/tmp}/rr-notify.XXXXXX" 2>/dev/null)" \
        || _cfg="${TMPDIR:-/tmp}/rr-notify.$$"
    printf '%s\n' "$1" > "$_cfg" && chmod 600 "$_cfg"
    if [ -n "$2" ]; then
        out="$(printf '%s' "$2" | "$CURL_BIN" -sS -m 15 -K "$_cfg" \
            --data-binary @- -w '\n%{http_code}' 2>&1)"; rc=$?
    else
        out="$(printf '' | "$CURL_BIN" -sS -m 15 -K "$_cfg" \
            -w '\n%{http_code}' 2>&1)"; rc=$?
    fi
    rm -f "$_cfg"
}
# base64（Bark/邮件主题/签名/微信 UIN 用）：优先 base64，其次 openssl
b64_encode() {
    if command -v base64 >/dev/null 2>&1; then
        printf '%s' "$1" | base64 2>/dev/null | tr -d '\n'
    elif command -v openssl >/dev/null 2>&1; then
        printf '%s' "$1" | openssl base64 -A 2>/dev/null
    else
        printf ''
    fi
}
# hmac_sha256_b64 <密钥> <消息>：钉钉/飞书加签用，缺 openssl 回空
hmac_sha256_b64() {
    command -v openssl >/dev/null 2>&1 || { printf ''; return; }
    printf '%s' "$2" | openssl dgst -sha256 -hmac "$1" -binary 2>/dev/null \
        | { if command -v base64 >/dev/null 2>&1; then base64 | tr -d '\n';
            else openssl base64 -A; fi; }
}
url_encode() { # 只编码签名里会出现的 +/= 和空白
    printf '%s' "$1" | sed 's/+/%2B/g; s/\//%2F/g; s/=/%3D/g; s/ /%20/g'
}
rand_hex() { # 随机十六进制（微信 client_id 用），busybox 无 od 走 uuid/md5
    t="$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-')"
    [ -n "$t" ] || t="$(head -c 32 /dev/urandom 2>/dev/null | md5sum 2>/dev/null | awk '{print $1}')"
    [ -n "$t" ] || t="$(sha256_of "$(date +%s 2>/dev/null)-$$")"
    printf '%s' "$t"
}
# notify_send <通道> <标题> <内容>：打印结果，rc=0 成功。
# 测试发送不看开关（配好先测、测通再开），正式提醒由调用方查开关。
notify_send() {
    ch="$1"; title="$2"; content="$3"
    command -v "$CURL_BIN" >/dev/null 2>&1 || { echo "缺 curl，没法发送"; return 1; }
    notify_configured "$ch" || { echo "这个通道还没配好"; return 1; }
    text="$title
$content"
    secrets=""
    out=""; rc=0
    case "$ch" in
        webhook)
            url="$(notify_get webhook_url '')"
            payload="{\"title\":\"$(json_escape "$title")\",\"content\":\"$(json_escape "$content")\",\"source\":\"RuiNyanRouter\"}"
            nfy_curl "url = \"$(k_escape "$url")\"
header = \"Content-Type: application/json\"" "$payload"
            ;;
        telegram)
            secret="$(notify_get telegram_bot_token '')"; secrets="$secret"
            # 表单走 stdin 的 data-urlencode 配置行，密钥只在配置 URL 里
            nfy_curl "url = \"https://api.telegram.org/bot$(k_escape "$secret")/sendMessage\"
data-urlencode = \"chat_id=$(k_escape "$(notify_get telegram_chat_id '')")\"
data-urlencode = \"text=$(k_escape "$text")\"" ""
            ;;
        pushplus)
            secret="$(notify_get pushplus_token '')"; secrets="$secret"
            payload="{\"token\":\"$(json_escape "$secret")\",\"title\":\"$(json_escape "$title")\",\"content\":\"$(json_escape "$content")\"}"
            nfy_curl "url = \"https://www.pushplus.plus/send\"
header = \"Content-Type: application/json\"" "$payload"
            ;;
        qq)
            # QQ 官方 Bot：先用 AppID/AppSecret 换 access_token，再发
            # 群（v2/groups）或用户（v2/users）主动消息。主动消息受
            # 平台频次/窗口限制，机器人须已在群里或用户已加机器人。
            secret="$(notify_get qq_secret '')"; secrets="$secret"
            payload="{\"appId\":\"$(json_escape "$(notify_get qq_appid '')")\",\"clientSecret\":\"$(json_escape "$secret")\"}"
            nfy_curl "url = \"https://bots.qq.com/app/getAppAccessToken\"
header = \"Content-Type: application/json\"" "$payload"
            token="$(printf '%s' "$out" | sed -n 's/.*"access_token"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
            if [ "$rc" != "0" ] || [ -z "$token" ]; then
                echo "QQ 换 access_token 失败（检查 AppID/AppSecret）"
                return 1
            fi
            secrets="$secrets
$token"
            if [ "$(notify_get qq_target_type group)" = "user" ]; then
                url="https://api.sgroup.qq.com/v2/users/$(notify_get qq_target '')/messages"
            else
                url="https://api.sgroup.qq.com/v2/groups/$(notify_get qq_target '')/messages"
            fi
            payload="{\"content\":\"$(json_escape "$text")\",\"msg_type\":0}"
            nfy_curl "url = \"$(k_escape "$url")\"
header = \"Content-Type: application/json\"
header = \"Authorization: QQBot $(k_escape "$token")\"" "$payload"
            ;;
        discord)
            hook="$(notify_get discord_webhook_url '')"
            payload="{\"content\":\"$(json_escape "**$title**
$content")\"}"
            if [ -n "$hook" ]; then
                secrets="$hook"
                nfy_curl "url = \"$(k_escape "$hook")\"
header = \"Content-Type: application/json\"" "$payload"
            else
                secret="$(notify_get discord_bot_token '')"; secrets="$secret"
                url="https://discord.com/api/v10/channels/$(notify_get discord_channel_id '')/messages"
                nfy_curl "url = \"$(k_escape "$url")\"
header = \"Content-Type: application/json\"
header = \"Authorization: Bot $(k_escape "$secret")\"" "$payload"
            fi
            ;;
        clawbot)
            # 微信龙虾 ClawBot（iLink）：bot_token + 目标用户 ID。
            # context_token 可选（对方最近一条消息带的，主动发常要它）。
            secret="$(notify_get clawbot_token '')"; secrets="$secret"
            ctx="$(notify_get clawbot_context_token '')"
            [ -n "$ctx" ] && secrets="$secrets
$ctx"
            uin="$(b64_encode "$(date +%s)$$")"
            payload="{\"msg\":{\"from_user_id\":\"\",\"to_user_id\":\"$(json_escape "$(notify_get clawbot_target '')")\",\"client_id\":\"$(rand_hex)\",\"message_type\":2,\"message_state\":2,\"item_list\":[{\"type\":1,\"text_item\":{\"text\":\"$(json_escape "$text")\"}}]"
            [ -n "$ctx" ] && payload="$payload,\"context_token\":\"$(json_escape "$ctx")\""
            payload="$payload},\"base_info\":{\"channel_version\":\"2.4.10\",\"bot_agent\":\"RuiNyanRouter/1.0\"}}"
            nfy_curl "url = \"https://ilinkai.weixin.qq.com/ilink/bot/sendmessage\"
header = \"Content-Type: application/json\"
header = \"AuthorizationType: ilink_bot_token\"
header = \"Authorization: Bearer $(k_escape "$secret")\"
header = \"iLink-App-Id: bot\"
header = \"iLink-App-ClientVersion: 132106\"
header = \"X-WECHAT-UIN: $(k_escape "$uin")\"" "$payload"
            ;;
        wecom)
            hook="$(notify_get wecom_webhook_url '')"; secrets="$hook"
            payload="{\"msgtype\":\"text\",\"text\":{\"content\":\"$(json_escape "$text")\"}}"
            nfy_curl "url = \"$(k_escape "$hook")\"
header = \"Content-Type: application/json\"" "$payload"
            ;;
        dingtalk)
            hook="$(notify_get dingtalk_webhook_url '')"; secrets="$hook"
            kw="$(notify_get dingtalk_keyword '')"
            dtext="$text"
            # 关键词安全设置：内容里必须含关键词，缺了自动带上
            case "$dtext" in *"$kw"*) ;; *) [ -n "$kw" ] && dtext="【$kw】$dtext" ;; esac
            dsecret="$(notify_get dingtalk_secret '')"
            if [ -n "$dsecret" ]; then
                secrets="$secrets
$dsecret"
                ts="$(date +%s)000"
                sign="$(hmac_sha256_b64 "$dsecret" "$ts
$dsecret")"
                [ -n "$sign" ] || { echo "钉钉加签需要 openssl，路由器上没有"; return 1; }
                case "$hook" in *\?*) hook="$hook&timestamp=$ts&sign=$(url_encode "$sign")" ;;
                    *) hook="$hook?timestamp=$ts&sign=$(url_encode "$sign")" ;; esac
            fi
            payload="{\"msgtype\":\"text\",\"text\":{\"content\":\"$(json_escape "$dtext")\"}}"
            nfy_curl "url = \"$(k_escape "$hook")\"
header = \"Content-Type: application/json\"" "$payload"
            ;;
        feishu)
            hook="$(notify_get feishu_webhook_url '')"; secrets="$hook"
            fsecret="$(notify_get feishu_secret '')"
            payload="{\"msg_type\":\"text\",\"content\":{\"text\":\"$(json_escape "$text")\"}}"
            if [ -n "$fsecret" ]; then
                secrets="$secrets
$fsecret"
                ts="$(date +%s)"
                sign="$(hmac_sha256_b64 "$ts
$fsecret" "")"
                [ -n "$sign" ] || { echo "飞书加签需要 openssl，路由器上没有"; return 1; }
                payload="{\"timestamp\":\"$ts\",\"sign\":\"$(json_escape "$sign")\",\"msg_type\":\"text\",\"content\":{\"text\":\"$(json_escape "$text")\"}}"
            fi
            nfy_curl "url = \"$(k_escape "$hook")\"
header = \"Content-Type: application/json\"" "$payload"
            ;;
        bark)
            secret="$(notify_get bark_key '')"; secrets="$secret"
            server="$(notify_get bark_server '')"
            [ -n "$server" ] || server="https://api.day.app"
            server="$(printf '%s' "$server" | sed 's:/*$::')"
            payload="{\"device_key\":\"$(json_escape "$secret")\",\"title\":\"$(json_escape "$title")\",\"body\":\"$(json_escape "$content")\",\"group\":\"RuiNyanRouter\"}"
            nfy_curl "url = \"$(k_escape "$server")/push\"
header = \"Content-Type: application/json\"" "$payload"
            ;;
        email)
            # curl SMTP：465 隐式 TLS、587 STARTTLS（auto 按端口猜），
            # 加密方式可手动选。密码只进 600 配置文件。
            host="$(notify_get email_smtp_host '')"
            port="$(notify_get email_smtp_port '')"
            sec="$(notify_get email_smtp_security auto)"
            if [ "$sec" = "auto" ]; then
                case "$port" in 465) sec="ssl" ;; 587) sec="starttls" ;;
                    *) if [ -n "$(notify_get email_smtp_user '')" ]; then sec="starttls"; else sec="none"; fi ;;
                esac
            fi
            [ -n "$port" ] || { if [ "$sec" = "ssl" ]; then port=465; else port=587; fi; }
            if [ "$sec" = "ssl" ]; then scheme="smtps"; else scheme="smtp"; fi
            cfg="url = \"$scheme://$host:$port\""
            [ "$sec" = "starttls" ] && cfg="$cfg
ssl-reqd"
            euser="$(notify_get email_smtp_user '')"
            if [ -n "$euser" ]; then
                secret="$(notify_get email_smtp_pass '')"; secrets="$secret"
                cfg="$cfg
user = \"$(k_escape "$euser:$secret")\""
            fi
            cfg="$cfg
mail-from = \"<$(k_escape "$(notify_get email_from '')")>\""
            _rest="$(notify_get email_to '')"
            while [ -n "$_rest" ]; do
                case "$_rest" in
                    *,*) _one="${_rest%%,*}"; _rest="${_rest#*,}" ;;
                    *) _one="$_rest"; _rest="" ;;
                esac
                _one="$(printf '%s' "$_one" | sed 's/^ *//; s/ *$//')"
                [ -n "$_one" ] && cfg="$cfg
mail-rcpt = \"<$(k_escape "$_one")>\""
            done
            cfg="$cfg
upload-file = \"-\""
            subj_b64="$(b64_encode "$title")"
            if [ -n "$subj_b64" ]; then subj="=?UTF-8?B?$subj_b64?="; else subj="$title"; fi
            # 可读邮件：标题作主题（UTF-8 编码头），正文标题/内容/落款分行，
            # 纯文本不带 JSON；测试邮件走同一排版
            payload="From: <$(notify_get email_from '')>
To: $(notify_get email_to '')
Subject: $subj
Date: $(date '+%a, %d %b %Y %H:%M:%S %z' 2>/dev/null)
MIME-Version: 1.0
Content-Type: text/plain; charset=utf-8
Content-Transfer-Encoding: 8bit

$title

$content

—— RuiNyanRouter 路由器提醒
"
            nfy_curl "$cfg" "$payload"
            if [ "$rc" != "0" ]; then
                echo "邮件发送失败（curl 退出码 $rc，检查 SMTP 服务器/端口/加密/授权码）"
                return 1
            fi
            echo "已发送（SMTP）"
            return 0
            ;;
        *) echo "未知通道：$ch"; return 1 ;;
    esac
    code="$(printf '%s' "$out" | tail -n 1)"
    body="$(printf '%s' "$out" | sed '$d' | head -c 300)"
    # 回显里若带密钥（服务端报错可能回带），逐个打码再出
    printf '%s\n' "$secrets" | while IFS= read -r s; do
        [ -n "$s" ] || continue
        body="$(printf '%s' "$body" | awk -v s="$s" '
            { while ((i=index($0,s))>0) $0=substr($0,1,i-1) "***" substr($0,i+length(s)); print }')"
        printf '%s' "$body" > "${TMPDIR:-/tmp}/rr-notify-body.$$"
    done
    [ -f "${TMPDIR:-/tmp}/rr-notify-body.$$" ] && {
        body="$(cat "${TMPDIR:-/tmp}/rr-notify-body.$$")"
        rm -f "${TMPDIR:-/tmp}/rr-notify-body.$$"
    }
    if [ "$rc" != "0" ]; then echo "发送失败（curl 退出码 $rc）：$body"; return 1; fi
    case "$code" in 2*) ;; *) echo "发送失败（HTTP $code）：$body"; return 1 ;; esac
    case "$ch" in
        telegram) case "$body" in *'"ok":true'*|*'"ok": true'*) ;; \
            *) echo "Telegram 返回异常：$body"; return 1 ;; esac ;;
        pushplus|bark) case "$body" in *'"code":200'*|*'"code": 200'*) ;; \
            *) echo "返回异常：$body"; return 1 ;; esac ;;
        qq) case "$body" in *'"id"'*|*'"timestamp"'*) ;; \
            *) echo "QQ 返回异常（主动消息可能被平台限制）：$body"; return 1 ;; esac ;;
        clawbot) case "$body" in ''|*'"ret":0'*|*'"ret": 0'*) ;; \
            *) echo "微信 ClawBot 返回异常：$body"; return 1 ;; esac ;;
        wecom|dingtalk) case "$body" in *'"errcode":0'*|*'"errcode": 0'*) ;; \
            *) echo "返回异常：$body"; return 1 ;; esac ;;
        feishu) case "$body" in *'"code":0'*|*'"code": 0'*|*'"StatusCode":0'*) ;; \
            *) echo "飞书返回异常：$body"; return 1 ;; esac ;;
    esac
    echo "已发送（HTTP $code）"
}
# notify_send_enabled <标题> <内容>：开了开关且配好的通道都发，
# 一个失败不挡其余；全部成功（或没通道开）rc=0，有失败 rc=1。
notify_send_enabled() {
    _fail=0
    for _ch in $NOTIFY_CHANNELS; do
        [ "$(notify_get "${_ch}_enabled" 0)" = "1" ] || continue
        notify_configured "$_ch" || continue
        notify_send "$_ch" "$1" "$2" >/dev/null 2>&1 || _fail=1
    done
    return $_fail
}

# ---------- 统一表单校验（datatype）----------
# validate_value <类型> <值>：ok rc=0；不合法打印原因 rc=1。
# 类型：port web-port ipv4 ipv6 cidr mac hostname domain url email
#       bool uint uint:min:max int:min:max time ssid password text:N
#       chat-id channel-id select:a,b,c
# 前端 index.html 有同名同规则的 JS 版做即时提示，服务端这份是最终把关。
validate_value() {
    _vt="$1"; _vv="$2"
    case "$_vv" in *"
"*) echo "不能带换行"; return 1 ;; esac
    case "$_vt" in
        port)
            case "$_vv" in ''|*[!0-9]*) echo "端口须是数字"; return 1 ;; esac
            [ "$_vv" -ge 1 ] && [ "$_vv" -le 65535 ] || { echo "端口须在 1-65535"; return 1; } ;;
        web-port)
            valid_web_port "$_vv" || { echo "端口须是 1024-65535 的数字"; return 1; } ;;
        ipv4)
            printf '%s' "$_vv" | awk -F. 'NF==4{for(i=1;i<=4;i++){if($i!~/^[0-9]+$/||$i>255)exit 1;if(length($i)>1&&substr($i,1,1)=="0")exit 1}exit 0}{exit 1}' \
                || { echo "IPv4 地址不合法"; return 1; } ;;
        ipv6)
            case "$_vv" in *[!0-9A-Fa-f:.]*|'') echo "IPv6 地址不合法"; return 1 ;; esac
            case "$_vv" in *:*) ;; *) echo "IPv6 地址不合法"; return 1 ;; esac
            case "$_vv" in *:::*|.*|*.) echo "IPv6 地址不合法"; return 1 ;; esac ;;
        cidr)
            _ip="${_vv%/*}"; _pfx="${_vv##*/}"
            [ "$_ip" != "$_vv" ] || { echo "CIDR 须写成 地址/前缀，如 192.168.31.0/24"; return 1; }
            case "$_pfx" in ''|*[!0-9]*) echo "CIDR 前缀须是数字"; return 1 ;; esac
            if validate_value ipv4 "$_ip" >/dev/null 2>&1; then
                [ "$_pfx" -le 32 ] || { echo "IPv4 CIDR 前缀须在 0-32"; return 1; }
            elif validate_value ipv6 "$_ip" >/dev/null 2>&1; then
                [ "$_pfx" -le 128 ] || { echo "IPv6 CIDR 前缀须在 0-128"; return 1; }
            else echo "CIDR 地址部分不合法"; return 1; fi ;;
        mac)
            printf '%s' "$_vv" | grep -qiE '^([0-9a-f]{2}:){5}[0-9a-f]{2}$' \
                || { echo "MAC 须是 aa:bb:cc:dd:ee:ff 形式"; return 1; } ;;
        hostname|domain)
            [ -n "$_vv" ] && [ "${#_vv}" -le 253 ] || { echo "域名不合法"; return 1; }
            printf '%s' "$_vv" | grep -qE '^[A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?(\.[A-Za-z0-9_]([A-Za-z0-9_-]*[A-Za-z0-9_])?)*$' \
                || { echo "域名不合法"; return 1; } ;;
        url)
            case "$_vv" in http://*|https://*) ;; *) echo "地址须以 http:// 或 https:// 开头"; return 1 ;; esac
            case "$_vv" in *' '*|*'"'*|*'<'*|*'>'*) echo "地址里不能有空格或引号"; return 1 ;; esac
            _host="$(printf '%s' "$_vv" | sed 's#^[a-z]*://##; s#[:/?].*##')"
            [ -n "$_host" ] || { echo "地址缺主机名"; return 1; }
            validate_value hostname "$_host" >/dev/null 2>&1 \
                || validate_value ipv4 "$_host" >/dev/null 2>&1 \
                || { echo "地址主机名不合法"; return 1; } ;;
        email)
            printf '%s' "$_vv" | grep -qE '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' \
                || { echo "邮箱不合法"; return 1; } ;;
        bool)
            case "$_vv" in 0|1|true|false|on|off) ;; *) echo "只能是 0/1"; return 1 ;; esac ;;
        uint)
            case "$_vv" in ''|*[!0-9]*) echo "须是非负整数"; return 1 ;; esac ;;
        uint:*)
            _rest="${_vt#uint:}"; _min="${_rest%%:*}"; _max="${_rest##*:}"
            case "$_vv" in ''|*[!0-9]*) echo "须是 $_min-$_max 的整数"; return 1 ;; esac
            [ "$_vv" -ge "$_min" ] && [ "$_vv" -le "$_max" ] \
                || { echo "须在 $_min-$_max 之间"; return 1; } ;;
        int:*)
            _rest="${_vt#int:}"; _min="${_rest%%:*}"; _max="${_rest##*:}"
            case "$_vv" in -*) _abs="${_vv#-}" ;; *) _abs="$_vv" ;; esac
            case "$_abs" in ''|*[!0-9]*) echo "须是 $_min-$_max 的整数"; return 1 ;; esac
            [ "$_vv" -ge "$_min" ] && [ "$_vv" -le "$_max" ] \
                || { echo "须在 $_min-$_max 之间"; return 1; } ;;
        time)
            printf '%s' "$_vv" | grep -qE '^([01][0-9]|2[0-3]):[0-5][0-9]$' \
                || { echo "时间须是 HH:MM（24 小时）"; return 1; } ;;
        ssid)
            [ -n "$_vv" ] && [ "${#_vv}" -le 32 ] || { echo "SSID 须是 1-32 字符"; return 1; } ;;
        password)
            [ "${#_vv}" -ge 6 ] || { echo "密码至少 6 位"; return 1; } ;;
        text:*)
            _max="${_vt#text:}"
            [ "${#_vv}" -le "$_max" ] || { echo "太长了（上限 $_max 字符）"; return 1; } ;;
        chat-id)
            case "$_vv" in
                @*) printf '%s' "$_vv" | grep -qE '^@[A-Za-z0-9_]{4,}$' || { echo "Chat ID 格式不对"; return 1; } ;;
                -*) case "${_vv#-}" in ''|*[!0-9]*) echo "Chat ID 格式不对"; return 1 ;; esac ;;
                ''|*[!0-9]*) echo "Chat ID 格式不对"; return 1 ;;
            esac ;;
        channel-id)
            case "$_vv" in ''|*[!0-9]*) echo "频道 ID 须是数字"; return 1 ;; esac ;;
        select:*)
            _opts=",${_vt#select:},"
            case "$_opts" in *,"$_vv",*) ;; *) echo "只能选：${_vt#select:}"; return 1 ;; esac ;;
        *) echo "未知校验类型 $_vt"; return 1 ;;
    esac
    return 0
}
# validate_optional <类型> <值>：空值放行（留空不改/可选字段）
validate_optional() {
    [ -n "$2" ] || return 0
    validate_value "$1" "$2"
}

# ---------- 只读账号 ----------
# 管理员密码 password_sha256；只读密码 readonly_password_sha256，
# 两者不能相同（相同就分不清角色）。只读会话只能看、不能改，
# 服务端 api.sh 按角色拦写操作，前端禁用只是提示层。
readonly_enabled() { [ -n "$(cfg_get_from "$WEB_CONF" readonly_password_sha256 '')" ]; }
set_readonly_password() { # set_readonly_password <新密码>（管理员会话/SSH 调用）
    validate_value password "$1" || return 1
    [ "$(sha256_of "$1")" != "$(cfg_get_from "$WEB_CONF" password_sha256 '')" ] \
        || { echo "只读密码不能和管理员密码一样"; return 1; }
    cfg_set_in "$WEB_CONF" readonly_password_sha256 "$(sha256_of "$1")" \
        || { echo "写入配置失败（权限？）"; return 1; }
    echo "只读密码已设置，用它登录只能看不能改"
}
disable_readonly() {
    cfg_set_in "$WEB_CONF" readonly_password_sha256 "" \
        || { echo "写入配置失败（权限？）"; return 1; }
    echo "只读账号已关闭"
}

# ---------- 首次向导 ----------
# wizard_done=1 完成；新装（配置新建/默认密码）未完成时登录后弹向导，
# 老用户已改过密码又没标记的视为已完成、不打扰（配置页可重开）。
wizard_needed() {
    [ "$(cfg_get_from "$WEB_CONF" wizard_done '')" = "1" ] && return 1
    [ "$(cfg_get_from "$WEB_CONF" wizard_done '')" = "0" ] && return 0
    password_is_default
}
wizard_set() { # wizard_set <done 0|1> <step>
    case "$1" in 0|1) ;; *) echo "wizard done 只能是 0/1"; return 1 ;; esac
    validate_value uint:0:9 "${2:-0}" || return 1
    cfg_set_in "$WEB_CONF" wizard_done "$1" || return 1
    cfg_set_in "$WEB_CONF" wizard_step "${2:-0}" || return 1
    echo "向导状态已保存"
}
