#!/bin/sh
# 网页界面小接口（busybox httpd CGI）。只做固定动作，不拼自由命令。
# action=status|tools|config|set-port|login|logout|tailscale|change-password|
#        hosts|hosts-preview|hosts-save|hosts-rollback|hosts-apply|
#        hosts-system-search|home-host|
#        notify|notify-save|notify-test
set -u
WEB_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TOOLS_DIR="$(cd "$WEB_DIR/.." && pwd)"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
CONFIG="$CONFIG_DIR/web-ui.conf"
STATE_DIR="${RUINYAN_ROUTER_WEB_STATE:-/tmp/ruinyan-router}"
SESSION_FILE="$STATE_DIR/web-session"
CARD="${TAILSCALE_CARD:-$TOOLS_DIR/tailscale-card/tailscale-card.sh}"
# uhttpd 的 $0 可能不是文件系统路径，上面算出的卡片不存在时逐个回退
if [ ! -f "$CARD" ] && [ -n "${SCRIPT_FILENAME:-}" ]; then
    CARD="$(cd "$(dirname "$SCRIPT_FILENAME")/../../.." 2>/dev/null && pwd)/tailscale-card/tailscale-card.sh"
fi
[ -f "$CARD" ] || CARD="/data/ruinyan-router/tailscale-card/tailscale-card.sh"
DHCP_LEASES="${DHCP_LEASES:-/tmp/dhcp.leases}"
ARP_FILE="${ARP_FILE:-/proc/net/arp}"
PROC_MEMINFO="${PROC_MEMINFO:-/proc/meminfo}"
DATA_DIR="${RUINYAN_DATA_DIR:-/data}"

# 配置页逻辑与 web-ui.sh 共用 config-lib.sh；找不到时状态/登录照常，
# 配置类动作明确报错，不半瘫。
LIB=""
for cand in "$WEB_DIR/../config-lib.sh" "/data/ruinyan-router/web-ui/config-lib.sh"; do
    [ -f "$cand" ] && { LIB="$cand"; break; }
done
if [ -n "$LIB" ]; then
    # shellcheck disable=SC1090
    . "$LIB"
else
    cfg_get_from() {
        if [ -f "$1" ]; then
            v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"
            [ -n "$v" ] && { printf '%s\n' "$v"; return; }
        fi
        printf '%s\n' "$3"
    }
    sha256_of() {
        if command -v sha256sum >/dev/null 2>&1; then printf '%s' "$1" | sha256sum | awk '{print $1}';
        elif command -v openssl >/dev/null 2>&1; then printf '%s' "$1" | openssl dgst -sha256 | awk '{print $NF}';
        else printf ''; fi
    }
    json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\n' ' '; }
fi
cfg_get() { cfg_get_from "$CONFIG" "$1" "$2"; }
header_json() { printf 'Content-Type: application/json\r\n'; [ -n "${1:-}" ] && printf '%s\r\n' "$1"; printf '\r\n'; }
fail() { printf 'Status: %s\r\n' "$1"; header_json; printf '{"ok":false,"error":"%s"}\n' "$(json_escape "$2")"; exit 0; }
need_lib() { [ -n "$LIB" ] || fail 500 "config-lib.sh 缺失，配置功能不可用（重新部署 web-ui 目录）"; }
need_post() { [ "${REQUEST_METHOD:-GET}" = "POST" ] || fail 405 "这个动作要用 POST"; }

# 参数：QUERY_STRING + POST body，key=value& 解析，值做完整 URL 解码
#（hosts 多行内容/密码特殊字符都靠它）
BODY=""
if [ "${REQUEST_METHOD:-GET}" = "POST" ]; then
    len="${CONTENT_LENGTH:-0}"
    case "$len" in ''|*[!0-9]*) len=0 ;; esac
    [ "$len" -le 131072 ] || fail 413 "请求太大了"
    BODY="$(head -c "$len" 2>/dev/null || true)"
fi
PARAMS="${QUERY_STRING:-}&$BODY"
urldecode() {
    printf '%s' "$1" | awk 'BEGIN{ORS=""}
        function hexv(c){ return index("0123456789abcdef", tolower(c))-1 }
        { gsub(/\+/, " ")
          while (match($0, /%[0-9A-Fa-f][0-9A-Fa-f]/)) {
              code=hexv(substr($0,RSTART+1,1))*16+hexv(substr($0,RSTART+2,1))
              $0=substr($0,1,RSTART-1) sprintf("%c",code) substr($0,RSTART+3) }
          print }'
}
param() {
    raw="$(printf '%s' "$PARAMS" | tr '&' '\n' | sed -n "s/^$1=//p" | tail -n 1)"
    urldecode "$raw"
}
new_token() {
    # 小米 busybox 没 od、ash 没 $RANDOM（set -u 下引用未设变量还会
    # 杀子 shell，真机实测 token 变空），走 uuid/urandom+md5sum
    t="$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-')"
    [ -n "$t" ] || t="$(head -c 32 /dev/urandom 2>/dev/null | md5sum 2>/dev/null | awk '{print $1}')"
    [ -n "$t" ] || t="$(sha256_of "$(date +%s 2>/dev/null)-$$")"
    printf '%s' "$t"
}
authed() {
    [ -f "$SESSION_FILE" ] || return 1
    sess="$(cat "$SESSION_FILE" 2>/dev/null)"
    [ -n "$sess" ] || return 1
    case "; ${HTTP_COOKIE:-}" in *"; ruinyan_session=$sess"*) return 0 ;; *) return 1 ;; esac
}
bool_json() { [ "$1" = "1" ] && printf 'true' || printf 'false'; }
# 米家 hosts 只读区信息；没有该文件 exists=false，前端隐藏不报错
system_hosts_json() {
    sys="$(system_hosts_path)"
    if [ -n "$sys" ]; then
        printf '{"exists":true,"path":"%s","entries":%s}' \
            "$(json_escape "$sys")" "$(hosts_entry_count "$sys")"
    else
        printf '{"exists":false,"path":"","entries":0}'
    fi
}
# ruinyan.home 映射信息：局域网地址 + Tailscale 侧 MagicDNS/tailnet IP
home_host_json() { # home_host_json <实际端口>；有完成标记走缓存不探测
    info="$(home_host_info "$1")"
    printf '{"host":"ruinyan.home","state":"%s","lan_ip":"%s","our_ip":"%s","system_ip":"%s","applied":%s,"lan_url":"http://ruinyan.home:%s/","magicdns":"%s","tailnet_ip":"%s","subnet_route":"%s","tailscale_url":"%s"}' \
        "$(printf '%s' "$info" | cut -f1)" \
        "$(printf '%s' "$info" | cut -f2)" \
        "$(printf '%s' "$info" | cut -f3)" \
        "$(printf '%s' "$info" | cut -f4)" \
        "$(printf '%s' "$info" | cut -f5)" \
        "$1" \
        "$(json_escape "$(printf '%s' "$info" | cut -f6)")" \
        "$(printf '%s' "$info" | cut -f7)" \
        "$(printf '%s' "$info" | cut -f8)" \
        "$(ts_dns="$(printf '%s' "$info" | cut -f6)"; ts_ip="$(printf '%s' "$info" | cut -f7)"; \
           if [ -n "$ts_dns" ]; then printf 'http://%s:%s/' "$ts_dns" "$1"; \
           elif [ -n "$ts_ip" ]; then printf 'http://%s:%s/' "$ts_ip" "$1"; fi)"
}
# hosts_prepare_save 报告 -> duplicates/conflicts JSON 数组
cross_json() { # cross_json <报告> <dup|conflict>
    printf '%s\n' "$1" | awk -F '\t' -v kind="$2" '
        $1==kind {
            if (kind=="dup")
                printf "%s{\"domain\":\"%s\",\"ip\":\"%s\"}", (c++?",":""), $2, $3
            else
                printf "%s{\"domain\":\"%s\",\"ours\":\"%s\",\"system\":\"%s\"}", \
                    (c++?",":""), $2, $3, $4 }'
}

action="$(param action)"; [ -n "$action" ] || action=status

case "$action" in
    login)
        [ "$(cfg_get enabled 0)" = "1" ] || fail 403 "网页界面未启用"
        want="$(cfg_get password_sha256 '')"
        [ -n "$want" ] || fail 403 "还没设登录密码"
        [ "$(sha256_of "$(param password)")" = "$want" ] || fail 401 "密码不对"
        mkdir -p "$STATE_DIR"
        sess="$(new_token)"
        [ -n "$sess" ] || fail 500 "会话生成失败"
        printf '%s\n' "$sess" > "$SESSION_FILE"; chmod 600 "$SESSION_FILE"
        header_json "Set-Cookie: ruinyan_session=$sess; HttpOnly; Path=/; SameSite=Strict"
        printf '{"ok":true}\n'
        ;;
    logout)
        rm -f "$SESSION_FILE"
        header_json "Set-Cookie: ruinyan_session=; HttpOnly; Path=/; Max-Age=0"
        printf '{"ok":true}\n'
        ;;
    status|tools|config|set-port|tailscale|change-password|hosts|hosts-preview|hosts-save|hosts-rollback|hosts-apply|hosts-system-search|home-host|notify|notify-save|notify-test)
        authed || fail 401 "先登录"
        case "$action" in
            status)
                mem_total="$(awk '/^MemTotal:/{print $2}' "$PROC_MEMINFO" 2>/dev/null)"
                mem_avail="$(awk '/^MemAvailable:/{print $2}' "$PROC_MEMINFO" 2>/dev/null)"
                [ -n "$mem_avail" ] || mem_avail="$(awk '/^MemFree:/{print $2}' "$PROC_MEMINFO" 2>/dev/null)"
                flash="$(df -k "$DATA_DIR" 2>/dev/null | awk 'NR==2{print $2","$4}')"
                uptime_s="$(awk '{print int($1)}' /proc/uptime 2>/dev/null)"
                card_json="$(sh "$CARD" status --json 2>/dev/null || echo '{"form":"unknown"}')"
                # 设备名：租约主机名优先；没报主机名的（多是手机随机
                # MAC）本地没有别的来源（小米 devicelist 只有时间戳、
                # 无 mDNS、ubus 租约为空，真机核查过），按随机 MAC/
                # OUI 厂商/未知设备兜底不留空；ARP 里有但没租约的
                # （静态 IP 等）也并进来。
                devices="$(awk -v leases="$DHCP_LEASES" -v arp="$ARP_FILE" '
                    function vendor(mac,   oui) {
                        oui=toupper(substr(mac,1,8))
                        if (oui in V) return V[oui]
                        return "" }
                    function emit(mac, ip, name, source,   kind, vend, disp) {
                        vend=vendor(mac)
                        if (name!="" && name!="*") { kind="hostname"; disp=name }
                        else if (substr(mac,2,1) ~ /[26AaEe]/) {
                            kind="random"; disp="未知设备（随机MAC）" }
                        else if (vend!="") { kind="vendor"; disp=vend " 设备" }
                        else { kind="unknown"; disp="未知设备" }
                        gsub(/\\/,"\\\\",disp); gsub(/"/,"\\\"",disp)
                        printf "%s{\"mac\":\"%s\",\"ip\":\"%s\",\"name\":\"%s\",\"name_kind\":\"%s\",\"vendor\":\"%s\",\"source\":\"%s\"}",
                            (count++?",":""), mac, ip, disp, kind, vend, source }
                    BEGIN {
                        split("00:03:93 Apple|00:0A:27 Apple|3C:07:54 Apple|AC:DE:48 Apple|" \
                          "00:12:47 Samsung|5C:3C:27 Samsung|00:E0:FC Huawei|48:DB:50 Huawei|" \
                          "64:09:80 Xiaomi|78:11:DC Xiaomi|F8:A4:5F Xiaomi|50:C7:BF TP-Link|" \
                          "64:66:B3 TP-Link|00:1B:21 Intel|3C:FD:FE Intel|8C:8D:28 Intel|" \
                          "00:E0:4C Realtek|24:0A:C4 Espressif|30:AE:A4 Espressif|84:CC:A8 Espressif|" \
                          "B8:27:EB Raspberry Pi|DC:A6:32 Raspberry Pi|E4:5F:01 Raspberry Pi|" \
                          "3C:5A:B4 Google|F4:F5:D8 Google|00:FC:8B Amazon|44:65:0D Amazon|" \
                          "00:15:5D Microsoft|7C:1E:52 Microsoft|00:14:22 Dell|F8:BC:12 Dell|" \
                          "54:EE:75 Lenovo|1C:87:2C ASUSTek|00:0C:76 Foxconn|00:15:AF AzureWave", pairs, "|")
                        for (i in pairs) { split(pairs[i], kv, " "); V[kv[1]]=substr(pairs[i],10) }
                        while ((getline line < leases) > 0) {
                            n=split(line, f, /[ \t]+/)
                            if (n>=4) { seen[tolower(f[2])]=1; emit(f[2], f[3], f[4], "dhcp") } }
                        while ((getline line < arp) > 0) {
                            n=split(line, f, /[ \t]+/)
                            # /proc/net/arp: IP 类型 标志 MAC 掩码 接口；只收完整条目
                            if (n>=6 && f[3]=="0x2" && f[4]!="00:00:00:00:00:00" \
                                && !(tolower(f[4]) in seen))
                                emit(f[4], f[1], "*", "arp") }
                    }' 2>/dev/null)"
                header_json
                printf '{"ok":true,"tailscale":%s,"mem_total_kb":%s,"mem_avail_kb":%s,"flash_total_kb":%s,"flash_avail_kb":%s,"uptime_s":%s,"devices":[%s]}\n' \
                    "$card_json" "${mem_total:-null}" "${mem_avail:-null}" \
                    "${flash%%,*}" "${flash##*,}" "${uptime_s:-null}" "$devices"
                ;;
            tools)
                card_json="$(sh "$CARD" status --json 2>/dev/null || echo '{"form":"unknown"}')"
                ssh_state="not-installed"
                [ -d /data/router-ssh ] && ssh_state="installed"
                [ -n "${ROUTER_SSH_DIR:-}" ] && [ -d "$ROUTER_SSH_DIR" ] && ssh_state="installed"
                header_json
                printf '{"ok":true,"tailscale":%s,"router_ssh":"%s","web_ui":"running"}\n' "$card_json" "$ssh_state"
                ;;
            config)
                need_lib
                hosts_lines=0
                [ -f "$HOSTS_FILE" ] && hosts_lines="$(grep -cv '^[[:space:]]*\(#\|$\)' "$HOSTS_FILE" 2>/dev/null || echo 0)"
                header_json
                actual_port="$(cat "$STATE_DIR/web-ui.port" 2>/dev/null || cfg_get port 18080)"
                printf '{"ok":true,"placeholder":false,"port":%s,"actual_port":%s,"password_is_default":%s,"home":%s,"hosts":{"path":"%s","exists":%s,"entries":%s,"applied":%s},"notify":{"webhook_enabled":%s,"telegram_enabled":%s,"pushplus_enabled":%s}}\n' \
                    "$(cfg_get port 18080)" \
                    "$actual_port" \
                    "$(password_is_default && echo true || echo false)" \
                    "$(home_host_json "$actual_port")" \
                    "$(json_escape "$HOSTS_FILE")" \
                    "$([ -f "$HOSTS_FILE" ] && echo true || echo false)" \
                    "${hosts_lines:-0}" \
                    "$(hosts_applied && echo true || echo false)" \
                    "$(bool_json "$(notify_get webhook_enabled 0)")" \
                    "$(bool_json "$(notify_get telegram_enabled 0)")" \
                    "$(bool_json "$(notify_get pushplus_enabled 0)")"
                ;;
            set-port)
                need_lib; need_post
                out="$(set_web_port "$(param port)")" || fail 400 "$out"
                header_json
                printf '{"ok":true,"port":%s,"message":"%s"}\n' \
                    "$(cfg_get port 18080)" "$(json_escape "$out")"
                ;;
            change-password)
                need_lib; need_post
                out="$(change_password "$(param old_password)" "$(param new_password)")" \
                    || fail 400 "$out"
                # 换新会话 token，旧 cookie 立刻失效
                mkdir -p "$STATE_DIR"
                sess="$(new_token)"
                [ -n "$sess" ] || fail 500 "会话生成失败"
                printf '%s\n' "$sess" > "$SESSION_FILE"; chmod 600 "$SESSION_FILE"
                header_json "Set-Cookie: ruinyan_session=$sess; HttpOnly; Path=/; SameSite=Strict"
                printf '{"ok":true,"message":"%s"}\n' "$(json_escape "$out")"
                ;;
            hosts)
                need_lib
                content=""
                [ -f "$HOSTS_FILE" ] && content="$(cat "$HOSTS_FILE")"
                backups="$(ls -t "$HOSTS_FILE".bak-* 2>/dev/null | while IFS= read -r b; do
                    printf '"%s",' "$(json_escape "$(basename "$b")")"; done | sed 's/,$//')"
                header_json
                printf '{"ok":true,"path":"%s","exists":%s,"applied":%s,"base_hash":"%s","content":"%s","backups":[%s],"system":%s,"home":%s}\n' \
                    "$(json_escape "$HOSTS_FILE")" \
                    "$([ -f "$HOSTS_FILE" ] && echo true || echo false)" \
                    "$(hosts_applied && echo true || echo false)" \
                    "$(file_sha256 "$HOSTS_FILE")" \
                    "$(json_escape "$content")" "$backups" \
                    "$(system_hosts_json)" \
                    "$(home_host_json "$(cat "$STATE_DIR/web-ui.port" 2>/dev/null || cfg_get port 18080)")"
                ;;
            hosts-system-search)
                need_lib
                sys="$(system_hosts_path)"
                result="$(hosts_system_search "$(param q)")"
                total="$(printf '%s\n' "$result" | head -n 1)"
                matches="$(printf '%s\n' "$result" | tail -n +2 | while IFS= read -r l; do
                    [ -n "$l" ] || continue
                    printf '"%s",' "$(json_escape "$l")"; done | sed 's/,$//')"
                header_json
                printf '{"ok":true,"system":%s,"total":%s,"matches":[%s]}\n' \
                    "$(system_hosts_json)" "${total:-0}" "$matches"
                ;;
            hosts-preview|hosts-save)
                need_lib; need_post
                mkdir -p "$STATE_DIR"
                tmp_new="$STATE_DIR/hosts-new.$$"
                printf '%s\n' "$(param content)" > "$tmp_new"
                errs="$(hosts_validate_file "$tmp_new")"
                if [ -n "$errs" ]; then
                    rm -f "$tmp_new"
                    header_json
                    printf '{"ok":false,"valid":false,"error":"%s"}\n' "$(json_escape "$errs")"
                    exit 0
                fi
                # 以米家为基准去重后才是实际保存版，差异按它算；
                # 冲突选择 conflict_choice=keep|drop，没选预览先报冲突
                choice="$(param conflict_choice)"
                case "$choice" in keep|drop) ;; *) choice="" ;; esac
                tmp_clean="$STATE_DIR/hosts-clean.$$"
                report="$(hosts_prepare_save "$tmp_new" "$tmp_clean" "$choice")"
                diff="$(hosts_diff "$HOSTS_FILE" "$tmp_clean")"
                if [ "$action" = "hosts-preview" ]; then
                    rm -f "$tmp_new" "$tmp_clean"
                    header_json
                    printf '{"ok":true,"valid":true,"base_hash":"%s","diff":"%s","system":%s,"duplicates":[%s],"conflicts":[%s]}\n' \
                        "$(file_sha256 "$HOSTS_FILE")" "$(json_escape "$diff")" \
                        "$(system_hosts_json)" \
                        "$(cross_json "$report" dup)" \
                        "$(cross_json "$report" conflict)"
                    exit 0
                fi
                rm -f "$tmp_clean"
                # 保存必须先预览确认：confirm=1 且 base_hash 与现文件一致
                #（预览后文件被别人改过就 409，重新预览）
                if [ "$(param confirm)" != "1" ]; then
                    rm -f "$tmp_new"; fail 400 "保存前先预览差异并确认"
                fi
                if [ "$(param base_hash)" != "$(file_sha256 "$HOSTS_FILE")" ]; then
                    rm -f "$tmp_new"; fail 409 "hosts 已被改动，重新预览差异再保存"
                fi
                out="$(HOSTS_CONFLICT_CHOICE="$choice" hosts_save "$tmp_new")"; rc=$?
                rm -f "$tmp_new"
                # rc=3 有冲突没选：409 带冲突清单，前端选完重新预览保存
                [ "$rc" = "3" ] && printf 'Status: 409 Conflict\r\n'
                header_json
                printf '{"ok":%s,"applied":%s,"message":"%s","diff":"%s","base_hash":"%s","duplicates":[%s],"conflicts":[%s]}\n' \
                    "$([ "$rc" = "0" ] || [ "$rc" = "2" ] && echo true || echo false)" \
                    "$([ "$rc" = "0" ] && echo true || echo false)" \
                    "$(json_escape "$out")" "$(json_escape "$diff")" \
                    "$(file_sha256 "$HOSTS_FILE")" \
                    "$(cross_json "$report" dup)" \
                    "$(cross_json "$report" conflict)"
                ;;
            home-host)
                need_lib; need_post
                [ "$(param confirm)" = "1" ] || fail 400 "这个动作要确认"
                op="$(param op)"
                case "$op" in
                    ensure) out="$(home_host_ensure)"; rc=$? ;;
                    remove) out="$(home_host_remove)"; rc=$? ;;
                    *) fail 400 "未知 op" ;;
                esac
                header_json
                printf '{"ok":%s,"message":"%s","base_hash":"%s","home":%s}\n' \
                    "$([ "$rc" = "0" ] || [ "$rc" = "2" ] && echo true || echo false)" \
                    "$(json_escape "$out")" \
                    "$(file_sha256 "$HOSTS_FILE")" \
                    "$(home_host_json "$(cat "$STATE_DIR/web-ui.port" 2>/dev/null || cfg_get port 18080)")"
                ;;
            hosts-apply)
                need_lib; need_post
                [ "$(param confirm)" = "1" ] || fail 400 "挂载要确认"
                out="$(hosts_mount)"; rc=$?
                header_json
                printf '{"ok":%s,"applied":%s,"message":"%s","base_hash":"%s"}\n' \
                    "$([ "$rc" = "0" ] && echo true || echo false)" \
                    "$(hosts_applied && echo true || echo false)" \
                    "$(json_escape "$out")" \
                    "$(file_sha256 "$HOSTS_FILE")"
                ;;
            hosts-rollback)
                need_lib; need_post
                [ "$(param confirm)" = "1" ] || fail 400 "回滚要确认"
                out="$(hosts_rollback)"; rc=$?
                header_json
                printf '{"ok":%s,"applied":%s,"message":"%s","base_hash":"%s"}\n' \
                    "$([ "$rc" != "1" ] && echo true || echo false)" \
                    "$([ "$rc" = "0" ] && echo true || echo false)" \
                    "$(json_escape "$out")" "$(file_sha256 "$HOSTS_FILE")"
                ;;
            notify)
                need_lib
                header_json
                printf '{"ok":true,"webhook":{"enabled":%s,"url":"%s"},"telegram":{"enabled":%s,"bot_token_set":%s,"bot_token_masked":"%s","chat_id":"%s"},"pushplus":{"enabled":%s,"token_set":%s,"token_masked":"%s"}}\n' \
                    "$(bool_json "$(notify_get webhook_enabled 0)")" \
                    "$(json_escape "$(notify_get webhook_url '')")" \
                    "$(bool_json "$(notify_get telegram_enabled 0)")" \
                    "$([ -n "$(notify_get telegram_bot_token '')" ] && echo true || echo false)" \
                    "$(json_escape "$(mask_secret "$(notify_get telegram_bot_token '')")")" \
                    "$(json_escape "$(notify_get telegram_chat_id '')")" \
                    "$(bool_json "$(notify_get pushplus_enabled 0)")" \
                    "$([ -n "$(notify_get pushplus_token '')" ] && echo true || echo false)" \
                    "$(json_escape "$(mask_secret "$(notify_get pushplus_token '')")")"
                ;;
            notify-save)
                need_lib; need_post
                out="$(
                    N_WEBHOOK_ENABLED="$(param webhook_enabled)" \
                    N_WEBHOOK_URL="$(param webhook_url)" \
                    N_TELEGRAM_ENABLED="$(param telegram_enabled)" \
                    N_TELEGRAM_BOT_TOKEN="$(param telegram_bot_token)" \
                    N_TELEGRAM_BOT_TOKEN_CLEAR="$(param telegram_bot_token_clear)" \
                    N_TELEGRAM_CHAT_ID="$(param telegram_chat_id)" \
                    N_PUSHPLUS_ENABLED="$(param pushplus_enabled)" \
                    N_PUSHPLUS_TOKEN="$(param pushplus_token)" \
                    N_PUSHPLUS_TOKEN_CLEAR="$(param pushplus_token_clear)" \
                    notify_save)" || fail 400 "$out"
                header_json
                printf '{"ok":true,"message":"%s"}\n' "$(json_escape "$out")"
                ;;
            notify-test)
                need_lib; need_post
                ch="$(param channel)"
                case "$ch" in webhook|telegram|pushplus) ;; *) fail 400 "未知通道" ;; esac
                out="$(notify_send "$ch" "RuiNyanRouter 测试提醒" \
                    "通道 $ch 测试发送，收到说明配置通了。$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)")"
                rc=$?
                header_json
                printf '{"ok":%s,"message":"%s"}\n' \
                    "$([ "$rc" = "0" ] && echo true || echo false)" "$(json_escape "$out")"
                ;;
            tailscale)
                cmd="$(param cmd)"
                case "$cmd" in
                    install|check-update|update|uninstall|restart|stop) ;;
                    *) fail 400 "不支持的动作" ;;
                esac
                needs_confirm=0; extra=""
                if [ "$cmd" = "check-update" ]; then
                    # 结构化返回，前端按当前语言渲染，不穿帮中文
                    chk="$(sh "$CARD" check-update --json 2>/dev/null || true)"
                    st="$(printf '%s' "$chk" | sed -n 's/.*"status"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
                    cur="$(printf '%s' "$chk" | sed -n 's/.*"current"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
                    lat="$(printf '%s' "$chk" | sed -n 's/.*"latest"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
                    scur="$(printf '%s' "$chk" | sed -n 's/.*"script_current"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
                    slat="$(printf '%s' "$chk" | sed -n 's/.*"script_latest"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
                    savail="$(printf '%s' "$chk" | sed -n 's/.*"script_update_available"[[:space:]]*:[[:space:]]*\(true\|false\|null\).*/\1/p')"
                    [ -n "$st" ] || st="unknown"
                    [ -n "$savail" ] || savail="null"
                    extra=",\"code\":\"check\",\"bin_status\":\"$st\",\"cur\":\"$cur\",\"lat\":\"$lat\",\"scur\":\"$scur\",\"slat\":\"$slat\",\"script_avail\":$savail"
                    out="check"; rc=0
                    [ "$st" = "unknown" ] && [ "$savail" = "null" ] && rc=1
                elif [ "$cmd" = "update" ]; then
                    # 直接点更新先检查本体+脚本两者：都最新明说不重复
                    # 更新；哪个有新版列哪个，弹确认后一起更新（卡片
                    # 先脚本后本体），结果分别明说。Docker 查不了版本，
                    # 确认后拉镜像重建。
                    form="$(sh "$CARD" status --json 2>/dev/null | sed -n 's/.*"form"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
                    if [ "$form" = "docker" ]; then
                        if [ "$(param confirm)" != "1" ]; then
                            needs_confirm=1; extra=',"code":"docker_confirm"'; out="docker_confirm"; rc=0
                        else
                            res="$(sh "$CARD" update --json 2>/dev/null)"; rc=$?
                            extra=",\"code\":\"update_result\",\"result\":${res:-null}"; out="update_result"
                        fi
                    else
                        chk="$(sh "$CARD" check-update --json 2>/dev/null || true)"
                        st="$(printf '%s' "$chk" | sed -n 's/.*"status"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
                        cur="$(printf '%s' "$chk" | sed -n 's/.*"current"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
                        lat="$(printf '%s' "$chk" | sed -n 's/.*"latest"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
                        scur="$(printf '%s' "$chk" | sed -n 's/.*"script_current"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
                        slat="$(printf '%s' "$chk" | sed -n 's/.*"script_latest"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
                        savail="$(printf '%s' "$chk" | sed -n 's/.*"script_update_available"[[:space:]]*:[[:space:]]*\(true\|false\|null\).*/\1/p')"
                        bin_todo=0; [ "$st" = "update_available" ] && bin_todo=1
                        script_todo=0; [ "$savail" = "true" ] && script_todo=1
                        if [ "$bin_todo" = "0" ] && [ "$script_todo" = "0" ]; then
                            case "$st" in
                                up_to_date|ahead)
                                    extra=",\"code\":\"update_none\",\"cur\":\"$cur\",\"scur\":\"$scur\",\"script_avail\":$savail"
                                    out="update_none"
                                    if [ "$savail" = "false" ]; then rc=0; else rc=1; fi ;;
                                *) extra=',"code":"check_failed"'; out="check_failed"; rc=1 ;;
                            esac
                        elif [ "$(param confirm)" != "1" ]; then
                            needs_confirm=1; rc=0; out="update_confirm"
                            extra=",\"code\":\"update_confirm\",\"bin_todo\":$bin_todo,\"script_todo\":$script_todo,\"bin_status\":\"$st\",\"script_avail\":$savail,\"cur\":\"$cur\",\"lat\":\"$lat\",\"scur\":\"$scur\",\"slat\":\"$slat\""
                        else
                            res="$(sh "$CARD" update --yes --json 2>/dev/null)"; rc=$?
                            extra=",\"code\":\"update_result\",\"result\":${res:-null}"; out="update_result"
                        fi
                    fi
                elif [ "$cmd" = "uninstall" ]; then
                    # 卸载必须确认；保留配置默认开，不勾=卸干净须再确认
                    [ "$(param confirm)" = "1" ] || fail 400 "卸载要确认"
                    if [ "$(param keep_config)" = "0" ]; then
                        [ "$(param confirm_clean)" = "1" ] || fail 400 "卸干净要二次确认"
                        out="$(sh "$CARD" uninstall --with-state --confirm-delete-state 2>&1)"; rc=$?
                    else
                        out="$(sh "$CARD" uninstall --keep-config 2>&1)"; rc=$?
                    fi
                    # 卸载动作后清状态文件，下次打开界面复查补展示
                    [ "$rc" = "0" ] && [ -n "$LIB" ] && home_host_state_clear
                elif [ "$cmd" = "restart" ] || [ "$cmd" = "stop" ]; then
                    [ "$(param confirm)" = "1" ] || fail 400 "这个动作要确认"
                    out="$(sh "$CARD" "$cmd" 2>&1)"; rc=$?
                else
                    out="$(sh "$CARD" "$cmd" 2>&1)"; rc=$?
                    if [ "$cmd" = "install" ] && [ "$rc" = "0" ] && [ -n "$LIB" ]; then
                        # 事后装 Tailscale：自动补映射并回完整地址
                        # （局域网 IP+域名+MagicDNS/tailnet IP），
                        # 前端刷新状态即补展示
                        home_host_ensure "$(cat "$STATE_DIR/web-ui.port" 2>/dev/null || cfg_get port 18080)" >/dev/null 2>&1 || true
                        extra=",\"home\":$(home_host_json "$(cat "$STATE_DIR/web-ui.port" 2>/dev/null || cfg_get port 18080)")"
                    fi
                fi
                # 输出为空也明说原因，不让页面只剩一个「未知」
                if [ -z "$out" ]; then
                    if [ "$cmd" = "check-update" ]; then
                        out="查更新失败：直连和镜像站都试过了，连不上或超时，当前版本没变，稍后再试。"
                    elif [ $rc = 0 ]; then
                        out="执行完成。"
                    else
                        out="执行失败：没拿到结果（连不上或超时），稍后再试。"
                    fi
                fi
                header_json
                printf '{"ok":%s,"needs_confirm":%s,"output":"%s"%s}\n' \
                    "$([ $rc = 0 ] && echo true || echo false)" \
                    "$([ "$needs_confirm" = "1" ] && echo true || echo false)" \
                    "$(json_escape "$out")" "$extra"
                ;;
        esac
        ;;
    *) fail 400 "未知 action" ;;
esac
