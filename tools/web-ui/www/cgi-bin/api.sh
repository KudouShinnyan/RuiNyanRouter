#!/bin/sh
# 网页界面小接口（busybox httpd CGI）。只做固定动作，不拼自由命令。
# action=status|tools|config|login|logout|tailscale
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

cfg_get() {
    if [ -f "$CONFIG" ]; then
        v="$(sed -n "s/^$1=//p" "$CONFIG" | tail -n 1)"
        [ -n "$v" ] && { printf '%s\n' "$v"; return; }
    fi
    printf '%s\n' "$2"
}
json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\n' ' '; }
header_json() { printf 'Content-Type: application/json\r\n'; [ -n "${1:-}" ] && printf '%s\r\n' "$1"; printf '\r\n'; }
fail() { printf 'Status: %s\r\n' "$1"; header_json; printf '{"ok":false,"error":"%s"}\n' "$(json_escape "$2")"; exit 0; }

# 参数：QUERY_STRING + POST body，简单 key=value& 解析（值做最小解码）
BODY=""
if [ "${REQUEST_METHOD:-GET}" = "POST" ]; then
    BODY="$(head -c "${CONTENT_LENGTH:-0}" 2>/dev/null || true)"
fi
PARAMS="${QUERY_STRING:-}&$BODY"
param() {
    printf '%s' "$PARAMS" | tr '&' '\n' | sed -n "s/^$1=//p" | tail -n 1 \
        | sed 's/+/ /g; s/%20/ /g'
}
sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then printf '%s' "$1" | sha256sum | awk '{print $1}';
    elif command -v openssl >/dev/null 2>&1; then printf '%s' "$1" | openssl dgst -sha256 | awk '{print $NF}';
    else printf ''; fi
}
authed() {
    [ -f "$SESSION_FILE" ] || return 1
    token="$(cat "$SESSION_FILE" 2>/dev/null)"
    [ -n "$token" ] || return 1
    case "; ${HTTP_COOKIE:-}" in *"; ruinyan_session=$token"*) return 0 ;; *) return 1 ;; esac
}

action="$(param action)"; [ -n "$action" ] || action=status

case "$action" in
    login)
        [ "$(cfg_get enabled 0)" = "1" ] || fail 403 "网页界面未启用"
        want="$(cfg_get password_sha256 '')"
        [ -n "$want" ] || fail 403 "还没设登录密码"
        [ "$(sha256_of "$(param password)")" = "$want" ] || fail 401 "密码不对"
        mkdir -p "$STATE_DIR"
        token="$(openssl rand -hex 16 2>/dev/null || true)"
        [ -n "$token" ] || token="$(head -c 32 /dev/urandom 2>/dev/null | od -An -tx1 2>/dev/null | tr -d ' \n')"
        [ -n "$token" ] || token="$(date +%s)-$$"
        printf '%s\n' "$token" > "$SESSION_FILE"; chmod 600 "$SESSION_FILE"
        header_json "Set-Cookie: ruinyan_session=$token; HttpOnly; Path=/; SameSite=Strict"
        printf '{"ok":true}\n'
        ;;
    logout)
        rm -f "$SESSION_FILE"
        header_json "Set-Cookie: ruinyan_session=; HttpOnly; Path=/; Max-Age=0"
        printf '{"ok":true}\n'
        ;;
    status|tools|config|tailscale)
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
                header_json
                printf '{"ok":true,"placeholder":true,"port":%s,"note":"配置页占位：提醒通道/hosts/设备管控后续逐个实装"}\n' "$(cfg_get port 18080)"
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
