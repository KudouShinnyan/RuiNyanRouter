#!/bin/sh
# 网页界面小接口（busybox httpd CGI）。工具操作只做固定动作不拼自由命令；
# 唯一例外是日志框终端（terminal-*）：默认关，开启须确认，见下方。
# action=status|tools|tool|config|set-port|login|logout|tailscale|change-password|wifi-qr|wifi-qr-svg|
#        hosts|hosts-preview|hosts-save|hosts-rollback|hosts-apply|
#        home-host|
#        notify|notify-save|notify-test|terminal-state|terminal-set|terminal-run
set -u
WEB_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TOOLS_DIR="$(cd "$WEB_DIR/.." && pwd)"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
CONFIG="$CONFIG_DIR/web-ui.conf"
STATE_DIR="${RUINYAN_ROUTER_WEB_STATE:-/tmp/ruinyan-router}"
# 会话存 /data 持久目录：路由器重启不踢登录（缓存仍在 /tmp，重启冷启动
# 只慢一次）。测试显式给 RUINYAN_ROUTER_WEB_STATE 时会话跟它走。
if [ -n "${RUINYAN_ROUTER_SESSION_STATE:-}" ]; then
    SESSION_STATE_DIR="$RUINYAN_ROUTER_SESSION_STATE"
elif [ -n "${RUINYAN_ROUTER_WEB_STATE:-}" ]; then
    SESSION_STATE_DIR="$RUINYAN_ROUTER_WEB_STATE"
else
    SESSION_STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}/web"
fi
SESSION_FILE="$SESSION_STATE_DIR/web-session"
SESSION_DIR="$SESSION_STATE_DIR/web-sessions"
LEGACY_SESSION_FILE="/tmp/ruinyan-router/web-session"
LEGACY_SESSION_DIR="/tmp/ruinyan-router/web-sessions"
CARD="${TAILSCALE_CARD:-$TOOLS_DIR/tailscale-card/tailscale-card.sh}"
# uhttpd 的 $0 可能不是文件系统路径，上面算出的卡片不存在时逐个回退
if [ ! -f "$CARD" ] && [ -n "${SCRIPT_FILENAME:-}" ]; then
    CARD="$(cd "$(dirname "$SCRIPT_FILENAME")/../../.." 2>/dev/null && pwd)/tailscale-card/tailscale-card.sh"
fi
[ -f "$CARD" ] || CARD="/data/ruinyan-router/tailscale-card/tailscale-card.sh"
DHCP_LEASES="${DHCP_LEASES:-/tmp/dhcp.leases}"
ETHERS_FILE="${ETHERS_FILE:-/etc/ethers}"
HOSTS_SYS_FILE="${HOSTS_SYS_FILE:-/etc/hosts}"
UCI_BIN="${UCI_BIN:-uci}"
IWINFO_BIN="${IWINFO_BIN:-iwinfo}"
ARP_FILE="${ARP_FILE:-/proc/net/arp}"
PROC_MEMINFO="${PROC_MEMINFO:-/proc/meminfo}"
DATA_DIR="${RUINYAN_DATA_DIR:-/data}"
OPENWRT_RELEASE="${OPENWRT_RELEASE_FILE:-/etc/openwrt_release}"
DEVICE_TREE_MODEL="${DEVICE_TREE_MODEL:-/proc/device-tree/model}"
PROC_LOADAVG="${PROC_LOADAVG:-/proc/loadavg}"
THERMAL_DIR="${THERMAL_DIR:-/sys/class/thermal}"
RESOLV_CONF="${RESOLV_CONF:-/etc/resolv.conf}"
MOUNTS_FILE="${MOUNTS_FILE:-/proc/mounts}"
UBUS_BIN="${UBUS_BIN:-ubus}"
IP_BIN="${IP_BIN:-ip}"
PING_BIN="${PING_BIN:-ping}"
NSLOOKUP_BIN="${NSLOOKUP_BIN:-nslookup}"
DNSMASQ_INIT="${DNSMASQ_INIT:-/etc/init.d/dnsmasq}"
DEVICE_REGISTRY="${DEVICE_REGISTRY:-${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}/device-watch.registry}"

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
PARAMS="${QUERY_STRING:-}"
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
# 会话带角色：web-sessions/<token> 内容 admin|readonly（600）。
# 旧版单文件 web-session 仍认作 admin，升级不踢现有登录。
session_token() {
    printf '%s' "; ${HTTP_COOKIE:-}" | sed -n 's/.*; ruinyan_session=\([A-Za-z0-9_-]*\).*/\1/p'
}
session_role() {
    _tok="$(session_token)"
    case "$_tok" in ''|*[!A-Za-z0-9_-]*) return 1 ;; esac
    if [ -f "$SESSION_DIR/$_tok" ]; then
        _role="$(cat "$SESSION_DIR/$_tok" 2>/dev/null)"
        case "$_role" in admin|readonly) printf '%s\n' "$_role"; return 0 ;; *) return 1 ;; esac
    fi
    if [ -f "$SESSION_FILE" ] && [ "$(cat "$SESSION_FILE" 2>/dev/null)" = "$_tok" ]; then
        printf 'admin\n'; return 0
    fi
    # 升级前会话在 /tmp：仍认，升级不踢现有登录（新登录写持久目录）
    if [ "$SESSION_DIR" != "$LEGACY_SESSION_DIR" ] && [ -f "$LEGACY_SESSION_DIR/$_tok" ]; then
        _role="$(cat "$LEGACY_SESSION_DIR/$_tok" 2>/dev/null)"
        case "$_role" in admin|readonly) printf '%s\n' "$_role"; return 0 ;; esac
    fi
    if [ "$SESSION_FILE" != "$LEGACY_SESSION_FILE" ] \
        && [ -f "$LEGACY_SESSION_FILE" ] \
        && [ "$(cat "$LEGACY_SESSION_FILE" 2>/dev/null)" = "$_tok" ]; then
        printf 'admin\n'; return 0
    fi
    return 1
}
authed() { session_role >/dev/null 2>&1; }
is_admin() { [ "$(session_role 2>/dev/null)" = "admin" ]; }
need_admin() { is_admin || fail 403 "只读账号只能看，不能改"; }
new_session() { # new_session <role> -> token（多会话并存，互不踢）
    mkdir -p "$SESSION_DIR" || return 1
    chmod 700 "$SESSION_DIR" 2>/dev/null
    _tok="$(new_token)"
    [ -n "$_tok" ] || return 1
    printf '%s\n' "$1" > "$SESSION_DIR/$_tok" && chmod 600 "$SESSION_DIR/$_tok" || return 1
    printf '%s' "$_tok"
}
drop_sessions() { # drop_sessions <role|all>（持久目录+旧 /tmp 一起清）
    if [ "$1" = "all" ]; then
        rm -rf "$SESSION_DIR" "$SESSION_FILE" "$LEGACY_SESSION_DIR" "$LEGACY_SESSION_FILE"
        return 0
    fi
    for _d in "$SESSION_DIR" "$LEGACY_SESSION_DIR"; do
        for _f in "$_d"/*; do
            [ -f "$_f" ] && [ "$(cat "$_f" 2>/dev/null)" = "$1" ] && rm -f "$_f"
        done
    done
    if [ "$1" = "admin" ]; then rm -f "$SESSION_FILE" "$LEGACY_SESSION_FILE"; fi
    return 0
}
# 只读可做的工具 op 白名单（纯查看类）；其余一律拦
readonly_tool_op_ok() {
    case "$1" in
        status|list|check|logs|log|diff|registry|catalog|health|policy|roots|read|\
        profile-list|slot-list|hook-list|backup-preview|intercept-stats|\
        known|daily|devices|scan|preview|restore-dry|apply-dry|\
        check-updates|versions|usage|summary|clip-get|export-preview|show|ranking|level)
            return 0 ;;
        *) return 1 ;;
    esac
}
bool_json() { [ "$1" = "1" ] && printf 'true' || printf 'false'; }
# 提醒通道 JSON：密钥明文回填编辑框（登录后局域网/tailnet，与其它字段一致）
nj_bool() { bool_json "$(notify_get "$1" 0)"; }
nj_str() { json_escape "$(notify_get "$1" '')"; }
nj_set() { [ -n "$(notify_get "$1" '')" ] && printf 'true' || printf 'false'; }
nj_mask() { json_escape "$(notify_get "$1" '')"; }
notify_json() {
    printf '{"ok":true'
    printf ',"webhook":{"enabled":%s,"url":"%s"}' "$(nj_bool webhook_enabled)" "$(nj_str webhook_url)"
    printf ',"telegram":{"enabled":%s,"bot_token_set":%s,"bot_token_masked":"%s","chat_id":"%s"}' \
        "$(nj_bool telegram_enabled)" "$(nj_set telegram_bot_token)" "$(nj_mask telegram_bot_token)" "$(nj_str telegram_chat_id)"
    printf ',"pushplus":{"enabled":%s,"token_set":%s,"token_masked":"%s"}' \
        "$(nj_bool pushplus_enabled)" "$(nj_set pushplus_token)" "$(nj_mask pushplus_token)"
    printf ',"qq":{"enabled":%s,"appid":"%s","secret_set":%s,"secret_masked":"%s","target_type":"%s","target":"%s"}' \
        "$(nj_bool qq_enabled)" "$(nj_str qq_appid)" "$(nj_set qq_secret)" "$(nj_mask qq_secret)" \
        "$(json_escape "$(notify_get qq_target_type group)")" "$(nj_str qq_target)"
    printf ',"discord":{"enabled":%s,"webhook_url_set":%s,"webhook_url_masked":"%s","bot_token_set":%s,"bot_token_masked":"%s","channel_id":"%s"}' \
        "$(nj_bool discord_enabled)" "$(nj_set discord_webhook_url)" "$(nj_mask discord_webhook_url)" \
        "$(nj_set discord_bot_token)" "$(nj_mask discord_bot_token)" "$(nj_str discord_channel_id)"
    printf ',"clawbot":{"enabled":%s,"token_set":%s,"token_masked":"%s","target":"%s","context_token_set":%s,"context_token_masked":"%s"}' \
        "$(nj_bool clawbot_enabled)" "$(nj_set clawbot_token)" "$(nj_mask clawbot_token)" "$(nj_str clawbot_target)" \
        "$(nj_set clawbot_context_token)" "$(nj_mask clawbot_context_token)"
    printf ',"wecom":{"enabled":%s,"webhook_url_set":%s,"webhook_url_masked":"%s"}' \
        "$(nj_bool wecom_enabled)" "$(nj_set wecom_webhook_url)" "$(nj_mask wecom_webhook_url)"
    printf ',"dingtalk":{"enabled":%s,"webhook_url_set":%s,"webhook_url_masked":"%s","keyword":"%s","secret_set":%s,"secret_masked":"%s"}' \
        "$(nj_bool dingtalk_enabled)" "$(nj_set dingtalk_webhook_url)" "$(nj_mask dingtalk_webhook_url)" \
        "$(nj_str dingtalk_keyword)" "$(nj_set dingtalk_secret)" "$(nj_mask dingtalk_secret)"
    printf ',"feishu":{"enabled":%s,"webhook_url_set":%s,"webhook_url_masked":"%s","secret_set":%s,"secret_masked":"%s"}' \
        "$(nj_bool feishu_enabled)" "$(nj_set feishu_webhook_url)" "$(nj_mask feishu_webhook_url)" \
        "$(nj_set feishu_secret)" "$(nj_mask feishu_secret)"
    printf ',"bark":{"enabled":%s,"key_set":%s,"key_masked":"%s","server":"%s"}' \
        "$(nj_bool bark_enabled)" "$(nj_set bark_key)" "$(nj_mask bark_key)" "$(nj_str bark_server)"
    printf ',"email":{"enabled":%s,"smtp_host":"%s","smtp_port":"%s","smtp_user":"%s","smtp_pass_set":%s,"smtp_pass_masked":"%s","from":"%s","to":"%s","smtp_security":"%s"}' \
        "$(nj_bool email_enabled)" "$(nj_str email_smtp_host)" "$(nj_str email_smtp_port)" \
        "$(nj_str email_smtp_user)" "$(nj_set email_smtp_pass)" "$(nj_mask email_smtp_pass)" \
        "$(nj_str email_from)" "$(nj_str email_to)" "$(json_escape "$(notify_get email_smtp_security auto)")"
    printf '}\n'
}
# 米家 hosts 只读区信息；没有该文件 exists=false，前端隐藏不报错。
# 带参数 1 时附全文 content（只读框展开直接看列表），预览等动作
# 不带全文，免得每次回几十 KB。
system_hosts_json() {
    sys="$(system_hosts_path)"
    if [ -n "$sys" ]; then
        sys_content=""
        [ "${1:-}" = "1" ] && sys_content="$(cat "$sys" 2>/dev/null)"
        printf '{"exists":true,"path":"%s","entries":%s,"content":"%s"}' \
            "$(json_escape "$sys")" "$(hosts_entry_count "$sys")" \
            "$(json_escape "$sys_content")"
    else
        printf '{"exists":false,"path":"","entries":0,"content":""}'
    fi
}
# ruinyan.home 映射信息：局域网地址 + Tailscale 侧 MagicDNS/tailnet IP
home_host_json() { # home_host_json <实际端口>；地址现算展示
    info="$(home_host_info)"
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


# --- 工具页：全部工具清单/启停/固定操作（白名单，不拼自由命令）---
# 工具脚本位置两种布局都认：仓库 tools/<id>/<id>.sh；路由器部署
# /data/ruinyan-router/tools/<id>/<id>.sh（web-ui 另有扁平副本）。
CRONTAB_FILE="${RUINYAN_CRONTAB_FILE:-/etc/crontabs/root}"
# 止血: 后台刷新全局单飞锁。同时只跑一个后台刷新(home/card/detail/tools
# 共用),其余直接回旧值不 fork;锁超120秒视为残留可抢。已在单飞
# 后台里的嵌套刷新同步做,不再 fork(防七页同时刷新压重启单核)。
BG_REFRESH_LOCK="$STATE_DIR/bg-refresh.lock"
bg_refresh_acquire() {
    mkdir -p "$STATE_DIR" 2>/dev/null
    if mkdir "$BG_REFRESH_LOCK" 2>/dev/null; then
        printf '%s' "$(date +%s 2>/dev/null || echo 0)" > "$BG_REFRESH_LOCK/ts" 2>/dev/null; return 0
    fi
    _lt="$(cat "$BG_REFRESH_LOCK/ts" 2>/dev/null || echo 0)"
    case "$_lt" in ''|*[!0-9]*) _lt=0 ;; esac
    _ln="$(date +%s 2>/dev/null || echo 0)"
    if [ $(( _ln - _lt )) -gt 120 ]; then
        rm -rf "$BG_REFRESH_LOCK"
        if mkdir "$BG_REFRESH_LOCK" 2>/dev/null; then
            printf '%s' "$_ln" > "$BG_REFRESH_LOCK/ts" 2>/dev/null; return 0
        fi
    fi
    return 1
}
bg_refresh_release() { rm -rf "$BG_REFRESH_LOCK"; }
home_host_json_cached() { # 地址展示缓存300秒先回旧值后台刷新（config/hosts 冷拉约1.2秒大头）
    # 缓存键带 hosts 内容与局域网 IP：映射/IP 变了立刻失效现查
    _key="$(printf '%s|%s|%s' "$1" "${WEB_UI_LAN_IP:-}" "$(file_sha256 "$HOSTS_FILE" 2>/dev/null)" | md5sum 2>/dev/null | cut -c1-12)"
    _f="$STATE_DIR/home-host-$_key.json"; _ts="$STATE_DIR/home-host-$_key.ts"
    _now="$(date +%s 2>/dev/null || echo 0)"
    if [ -s "$_f" ] && [ -f "$_ts" ]; then
        _age=$(( _now - $(cat "$_ts" 2>/dev/null || echo 0) ))
        if [ "$_age" -ge 0 ] && [ "$_age" -lt 300 ]; then cat "$_f"; return 0; fi
        if [ "$_age" -ge 300 ] && [ "$_age" -lt 3600 ]; then
            if [ -n "${BG_REFRESH_HELD:-}" ]; then
                _o="$(home_host_json "$1")"; [ -n "$_o" ] && { printf '%s' "$_o" > "$_f.tmp.$$" && mv "$_f.tmp.$$" "$_f"; printf '%s' "$(date +%s)" > "$_ts"; }
            elif bg_refresh_acquire; then
                ( exec >/dev/null 2>&1 </dev/null; BG_REFRESH_HELD=1; export BG_REFRESH_HELD; _o="$(home_host_json "$1")"; [ -n "$_o" ] && { printf '%s' "$_o" > "$_f.tmp.$$.bg" && mv "$_f.tmp.$$.bg" "$_f"; printf '%s' "$(date +%s)" > "$_ts"; }; bg_refresh_release ) >/dev/null 2>&1 </dev/null &
            fi
            cat "$_f"; return 0
        fi
    fi
    _out="$(home_host_json "$1")"
    mkdir -p "$STATE_DIR" 2>/dev/null
    printf '%s' "$_out" > "$_f.tmp.$$" 2>/dev/null && mv "$_f.tmp.$$" "$_f" 2>/dev/null
    printf '%s' "$_now" > "$_ts" 2>/dev/null
    printf '%s' "$_out"
}
# 顺序与前端 PAGE_TOOLS 同步（2027-01-01 排序审计）：按页拼接，合并隐藏项紧跟主卡
# （device-watch/device-control/wol 在设备列表卡工具栏、log-center/cert-manager/
# traffic-insight/update-sentinel/config-backup 并入主卡、notify-center 在提醒通道卡）；
# opkg/fail2ban 此前漏登记（opkg 操作被判未知工具、fail2ban 工具页不露卡），一并补齐。
TOOL_IDS="device-watch device-control wol topology parental-control presence mac-filter lan-sentinel wifi-qr connections traffic-stats traffic-insight net-monitor net-diag channel-scan ddns dns-record port-forward guest-ssid wifi-schedule dns-filter boost qos store-accel udp-relay exposure-audit vpn-client guest-portal wan-import clash-card single-proxy extras file-manager file-share backup-manager config-backup storage-clean usb-share git-sync cloud-sync config-rollback migrate pxe genshin-helper starrail-helper zzz-helper bh3-helper wos-redeem wjdr-redeem subscribe-watch stock-watch log-viewer log-center task-manager speedtest opkg cron-manager autostart ssh-client shell-shortcuts family-home service-watchdog temp-alert power-notify scheduled-reboot led-control custom-scripts acme cert-manager fail2ban firmware-plus mqtt firmware-api router-ssh firmware-update update-sentinel firmware-ssh-check notify-center extra-storage"
page_tool_ids() { # 分标签懒加载：只跑本页工具 status，不全量70个
    case "$1" in
        devices) echo "extras device-watch device-control wol topology parental-control presence mac-filter lan-sentinel" ;;
        network) echo "extras wifi-qr connections traffic-stats traffic-insight net-monitor net-diag channel-scan ddns dns-record port-forward guest-ssid wifi-schedule dns-filter boost qos store-accel udp-relay exposure-audit vpn-client guest-portal wan-import" ;;
        proxy) echo "extras clash-card single-proxy" ;;
        extras) echo "extras opkg" ;;
        files) echo "extras file-manager file-share backup-manager config-backup storage-clean usb-share git-sync cloud-sync config-rollback migrate pxe" ;;
        tools) echo "extras genshin-helper starrail-helper zzz-helper bh3-helper wos-redeem wjdr-redeem subscribe-watch stock-watch log-viewer log-center task-manager speedtest cron-manager autostart ssh-client shell-shortcuts family-home service-watchdog temp-alert power-notify scheduled-reboot led-control custom-scripts acme cert-manager fail2ban firmware-plus mqtt" ;;
        config) echo "extras firmware-api router-ssh firmware-update update-sentinel firmware-ssh-check notify-center" ;;
        *) echo "$TOOL_IDS" ;;
    esac
}
tool_script() { # tool_script <id> -> 脚本路径（找不到为空）
    _id="$1"; _name="$_id.sh"
    [ "$_id" = "router-ssh" ] && _name="install-router-ssh.sh"
    for _base in "${RUINYAN_TOOLS_DIR:-}" "$WEB_DIR/../.." \
        "/data/ruinyan-router/tools" "/data/ruinyan-router" "$TOOLS_DIR"; do
        [ -n "$_base" ] || continue
        [ -f "$_base/$_id/$_name" ] && { printf '%s\n' "$_base/$_id/$_name"; return; }
        [ -f "$_base/tools/$_id/$_name" ] && { printf '%s\n' "$_base/tools/$_id/$_name"; return; }
    done
}
tool_kind() { # 三类审计（2026-12-31）：manual=纯手动点按钮执行、无常驻无定时，不设启用开关；
    # hybrid=手动操作直接可用，启用开关只管定时 tick/自动生效/开机恢复，不挡手动；
    # switch=真常驻服务（代理内核/中继/broker/快传），启用才拉起守护，保留开关；
    # special=单独状态。新增工具按此归类，别默认塞进 switch。
    case "$1" in
        wol|wifi-qr|net-diag|topology|log-viewer|connections|cron-manager|file-manager|migrate|storage-clean|task-manager|family-home|extra-storage) echo manual ;;
        clash-card|single-proxy|udp-relay|mqtt|file-share) echo switch ;;
        router-ssh|web-ui) echo special ;;
        *) echo hybrid ;;
    esac
}
tool_enabled() { # 读配置 enabled（不跑脚本、无副作用）
    [ "$(cfg_get_from "$CONFIG_DIR/$1.conf" enabled 0)" = "1" ]
}
tool_tick_schedule() { # 有 tick 的工具给 cron 表达式，没有为空
    case "$1" in
        guest-ssid|scheduled-reboot|wifi-schedule|parental-control|stock-watch|fail2ban|boost) echo '* * * * *' ;;
        net-monitor|file-share|custom-scripts|led-control|log-center|device-watch|power-notify|temp-alert|traffic-stats|device-control|udp-relay|mac-filter|qos|service-watchdog|lan-sentinel|presence|traffic-insight) echo '*/5 * * * *' ;;
        firmware-update) echo '41 4 * * 1' ;;
        clash-card) echo '23 5 * * *' ;;
        ddns|genshin-helper|starrail-helper|zzz-helper|bh3-helper|wos-redeem|wjdr-redeem|subscribe-watch) echo '*/10 * * * *' ;;
        config-backup|git-sync|cloud-sync|dns-record) echo '17 * * * *' ;;
        cert-manager|acme|update-sentinel|notify-center) echo '27 5 * * *' ;;
        config-rollback|firmware-plus|backup-manager) echo '37 3 * * *' ;;
        guest-portal) echo '7 * * * *' ;;
        exposure-audit) echo '23 4 * * *' ;;
        firmware-ssh-check) echo '37 4 * * *' ;;
        channel-scan) echo '47 4 * * *' ;;
        dns-filter|store-accel) echo '13 5 * * *' ;;
        speedtest) echo '53 5 * * *' ;;
        *) echo '' ;;
    esac
}
cron_marker() { printf '# RuiNyanRouter tool:%s' "$1"; }
cron_has() { [ -f "$CRONTAB_FILE" ] && grep -qF "$(cron_marker "$1")" "$CRONTAB_FILE" 2>/dev/null; }
# 网页启用/关闭时同步挂/摘我们自己的 tick 行（只动带标记的行，
# 系统行原样保留；首次改动前备份一份 .ruinyan-bak）。
cron_sync() { # cron_sync <id> <on|off> <脚本路径>
    _id="$1"; _mode="$2"; _script="$3"
    _sched="$(tool_tick_schedule "$_id")"
    [ -n "$_sched" ] || return 0
    case "$_script" in *' '*|'') echo "脚本路径异常，cron 没挂（$_script），定时需手动挂 tick。"; return 1 ;; esac
    _dir="$(dirname "$CRONTAB_FILE")"
    mkdir -p "$_dir" 2>/dev/null || { echo "crontab 目录写不了，定时需手动挂 tick。"; return 1; }
    [ -f "$CRONTAB_FILE" ] || : > "$CRONTAB_FILE" 2>/dev/null \
        || { echo "crontab 写不了，定时需手动挂 tick。"; return 1; }
    [ -f "$CRONTAB_FILE.ruinyan-bak" ] || cp "$CRONTAB_FILE" "$CRONTAB_FILE.ruinyan-bak" 2>/dev/null
    _tmp="$CRONTAB_FILE.ruinyan-tmp.$$"
    grep -vF "$(cron_marker "$_id")" "$CRONTAB_FILE" > "$_tmp" 2>/dev/null || true
    if [ "$_mode" = "on" ]; then
        printf '%s sh %s tick >/dev/null 2>&1 %s\n' "$_sched" "$_script" "$(cron_marker "$_id")" >> "$_tmp"
    fi
    # 写回原文件保住 inode/权限，crond 下一分钟自己重读
    if cat "$_tmp" > "$CRONTAB_FILE" 2>/dev/null; then
        rm -f "$_tmp"
        if [ "$_mode" = "on" ]; then echo "定时已挂 cron（$_sched tick）。"
        else echo "定时 cron 行已摘。"; fi
        return 0
    fi
    rm -f "$_tmp"
    echo "crontab 写失败，定时需手动挂 tick。"
    return 1
}
json_escape_text() { # 多行文本 JSON 转义（保留换行）
    printf '%s' "$1" | awk 'BEGIN{ORS=""}
        { gsub(/\\/,"\\\\"); gsub(/"/,"\\\""); gsub(/\t/,"\\t"); gsub(/\r/,"")
          if (NR>1) printf "\\n"; printf "%s", $0 }'
}

run_with_timeout() { # run_with_timeout <秒> <命令...>
    # busybox timeout 只认 -t 秒，GNU 只认位置参数，真机实测过
    _secs="$1"; shift
    if ! command -v timeout >/dev/null 2>&1; then "$@"; return; fi
    if timeout -t 1 true 2>/dev/null; then timeout -t "$_secs" "$@"
    else timeout "$_secs" "$@"; fi
}
tool_detail() { # 已启用/手动工具的状态详情（脚本 status，截断防爆）
    _script="$(tool_script "$1")"
    [ -n "$_script" ] || return 0
    run_with_timeout 5 sh "$_script" status 2>&1 | head -c 4000
}
# 首屏加速：tailscale 卡 status/usage 真机各约 4 秒（精简二进制启动+
# 查询），status 与 tools 各调一遍串行就是十几秒空白。结果缓存 120 秒
# 到 /tmp，两接口共用；tailscale 写操作后清缓存（见 tailscale 分支）。
CARD_CACHE_DIR="$STATE_DIR/card-cache"
# 空结果/{} 不是真数据:不落缓存、不覆盖旧真值(曾把网络页卡毒成空白)
card_json_real() { case "$1" in ''|'{}') return 1;; *'"form"'*|*'"backend_state"'*) return 0;; *) return 1;; esac; }
card_cached_json() { # $1=缓存名 $2..=命令
    _name="$1"; shift
    _f="$CARD_CACHE_DIR/$_name.json"; _ts="$CARD_CACHE_DIR/$_name.ts"
    _now="$(date +%s 2>/dev/null || echo 0)"
    if [ -s "$_f" ] && [ -f "$_ts" ] && card_json_real "$(cat "$_f" 2>/dev/null)"; then
        _age=$(( _now - $(cat "$_ts" 2>/dev/null || echo 0) ))
        if [ "$_age" -ge 0 ] && [ "$_age" -lt 120 ]; then cat "$_f"; return 0; fi
        # 120秒~1小时先回旧值、全局单飞后台刷新，下次登录不等卡片那 4 秒
        if [ "$_age" -ge 120 ] && [ "$_age" -lt 3600 ]; then
            if [ -n "${BG_REFRESH_HELD:-}" ]; then
                _o="$("$@" 2>/dev/null)"; card_json_real "$_o" && { printf '%s' "$_o" > "$_f.tmp.$$" && mv "$_f.tmp.$$" "$_f"; printf '%s' "$(date +%s)" > "$_ts"; }
            elif bg_refresh_acquire; then
                ( exec >/dev/null 2>&1 </dev/null; BG_REFRESH_HELD=1; export BG_REFRESH_HELD; _o="$("$@" 2>/dev/null)"; card_json_real "$_o" && { printf '%s' "$_o" > "$_f.tmp.$$.bg" && mv "$_f.tmp.$$.bg" "$_f"; printf '%s' "$(date +%s)" > "$_ts"; }; bg_refresh_release ) >/dev/null 2>&1 </dev/null &
            fi
            cat "$_f"; return 0
        fi
    fi
    _out="$("$@" 2>/dev/null)"
    if card_json_real "$_out"; then
        mkdir -p "$CARD_CACHE_DIR" 2>/dev/null
        printf '%s' "$_out" > "$_f.tmp.$$" 2>/dev/null && mv "$_f.tmp.$$" "$_f" 2>/dev/null
        printf '%s' "$_now" > "$_ts" 2>/dev/null
    else
        _out='{}'
    fi
    printf '%s' "$_out"
}
card_status_json() { card_cached_json status sh "$CARD" status --json; }
card_usage_json() { card_cached_json usage sh "$CARD" usage --json; }
# 工具详情缓存：~50 个工具 status 串行跑是 tools 接口慢的主因，
# 结果缓存 180 秒；工具写操作后清对应缓存（见 tool 分支）。
DETAIL_CACHE_DIR="$STATE_DIR/tool-detail"
tool_detail_cached() {
    _f="$DETAIL_CACHE_DIR/$1.txt"; _ts="$DETAIL_CACHE_DIR/$1.ts"
    _now="$(date +%s 2>/dev/null || echo 0)"
    if [ -f "$_f" ] && [ -f "$_ts" ]; then
        _age=$(( _now - $(cat "$_ts" 2>/dev/null || echo 0) ))
        if [ "$_age" -ge 0 ] && [ "$_age" -lt 180 ]; then cat "$_f"; return 0; fi
        if [ "$_age" -ge 180 ] && [ "$_age" -lt 3600 ]; then
            if [ -n "${BG_REFRESH_HELD:-}" ]; then
                _o="$(tool_detail "$1")"; printf '%s' "$_o" > "$_f.tmp.$$" && mv "$_f.tmp.$$" "$_f"; printf '%s' "$(date +%s)" > "$_ts"
            elif bg_refresh_acquire; then
                ( exec >/dev/null 2>&1 </dev/null; BG_REFRESH_HELD=1; export BG_REFRESH_HELD; _o="$(tool_detail "$1")"; printf '%s' "$_o" > "$_f.tmp.$$.bg" && mv "$_f.tmp.$$.bg" "$_f"; printf '%s' "$(date +%s)" > "$_ts"; bg_refresh_release ) >/dev/null 2>&1 </dev/null &
            fi
            cat "$_f"; return 0
        fi
    fi
    _out="$(tool_detail "$1")"
    mkdir -p "$DETAIL_CACHE_DIR" 2>/dev/null
    printf '%s' "$_out" > "$_f.tmp.$$" 2>/dev/null && mv "$_f.tmp.$$" "$_f" 2>/dev/null
    printf '%s' "$_now" > "$_ts" 2>/dev/null
    printf '%s' "$_out"
}
tools_items_json() { # $1=工具 id 列表（空=全部）
    _ids="${1:-$TOOL_IDS}"
    # 并行预热详情缓存（最多 3 路，止血降并发）：串行逐个跑 status 真机约 11 秒，
    # 并行+180 秒缓存后首屏只剩最慢那个工具的时间量级。
    _warm=""
    for _id in $_ids; do
        case "$_id" in router-ssh|web-ui) continue ;; esac
        _script="$(tool_script "$_id")"; [ -n "$_script" ] || continue
        _warm="$_warm $_id" # manual/hybrid 手动直达、switch 也给只读 status，详情全给
    done
    _n=0
    for _id in $_warm; do
        tool_detail_cached "$_id" >/dev/null 2>&1 &
        _n=$((_n+1)); [ $((_n % 3)) = 0 ] && wait
    done
    wait
    _first=1
    for _id in $_ids; do
        _kind="$(tool_kind "$_id")"
        _script="$(tool_script "$_id")"
        _present=false; [ -n "$_script" ] && _present=true
        _enabled=false; _detail=""
        case "$_id" in
            router-ssh)
                if [ -d "${ROUTER_SSH_DIR:-/data/router-ssh}" ]; then
                    _enabled=true; _detail="installed=${ROUTER_SSH_DIR:-/data/router-ssh}"
                fi ;;
            web-ui)
                _enabled=true
                _detail="port=$(cat "$STATE_DIR/web-ui.port" 2>/dev/null || cfg_get port 18080)" ;;
            *)
                if [ "$_kind" = "manual" ]; then _enabled=true # hybrid 的 enabled=定时/自动开关状态，不挡手动
                elif tool_enabled "$_id"; then _enabled=true; fi
                if [ "$_present" = "true" ]; then # status 只读探测，详情不被开关藏
                    _detail="$(tool_detail_cached "$_id")"
                fi
                if [ "$_id" = "wifi-qr" ]; then
                    _sp="$(wifi_qr_share_path)"
                    [ -n "$_sp" ] && _detail="$_detail
share_path=$_sp"
                fi ;;
        esac
        _sched="$(tool_tick_schedule "$_id")"
        _cron=null
        if [ -n "$_sched" ]; then
            if cron_has "$_id"; then _cron=true; else _cron=false; fi
        fi
        [ "$_first" = "1" ] || printf ','
        _first=0
        printf '{"id":"%s","kind":"%s","present":%s,"enabled":%s,"cron":%s,"detail":"%s"}' \
            "$_id" "$_kind" "$_present" "$_enabled" "$_cron" \
            "$(json_escape_text "$_detail")"
    done
}

# tools 整体结果缓存：70 个工具逐个 fork 的累积开销是冷启动大头，
# 180 秒内直接回、1 小时内先回旧值全局单飞后台刷新；工具写操作后清缓存。
tools_items_cached() { # $1=page（空/all=全部）
    _page="${1:-all}"
    case "$_page" in devices|network|proxy|extras|files|tools|config) ;; *) _page=all ;; esac
    _f="$STATE_DIR/tools-items-$_page.json"; _ts="$STATE_DIR/tools-items-$_page.ts"
    _now="$(date +%s 2>/dev/null || echo 0)"
    if [ -s "$_f" ] && [ -f "$_ts" ]; then
        _age=$(( _now - $(cat "$_ts" 2>/dev/null || echo 0) ))
        if [ "$_age" -ge 0 ] && [ "$_age" -lt 180 ]; then cat "$_f"; return 0; fi
        if [ "$_age" -ge 180 ] && [ "$_age" -lt 3600 ]; then
            if [ -n "${BG_REFRESH_HELD:-}" ]; then
                _o="$(tools_items_json "$(page_tool_ids "$_page")")"; [ -n "$_o" ] && { printf '%s' "$_o" > "$_f.tmp.$$" && mv "$_f.tmp.$$" "$_f"; printf '%s' "$(date +%s)" > "$_ts"; }
            elif bg_refresh_acquire; then
                ( exec >/dev/null 2>&1 </dev/null; BG_REFRESH_HELD=1; export BG_REFRESH_HELD; _o="$(tools_items_json "$(page_tool_ids "$_page")")"; [ -n "$_o" ] && { printf '%s' "$_o" > "$_f.tmp.$$.bg" && mv "$_f.tmp.$$.bg" "$_f"; printf '%s' "$(date +%s)" > "$_ts"; }; bg_refresh_release ) >/dev/null 2>&1 </dev/null &
            fi
            cat "$_f"; return 0
        fi
    fi
    _out="$(tools_items_json "$(page_tool_ids "$_page")")"
    mkdir -p "$STATE_DIR" 2>/dev/null
    printf '%s' "$_out" > "$_f.tmp.$$" 2>/dev/null && mv "$_f.tmp.$$" "$_f" 2>/dev/null
    printf '%s' "$_now" > "$_ts" 2>/dev/null
    printf '%s' "$_out"
}

# --- WiFi 二维码分享：卡片内直接出码，分享链接带随机令牌（24h）---
# 生成前只有登录后能看码；点「生成分享页」才落令牌，链接可打开/复制
# 给客人，过期或重新生成后旧链接失效。令牌文件 600，不入仓。
WIFI_QR_STATE="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
wifi_qr_share_file() { printf '%s/wifi-qr-share.token' "$WIFI_QR_STATE"; }
wifi_qr_share_path() { # 有效分享链接的相对路径，无/过期为空
    _f="$(wifi_qr_share_file)"; [ -f "$_f" ] || return 0
    read -r _tok _exp < "$_f" 2>/dev/null || return 0
    case "$_tok" in ''|*[!0-9a-f]*) return 0 ;; esac
    case "$_exp" in ''|*[!0-9]*) return 0 ;; esac
    [ "$_exp" -gt "$(date +%s)" ] || return 0
    printf 'cgi-bin/api.sh?action=wifi-qr&token=%s' "$_tok"
}
wifi_qr_make_share() { # 生成/刷新令牌，打印相对路径
    mkdir -p "$WIFI_QR_STATE" || return 1
    _tok="$(new_token | cut -c1-24)"
    [ -n "$_tok" ] || return 1
    printf '%s %s\n' "$_tok" "$(( $(date +%s) + 86400 ))" > "$(wifi_qr_share_file)"
    chmod 600 "$(wifi_qr_share_file)"
    wifi_qr_share_path
}
wifi_qr_token_ok() {
    _want="$(wifi_qr_share_path)"
    [ -n "$_want" ] && [ "$(param token)" = "${_want##*token=}" ]
}

# --- 在线设备：参考米家设备列表的呈现（名字/在线/连接方式/信号），
# 全部用通用来源自研实现，不抄厂商代码/资源。名字优先级：
# 用户别名(config/device-names.conf) > UCI 静态租约名 > /etc/ethers >
# DHCP 主机名 > hosts 里 IP 对应名 > OUI 厂商/随机MAC/未知兜底。
# 连接方式/信号来自 iwinfo assoclist（标准与厂商表格两种格式都认），
# ARP 接口 eth* 判有线。
DEVICE_NAMES_CONF="$CONFIG_DIR/device-names.conf"
DEVICE_HIDDEN_CONF="$CONFIG_DIR/device-hidden.conf"
devices_json() {
    _hidden=""
    [ -f "$DEVICE_HIDDEN_CONF" ] && _hidden="$(tr 'A-Z' 'a-z' < "$DEVICE_HIDDEN_CONF")"
    _names=""
    if [ -f "$DEVICE_NAMES_CONF" ]; then
        _names="$(awk -F= 'NF>=2 && $1!="" {n=$0; sub(/^[^=]*=/,"",n);
            printf "%s\t%s\talias\n", tolower($1), n}' "$DEVICE_NAMES_CONF")"
    fi
    if command -v "$UCI_BIN" >/dev/null 2>&1; then
        _uci="$("$UCI_BIN" -q show dhcp 2>/dev/null | awk '
            function unq(v){ gsub(/^'\''|'\''$/,"",v); return v }
            /\.mac=/ { sec=$0; sub(/\.mac=.*/,"",sec); mac[sec]=tolower(unq(substr($0,index($0,"=")+1))) }
            /\.name=/ { sec=$0; sub(/\.name=.*/,"",sec); nm[sec]=unq(substr($0,index($0,"=")+1)) }
            END { for (k in mac) if (nm[k]!="") printf "%s\t%s\tstatic\n", mac[k], nm[k] }')"
        [ -n "$_uci" ] && _names="$_names
$_uci"
    fi
    if [ -f "$ETHERS_FILE" ]; then
        _eth="$(awk '$1 ~ /:/ && $2!="" && $1!~/^#/ {printf "%s\t%s\tethers\n", tolower($1), $2}' "$ETHERS_FILE")"
        [ -n "$_eth" ] && _names="$_names
$_eth"
    fi
    _static=""
    if command -v "$UCI_BIN" >/dev/null 2>&1; then
        _static="$("$UCI_BIN" -q show dhcp 2>/dev/null | awk '
            function unq(v){ gsub(/^'\''|'\''$/,"",v); return v }
            /\.mac=/ { sec=$0; sub(/\.mac=.*/,"",sec); sub(/^dhcp\./,"",sec);
                mac[sec]=tolower(unq(substr($0,index($0,"=")+1))) }
            /\.ip=/ { sec=$0; sub(/\.ip=.*/,"",sec); sub(/^dhcp\./,"",sec);
                ip[sec]=unq(substr($0,index($0,"=")+1)) }
            END { for (k in mac) if (ip[k]!="")
                printf "%s\t%s\t%s\n", mac[k], ip[k], (k ~ /^ruinyan_/ ? "1" : "0") }')"
    fi
    _control=""
    [ -f "$CONFIG_DIR/device-control.rules" ] && _control="$(cat "$CONFIG_DIR/device-control.rules")"
    _hosts=""
    for _hf in "$HOSTS_SYS_FILE" "$CONFIG_DIR/hosts"; do
        [ -f "$_hf" ] || continue
        _h="$(awk '$1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && $2!="" && $2!="localhost" && $2!="ruinyan.home" && $2!="broadcasthost" {printf "%s\t%s\n", $1, $2}' "$_hf")"
        [ -n "$_h" ] && _hosts="$_hosts
$_h"
    done
    _wifi=""
    if command -v "$IWINFO_BIN" >/dev/null 2>&1; then
        for _if in $("$IWINFO_BIN" 2>/dev/null | awk '/^[a-zA-Z]/ {print $1}'); do
            _assoc="$("$IWINFO_BIN" "$_if" assoclist 2>/dev/null)" || continue
            [ -n "$_assoc" ] || continue
            _w="$(printf '%s\n' "$_assoc" | awk '
                /^channel:/ { ch=$2 }
                /^CLIENT_MAC/ { vendor=1; next }
                vendor && $1 ~ /:/ { band=(ch!="" && ch<=14)?"wifi-2.4g":"wifi-5g";
                    printf "%s\t%s\t%s\t%s\t%s\t%s\n", tolower($1), band, $4, $7, $12, $19; next }
                $1 ~ /:/ && $3=="dBm" { printf "%s\twifi\t%s\t\t\t\n", tolower($1), $2 }')"
            [ -n "$_w" ] && _wifi="$_wifi
$_w"
        done
    fi
    awk -v leases="$DHCP_LEASES" -v arp="$ARP_FILE" \
        -v names="$_names" -v hosts="$_hosts" -v wifi="$_wifi" -v hidden="$_hidden" \
        -v static="$_static" -v control="$_control" '
        function vendor(mac,   oui) {
            oui=toupper(substr(mac,1,8))
            if (oui in V) return V[oui]
            return "" }
        function esc(t) { gsub(/\\/,"\\\\",t); gsub(/"/,"\\\"",t); return t }
        function devtype(t) { t=tolower(t)
            if (t ~ /(iphone|ipad|android|phone|redmi|honor|galaxy|pixel|oneplus|oppo|vivo|realme|huawei|小米手机|手机|平板|tablet)/) return "phone"
            if (t ~ /(macbook|laptop|desktop|notebook|thinkpad|imac|pc-|-pc|电脑|笔记本|主机)/) return "computer"
            if (t ~ /(tv|television|bravia|appletv|chromecast|电视|盒子|投影)/) return "tv"
            if (t ~ /(playstation|ps[45]|xbox|nintendo|switch|steamdeck|游戏机)/) return "game"
            if (t ~ /(nas|synology|qnap|群晖|威联通|存储)/) return "nas"
            if (t ~ /(printer|print|打印机|epson|canon|brother)/) return "printer"
            if (t ~ /(router|gateway|路由器|openwrt|网关)/) return "router"
            if (t ~ /(esp|iot|sensor|bulb|plug|switchbot|aqara|yeelight|智能|插座|灯|摄像头|camera|空调|冰箱|洗衣)/) return "iot"
            return "unknown" }
        function emit(mac, ip, host, source, expires,   kind, disp, vend, conn, sig, on, dtype) {
            mac=tolower(mac); vend=vendor(mac)
            if (mac in alias) { kind=alias_kind[mac]; disp=alias[mac] }
            else if (host!="" && host!="*") { kind="hostname"; disp=host }
            else if (ip in hostname_by_ip) { kind="hosts"; disp=hostname_by_ip[ip] }
            else if (substr(mac,2,1) ~ /[26AaEe]/) { kind="random"; disp="未知设备（随机MAC）" }
            else if (vend!="") { kind="vendor"; disp=vend " 设备" }
            else { kind="unknown"; disp="未知设备" }
            conn="unknown"; sig="null"; on="false"
            dtype=devtype(disp " " host " " vend)
            if (mac in wband) { conn=wband[mac]; on="true";
                if (wsig[mac] ~ /^-?[0-9]+$/) sig=wsig[mac] }
            else if (mac in arp_iface) { on="true";
                if (arp_iface[mac] ~ /^eth/) conn="wired";
                else if (arp_iface[mac] ~ /^wl/) conn="wifi" }
            printf "%s{\"mac\":\"%s\",\"ip\":\"%s\",\"name\":\"%s\",\"name_kind\":\"%s\",\"vendor\":\"%s\",\"type\":\"%s\",\"source\":\"%s\",\"online\":%s,\"hidden\":%s,\"connection\":\"%s\",\"signal_dbm\":%s,\"rx_rate\":%s,\"tx_rate\":%s,\"conn_s\":%s,\"lease_expires\":%s,\"static_ip\":%s,\"static_ours\":%s,\"blocked\":%s,\"limit_kbps\":%s}",
                (count++?",":""), mac, ip, esc(disp), kind, vend, dtype, source, on,
                (mac in hidden_set ? "true" : "false"), conn, sig,
                (wrx[mac] ~ /^[0-9.]+$/ ? wrx[mac] : "null"),
                (wtx[mac] ~ /^[0-9.]+$/ ? wtx[mac] : "null"),
                (wconn[mac] ~ /^[0-9]+$/ ? wconn[mac] : "null"),
                (expires ~ /^[0-9]+$/ ? expires : "null"),
                (mac in static_ip ? "\"" static_ip[mac] "\"" : "null"),
                (static_ours[mac]=="1" ? "true" : "false"),
                ((mac in blocked_set || ip in blocked_set) ? "true" : "false"),
                (ip in limit_kbps ? limit_kbps[ip] : "null") }
        BEGIN {
            split("00:03:93 Apple|00:0A:27 Apple|3C:07:54 Apple|AC:DE:48 Apple|F0:18:98 Apple|" \
              "00:12:47 Samsung|5C:3C:27 Samsung|8C:77:12 Samsung|00:E0:FC Huawei|48:DB:50 Huawei|F4:DC:F9 Honor|" \
              "64:09:80 Xiaomi|78:11:DC Xiaomi|F8:A4:5F Xiaomi|50:C7:BF TP-Link|64:66:B3 TP-Link|" \
              "00:1B:21 Intel|3C:FD:FE Intel|8C:8D:28 Intel|00:E0:4C Realtek|24:0A:C4 Espressif|" \
              "30:AE:A4 Espressif|84:CC:A8 Espressif|B8:27:EB Raspberry Pi|DC:A6:32 Raspberry Pi|" \
              "E4:5F:01 Raspberry Pi|3C:5A:B4 Google|F4:F5:D8 Google|00:FC:8B Amazon|44:65:0D Amazon|" \
              "00:15:5D Microsoft|7C:1E:52 Microsoft|00:14:22 Dell|F8:BC:12 Dell|54:EE:75 Lenovo|" \
              "1C:87:2C ASUSTek|00:0C:76 Foxconn|00:15:AF AzureWave|00:04:4B NVIDIA|00:1D:0F TP-Link", pairs, "|")
            for (i in pairs) { split(pairs[i], kv, " "); V[kv[1]]=substr(pairs[i],10) }
            nn=split(static, lines, "\n")
            for (i=1;i<=nn;i++) { if (split(lines[i], f, "\t")>=3) {
                static_ip[f[1]]=f[2]; static_ours[f[1]]=f[3] } }
            nn=split(control, lines, "\n")
            for (i=1;i<=nn;i++) { split(lines[i], f, " ")
                if (f[1]=="block") blocked_set[tolower(f[2])]=1
                else if (f[1]=="limit" && f[3] ~ /^[0-9]+$/) limit_kbps[f[2]]=f[3] }
            nn=split(hidden, lines, "\n")
            for (i=1;i<=nn;i++) if (lines[i]!="") hidden_set[lines[i]]=1
            nn=split(names, lines, "\n")
            for (i=1;i<=nn;i++) { if (split(lines[i], f, "\t")>=3 && !(f[1] in alias)) {
                alias[f[1]]=f[2]; alias_kind[f[1]]=f[3] } }
            nn=split(hosts, lines, "\n")
            for (i=1;i<=nn;i++) { if (split(lines[i], f, "\t")>=2 && !(f[1] in hostname_by_ip))
                hostname_by_ip[f[1]]=f[2] }
            nn=split(wifi, lines, "\n")
            for (i=1;i<=nn;i++) { if (split(lines[i], f, "\t")>=2) {
                wband[f[1]]=f[2]; wsig[f[1]]=f[3]; wrx[f[1]]=f[4]; wtx[f[1]]=f[5]; wconn[f[1]]=f[6] } }
            while ((getline line < arp) > 0) {
                n=split(line, f, /[ \t]+/)
                if (n>=6 && f[3]=="0x2" && f[4]!="00:00:00:00:00:00") {
                    arp_iface[tolower(f[4])]=f[6]
                    if (!(tolower(f[4]) in arp_ip)) {
                        arp_ip[tolower(f[4])]=f[1]; arp_order[++arp_n]=tolower(f[4]) } } }
            while ((getline line < leases) > 0) {
                n=split(line, f, /[ \t]+/)
                if (n>=4 && !(tolower(f[2]) in seen)) {
                    seen[tolower(f[2])]=1; emit(f[2], f[3], f[4], "dhcp", f[1]) } }
            # ARP 里有但没租约的（静态 IP 等）也并进来
            for (i=1;i<=arp_n;i++) {
                m=arp_order[i]
                if (!(m in seen)) { seen[m]=1; emit(m, arp_ip[m], "*", "arp", "") } }
        }' 2>/dev/null
}


# --- 首页网络信息卡（只读）：型号/固件/WAN/网关/DNS/负载/温度/WiFi 概览 ---
# 通用来源：/etc/openwrt_release、device-tree、ubus network.interface.wan，
# 兜底 UCI/ip route/resolv.conf。查不到明说 unknown/空，不编造。WiFi 密码不回显。
router_model() {
    _m="$(tr -d '\0' < "$DEVICE_TREE_MODEL" 2>/dev/null)"
    [ -n "$_m" ] || _m="$(sed -n "s/^DISTRIB_TARGET=['\"]\?\([^'\"]*\).*/\1/p" "$OPENWRT_RELEASE" 2>/dev/null | head -n 1)"
    printf '%s' "${_m:-unknown}"
}
firmware_version() {
    _v="$(sed -n "s/^DISTRIB_RELEASE=['\"]\?\([^'\"]*\).*/\1/p" "$OPENWRT_RELEASE" 2>/dev/null | head -n 1)"
    [ -n "$_v" ] || _v="$(sed -n "s/^DISTRIB_DESCRIPTION=['\"]\?\([^'\"]*\).*/\1/p" "$OPENWRT_RELEASE" 2>/dev/null | head -n 1)"
    printf '%s' "${_v:-unknown}"
}
cpu_temp_c() {
    for _z in "$THERMAL_DIR"/thermal_zone*/temp; do
        [ -r "$_z" ] || continue
        _t="$(cat "$_z" 2>/dev/null)"
        case "$_t" in ''|*[!0-9-]*) continue ;; esac
        if [ "$_t" -gt 1000 ]; then awk -v t="$_t" 'BEGIN{printf "%.1f", t/1000}'
        else printf '%s' "$_t"; fi
        return
    done
    printf 'null'
}
wifi_overview_json() {
    command -v "$UCI_BIN" >/dev/null 2>&1 || { printf ''; return; }
    "$UCI_BIN" show wireless 2>/dev/null | awk '
        function unq(v){ gsub(/^'\''|'\''$/,"",v); return v }
        function esc(t){ gsub(/\\/,"\\\\",t); gsub(/"/,"\\\"",t); return t }
        /^wireless\.[^.=]+=wifi-device/ { sec=$0; sub(/^wireless\./,"",sec); sub(/=.*/,"",sec); dev[sec]=1 }
        /^wireless\.[^.=]+=wifi-iface/ { sec=$0; sub(/^wireless\./,"",sec); sub(/=.*/,"",sec); iface[++ni]=sec }
        { line=$0; sub(/^wireless\./,"",line); eq=index(line,"="); kv=substr(line,1,eq-1)
          dot=index(kv,"."); if (dot==0) next; sec=substr(kv,1,dot-1); key=substr(kv,dot+1)
          if (key=="key" || key=="password") next
          val[sec SUBSEP key]=unq(substr(line,eq+1)) }
        END { for (i=1;i<=ni;i++) { s=iface[i]; d=val[s SUBSEP "device"]
            printf "%s{\"section\":\"%s\",\"ssid\":\"%s\",\"network\":\"%s\",\"encryption\":\"%s\",\"channel\":\"%s\",\"band\":\"%s\",\"htmode\":\"%s\",\"hidden\":%s,\"disabled\":%s}",
              (c++?",":""), esc(s), esc(val[s SUBSEP "ssid"]), esc(val[s SUBSEP "network"]),
              esc(val[s SUBSEP "encryption"]), esc(val[d SUBSEP "channel"]),
              esc(val[d SUBSEP "band"]), esc(val[d SUBSEP "htmode"]),
              (val[s SUBSEP "hidden"]=="1"?"true":"false"),
              (val[s SUBSEP "disabled"]=="1"?"true":"false") } }'
}
extra_storage_json() { # 扩展空间候选/已挂分区（probe quick，不全扫内容，首页闪存区用）
    _es="$(tool_script extra-storage)"
    [ -n "$_es" ] || { printf '[]'; return; }
    run_with_timeout 5 sh "$_es" probe quick 2>/dev/null | awk -F'\t' '
      $4=="candidate" || $4=="mounted" || $4=="inuse" {
        gsub(/"/,"",$1); gsub(/"/,"",$5); gsub(/"/,"",$6)
        printf "%s{\"name\":\"%s\",\"size_kb\":%d,\"state\":\"%s\",\"mountpoint\":\"%s\",\"content\":\"%s\",\"autostart\":%s,\"avail_kb\":%s,\"total_kb\":%s}",
          (n++?",":""), $1, $3, $4, $5, $6, ($7=="1"?"true":"false"), ($8~/^[0-9]+$/?$8:"null"), ($9~/^[0-9]+$/?$9:"null") }
      BEGIN{printf "["} END{printf "]"}'
}
usb_storage_json() { # 外接存储精准检测：SD/USB 块设备已挂载的（排除闪存 ubi/mtd、tmpfs、系统挂载）
    [ -f "$MOUNTS_FILE" ] || { printf ''; return; }
    awk '
      $3=="tmpfs" || $3=="ramfs" || $3=="squashfs" || $3=="ubifs" || $3=="jffs2" || $3=="overlay" || $3=="proc" || $3=="sysfs" {next}
      $2=="/" || $2=="/data" || $2 ~ /^\/data\/ruinyan-router\/extra\// {next}
      ($1 ~ /^\/dev\/sd[a-z]/) || ($1 ~ /^\/dev\/mmcblk[0-9]/ && $2 ~ /^\/(mnt|media|usb|run\/media)(\/|$)/) || ($2 ~ /^\/(mnt|media|usb|run\/media)\// && $1 ~ /^\/dev\//) {
        if (!seen[$2]++) print $1, $2, $3 }' "$MOUNTS_FILE" 2>/dev/null | while read -r _dev _mp _fs; do
        _kind=external-other
        case "$(basename "$_dev")" in mmcblk*) _kind=external-sd ;;
          *) _real="$(readlink -f "/sys/class/block/$(basename "$_dev")/device" 2>/dev/null)"
             case "$_real" in */usb*|*usb[0-9]*) _kind=external-usb ;; esac ;; esac
        "${DF_BIN:-df}" -k "$_mp" 2>/dev/null | awk -v dev="$_dev" -v mp="$_mp" -v fs="$_fs" -v kind="$_kind" 'NR==2{
            printf "{\"device\":\"%s\",\"mount\":\"%s\",\"fstype\":\"%s\",\"kind\":\"%s\",\"total_kb\":%s,\"used_kb\":%s,\"avail_kb\":%s}\n",
            dev, mp, fs, kind, $2, $3, $4}'
    done | awk '{printf "%s%s", (NR>1?",":""), $0}'
}
external_storage_json() { usb_storage_json; }
storage_targets_json() { # 备份/日志/大文件当前存放位置（extra-storage.conf）
    _f="$CONFIG_DIR/extra-storage.conf"
    _b="$(sed -n 's/^target_backup=//p' "$_f" 2>/dev/null | tail -n 1)"
    _l="$(sed -n 's/^target_log=//p' "$_f" 2>/dev/null | tail -n 1)"
    _fi="$(sed -n 's/^target_files=//p' "$_f" 2>/dev/null | tail -n 1)"
    printf '{"backup":"%s","log":"%s","files":"%s"}' \
      "$(json_escape "${_b:-data}")" "$(json_escape "${_l:-data}")" "$(json_escape "${_fi:-data}")"
}
network_json() {
    _wan_ip=""; _gw=""; _proto=""; _dns=""
    if command -v "$UBUS_BIN" >/dev/null 2>&1; then
        _ub="$("$UBUS_BIN" call network.interface.wan status 2>/dev/null)"
        if [ -n "$_ub" ]; then
            _proto="$(printf '%s' "$_ub" | sed -n 's/.*"proto": *"\([^"]*\)".*/\1/p' | head -n 1)"
            _wan_ip="$(printf '%s' "$_ub" | sed -n 's/.*"address": *"\([0-9.]*\)".*/\1/p' | head -n 1)"
            _gw="$(printf '%s' "$_ub" | sed -n 's/.*"nexthop": *"\([0-9.]*\)".*/\1/p' | head -n 1)"
            _dns="$(printf '%s' "$_ub" | awk '/"dns-server"/{f=1} f&&/"[0-9]+\.[0-9.]+"/{gsub(/[" ,]/,""); print} /\]/{if(f)exit}')"
        fi
    fi
    if command -v "$UCI_BIN" >/dev/null 2>&1; then
        [ -n "$_proto" ] || _proto="$("$UCI_BIN" -q get network.wan.proto 2>/dev/null)"
        [ -n "$_wan_ip" ] || _wan_ip="$("$UCI_BIN" -q get network.wan.ipaddr 2>/dev/null)"
        [ -n "$_gw" ] || _gw="$("$UCI_BIN" -q get network.wan.gateway 2>/dev/null)"
        [ -n "$_dns" ] || _dns="$("$UCI_BIN" -q get network.wan.dns 2>/dev/null | tr ' ' '\n')"
    fi
    [ -n "$_gw" ] || _gw="$("$IP_BIN" route 2>/dev/null | awk '/^default/{print $3; exit}')"
    _dns="$(printf '%s\n' "$_dns" | awk '/^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/')"
    if [ -z "$_dns" ]; then
        for _rf in "${RESOLV_AUTO:-/tmp/resolv.conf.auto}" "$RESOLV_CONF"; do
            [ -f "$_rf" ] && _dns="$_dns
$(awk '$1=="nameserver" && $2 ~ /^[0-9]+\./{print $2}' "$_rf" 2>/dev/null)"
        done
        _dns="$(printf '%s\n' "$_dns" | sort -u | sed '/^$/d')"
    fi
    _dns_json="$(printf '%s\n' "$_dns" | awk '/^[0-9a-fA-F.:]+$/{printf "%s\"%s\"", (c++?",":""), $0}')"
    _load="$(awk '{printf "%s %s %s", $1, $2, $3}' "$PROC_LOADAVG" 2>/dev/null)"
    printf '{"model":"%s","firmware":"%s","wan_ip":"%s","gateway":"%s","wan_proto":"%s","dns":[%s],"load":"%s","temp_c":%s,"wifi":[%s],"usb":[%s]}' \
        "$(json_escape "$(router_model)")" "$(json_escape "$(firmware_version)")" \
        "$_wan_ip" "$_gw" "$(json_escape "$_proto")" "$_dns_json" "$_load" \
        "$(cpu_temp_c)" "$(wifi_overview_json)" "$(usb_storage_json)"
}
# 离线设备历史：device-watch 注册表里不在当前 ARP 在线集的
offline_devices_json() {
    [ -f "$DEVICE_REGISTRY" ] || { printf ''; return; }
    _online=""
    [ -f "$ARP_FILE" ] && _online="$(awk 'NR>1 && $3=="0x2" {print tolower($4)}' "$ARP_FILE" 2>/dev/null)"
    awk -F'\t' -v online="$_online" '
        function esc(t){ gsub(/\\/,"\\\\",t); gsub(/"/,"\\\"",t); return t }
        BEGIN { n=split(online, a, "\n"); for (i=1;i<=n;i++) on[a[i]]=1 }
        NF>=5 && !($1 in on) {
            printf "%s{\"mac\":\"%s\",\"ip\":\"%s\",\"name\":\"%s\",\"first_seen\":%s,\"last_seen\":%s}",
            (c++?",":""), $1, $2, esc($3), $4, $5 }' "$DEVICE_REGISTRY" 2>/dev/null
}
valid_ipv4() { printf '%s' "$1" | awk -F. 'NF==4{for(i=1;i<=4;i++){if($i!~/^[0-9]+$/||$i<0||$i>255)exit 1}exit 0}{exit 1}'; }
valid_mac() { case "$1" in [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) return 0;; *) return 1;; esac; }

# --- 日志框终端：默认关，开启须确认（前端弹确认 + 接口要 confirm=1）---
# 开启后登录会话可在日志框输入任意 shell 命令（root），等同 SSH 权限，
# 所以默认关、开关落 config/terminal.conf（600），命令审计落 state。
# 单条命令非交互：stdin /dev/null、30 秒超时、输出截断 16KB。
TERMINAL_CONF="$CONFIG_DIR/terminal.conf"
terminal_enabled() { [ "$(cfg_get_from "$TERMINAL_CONF" enabled 0)" = "1" ]; }
# 终端当前路径：记住 cd 到哪，提示符显示，下一条接着（state 不入仓）
TERMINAL_CWD_FILE="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}/terminal.cwd"
terminal_cwd() {
    _c=""; [ -f "$TERMINAL_CWD_FILE" ] && _c="$(cat "$TERMINAL_CWD_FILE" 2>/dev/null)"
    if [ -n "$_c" ] && [ -d "$_c" ]; then printf '%s' "$_c"
    elif [ -d /data/ruinyan-router ]; then printf '/data/ruinyan-router'; else printf '/'; fi
}
terminal_audit() { # terminal_audit <rc> <cmd>
    _dir="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
    mkdir -p "$_dir" 2>/dev/null || return 0
    _f="$_dir/terminal-audit.log"
    printf '%s rc=%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$1" \
        "$(printf '%s' "$2" | tr '\n' ' ')" >> "$_f" 2>/dev/null || return 0
    chmod 600 "$_f" 2>/dev/null
    if [ "$(wc -c < "$_f" 2>/dev/null || echo 0)" -gt 262144 ]; then
        tail -c 131072 "$_f" > "$_f.tmp" 2>/dev/null && mv "$_f.tmp" "$_f" && chmod 600 "$_f"
    fi
}

# 文件上传原始流：body 是文件本身不走 key=value，128KB 上限不适用；
# 参数只认 QUERY_STRING（path），管理员才行，落盘走 file-manager 权限模型。
if [ "$(param action)" = "file-upload" ]; then
    [ "${REQUEST_METHOD:-GET}" = "POST" ] || fail 405 "上传要用 POST"
    authed || fail 401 "先登录"
    need_admin
    _up_path="$(param path)"
    [ -n "$_up_path" ] && [ "${#_up_path}" -le 1024 ] || fail 400 "路径不合法"
    case "$_up_path" in *"
"*) fail 400 "路径不能带换行" ;; esac
    _fm="$(tool_script file-manager)"
    [ -n "$_fm" ] || fail 500 "文件管理器未部署"
    _len="${CONTENT_LENGTH:-0}"
    case "$_len" in ''|*[!0-9]*) _len=0 ;; esac
    _out="$(head -c "$_len" 2>/dev/null | sh "$_fm" upload-raw "$_up_path" --confirm 2>&1)"; _rc=$?
    if [ "$_rc" = "0" ]; then header_json; printf '{"ok":true,"output":"%s"}\n' "$(json_escape "$_out")"
    else fail 400 "$_out"; fi
    exit 0
fi
if [ "${REQUEST_METHOD:-GET}" = "POST" ]; then
    len="${CONTENT_LENGTH:-0}"
    case "$len" in ''|*[!0-9]*) len=0 ;; esac
    [ "$len" -le 131072 ] || fail 413 "请求太大了"
    BODY="$(head -c "$len" 2>/dev/null || true)"
fi
PARAMS="${QUERY_STRING:-}&$BODY"
action="$(param action)"; [ -n "$action" ] || action=status
# 统一 API 入口：action=api&v=1&resource=<资源>，资源名与旧 action 一一对应，
# 旧 action=... 直达继续兼容。资源白名单外一律 400，不拼自由命令。
API_RESOURCES="login logout status tools tool config set-port tailscale change-password readonly-password wizard validate api-info hosts hosts-preview hosts-save hosts-rollback hosts-apply home-host notify notify-save notify-test uninstall-router factory-reset update-router terminal-state terminal-set terminal-run device-rename device-hide device-static-bind device-static-unbind diagnose wifi-qr wifi-qr-svg file-get"
if [ "$action" = "api" ]; then
    [ "$(param v)" = "1" ] || fail 400 "只支持 v=1"
    action="$(param resource)"
    case " $API_RESOURCES " in *" $action "*) ;; *) fail 400 "未知 resource" ;; esac
fi

case "$action" in
    login)
        [ "$(cfg_get enabled 0)" = "1" ] || fail 403 "网页界面未启用"
        want="$(cfg_get password_sha256 '')"
        [ -n "$want" ] || fail 403 "还没设登录密码"
        _hash="$(sha256_of "$(param password)")"
        _role=""
        if [ "$_hash" = "$want" ]; then _role=admin
        elif [ -n "$(cfg_get readonly_password_sha256 '')" ] \
            && [ "$_hash" = "$(cfg_get readonly_password_sha256 '')" ]; then _role=readonly
        else fail 401 "密码不对"; fi
        mkdir -p "$SESSION_STATE_DIR" && chmod 700 "$SESSION_STATE_DIR" 2>/dev/null
        sess="$(new_session "$_role")" || fail 500 "会话生成失败"
        header_json "Set-Cookie: ruinyan_session=$sess; HttpOnly; Path=/; SameSite=Strict"
        printf '{"ok":true,"role":"%s","api_version":1}\n' "$_role"
        ;;
    logout)
        _tok="$(session_token)"
        case "$_tok" in ''|*[!A-Za-z0-9_-]*) ;; *) rm -f "$SESSION_DIR/$_tok" "$LEGACY_SESSION_DIR/$_tok" ;; esac
        if [ -f "$SESSION_FILE" ] && [ "$(cat "$SESSION_FILE" 2>/dev/null)" = "$_tok" ]; then
            rm -f "$SESSION_FILE"
        fi
        if [ -f "$LEGACY_SESSION_FILE" ] && [ "$(cat "$LEGACY_SESSION_FILE" 2>/dev/null)" = "$_tok" ]; then
            rm -f "$LEGACY_SESSION_FILE"
        fi
        header_json "Set-Cookie: ruinyan_session=; HttpOnly; Path=/; SameSite=Strict; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT"
        printf '{"ok":true}\n'
        ;;
    wifi-qr|wifi-qr-svg)
        # 分享页：带有效令牌免登录（客人打开），或已登录直接看；
        # SVG 码图只给已登录的卡片内嵌，不单独免登录露密码码
        if [ "$action" = "wifi-qr-svg" ]; then authed || fail 401 "先登录"
        elif ! wifi_qr_token_ok && ! authed; then fail 401 "分享链接无效或已过期，重新生成一条"; fi
        wscript="$(tool_script wifi-qr)"
        [ -n "$wscript" ] || fail 500 "WiFi 二维码工具未部署"
        if [ "$action" = "wifi-qr-svg" ]; then
            _band="$(param band)"; case "$_band" in 5|5G) _band=5 ;; *) _band=2.4 ;; esac
            svg="$(run_with_timeout 30 sh "$wscript" svg --band "$_band" 2>/dev/null)"; rc=$?
            [ "$rc" = "0" ] && [ -n "$svg" ] || fail 500 "二维码生成失败"
            printf 'Content-Type: image/svg+xml\r\nCache-Control: no-store\r\n\r\n%s\n' "$svg"
        else
            run_with_timeout 30 sh "$wscript" html >/dev/null 2>&1 \
                || fail 500 "二维码生成失败"
            printf 'Content-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nX-Robots-Tag: noindex\r\n\r\n'
            cat "$WIFI_QR_STATE/wifi-qr.html"
        fi
        ;;
    status|tools|tool|config|set-port|tailscale|change-password|readonly-password|wizard|validate|api-info|hosts|hosts-preview|hosts-save|hosts-rollback|hosts-apply|home-host|notify|notify-save|notify-test|uninstall-router|factory-reset|update-router|terminal-state|terminal-set|terminal-run|device-rename|device-hide|device-static-bind|device-static-unbind|diagnose|file-get)
        authed || fail 401 "先登录"
        # 只读角色：只放行查看类动作，写操作服务端直接拦（前端禁用只是提示）
        if ! is_admin; then
            case "$action" in
                status|tools|config|hosts|notify|terminal-state|diagnose|validate|api-info|file-get) ;;
                tool) readonly_tool_op_ok "$(param op)" \
                    || fail 403 "只读账号只能看，不能改" ;;
                tailscale) [ "$(param cmd)" = "check-update" ] \
                    || fail 403 "只读账号只能看，不能改" ;;
                *) fail 403 "只读账号只能看，不能改" ;;
            esac
        fi
        case "$action" in
            file-get)
                # 预览/下载流式输出（图片视频音乐在线看、Range 拖进度）；
                # 路径先经 file-manager stat-path 做白名单+敏感校验
                _fg_path="$(param path)"
                [ -n "$_fg_path" ] && [ "${#_fg_path}" -le 1024 ] || fail 400 "路径不合法"
                _fm="$(tool_script file-manager)"
                [ -n "$_fm" ] || fail 500 "文件管理器未部署"
                _st="$(sh "$_fm" stat-path "$_fg_path" 2>&1)" || fail 400 "$_st"
                _real="$(printf '%s\n' "$_st" | sed -n 's/^path=//p' | tail -n 1)"
                _size="$(printf '%s\n' "$_st" | sed -n 's/^size=//p' | tail -n 1)"
                _name="$(printf '%s\n' "$_st" | sed -n 's/^name=//p' | tail -n 1)"
                case "$_size" in ''|*[!0-9]*) fail 500 "文件大小读不到" ;; esac
                _ext="$(printf '%s' "$_name" | sed 's/.*\.//' | tr 'A-Z' 'a-z')"
                case "$_ext" in
                    png) _ct="image/png" ;; jpg|jpeg) _ct="image/jpeg" ;;
                    gif) _ct="image/gif" ;; webp) _ct="image/webp" ;;
                    bmp) _ct="image/bmp" ;; svg) _ct="image/svg+xml" ;;
                    mp4|m4v) _ct="video/mp4" ;; webm) _ct="video/webm" ;;
                    mov) _ct="video/quicktime" ;; mkv) _ct="video/x-matroska" ;;
                    mp3) _ct="audio/mpeg" ;; wav) _ct="audio/wav" ;;
                    ogg) _ct="audio/ogg" ;; m4a) _ct="audio/mp4" ;;
                    flac) _ct="audio/flac" ;; txt|log|md|json|conf|ini|sh) _ct="text/plain; charset=utf-8" ;;
                    pdf) _ct="application/pdf" ;;
                    *) _ct="application/octet-stream" ;;
                esac
                _disp="inline"; [ "$(param dl)" = "1" ] && _disp="attachment"
                _safe_name="$(printf '%s' "$_name" | tr -d '"\\\r\n')"
                _start=0; _end=$((_size-1)); _partial=0
                case "${HTTP_RANGE:-}" in
                    bytes=*-*)
                        _r="${HTTP_RANGE#bytes=}"; _rs="${_r%%-*}"; _re="${_r#*-}"
                        case "$_rs" in ''|*[!0-9]*) _rs=0 ;; esac
                        case "$_re" in ''|*[!0-9]*) _re=$((_size-1)) ;; esac
                        [ "$_re" -ge "$_size" ] && _re=$((_size-1))
                        if [ "$_rs" -le "$_re" ] && [ "$_size" -gt 0 ]; then
                            _start="$_rs"; _end="$_re"; _partial=1
                        fi ;;
                esac
                _clen=$((_end-_start+1)); [ "$_size" = "0" ] && _clen=0
                [ "$_partial" = "1" ] && printf 'Status: 206\r\n'
                printf 'Content-Type: %s\r\n' "$_ct"
                printf 'Content-Length: %s\r\n' "$_clen"
                printf 'Accept-Ranges: bytes\r\n'
                printf 'Content-Disposition: %s; filename="%s"\r\n' "$_disp" "$_safe_name"
                [ "$_partial" = "1" ] && printf 'Content-Range: bytes %s-%s/%s\r\n' "$_start" "$_end" "$_size"
                printf 'Cache-Control: no-store\r\n\r\n'
                if [ "$_clen" -gt 0 ]; then
                    if [ "$_start" = "0" ] && [ "$_clen" = "$_size" ]; then cat "$_real"
                    else dd if="$_real" bs=65536 skip="$_start" count="$_clen" iflag=skip_bytes,count_bytes 2>/dev/null \
                        || tail -c "+$((_start+1))" "$_real" | head -c "$_clen"; fi
                fi
                ;;
            api-info)
                header_json
                printf '{"ok":true,"api_version":1,"role":"%s","resources":"%s","datatypes":["port","web-port","ipv4","ipv6","cidr","mac","hostname","domain","url","email","bool","uint","uint:min:max","int:min:max","time","ssid","password","text:N","chat-id","channel-id","select:a,b,c"],"readonly_ops":"status list check logs diff registry catalog health policy"}\n' \
                    "$(session_role)" "$API_RESOURCES"
                ;;
            validate)
                need_lib
                _vt="$(param type)"; _vv="$(param value)"
                case "$_vt" in *[!A-Za-z0-9:_.,-]*|'') fail 400 "校验类型不合法" ;; esac
                if [ "$(param optional)" = "1" ]; then
                    _err="$(validate_optional "$_vt" "$_vv")"; _rc=$?
                else
                    _err="$(validate_value "$_vt" "$_vv")"; _rc=$?
                fi
                header_json
                printf '{"ok":true,"valid":%s,"error":"%s"}\n' \
                    "$([ "$_rc" = "0" ] && echo true || echo false)" "$(json_escape "$_err")"
                ;;
            readonly-password)
                need_lib; need_post; need_admin
                if [ "$(param disable)" = "1" ]; then
                    out="$(disable_readonly)" || fail 400 "$out"
                    drop_sessions readonly
                else
                    out="$(set_readonly_password "$(param new_password)")" || fail 400 "$out"
                    drop_sessions readonly
                fi
                header_json
                printf '{"ok":true,"readonly_enabled":%s,"message":"%s"}\n' \
                    "$(readonly_enabled && echo true || echo false)" "$(json_escape "$out")"
                ;;
            wizard)
                need_lib
                if [ "${REQUEST_METHOD:-GET}" = "POST" ]; then
                    need_admin
                    out="$(wizard_set "$(param done)" "$(param step)")" || fail 400 "$out"
                fi
                header_json
                printf '{"ok":true,"needed":%s,"done":%s,"step":%s,"password_is_default":%s,"readonly_enabled":%s}\n' \
                    "$(wizard_needed && echo true || echo false)" \
                    "$([ "$(cfg_get wizard_done '')" = "1" ] && echo true || echo false)" \
                    "$(cfg_get wizard_step 0)" \
                    "$(password_is_default && echo true || echo false)" \
                    "$(readonly_enabled && echo true || echo false)"
                ;;
            status)
                mem_total="$(awk '/^MemTotal:/{print $2}' "$PROC_MEMINFO" 2>/dev/null)"
                mem_avail="$(awk '/^MemAvailable:/{print $2}' "$PROC_MEMINFO" 2>/dev/null)"
                [ -n "$mem_avail" ] || mem_avail="$(awk '/^MemFree:/{print $2}' "$PROC_MEMINFO" 2>/dev/null)"
                flash="$(df -k "$DATA_DIR" 2>/dev/null | awk 'NR==2{print $2","$4}')"
                uptime_s="$(awk '{print int($1)}' /proc/uptime 2>/dev/null)"
                _sd="$STATE_DIR/status-par.$$"; mkdir -p "$_sd"
                # 止血: status 并行降 2 路分两批,不四路齐 fork
                card_status_json > "$_sd/card" 2>/dev/null &
                devices_json > "$_sd/devices" 2>/dev/null &
                wait
                network_json > "$_sd/network" 2>/dev/null &
                offline_devices_json > "$_sd/offline" 2>/dev/null &
                wait
                card_json="$(cat "$_sd/card" 2>/dev/null)"
                case "$card_json" in ''|'{}') card_json='{"form":"unknown"}' ;; esac
                devices="$(cat "$_sd/devices" 2>/dev/null)"
                _net="$(cat "$_sd/network" 2>/dev/null)"; [ -n "$_net" ] || _net='{}'
                _off="$(cat "$_sd/offline" 2>/dev/null)"
                rm -rf "$_sd"
                header_json
                printf '{"ok":true,"tailscale":%s,"mem_total_kb":%s,"mem_avail_kb":%s,"flash_total_kb":%s,"flash_avail_kb":%s,"uptime_s":%s,"network":%s,"devices":[%s],"offline_devices":[%s],"extra_storage":%s,"external_storage":[%s],"storage_targets":%s}\n' \
                    "$card_json" "${mem_total:-null}" "${mem_avail:-null}" \
                    "${flash%%,*}" "${flash##*,}" "${uptime_s:-null}" \
                    "$_net" "$devices" "$_off" "$(extra_storage_json)" "$(external_storage_json)" "$(storage_targets_json)"
                ;;
            tools)
                _page="$(param page)"
                case "$_page" in devices|network|proxy|extras|files|tools|config) ;; *) _page=all ;; esac
                card_json='null'
                case "$_page" in
                    network|extras|all)
                        # status/usage 并行（旧版串行，冷缓存各约4秒叠加）
                        _sd="$STATE_DIR/tools-par.$$"; mkdir -p "$_sd"
                        card_status_json > "$_sd/card" 2>/dev/null &
                        card_usage_json > "$_sd/usage" 2>/dev/null &
                        wait
                        card_json="$(cat "$_sd/card" 2>/dev/null)"
                        # 空结果 {} 拼 usage 会拼出 {,"usage":...} 非法 JSON,
                        # 前端整包解析失败变空白页;统一成 unknown 占位
                        case "$card_json" in ''|'{}') card_json='{"form":"unknown"}' ;; esac
                        usage_json="$(cat "$_sd/usage" 2>/dev/null)"; [ -n "$usage_json" ] || usage_json='{}'
                        rm -rf "$_sd"
                        card_json="$(printf '%s' "$card_json" | sed "s/}$/,\"usage\":$usage_json}/")" ;;
                esac
                ssh_state="not-installed"
                [ -d "${ROUTER_SSH_DIR:-/data/router-ssh}" ] && ssh_state="installed"
                header_json
                printf '{"ok":true,"page":"%s","tailscale":%s,"router_ssh":"%s","web_ui":"running","items":[%s]}\n' \
                    "$_page" "$card_json" "$ssh_state" "$(tools_items_cached "$_page")"
                ;;
            tool)
                need_post
                tid="$(param tool)"; top="$(param op)"
                a1="$(param arg1)"; a2="$(param arg2)"; a3="$(param arg3)"
                a4="$(param arg4)"; a5="$(param arg5)"; a6="$(param arg6)"
                case " $TOOL_IDS " in *" $tid "*) ;; *) fail 400 "未知工具" ;; esac
                _ai=0
                for _a in "$a1" "$a2" "$a3" "$a4" "$a5" "$a6"; do
                    _ai=$((_ai+1)); _max=512
                    [ "$tid:$top" = "ssh-client:key-import" ] && [ "$_ai" = "2" ] && _max=8192
                    [ "$tid:$top" = "opkg:use-conf-set" ] && [ "$_ai" = "3" ] && _max=8192
                    [ "$tid:$top" = "file-manager:write" ] && [ "$_ai" = "2" ] && _max=100000
                    [ "$tid" = "file-manager" ] && [ "$_ai" -le 2 ] && [ "$_max" -lt 1024 ] && _max=1024
                    [ "${#_a}" -le "$_max" ] || fail 400 "参数太长"
                    case "$_a" in *"
"*) fail 400 "参数不能带换行" ;; esac
                done
                tscript="$(tool_script "$tid")"
                [ -n "$tscript" ] || fail 400 "这个工具还没部署到路由器（脚本不在）"
                # 危险/改网络的操作必须带 confirm=1（前端弹确认）
                case "$tid:$top" in
                    device-control:enable|device-control:disable|device-control:block|\
                    device-control:apply|device-control:clear|\
                    guest-portal:enable|guest-portal:disable|guest-portal:apply|\
                    pxe:enable|pxe:disable|pxe:apply|\
                    guest-ssid:enable|guest-ssid:disable|guest-ssid:apply|guest-ssid:on|guest-ssid:off|\
                    custom-scripts:enable|custom-scripts:disable|custom-scripts:run|custom-scripts:remove|net-diag:dhcp-scan|\
                    udp-relay:enable|udp-relay:disable|udp-relay:stop|udp-relay:restart|udp-relay:token-rotate|udp-relay:autostart-on|udp-relay:autostart-off|udp-relay:rule-remove|udp-relay:rule-disable|\
                    port-forward:enable|port-forward:disable|port-forward:add|port-forward:apply|\
                    scheduled-reboot:enable|scheduled-reboot:reboot-now|\
                    dns-filter:apply|traffic-stats:setup-confirm|traffic-stats:teardown|\
                    config-backup:restore-confirm|file-share:stop|\
                    wifi-schedule:enable|wifi-schedule:disable|wifi-schedule:apply|wifi-schedule:on|wifi-schedule:off|\
                    led-control:enable|led-control:off|\
                    parental-control:enable|parental-control:disable|mac-filter:enable|mac-filter:disable|\
                    qos:enable|qos:disable|usb-share:enable|usb-share:samba|usb-share:ftp|\
                    vpn-client:enable|vpn-client:up|vpn-client:down|vpn-client:openvpn|\
                    clash-card:enable|clash-card:start|clash-card:install-core|clash-card:uninstall-core|clash-card:split-apply|\
                    single-proxy:enable|single-proxy:start|single-proxy:remove-node|single-proxy:split-apply|\
                    extras:install|extras:uninstall|extras:use-start|extras:use-stop|extras:use-run|\
                    device-control:limit|device-control:unblock|\
                    router-ssh:install|config-rollback:restore-confirm|migrate:import-confirm|service-watchdog:restart|\
                    shell-shortcuts:enable|shell-shortcuts:disable|shell-shortcuts:alias-add|shell-shortcuts:alias-remove|\
                    boost:enable|boost:disable|boost:start|boost:stop|wan-import:enable|wan-import:disable|wan-import:apply|store-accel:enable|store-accel:disable|store-accel:apply|\
                    ssh-client:enable|ssh-client:disable|ssh-client:run|ssh-client:test|ssh-client:connect|ssh-client:remove|ssh-client:key-import|ssh-client:password-set|ssh-client:password-clear|\
                    mqtt:install-broker|mqtt:account-add|mqtt:account-set|mqtt:account-del|mqtt:account-enable|mqtt:account-disable|opkg:use-conf-set|opkg:use-run|extra-storage:mount|extra-storage:unmount|extra-storage:format|file-manager:delete|file-manager:rename|file-manager:write|file-manager:unlock|file-manager:copy|file-manager:move)
                        [ "$(param confirm)" = "1" ] || fail 400 "这个操作要确认" ;;
                esac
                # 真常驻 switch 未启用只许 enable；manual/hybrid 手动操作不挡，开关只管定时/自动；
                # 例外 firmware-api 的 check/set-mode 只是探测/切模式，
                # 未启用也放行，标注才看得见、切得动（tick 仍受开关管）；
                # extras 的开关只管 RAM 包开机恢复，查更新/装卸/启停
                # 不受它管（否则没开开机恢复就查不了更新、全显示未出包）
                if [ "$(tool_kind "$tid")" = "switch" ] && [ "$top" != "enable" ] \
                    && ! tool_enabled "$tid" && [ "$tid" != "extras" ] \
                    && [ "$top" != "status" ] && [ "$top" != "logs" ] \
                    && ! { [ "$tid" = "firmware-api" ] && { [ "$top" = "check" ] || [ "$top" = "set-mode" ]; }; }; then
                    fail 400 "先启用这个工具"
                fi
                # 白名单：tool:op -> 固定 argv，参数只作单独 argv 传，
                # 不拼 shell 字符串、不 eval
                set -- __invalid__
                case "$tid:$top" in
                    net-monitor:enable|net-monitor:disable|net-monitor:check) set -- "$top" ;;
                    net-monitor:set-targets) set -- set targets "$a1" ;;
                    net-monitor:set-threshold) set -- set threshold_ms "$a1" ;;
                    device-watch:enable|device-watch:disable|device-watch:list|device-watch:check) set -- "$top" ;;
                    wol:list) set -- list ;;
                    wol:wake) set -- wake "$a1" ;;
                    wol:add) set -- add "$a1" "$a2" ;;
                    wol:remove) set -- remove "$a1" ;;
                    config-backup:enable|config-backup:disable|config-backup:backup|config-backup:list) set -- "$top" ;;
                    config-backup:restore-dry) set -- restore "$a1" --dry-run ;;
                    config-backup:restore-confirm) set -- restore "$a1" --confirm ;;
                    config-backup:set-interval) set -- set interval_hours "$a1" ;;
                    config-backup:set-keep) set -- set keep "$a1" ;;
                    power-notify:enable|power-notify:disable|power-notify:check) set -- "$top" ;;
                    temp-alert:enable|temp-alert:disable|temp-alert:check) set -- "$top" ;;
                    temp-alert:set-threshold) set -- set threshold_c "$a1" ;;
                    exposure-audit:enable|exposure-audit:disable|exposure-audit:check) set -- "$top" ;;
                    firmware-ssh-check:enable|firmware-ssh-check:disable|firmware-ssh-check:check|firmware-ssh-check:record) set -- "$top" ;;
                    wifi-qr:generate) set -- html ;;
                    channel-scan:enable|channel-scan:disable|channel-scan:scan) set -- "$top" ;;
                    net-diag:dns-check|net-diag:dns-speed) set -- "$top" "$a1" ;;
                    net-diag:multi-egress|net-diag:dhcp-scan|net-diag:ipv6-info|net-diag:wifi-scan|net-diag:nat|net-diag:pppoe) set -- "$top" ;;
                    net-diag:set-egress) set -- set egress-urls "$a1" ;;
                    traffic-stats:enable|traffic-stats:disable|traffic-stats:sample|traffic-stats:daily|traffic-stats:devices) set -- "$top" ;;
                    traffic-stats:setup-dry) set -- setup --dry-run ;;
                    traffic-stats:setup-confirm) set -- setup --confirm ;;
                    traffic-stats:teardown) set -- teardown --confirm ;;
                    device-control:enable|device-control:disable|device-control:list|device-control:clear) set -- "$top" ;;
                    device-control:block) set -- block "$a1" "${a2:-0}" ;;
                    device-control:unblock) set -- unblock "$a1" ;;
                    device-control:limit) set -- limit "$a1" "$a2" ;;
                    device-control:apply-dry) set -- apply --dry-run ;;
                    device-control:apply) set -- apply ;;
                    ddns:enable|ddns:disable|ddns:check|ddns:update) set -- "$top" ;;
                    ddns:set-url) set -- set url "$a1" ;;
                    ddns:set-host) set -- set host "$a1" ;;
                    dns-filter:enable|dns-filter:disable|dns-filter:update) set -- "$top" ;;
                    dns-filter:set-urls) set -- set urls "$a1" ;;
                    dns-filter:allow) set -- allow "$a1" ;;
                    dns-filter:apply-dry) set -- apply --dry-run ;;
                    dns-filter:apply) set -- apply ;;
                    speedtest:enable|speedtest:disable|speedtest:run|speedtest:history) set -- "$top" ;;
                    speedtest:set-url) set -- set url "$a1" ;;
                    speedtest:set-seconds) set -- set seconds "$a1" ;;
                    topology:view) set -- text ;;
                    topology:generate) set -- html ;;
                    file-share:enable|file-share:disable|file-share:stop) set -- "$top" ;;
                    file-share:start) set -- start "${a1:-30}" ;;
                    guest-portal:enable|guest-portal:disable|guest-portal:list) set -- "$top" ;;
                    guest-portal:gen) set -- gen "${a1:-1}" "${a2:-24}" ;;
                    guest-portal:set-owner) set -- set owner_mac "$a1" ;;
                    guest-portal:revoke) set -- revoke "$a1" ;;
                    guest-portal:apply-dry) set -- apply --dry-run ;;
                    guest-portal:apply) set -- apply ;;
                    mqtt:enable|mqtt:disable|mqtt:start|mqtt:stop|mqtt:accounts|mqtt:preset-on|mqtt:preset-off) set -- "$top" ;;
                    mqtt:install-broker) set -- install-broker "${a1:-data}" ;;
                    mqtt:set-dispatch-user) set -- set dispatch-user "$a1" ;;
                    mqtt:set-dispatch-prefix) set -- set dispatch-prefix "$a1" ;;
                    mqtt:set-dispatch-pass) set -- set dispatch-pass "$a1" ;;
                    mqtt:account-add) set -- "$top" "$a1" "$a2" ;;
                    mqtt:account-set) set -- "$top" "$a1" "$a2" "$(param arg3)" ;;
                    mqtt:account-enable|mqtt:account-disable) set -- "$top" "$a1" ;;
                    mqtt:account-del) set -- account-del "$a1" "$a2" ;;
                    mqtt:set-port) set -- set port "$a1" ;;
                    mqtt:set-user) set -- set user "$a1" ;;
                    mqtt:set-pass) set -- set pass "$a1" ;;
                    pxe:enable|pxe:disable|pxe:check) set -- "$top" ;;
                    pxe:set-boot) set -- set boot_file "$a1" ;;
                    pxe:set-server) set -- set server_ip "$a1" ;;
                    pxe:apply-dry) set -- apply --dry-run ;;
                    pxe:apply) set -- apply ;;
                    guest-ssid:enable|guest-ssid:disable|guest-ssid:auto) set -- "$top" ;;
                    guest-ssid:set-on) set -- set on "$a1" ;;
                    guest-ssid:set-off) set -- set off "$a1" ;;
                    guest-ssid:set-days) set -- set days "$a1" ;;
                    guest-ssid:apply-dry) set -- apply --dry-run ;;
                    guest-ssid:apply) set -- apply ;;
                    guest-ssid:on) set -- on "${a1:-60}" ;;
                    guest-ssid:off) set -- off "${a1:-60}" ;;
                    custom-scripts:enable|custom-scripts:disable|custom-scripts:list|custom-scripts:audit) set -- "$top" ;;
                    custom-scripts:run) set -- run "$a1" --confirm ;;
                    custom-scripts:schedule) set -- schedule "$a1" "$a2" ;;
                    custom-scripts:remove) set -- remove "$a1" --confirm ;;
                    udp-relay:enable|udp-relay:disable|udp-relay:start|udp-relay:stop|udp-relay:restart) set -- "$top" ;;
                    udp-relay:set-addr) set -- set addr "$a1" ;;
                    udp-relay:set-target) set -- set target "${a1:-off}" ;;
                    udp-relay:set-allow) set -- set allow "${a1:-off}" ;;
                    udp-relay:rules) set -- rules ;;
                    udp-relay:rule-add) set -- rule-add "$a1" "$a2" "${a3:-off}" "${a4:-off}" "${a5:-per-connection}" "${a6:-0}" ;;
                    udp-relay:rule-edit) set -- rule-edit "$a1" "$a2" "$a3" "${a4:-off}" "${a5:-off}" "${a6:-per-connection}" ;;
                    udp-relay:rule-remove) set -- rule-remove "$a1" ;;
                    udp-relay:rule-enable) set -- rule-enable "$a1" ;;
                    udp-relay:rule-disable) set -- rule-disable "$a1" ;;
                    udp-relay:token-rotate) set -- token-rotate --confirm ;;
                    udp-relay:autostart-on) set -- autostart on --confirm ;;
                    udp-relay:autostart-off) set -- autostart off --confirm ;;
                    port-forward:enable|port-forward:disable|port-forward:list) set -- "$top" ;;
                    port-forward:add) set -- add "$a1" "$a2" "$a3" "$a4" "${a5:-tcp}" --confirm ;;
                    port-forward:remove) set -- remove "$a1" ;;
                    port-forward:apply-dry) set -- apply --dry-run ;;
                    port-forward:apply) set -- apply ;;
                    scheduled-reboot:enable|scheduled-reboot:disable) set -- "$top" ;;
                    scheduled-reboot:set-time) set -- set time "$a1" ;;
                    scheduled-reboot:set-days) set -- set days "$a1" ;;
                    scheduled-reboot:reboot-now) set -- reboot-now --confirm ;;
                    log-viewer:enable|log-viewer:disable|log-viewer:list) set -- "$top" ;;
                    log-viewer:show) set -- show "$a1" "${a2:-50}" ;;
                    log-viewer:search) set -- search "$a1" "$a2" ;;
                    firmware-api:enable|firmware-api:disable|firmware-api:check) set -- "$top" ;;
                    firmware-api:set-mode) set -- set mode "$a1" ;;
                    device-watch:new-notify-on) set -- set new-device-notify on ;;
                    device-watch:new-notify-off) set -- set new-device-notify off ;;
                    device-watch:known) set -- known ;;
                    wifi-schedule:enable|wifi-schedule:disable|wifi-schedule:auto) set -- "$top" ;;
                    wifi-schedule:set-on) set -- set on "$a1" ;;
                    wifi-schedule:set-off) set -- set off "$a1" ;;
                    wifi-schedule:set-days) set -- set days "$a1" ;;
                    wifi-schedule:apply-dry) set -- apply --dry-run ;;
                    wifi-schedule:apply) set -- apply ;;
                    wifi-schedule:on) set -- on "${a1:-60}" ;;
                    wifi-schedule:off) set -- off "${a1:-60}" ;;
                    led-control:enable|led-control:disable|led-control:list|led-control:on|led-control:off) set -- "$top" ;;
                    led-control:set-off) set -- set off "$a1" ;;
                    led-control:set-on) set -- set on "$a1" ;;
                    led-control:set-days) set -- set days "$a1" ;;
                    led-control:apply-dry) set -- apply --dry-run ;;
                    led-control:apply) set -- apply ;;
                    parental-control:enable|parental-control:disable|parental-control:list) set -- "$top" ;;
                    parental-control:add) set -- add "$a1" "$a2" "$a3" "${a4:-daily}" "${a5:-block}" ;;
                    parental-control:remove) set -- remove "$a1" ;;
                    parental-control:apply-dry) set -- apply --dry-run ;;
                    parental-control:apply) set -- apply ;;
                    mac-filter:enable|mac-filter:disable|mac-filter:list) set -- "$top" ;;
                    mac-filter:set-mode) set -- set mode "$a1" ;;
                    mac-filter:set-owner) set -- set owner "$a1" ;;
                    mac-filter:add) set -- add "$a1" ;;
                    mac-filter:remove) set -- remove "$a1" ;;
                    mac-filter:apply-dry) set -- apply --dry-run ;;
                    mac-filter:apply) set -- apply ;;
                    qos:enable|qos:disable) set -- "$top" ;;
                    qos:set-down) set -- set down "$a1" ;;
                    qos:set-up) set -- set up "$a1" ;;
                    qos:apply-dry) set -- apply --dry-run ;;
                    qos:apply) set -- apply ;;
                    usb-share:enable|usb-share:disable|usb-share:list) set -- "$top" ;;
                    usb-share:samba) set -- samba "$a1" --confirm ;;
                    usb-share:ftp) set -- ftp "$a1" --confirm ;;
                    vpn-client:enable|vpn-client:disable) set -- "$top" ;;
                    vpn-client:up) set -- up "$a1" --confirm ;;
                    vpn-client:down) set -- down "$a1" --confirm ;;
                    vpn-client:openvpn) set -- openvpn "$a1" --confirm ;;
                    firmware-update:enable|firmware-update:disable|firmware-update:check) set -- "$top" ;;
                    firmware-update:set-url) set -- set url "$a1" ;;
                    clash-card:enable|clash-card:disable|clash-card:stop|clash-card:proxies|clash-card:nodes|clash-card:logs) set -- "$top" ;;
                    clash-card:set-subscription) set -- set subscription "$a1" ;;
                    clash-card:set-mode) set -- set mode "$a1" ;;
                    clash-card:set-split-mode) set -- set split-mode "$a1" ;;
                    clash-card:split-gen) set -- split-gen ;;
                    clash-card:split-update) set -- split-update ;;
                    clash-card:split-apply) set -- split-apply --confirm ;;
                    clash-card:split-clear) set -- split-clear ;;
                    clash-card:split-status) set -- split-status ;;
                    clash-card:update-subscription) set -- update-subscription ;;
                    clash-card:clear-subscription) set -- clear-subscription --confirm ;;
                    clash-card:start) set -- start --confirm ;;
                    clash-card:switch) set -- switch "$a1" "$a2" ;;
                    clash-card:add-link) set -- add-link "$a1" ;;
                    clash-card:add-node) set -- add-node "$a1" "$a2" "$a3" "$(param arg4)" "$(param arg5)" "$(param arg6)" ;;
                    clash-card:list-nodes) set -- list-nodes ;;
                    clash-card:remove-node) set -- remove-node "$a1" ;;
                    clash-card:rename-node) set -- rename-node "$a1" "$a2" ;;
                    clash-card:delay) set -- delay "$a1" ;;
                    clash-card:set-core) set -- set core "$a1" ;;
                    clash-card:install-core) set -- install-core --confirm ;;
                    clash-card:uninstall-core) set -- uninstall-core --confirm ;;
                    single-proxy:enable|single-proxy:disable|single-proxy:stop|single-proxy:list-nodes|single-proxy:logs) set -- "$top" ;;
                    single-proxy:set-core) set -- set core "$a1" ;;
                    single-proxy:set-port) set -- set port "$a1" ;;
                    single-proxy:set-allow-lan) set -- set allow-lan "$a1" ;;
                    single-proxy:set-split-mode) set -- set split-mode "$a1" ;;
                    single-proxy:split-gen) set -- split-gen ;;
                    single-proxy:split-apply) set -- split-apply --confirm ;;
                    single-proxy:split-clear) set -- split-clear ;;
                    single-proxy:split-status) set -- split-status ;;
                    single-proxy:add-link) set -- add-link "$a1" ;;
                    single-proxy:add-node) set -- add-node "$a1" "$a2" "$a3" "$(param arg4)" "$(param arg5)" "$(param arg6)" ;;
                    single-proxy:remove-node) set -- remove-node --confirm ;;
                    single-proxy:start) set -- start --confirm ;;
                    extras:enable|extras:disable|extras:list|extras:check-updates) set -- "$top" ;;
                    extras:install) case "$a2" in ram) _mode=ram ;; extra) _mode=extra ;; extra:[A-Za-z0-9_-]*) _mode="$a2" ;; external:/mnt/*/ruinyan-router/extras|external:/media/*/ruinyan-router/extras|external:/usb/*/ruinyan-router/extras|external:/run/media/*/ruinyan-router/extras) case "$a2" in *..*) _mode=flash ;; *) _mode="$a2" ;; esac ;; *) _mode=flash ;; esac
                        # arg3=指定版本（选版本对话框/更新按钮带），空=最新版；版本格式 extras.sh 校验
                        if [ -n "$a3" ]; then set -- install "$a1" --confirm --mode "$_mode" --version "$a3"
                        else set -- install "$a1" --confirm --mode "$_mode"; fi ;;
                    extra-storage:probe|extra-storage:status) set -- probe ;;
                    extra-storage:mount) case "$a2" in confirm-format) set -- mount "$a1" --confirm --confirm-format ;; confirm-data) set -- mount "$a1" --confirm --confirm-data ;; *) set -- mount "$a1" --confirm ;; esac ;;
                    extra-storage:unmount) set -- unmount "$a1" --confirm ;;
                    extra-storage:autostart-on) set -- autostart "$a1" on ;;
                    extra-storage:autostart-off) set -- autostart "$a1" off ;;
                    extra-storage:set-target) set -- set-target "$a1" "$a2" ;;
                    extras:uninstall) case "$a2" in purge) set -- uninstall "$a1" --confirm --purge-config --confirm-purge-config ;; *) set -- uninstall "$a1" --confirm ;; esac ;;
                    extras:use-start|extras:use-stop|extras:use-status|extras:use-run) set -- "$top" "$a1" ;;
                    git-sync:enable|git-sync:disable|git-sync:preview|git-sync:push|git-sync:pull-preview|\
                    cloud-sync:enable|cloud-sync:disable|cloud-sync:upload|cloud-sync:download-preview|\
                    cert-manager:enable|cert-manager:disable|cert-manager:check|cert-manager:renew|\
                    acme:enable|acme:disable|acme:issue|acme:renew|acme:list|acme:account|\
                    fail2ban:enable|fail2ban:disable|fail2ban:scan|fail2ban:list|\
                    dns-record:enable|dns-record:disable|dns-record:check|dns-record:update|\
                    update-sentinel:enable|update-sentinel:disable|update-sentinel:check|\
                    notify-center:enable|notify-center:disable|notify-center:summary|notify-center:test|\
                    config-rollback:enable|config-rollback:disable|config-rollback:snapshot|config-rollback:list|\
                    service-watchdog:enable|service-watchdog:disable|service-watchdog:check|\
                    lan-sentinel:enable|lan-sentinel:disable|lan-sentinel:check|lan-sentinel:known|\
                    presence:enable|presence:disable|presence:check|\
                    family-home:enable|family-home:disable|family-home:summary|family-home:clip-get|\
                    traffic-insight:enable|traffic-insight:disable|traffic-insight:sample|traffic-insight:report|\
                    migrate:enable|migrate:disable|migrate:export|\
                    firmware-plus:enable|firmware-plus:disable|firmware-plus:status|firmware-plus:diff|firmware-plus:apply|firmware-plus:confirm|firmware-plus:revert|firmware-plus:registry|firmware-plus:hook-list|firmware-plus:slot-list|firmware-plus:profile-list|firmware-plus:health|firmware-plus:policy|firmware-plus:backup-preview|firmware-plus:intercept-stats|firmware-plus:catalog|firmware-plus:logs) set -- "$top" ;;
                    cert-manager:add|cert-manager:remove|acme:add|acme:remove|fail2ban:ban|fail2ban:unban|lan-sentinel:ignore|service-watchdog:restart|firmware-plus:hook-run|firmware-plus:frag-preview|firmware-plus:slot-remove) set -- "$top" "$a1" ;;
                    config-rollback:restore-dry|config-rollback:restore-confirm|migrate:import-dry|migrate:import-confirm) set -- "$top" "$a1" ;;
                    family-home:clip-set) set -- clip-set "$a1" ;;
                    firmware-plus:stage|firmware-plus:slot-set|firmware-plus:profile-pause|firmware-plus:profile-bonus) set -- "$top" "$a1" "$a2" ;;
                    firmware-plus:guest-check) set -- guest-check "$a1" "$a2" "$a3" ;;
                    firmware-plus:profile-add) set -- profile-add "$a1" "$a2" "$a3" "$(param arg4)" "$(param arg5)" ;;
                    family-home:link-add) set -- link-add "$a1" "$a2" ;;
                    git-sync:set-provider) set -- set provider "$a1" ;;
                    git-sync:set-repo) set -- set repo "$a1" ;;
                    git-sync:set-token) set -- set token "$a1" ;;
                    cloud-sync:set-url) set -- set url "$a1" ;;
                    cloud-sync:set-user) set -- set user "$a1" ;;
                    cloud-sync:set-pass) set -- set pass "$a1" ;;
                    dns-record:set-name) set -- set name "$a1" ;;
                    dns-record:set-token) set -- set token "$a1" ;;
                    dns-record:set-zone) set -- set zone_id "$a1" ;;
                    dns-record:set-record) set -- set record_id "$a1" ;;
                    dns-record:set-url) set -- set url "$a1" ;;
                    acme:set-email) set -- set email "$a1" ;;
                    acme:set-challenge) set -- set challenge "$a1" ;;
                    acme:set-webroot) set -- set webroot "$a1" ;;
                    acme:set-zone) set -- set cf_zone_id "$a1" ;;
                    acme:set-token) set -- set cf_token "$a1" ;;
                    fail2ban:set-maxretry) set -- set maxretry "$a1" ;;
                    fail2ban:set-bantime) set -- set bantime_min "$a1" ;;
                    fail2ban:set-whitelist) set -- set whitelist "$a1" ;;
                    service-watchdog:set-services) set -- set services "$a1" ;;
                    presence:set-people) set -- set people "$a1" ;;
                    traffic-insight:set-limit) set -- set limit_mb "$a1" ;;
                    genshin-helper:enable|genshin-helper:disable|genshin-helper:poll|genshin-helper:signin|genshin-helper:signin-enable|genshin-helper:signin-disable|genshin-helper:results|genshin-helper:mail-enable|genshin-helper:mail-disable|\
                    starrail-helper:enable|starrail-helper:disable|starrail-helper:poll|starrail-helper:signin|starrail-helper:signin-enable|starrail-helper:signin-disable|starrail-helper:results|starrail-helper:mail-enable|starrail-helper:mail-disable|\
                    zzz-helper:enable|zzz-helper:disable|zzz-helper:poll|zzz-helper:signin|zzz-helper:signin-enable|zzz-helper:signin-disable|zzz-helper:results|zzz-helper:mail-enable|zzz-helper:mail-disable|\
                    bh3-helper:enable|bh3-helper:disable|bh3-helper:poll|bh3-helper:signin|bh3-helper:signin-enable|bh3-helper:signin-disable|bh3-helper:results|bh3-helper:mail-enable|bh3-helper:mail-disable) set -- "$top" ;;
                    genshin-helper:redeem|starrail-helper:redeem|zzz-helper:redeem|bh3-helper:redeem) set -- redeem "$a1" ;;
                    genshin-helper:poll-all|genshin-helper:signin-all|genshin-helper:results-all|genshin-helper:enable-all|genshin-helper:disable-all) set -- "$top" ;;
                    genshin-helper:redeem-all) set -- redeem-all "$a1" ;;
                    genshin-helper:cookie-add|starrail-helper:cookie-add|zzz-helper:cookie-add|bh3-helper:cookie-add) set -- cookie-add-stdin "$a1" "$a2" ;;
                    genshin-helper:player-remove|starrail-helper:player-remove|zzz-helper:player-remove|bh3-helper:player-remove) set -- player-remove "$a1" ;;
                    genshin-helper:source-add|starrail-helper:source-add|zzz-helper:source-add|bh3-helper:source-add) set -- source-add "$a1" "$a2" ;;
                    genshin-helper:source-remove|starrail-helper:source-remove|zzz-helper:source-remove|bh3-helper:source-remove) set -- source-remove "$a1" ;;
                    genshin-helper:source-check|starrail-helper:source-check|zzz-helper:source-check|bh3-helper:source-check) set -- source-check "$a1" ;;
                    genshin-helper:mail-scan|starrail-helper:mail-scan|zzz-helper:mail-scan|bh3-helper:mail-scan) set -- mail-scan --force ;;
                    genshin-helper:mail-set-interval|starrail-helper:mail-set-interval|zzz-helper:mail-set-interval|bh3-helper:mail-set-interval) set -- mail-set-interval "$a1" ;;
                    genshin-helper:mail-set|starrail-helper:mail-set|zzz-helper:mail-set|bh3-helper:mail-set) set -- mail-set "$a1" "" "$a2" "$a3" "" "" ;;
                    genshin-helper:mail-set-pass|starrail-helper:mail-set-pass|zzz-helper:mail-set-pass|bh3-helper:mail-set-pass) set -- mail-set-pass-stdin "$a1" ;;
                    wos-redeem:enable|wos-redeem:disable|wos-redeem:poll|wos-redeem:results|wos-redeem:mail-enable|wos-redeem:mail-disable|\
                    wjdr-redeem:enable|wjdr-redeem:disable|wjdr-redeem:poll|wjdr-redeem:results|wjdr-redeem:mail-enable|wjdr-redeem:mail-disable) set -- "$top" ;;
                    wos-redeem:redeem|wjdr-redeem:redeem) set -- redeem "$a1" ;;
                    wos-redeem:player-add|wjdr-redeem:player-add) set -- player-add "$a1" "$a2" "$a3" ;;
                    wos-redeem:player-remove|wjdr-redeem:player-remove) set -- player-remove "$a1" ;;
                    wos-redeem:source-add|wjdr-redeem:source-add) set -- source-add "$a1" "$a2" ;;
                    wos-redeem:source-remove|wjdr-redeem:source-remove) set -- source-remove "$a1" ;;
                    wos-redeem:source-check|wjdr-redeem:source-check) set -- source-check "$a1" ;;
                    wos-redeem:set-sign-key|wjdr-redeem:set-sign-key) set -- set-sign-key-stdin "$a1" ;;
                    wos-redeem:sign-key-show|wjdr-redeem:sign-key-show|wos-redeem:clear-sign-key|wjdr-redeem:clear-sign-key) set -- "$top" ;;
                    wos-redeem:mail-scan|wjdr-redeem:mail-scan) set -- mail-scan --force ;;
                    wos-redeem:mail-set-interval|wjdr-redeem:mail-set-interval) set -- mail-set-interval "$a1" ;;
                    wos-redeem:mail-set|wjdr-redeem:mail-set) set -- mail-set "$a1" "" "$a2" "$a3" "" "" ;;
                    wos-redeem:mail-set-pass|wjdr-redeem:mail-set-pass) set -- mail-set-pass-stdin "$a1" ;;
                    subscribe-watch:enable|subscribe-watch:disable|subscribe-watch:poll|subscribe-watch:results|\
                    stock-watch:enable|stock-watch:disable|stock-watch:poll|stock-watch:results) set -- "$top" ;;
                    subscribe-watch:add) set -- add "$a1" "$a2" ;;
                    subscribe-watch:remove) set -- remove "$a1" ;;
                    subscribe-watch:set-interval) set -- set-interval "$a1" ;;
                    stock-watch:add) set -- add "$a1" "$a2" "$a3" "$(param arg4)" "$(param arg5)" ;;
                    stock-watch:remove) set -- remove "$a1" ;;
                    ssh-client:enable|ssh-client:disable|ssh-client:status|ssh-client:list|ssh-client:logs) set -- "$top" ;;
                    ssh-client:add) set -- add "$a1" "$a2" "${a3:-22}" "${a4:-root}" ;;
                    ssh-client:remove|ssh-client:keygen|ssh-client:pubkey|ssh-client:test|ssh-client:connect|ssh-client:history|ssh-client:password-clear) set -- "$top" "$a1" ;;
                    ssh-client:key-import) set -- key-import "$a1" "$a2" ;;
                    ssh-client:password-set) set -- password-set "$a1" "$a2" ;;
                    ssh-client:run) set -- run "$a1" "$a2" ;;
                    opkg:enable|opkg:disable|opkg:list-installed|opkg:list-installed-detail) set -- "$top" ;;
                    opkg:update) set -- update "$a1" ;;
                    opkg:search) set -- search "$a1" ;;
                    opkg:search-detail) set -- search-detail "$a1" ;;
                    opkg:info|opkg:compat) set -- "$top" "$a1" ;;
                    opkg:upgrade) set -- upgrade "$a1" "$a2" ;;
                    opkg:install) set -- install "$a1" "$a2" "$a3" "$(param arg4)" ;;
                    opkg:conflict) set -- conflict "$a1" "$a2" ;;
                    opkg:builtin-check) set -- builtin-check "$a1" ;;
                    opkg:roots) set -- roots ;;
                    opkg:roots-detail) set -- roots-detail ;;
                    opkg:remove) set -- remove "$a1" "$a2" "$a3" "$(param arg4)" ;;
                    opkg:orphans) set -- orphans ;;
                    opkg:orphans-detail) set -- orphans-detail ;;
                    opkg:orphan-remove) set -- orphan-remove "$a1" "$a2" --confirm ;;
                    opkg:orphans-clean) set -- orphans-clean --confirm ;;
                    opkg:ram-restore-on) set -- ram-restore-on ;;
                    opkg:ram-restore-off) set -- ram-restore-off ;;
                    opkg:ram-restore-status) set -- ram-restore-status ;;
                    opkg:ram-etc-prune) set -- ram-etc-prune --confirm ;;
                    opkg:upgradable-detail) set -- upgradable-detail ;;
                    opkg:upgrade-all) set -- upgrade-all --confirm ;;
                    shell-shortcuts:enable|shell-shortcuts:disable|shell-shortcuts:status|shell-shortcuts:list|shell-shortcuts:alias-list|shell-shortcuts:regen) set -- "$top" ;;
                    shell-shortcuts:alias-add) set -- alias-add "$a1" "$a2" ;;
                    shell-shortcuts:alias-remove) set -- alias-remove "$a1" ;;
                    opkg:use-start|opkg:use-stop|opkg:use-probe|opkg:use-log) set -- "$top" "$a1" "$a2" ;;
                    opkg:use-conf-get) set -- use-conf-get "$a1" "$a2" "$a3" ;;
                    opkg:use-conf-set) set -- use-conf-set "$a1" "$a2" "$a3" "$(param arg4)" ;;
                    opkg:use-run) set -- use-run "$a1" "$a2" "$a3" "$a4" "$(param arg5)" ;;
                    opkg:service-list) set -- service list ;;
                    opkg:service-enable|opkg:service-disable|opkg:service-start|opkg:service-stop|opkg:service-restart|opkg:service-boot-on|opkg:service-boot-off) set -- service "${top#service-}" "$a1" "$a2" ;;
                    autostart:enable|autostart:list|autostart:status) set -- "$top" ;;
                    autostart:disable) set -- disable --confirm ;;
                    autostart:item-enable) set -- item-enable "$a1" ;;
                    autostart:item-disable) set -- item-disable "$a1" --confirm ;;
                    autostart:set-order) set -- set-order "$a1" "$a2" ;;
                    task-manager:enable|task-manager:disable|task-manager:status) set -- "$top" ;;
                    task-manager:list) set -- list "$a1" "${a2:-cpu}" ;;
                    task-manager:search) set -- search "$a1" "${a2:-cpu}" ;;
                    task-manager:kill) set -- kill "$a1" --confirm ;;
                    file-manager:enable|file-manager:disable|file-manager:status|file-manager:roots) set -- "$top" ;;
                    file-manager:list|file-manager:usage|file-manager:download|file-manager:mkdir|file-manager:read|file-manager:create|file-manager:lock) set -- "$top" "$a1" ;;
                    file-manager:rename) set -- rename "$a1" "$a2" --confirm ;;
                    file-manager:delete) set -- delete "$a1" --confirm ;;
                    file-manager:unlock) set -- unlock "$a1" "$a2" --confirm ;;
                    file-manager:copy) set -- copy "$a1" "$a2" --confirm ;;
                    file-manager:move) set -- move "$a1" "$a2" --confirm ;;
                    file-manager:write) set -- write-base64 "$a1" "$a2" ;;
                    file-manager:upload) set -- upload-base64 "$a1" "$a2" ;;
                    log-center:enable|log-center:disable|log-center:status|log-center:list|log-center:export) set -- "$top" ;;
                    log-center:show) set -- show "$a1" "${a2:-100}" ;;
                    log-center:level) set -- level "${a1:-error}" ;;
                    connections:enable|connections:disable|connections:status|connections:summary) set -- "$top" ;;
                    connections:list) set -- list "$a1" ;;
                    cron-manager:enable|cron-manager:disable|cron-manager:status|cron-manager:list) set -- "$top" ;;
                    cron-manager:add) set -- add "$a1" "$a2" --confirm ;;
                    cron-manager:remove) set -- remove "$a1" --confirm ;;
                    storage-clean:enable|storage-clean:disable|storage-clean:status|storage-clean:ranking|storage-clean:list) set -- "$top" ;;
                    storage-clean:clean) set -- clean --confirm ;;
                    backup-manager:enable|backup-manager:disable|backup-manager:status|backup-manager:list|backup-manager:auto-on|backup-manager:auto-off) set -- "$top" ;;
                    backup-manager:create) set -- create "$a1" ;;
                    backup-manager:delete) set -- delete "$a1" --confirm ;;
                    backup-manager:restore-dry) set -- restore "$a1" --dry-run ;;
                    backup-manager:restore-confirm) set -- restore "$a1" --confirm ;;
                    backup-manager:prune) set -- prune --confirm ;;
                    backup-manager:set-keep) set -- set-keep "$a1" ;;
                    boost:enable|boost:disable|boost:status) set -- "$top" ;;
                    boost:start) set -- start "$a1" "${a2:-60}" --confirm ;;
                    boost:start-dry) set -- start "$a1" "${a2:-60}" --dry-run ;;
                    boost:stop) set -- stop --confirm ;;
                    wan-import:enable|wan-import:disable|wan-import:status|wan-import:guide|wan-import:probe) set -- "$top" ;;
                    wan-import:set-username) set -- set username "$a1" ;;
                    wan-import:set-password) set -- set password "$a1" ;;
                    wan-import:apply) set -- apply --confirm ;;
                    wan-import:apply-dry) set -- apply --dry-run ;;
                    store-accel:enable|store-accel:disable|store-accel:status|store-accel:probe) set -- "$top" ;;
                    store-accel:apply) set -- apply --confirm ;;
                    store-accel:apply-dry) set -- apply --dry-run ;;
                    opkg:set-release|opkg:set-mirror) set -- "$top" "$a1" ;;
                    router-ssh:dry-run) set -- --dry-run ;;
                    router-ssh:install|config-rollback:restore-confirm|migrate:import-confirm|service-watchdog:restart) set -- ;;
                    web-ui:status) set -- status ;;
                    *:status|*:logs) set -- "$top" ;;
                    *) fail 400 "不支持的操作" ;;
                esac
                extra=""
                if [ "$tid:$top" = "wifi-qr:generate" ]; then
                    # 网页生成不回文件路径：生成分享页+令牌链接，
                    # 卡片内直接显示二维码图、打开按钮和复制链接
                    if run_with_timeout 30 sh "$tscript" html >/dev/null 2>&1; then
                        sp="$(wifi_qr_make_share)"
                        if [ -n "$sp" ]; then
                            rc=0; out="分享链接已生成（24 小时有效），二维码和链接在 WiFi 二维码卡片里。"
                            extra=",\"share_path\":\"$sp\""
                        else rc=1; out="分享链接生成失败：令牌写不了，稍后再试。"; fi
                    else rc=1; out="二维码生成失败：没拿到 SSID/密码或载荷太长。"; fi
                else
                # 退出码单独带回（管道后 $? 是 head 的，恒 0 会假报成功）
                _tmo=120; case "$tid:$top" in extras:install|acme:issue|acme:renew) _tmo=300 ;; esac
                out="$(run_with_timeout "$_tmo" sh "$tscript" "$@" 2>&1; echo "__RR_RC__$?")"
                rc="$(printf '%s' "$out" | sed -n 's/^__RR_RC__//p' | tail -n 1)"
                out="$(printf '%s' "$out" | sed '/^__RR_RC__/d' | head -c 8000)"
                fi
                case "$rc" in ''|*[!0-9]*) rc=1 ;; esac
                # 固件API切模式后顺带 check，日志框直接看每项走哪条路
                if [ "$tid:$top" = "firmware-api:set-mode" ] && [ "$rc" = "0" ]; then
                    _chk="$(run_with_timeout 30 sh "$tscript" check 2>&1 | head -c 4000)"
                    [ -n "$_chk" ] && out="$out
$_chk"
                fi
                # 启用/关闭同步 cron tick（有 tick 的工具）
                if [ "$top" = "enable" ] && tool_enabled "$tid"; then
                    cron_note="$(cron_sync "$tid" on "$tscript")"
                    [ -n "$cron_note" ] && out="$out
$cron_note"
                elif [ "$top" = "disable" ]; then
                    cron_note="$(cron_sync "$tid" off "$tscript")"
                    [ -n "$cron_note" ] && out="$out
$cron_note"
                fi
                [ -n "$out" ] || out="执行完成。"
                rm -f "$DETAIL_CACHE_DIR/$tid.txt" "$DETAIL_CACHE_DIR/$tid.ts" "$STATE_DIR"/tools-items*.json "$STATE_DIR"/tools-items*.ts 2>/dev/null
                header_json
                printf '{"ok":%s,"output":"%s"%s}\n' \
                    "$([ "$rc" = "0" ] && echo true || echo false)" \
                    "$(json_escape_text "$out")" "$extra"
                ;;
            device-rename)
                need_post
                _mac="$(param mac | tr 'A-Z' 'a-z')"
                case "$_mac" in
                    [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) ;;
                    *) fail 400 "MAC 不对" ;;
                esac
                _name="$(param name)"
                [ "${#_name}" -le 64 ] || fail 400 "名字太长（上限 64 字符）"
                case "$_name" in *"
"*|*"	"*) fail 400 "名字不能带换行" ;; esac
                mkdir -p "$CONFIG_DIR" || fail 500 "配置目录写不了"
                _tmp="$DEVICE_NAMES_CONF.tmp.$$"
                if [ -f "$DEVICE_NAMES_CONF" ]; then
                    grep -v "^$_mac=" "$DEVICE_NAMES_CONF" > "$_tmp" || true
                else : > "$_tmp"; fi
                [ -n "$_name" ] && printf '%s=%s\n' "$_mac" "$_name" >> "$_tmp"
                chmod 600 "$_tmp"; mv "$_tmp" "$DEVICE_NAMES_CONF"; chmod 600 "$DEVICE_NAMES_CONF"
                header_json
                printf '{"ok":true,"mac":"%s","name":"%s"}\n' "$_mac" "$(json_escape_text "$_name")"
                ;;
            device-hide)
                need_post
                _mac="$(param mac | tr 'A-Z' 'a-z')"
                case "$_mac" in
                    [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) ;;
                    *) fail 400 "MAC 不对" ;;
                esac
                _hid="$(param hidden)"
                case "$_hid" in 0|1) ;; *) fail 400 "hidden 只能是 0 或 1" ;; esac
                mkdir -p "$CONFIG_DIR" || fail 500 "配置目录写不了"
                _tmp="$DEVICE_HIDDEN_CONF.tmp.$$"
                if [ -f "$DEVICE_HIDDEN_CONF" ]; then
                    grep -vi "^$_mac$" "$DEVICE_HIDDEN_CONF" > "$_tmp" || true
                else : > "$_tmp"; fi
                [ "$_hid" = "1" ] && printf '%s\n' "$_mac" >> "$_tmp"
                chmod 600 "$_tmp"; mv "$_tmp" "$DEVICE_HIDDEN_CONF"; chmod 600 "$DEVICE_HIDDEN_CONF"
                header_json
                printf '{"ok":true,"mac":"%s","hidden":%s}\n' "$_mac" "$([ "$_hid" = "1" ] && echo true || echo false)"
                ;;

            device-static-bind|device-static-unbind)
                need_post
                [ "$(param confirm)" = "1" ] || fail 400 "绑/解绑静态 IP 要确认"
                _mac="$(param mac | tr 'A-Z' 'a-z')"
                valid_mac "$_mac" || fail 400 "MAC 不对"
                command -v "$UCI_BIN" >/dev/null 2>&1 || fail 400 "没找到 uci，静态 IP 绑定不可用（固件无 UCI）"
                _sec="ruinyan_$(printf '%s' "$_mac" | tr -d ':')"
                if [ "$action" = "device-static-bind" ]; then
                    _ip="$(param ip)"
                    valid_ipv4 "$_ip" || fail 400 "IP 格式不对"
                    # 同 IP 已绑给别的 MAC 就拒绝（只查 UCI 静态段）
                    _conflict="$("$UCI_BIN" -q show dhcp 2>/dev/null | awk -v ip="$_ip" -v mac="$_mac" '
                        function unq(v){ gsub(/^'\''|'\''$/,"",v); return v }
                        /\.mac=/ { sec=$0; sub(/\.mac=.*/,"",sec); m[sec]=tolower(unq(substr($0,index($0,"=")+1))) }
                        /\.ip=/ { sec=$0; sub(/\.ip=.*/,"",sec); i[sec]=unq(substr($0,index($0,"=")+1)) }
                        END { for (k in m) if (i[k]==ip && m[k]!=mac) { print m[k]; exit } }')"
                    [ -z "$_conflict" ] || fail 400 "IP $_ip 已绑给 $_conflict，先解绑它再绑"
                    "$UCI_BIN" set "dhcp.$_sec=host" || fail 500 "写 UCI 失败"
                    "$UCI_BIN" set "dhcp.$_sec.mac=$_mac"
                    "$UCI_BIN" set "dhcp.$_sec.ip=$_ip"
                    _nm="$(param name)"
                    case "$_nm" in ''|*[!A-Za-z0-9_-]*) ;; *) "$UCI_BIN" set "dhcp.$_sec.name=$_nm" ;; esac
                    "$UCI_BIN" commit dhcp || fail 500 "UCI commit 失败"
                    _msg="已绑 $_mac -> $_ip（UCI 段 dhcp.$_sec）。"
                else
                    _cur="$("$UCI_BIN" -q get "dhcp.$_sec.mac" 2>/dev/null | tr 'A-Z' 'a-z')"
                    if [ "$_cur" != "$_mac" ]; then
                        fail 400 "这个设备的静态绑定不是我们绑的（或没绑），不在网页里动它；去官方后台处理"
                    fi
                    "$UCI_BIN" delete "dhcp.$_sec" || fail 500 "删 UCI 段失败"
                    "$UCI_BIN" commit dhcp || fail 500 "UCI commit 失败"
                    _msg="已解绑 $_mac。"
                fi
                if [ -x "$DNSMASQ_INIT" ]; then
                    "$DNSMASQ_INIT" restart >/dev/null 2>&1 \
                        && _msg="$_msg dnsmasq 已重启，设备重连/续租后拿新地址。" \
                        || _msg="$_msg dnsmasq 重启失败，重启路由器后生效。"
                else
                    _msg="$_msg 没找到 dnsmasq 服务脚本，重启路由器后生效。"
                fi
                header_json
                printf '{"ok":true,"message":"%s"}\n' "$(json_escape "$_msg")"
                ;;
            diagnose)
                # 一键诊断（只读）：网关/DNS/互联网/WiFi/余量，逐项 ok/失败
                _gw="$("$IP_BIN" route 2>/dev/null | awk '/^default/{print $3; exit}')"
                [ -n "$_gw" ] || _gw="$("$UCI_BIN" -q get network.wan.gateway 2>/dev/null)"
                _dns1="$(awk '$1=="nameserver"{print $2; exit}' "$RESOLV_CONF" 2>/dev/null)"
                _out=""
                if [ -n "$_gw" ] && run_with_timeout 5 "$PING_BIN" -c 1 -W 2 "$_gw" >/dev/null 2>&1; then
                    _out="${_out}ok 网关 $_gw 可达
"
                else _out="${_out}fail 网关 ${_gw:-未知} ping 不通（WAN 没接好或网关不回 ping）
"; fi
                if run_with_timeout 8 "$NSLOOKUP_BIN" example.com ${_dns1:+"$_dns1"} >/dev/null 2>&1; then
                    _out="${_out}ok DNS 解析正常（${_dns1:-系统默认}）
"
                else _out="${_out}fail DNS 解析失败（${_dns1:-无 DNS 配置}）
"; fi
                if run_with_timeout 5 "$PING_BIN" -c 1 -W 2 223.5.5.5 >/dev/null 2>&1; then
                    _out="${_out}ok 互联网可达（223.5.5.5）
"
                else _out="${_out}fail 互联网 ping 不通（断网或上游拦 ping，结合上面两项看）
"; fi
                _wifi_n="$(wifi_overview_json | grep -o '"ssid"' | grep -c . || true)"
                if [ "${_wifi_n:-0}" -gt 0 ]; then
                    _out="${_out}ok WiFi 段 $_wifi_n 个（详情看首页网络卡）
"
                else _out="${_out}fail 没读到 WiFi 段（UCI wireless 为空或无 UCI）
"; fi
                _flash="$(df -k "$DATA_DIR" 2>/dev/null | awk 'NR==2{print $4}')"
                _mem="$(awk '/^MemAvailable:/{print $2}' "$PROC_MEMINFO" 2>/dev/null)"
                _out="${_out}info 闪存可用 ${_flash:-?} KB，内存可用 ${_mem:-?} KB，负载 $(awk '{print $1}' "$PROC_LOADAVG" 2>/dev/null)，温度 $(cpu_temp_c) C
"
                header_json
                printf '{"ok":true,"output":"%s"}\n' "$(json_escape_text "$_out")"
                ;;
            terminal-state)
                header_json
                printf '{"ok":true,"enabled":%s,"cwd":"%s"}\n' \
                    "$(terminal_enabled && echo true || echo false)" \
                    "$(json_escape "$(terminal_cwd)")"
                ;;
            terminal-set)
                need_post
                _en="$(param enabled)"
                case "$_en" in 0|1) ;; *) fail 400 "enabled 只能是 0 或 1" ;; esac
                if [ "$_en" = "1" ] && [ "$(param confirm)" != "1" ]; then
                    fail 400 "开启终端要先确认：开启后可在网页输入任意 root 命令"
                fi
                mkdir -p "$CONFIG_DIR" || fail 500 "配置目录写不了"
                printf 'enabled=%s\n' "$_en" > "$TERMINAL_CONF" || fail 500 "终端开关写不了"
                chmod 600 "$TERMINAL_CONF"
                header_json
                printf '{"ok":true,"enabled":%s}\n' "$([ "$_en" = "1" ] && echo true || echo false)"
                ;;
            terminal-run)
                need_post
                terminal_enabled || fail 403 "终端未开启（默认关，先在日志框点终端开启并确认）"
                _cmd="$(param cmd)"
                [ -n "$_cmd" ] || fail 400 "命令为空"
                [ "${#_cmd}" -le 2000 ] || fail 400 "命令太长（上限 2000 字符）"
                _cwd="$(terminal_cwd)"
                _out="$(cd "$_cwd" 2>/dev/null || cd /
                    PATH="$TOOLS_DIR/../bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}" HOME=/root TERM=dumb \
                    run_with_timeout 30 sh -c "$_cmd; __rc=\$?; printf '\\n__RR_PWD__%s\\n' \"\$PWD\"; exit \$__rc" </dev/null 2>&1; echo "__RR_RC__$?")"
                _rc="$(printf '%s' "$_out" | sed -n 's/^__RR_RC__//p' | tail -n 1)"
                _pwd="$(printf '%s' "$_out" | sed -n 's/^__RR_PWD__//p' | tail -n 1)"
                _out="$(printf '%s' "$_out" | sed '/^__RR_RC__/d; /^__RR_PWD__/d' | head -c 16000)"
                case "$_rc" in ''|*[!0-9]*) _rc=1 ;; esac
                if [ -n "$_pwd" ] && [ -d "$_pwd" ]; then
                    mkdir -p "$(dirname "$TERMINAL_CWD_FILE")" 2>/dev/null
                    printf '%s' "$_pwd" > "$TERMINAL_CWD_FILE" 2>/dev/null; _cwd="$_pwd"
                fi
                terminal_audit "$_rc" "$_cmd"
                header_json
                printf '{"ok":%s,"rc":%s,"cwd":"%s","output":"%s"}\n' \
                    "$([ "$_rc" = "0" ] && echo true || echo false)" "$_rc" \
                    "$(json_escape "$_cwd")" "$(json_escape_text "$_out")"
                ;;
            config)
                need_lib
                hosts_lines=0
                [ -f "$HOSTS_FILE" ] && hosts_lines="$(grep -cv '^[[:space:]]*\(#\|$\)' "$HOSTS_FILE" 2>/dev/null || echo 0)"
                header_json
                actual_port="$(cat "$STATE_DIR/web-ui.port" 2>/dev/null || cfg_get port 18080)"
                _ns=""
                for _c in $NOTIFY_CHANNELS; do
                    _ns="$_ns,\"${_c}_enabled\":$(bool_json "$(notify_get "${_c}_enabled" 0)")"
                done
                printf '{"ok":true,"api_version":1,"role":"%s","readonly_enabled":%s,"wizard_needed":%s,"wizard_step":%s,"placeholder":false,"port":%s,"actual_port":%s,"password_is_default":%s,"home":%s,"hosts":{"path":"%s","exists":%s,"entries":%s,"applied":%s},"notify":{%s}}\n' \
                    "$(session_role)" \
                    "$(readonly_enabled && echo true || echo false)" \
                    "$(wizard_needed && echo true || echo false)" \
                    "$(cfg_get wizard_step 0)" \
                    "$(cfg_get port 18080)" \
                    "$actual_port" \
                    "$(password_is_default && echo true || echo false)" \
                    "$(home_host_json_cached "$actual_port")" \
                    "$(json_escape "$HOSTS_FILE")" \
                    "$([ -f "$HOSTS_FILE" ] && echo true || echo false)" \
                    "${hosts_lines:-0}" \
                    "$(hosts_applied && echo true || echo false)" \
                    "${_ns#,}"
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
                # 换新会话 token，其他管理员旧会话立刻失效（只读会话不受影响）
                mkdir -p "$STATE_DIR"
                drop_sessions admin
                sess="$(new_session admin)" || fail 500 "会话生成失败"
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
                    "$(system_hosts_json 1)" \
                    "$(home_host_json_cached "$(cat "$STATE_DIR/web-ui.port" 2>/dev/null || cfg_get port 18080)")"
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
                notify_json
                ;;
            notify-save)
                need_lib; need_post
                # 只导出请求里真带了的参数：没带的通道 notify_save 保留旧配置，
                # 旧页面保存不会把新通道清掉
                out="$(
                    for _kv in "N_WEBHOOK_ENABLED webhook_enabled" \
                    "N_WEBHOOK_URL webhook_url" \
                    "N_TELEGRAM_ENABLED telegram_enabled" \
                    "N_TELEGRAM_BOT_TOKEN telegram_bot_token" \
                    "N_TELEGRAM_BOT_TOKEN_CLEAR telegram_bot_token_clear" \
                    "N_TELEGRAM_CHAT_ID telegram_chat_id" \
                    "N_PUSHPLUS_ENABLED pushplus_enabled" \
                    "N_PUSHPLUS_TOKEN pushplus_token" \
                    "N_PUSHPLUS_TOKEN_CLEAR pushplus_token_clear" \
                    "N_QQ_ENABLED qq_enabled" \
                    "N_QQ_APPID qq_appid" \
                    "N_QQ_SECRET qq_secret" \
                    "N_QQ_SECRET_CLEAR qq_secret_clear" \
                    "N_QQ_TARGET_TYPE qq_target_type" \
                    "N_QQ_TARGET qq_target" \
                    "N_DISCORD_ENABLED discord_enabled" \
                    "N_DISCORD_WEBHOOK_URL discord_webhook_url" \
                    "N_DISCORD_WEBHOOK_URL_CLEAR discord_webhook_url_clear" \
                    "N_DISCORD_BOT_TOKEN discord_bot_token" \
                    "N_DISCORD_BOT_TOKEN_CLEAR discord_bot_token_clear" \
                    "N_DISCORD_CHANNEL_ID discord_channel_id" \
                    "N_CLAWBOT_ENABLED clawbot_enabled" \
                    "N_CLAWBOT_TOKEN clawbot_token" \
                    "N_CLAWBOT_TOKEN_CLEAR clawbot_token_clear" \
                    "N_CLAWBOT_TARGET clawbot_target" \
                    "N_CLAWBOT_CONTEXT_TOKEN clawbot_context_token" \
                    "N_CLAWBOT_CONTEXT_TOKEN_CLEAR clawbot_context_token_clear" \
                    "N_WECOM_ENABLED wecom_enabled" \
                    "N_WECOM_WEBHOOK_URL wecom_webhook_url" \
                    "N_WECOM_WEBHOOK_URL_CLEAR wecom_webhook_url_clear" \
                    "N_DINGTALK_ENABLED dingtalk_enabled" \
                    "N_DINGTALK_WEBHOOK_URL dingtalk_webhook_url" \
                    "N_DINGTALK_WEBHOOK_URL_CLEAR dingtalk_webhook_url_clear" \
                    "N_DINGTALK_KEYWORD dingtalk_keyword" \
                    "N_DINGTALK_SECRET dingtalk_secret" \
                    "N_DINGTALK_SECRET_CLEAR dingtalk_secret_clear" \
                    "N_FEISHU_ENABLED feishu_enabled" \
                    "N_FEISHU_WEBHOOK_URL feishu_webhook_url" \
                    "N_FEISHU_WEBHOOK_URL_CLEAR feishu_webhook_url_clear" \
                    "N_FEISHU_SECRET feishu_secret" \
                    "N_FEISHU_SECRET_CLEAR feishu_secret_clear" \
                    "N_BARK_ENABLED bark_enabled" \
                    "N_BARK_KEY bark_key" \
                    "N_BARK_KEY_CLEAR bark_key_clear" \
                    "N_BARK_SERVER bark_server" \
                    "N_EMAIL_ENABLED email_enabled" \
                    "N_EMAIL_SMTP_HOST email_smtp_host" \
                    "N_EMAIL_SMTP_PORT email_smtp_port" \
                    "N_EMAIL_SMTP_USER email_smtp_user" \
                    "N_EMAIL_SMTP_PASS email_smtp_pass" \
                    "N_EMAIL_SMTP_PASS_CLEAR email_smtp_pass_clear" \
                    "N_EMAIL_FROM email_from" \
                    "N_EMAIL_TO email_to" \
                    "N_EMAIL_SMTP_SECURITY email_smtp_security"; do
                        _env="${_kv%% *}"; _p="${_kv#* }"
                        case "&$PARAMS&" in *"&$_p="*) export "$_env=$(param "$_p")" ;; esac
                    done
                    notify_save)" || fail 400 "$out"
                header_json
                printf '{"ok":true,"message":"%s"}\n' "$(json_escape "$out")"
                ;;
            uninstall-router)
                need_post
                [ "$(param confirm)" = "1" ] || fail 400 "卸载要确认"
                keep_cfg="$(param keep_config)"
                if [ "$keep_cfg" != "1" ] && [ "$(param confirm_delete_config)" != "1" ]; then
                    fail 400 "卸干净连配置全删，要二次确认"
                fi
                mgr=""
                for cand in "$WEB_DIR/../../ruinyan-router.sh" "$WEB_DIR/../../../ruinyan-router.sh" \
                            /data/ruinyan-router/ruinyan-router.sh; do
                    [ -f "$cand" ] && { mgr="$cand"; break; }
                done
                [ -n "$mgr" ] || fail 500 "没找到管理器脚本，SSH 里跑 ruinyan-router.sh uninstall"
                if [ "$keep_cfg" = "1" ]; then uargs="--keep-config --confirm"
                else uargs="--purge --confirm --confirm-delete-config"; fi
                # 卸载会停掉网页界面本身：延迟后台跑，先把响应发回去
                ( sleep 1; sh "$mgr" uninstall $uargs >/tmp/ruinyan-uninstall.log 2>&1 ) &
                header_json; printf '{"ok":true,"output":"卸载中"}\n'
                ;;
            update-router)
                need_post
                [ "$(param confirm)" = "1" ] || fail 400 "更新要确认"
                mgr=""
                for cand in "$WEB_DIR/../../ruinyan-router.sh" "$WEB_DIR/../../../ruinyan-router.sh" \
                            /data/ruinyan-router/ruinyan-router.sh; do
                    [ -f "$cand" ] && { mgr="$cand"; break; }
                done
                [ -n "$mgr" ] || fail 500 "没找到管理器脚本，SSH 里跑 ruinyan update --confirm"
                # 更新会覆盖网页文件并重启网页界面：延迟后台跑，先把响应发回去；
                # 日志落 /tmp/ruinyan-update.log，失败看那里，配置保留不动
                ( sleep 1; sh "$mgr" update --confirm >/tmp/ruinyan-update.log 2>&1 ) &
                header_json; printf '{"ok":true,"output":"更新中"}\n'
                ;;
            factory-reset)
                need_post
                [ "$(param confirm)" = "1" ] && [ "$(param confirm_delete_config)" = "1" ] \
                    || fail 400 "恢复出厂清空配置，要二次确认"
                mgr=""
                for cand in "$WEB_DIR/../../ruinyan-router.sh" "$WEB_DIR/../../../ruinyan-router.sh" \
                            /data/ruinyan-router/ruinyan-router.sh; do
                    [ -f "$cand" ] && { mgr="$cand"; break; }
                done
                [ -n "$mgr" ] || fail 500 "没找到管理器脚本，SSH 里跑 ruinyan-router.sh factory-reset"
                # 恢复出厂会重启网页界面本身：延迟后台跑，先把响应发回去
                ( sleep 1; sh "$mgr" factory-reset --confirm --confirm-delete-config >/tmp/ruinyan-factory-reset.log 2>&1 ) &
                header_json; printf '{"ok":true,"output":"恢复出厂中"}\n'
                ;;
            notify-test)
                need_lib; need_post
                ch="$(param channel)"
                case "$ch" in webhook|telegram|pushplus|qq|discord|clawbot|wecom|dingtalk|feishu|bark|email) ;; *) fail 400 "未知通道" ;; esac
                out="$(notify_send "$ch" "RuiNyanRouter 测试提醒" \
                    "通道 $ch 测试发送，收到说明配置通了。$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)")"
                rc=$?
                header_json
                printf '{"ok":%s,"message":"%s"}\n' \
                    "$([ "$rc" = "0" ] && echo true || echo false)" "$(json_escape "$out")"
                ;;
            tailscale)
                rm -rf "$CARD_CACHE_DIR" 2>/dev/null
                cmd="$(param cmd)"
                case "$cmd" in
                    install|check-update|update|uninstall|restart|stop|ping|routes|exit-node|exit-advertise|annotate|dismiss) ;;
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
                    elif [ "$(param confirm)" = "1" ] && [ -n "$(param checked_bin_status)" ]; then
                        # 确认阶段已查到的结果由前端带回，执行时不再
                        # 重复查版本，少一次被网络抖动误判的机会。
                        # 值只作判断与展示，格式严格校验后才透传卡片。
                        st="$(param checked_bin_status)"; cur="$(param checked_cur)"
                        lat="$(param checked_lat)"; scur="$(param checked_scur)"
                        slat="$(param checked_slat)"; savail="$(param checked_script_avail)"
                        case "$st" in update_available|up_to_date|ahead|unknown) ;; *) st="unknown" ;; esac
                        case "$savail" in true|false|null) ;; *) savail="null" ;; esac
                        for v in "$cur" "$lat" "$scur" "$slat"; do
                            case "$v" in *[!0-9A-Za-z._-]*) cur=""; lat=""; scur=""; slat="" ;; esac
                        done
                        res="$(sh "$CARD" update --yes --json \
                            "--checked-bin-status=$st" "--checked-cur=$cur" \
                            "--checked-lat=$lat" "--checked-scur=$scur" \
                            "--checked-slat=$slat" "--checked-script-avail=$savail" 2>/dev/null)"; rc=$?
                        extra=",\"code\":\"update_result\",\"result\":${res:-null}"; out="update_result"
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
                elif [ "$cmd" = "ping" ]; then
                    out="$(sh "$CARD" ping "$(param arg)" 2>&1)"; rc=$?
                elif [ "$cmd" = "routes" ]; then
                    [ "$(param confirm)" = "1" ] || fail 400 "这个动作要确认"
                    out="$(sh "$CARD" set-routes "$(param arg)" 2>&1)"; rc=$?
                elif [ "$cmd" = "exit-node" ] || [ "$cmd" = "exit-advertise" ]; then
                    [ "$(param confirm)" = "1" ] || fail 400 "这个动作要确认"
                    if [ "$cmd" = "exit-advertise" ]; then out="$(sh "$CARD" set-exit-node advertise 2>&1)"; else out="$(sh "$CARD" set-exit-node "$(param arg)" 2>&1)"; fi; rc=$?
                elif [ "$cmd" = "annotate" ]; then
                    case "$(param arg2)" in docker|direct|official|ignore) ;; *) fail 400 "形态不对" ;; esac
                    out="$(sh "$CARD" annotate "$(param arg)" "$(param arg2)" 2>&1)"; rc=$?
                elif [ "$cmd" = "dismiss" ]; then
                    out="$(sh "$CARD" dismiss "$(param arg)" 2>&1)"; rc=$?
                elif [ "$cmd" = "restart" ] || [ "$cmd" = "stop" ]; then
                    [ "$(param confirm)" = "1" ] || fail 400 "这个动作要确认"
                    out="$(sh "$CARD" "$cmd" 2>&1)"; rc=$?
                else
                    out="$(sh "$CARD" "$cmd" 2>&1)"; rc=$?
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
