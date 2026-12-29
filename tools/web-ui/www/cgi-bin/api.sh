#!/bin/sh
# 网页界面小接口（busybox httpd CGI）。只做固定动作，不拼自由命令。
# action=status|tools|config|login|logout|tailscale|change-password|
#        hosts|hosts-preview|hosts-save|hosts-rollback|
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
    t="$(head -c 32 /dev/urandom 2>/dev/null | od -An -tx1 2>/dev/null | tr -d ' \n')"
    [ -n "$t" ] || t="$(sha256_of "$(date +%s 2>/dev/null)-$$-$RANDOM")"
    printf '%s' "$t"
}
authed() {
    [ -f "$SESSION_FILE" ] || return 1
    sess="$(cat "$SESSION_FILE" 2>/dev/null)"
    [ -n "$sess" ] || return 1
    case "; ${HTTP_COOKIE:-}" in *"; ruinyan_session=$sess"*) return 0 ;; *) return 1 ;; esac
}
bool_json() { [ "$1" = "1" ] && printf 'true' || printf 'false'; }

action="$(param action)"; [ -n "$action" ] || action=status

case "$action" in
    login)
        [ "$(cfg_get enabled 0)" = "1" ] || fail 403 "网页界面未启用"
        want="$(cfg_get password_sha256 '')"
        [ -n "$want" ] || fail 403 "还没设登录密码"
        [ "$(sha256_of "$(param password)")" = "$want" ] || fail 401 "密码不对"
        mkdir -p "$STATE_DIR"
        sess="$(new_token)"
        printf '%s\n' "$sess" > "$SESSION_FILE"; chmod 600 "$SESSION_FILE"
        header_json "Set-Cookie: ruinyan_session=$sess; HttpOnly; Path=/; SameSite=Strict"
        printf '{"ok":true}\n'
        ;;
    logout)
        rm -f "$SESSION_FILE"
        header_json "Set-Cookie: ruinyan_session=; HttpOnly; Path=/; Max-Age=0"
        printf '{"ok":true}\n'
        ;;
    status|tools|config|tailscale|change-password|hosts|hosts-preview|hosts-save|hosts-rollback|notify|notify-save|notify-test)
        authed || fail 401 "先登录"
        case "$action" in
            status)
                mem_total="$(awk '/^MemTotal:/{print $2}' "$PROC_MEMINFO" 2>/dev/null)"
                mem_avail="$(awk '/^MemAvailable:/{print $2}' "$PROC_MEMINFO" 2>/dev/null)"
                [ -n "$mem_avail" ] || mem_avail="$(awk '/^MemFree:/{print $2}' "$PROC_MEMINFO" 2>/dev/null)"
                flash="$(df -k "$DATA_DIR" 2>/dev/null | awk 'NR==2{print $2","$4}')"
                uptime_s="$(awk '{print int($1)}' /proc/uptime 2>/dev/null)"
                card_json="$(sh "$CARD" status --json 2>/dev/null || echo '{"form":"unknown"}')"
                devices=""
                if [ -f "$DHCP_LEASES" ]; then
                    devices="$(awk '{printf "%s{\"mac\":\"%s\",\"ip\":\"%s\",\"name\":\"%s\"}", (NR>1?",":""), $2, $3, $4}' "$DHCP_LEASES")"
                fi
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
                printf '{"ok":true,"placeholder":false,"port":%s,"password_is_default":%s,"hosts":{"path":"%s","exists":%s,"entries":%s,"applied":%s},"notify":{"webhook_enabled":%s,"telegram_enabled":%s,"pushplus_enabled":%s}}\n' \
                    "$(cfg_get port 18080)" \
                    "$(password_is_default && echo true || echo false)" \
                    "$(json_escape "$HOSTS_FILE")" \
                    "$([ -f "$HOSTS_FILE" ] && echo true || echo false)" \
                    "${hosts_lines:-0}" \
                    "$(hosts_applied && echo true || echo false)" \
                    "$(bool_json "$(notify_get webhook_enabled 0)")" \
                    "$(bool_json "$(notify_get telegram_enabled 0)")" \
                    "$(bool_json "$(notify_get pushplus_enabled 0)")"
                ;;
            change-password)
                need_lib; need_post
                out="$(change_password "$(param old_password)" "$(param new_password)")" \
                    || fail 400 "$out"
                # 换新会话 token，旧 cookie 立刻失效
                mkdir -p "$STATE_DIR"
                sess="$(new_token)"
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
                printf '{"ok":true,"path":"%s","exists":%s,"applied":%s,"base_hash":"%s","content":"%s","backups":[%s]}\n' \
                    "$(json_escape "$HOSTS_FILE")" \
                    "$([ -f "$HOSTS_FILE" ] && echo true || echo false)" \
                    "$(hosts_applied && echo true || echo false)" \
                    "$(file_sha256 "$HOSTS_FILE")" \
                    "$(json_escape "$content")" "$backups"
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
                diff="$(hosts_diff "$HOSTS_FILE" "$tmp_new")"
                if [ "$action" = "hosts-preview" ]; then
                    rm -f "$tmp_new"
                    header_json
                    printf '{"ok":true,"valid":true,"base_hash":"%s","diff":"%s"}\n' \
                        "$(file_sha256 "$HOSTS_FILE")" "$(json_escape "$diff")"
                    exit 0
                fi
                # 保存必须先预览确认：confirm=1 且 base_hash 与现文件一致
                #（预览后文件被别人改过就 409，重新预览）
                if [ "$(param confirm)" != "1" ]; then
                    rm -f "$tmp_new"; fail 400 "保存前先预览差异并确认"
                fi
                if [ "$(param base_hash)" != "$(file_sha256 "$HOSTS_FILE")" ]; then
                    rm -f "$tmp_new"; fail 409 "hosts 已被改动，重新预览差异再保存"
                fi
                out="$(hosts_save "$tmp_new")"; rc=$?
                rm -f "$tmp_new"
                header_json
                printf '{"ok":%s,"applied":%s,"message":"%s","diff":"%s","base_hash":"%s"}\n' \
                    "$([ "$rc" != "1" ] && echo true || echo false)" \
                    "$([ "$rc" = "0" ] && echo true || echo false)" \
                    "$(json_escape "$out")" "$(json_escape "$diff")" \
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
                    install|check-update) ;;
                    update|restart|stop)
                        [ "$(param confirm)" = "1" ] || fail 400 "这个动作要确认" ;;
                    *) fail 400 "不支持的动作" ;;
                esac
                out="$(sh "$CARD" "$cmd" 2>&1)"; rc=$?
                header_json
                printf '{"ok":%s,"output":"%s"}\n' "$([ $rc = 0 ] && echo true || echo false)" "$(json_escape "$out")"
                ;;
        esac
        ;;
    *) fail 400 "未知 action" ;;
esac
