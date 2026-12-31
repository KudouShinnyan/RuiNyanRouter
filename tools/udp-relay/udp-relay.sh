#!/bin/sh
# RuiNyanRouter udp-relay：UDP-over-TCP 中继卡片（管理层）
# 给 UDP 出不去的环境用：客户端 TCP 连中继，中继代发 UDP（如 Discord 语音）。
# 纯 shell 管理二进制（源码 main.go，同目录；二进制自己编译放好，不自动下载）。
# 默认关：enable 才开机自启+守护 tick 拉起。只绑回环/局域网/tailnet，token 鉴权，
# token 只存文件 600 不回显。已有部署（/data/voice-udp-relay/）自动认领不打断。
set -u
TOOL="udp-relay"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
LOG_DIR="${RUINYAN_ROUTER_LOG:-/tmp/ruinyan-router}"
CONF="$CONFIG_DIR/$TOOL.conf"
STATE="$STATE_DIR/$TOOL.state"
kv_get() {
    if [ -f "$1" ]; then
        v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"
        [ -n "$v" ] && { printf '%s\n' "$v"; return; }
    fi
    printf '%s\n' "$3"
}
kv_set() {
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
now_str() { date '+%Y-%m-%d %H:%M:%S'; }
log_msg() {
    mkdir -p "$LOG_DIR" 2>/dev/null || return 0
    f="$LOG_DIR/$TOOL.log"
    [ -f "$f" ] && [ "$(wc -c < "$f" 2>/dev/null || echo 0)" -gt 65536 ] && mv "$f" "$f.1" 2>/dev/null
    printf '%s %s\n' "$(now_str)" "$1" >> "$f" 2>/dev/null || true
}

UCI_BIN="${UCI_BIN:-uci}"
# 已有部署目录优先认领（语音中继），其次本工具目录
relay_bin() {
    b="$(cfg_get bin '')"
    [ -n "$b" ] && { printf '%s\n' "$b"; return; }
    for c in /data/voice-udp-relay/voice-udp-relay \
             /data/extras/udp-relay/udp-relay-slim-* \
             /tmp/extras/udp-relay/udp-relay-slim-* \
             /data/ruinyan-router/udp-relay/udp-relay; do
        [ -x "$c" ] && { printf '%s\n' "$c"; return; }
    done
    printf '%s\n' /data/ruinyan-router/udp-relay/udp-relay
}
token_file() {
    t="$(cfg_get token_file '')"
    [ -n "$t" ] && { printf '%s\n' "$t"; return; }
    b="$(relay_bin)"
    printf '%s\n' "$(dirname "$b")/token"
}
relay_addr() { cfg_get addr 127.0.0.1:1056; }
relay_target() { cfg_get target ''; }  # 空=客户端每连接 AUTH 指定目标(语音模式);非空=固定目标 host:port
relay_allow() { cfg_get allow ''; }    # 空=不限;非空=逗号分隔目标 IP 前缀白名单
valid_target() { # host:port,host 为 IP 或域名
    h="${1%:*}"; port="${1##*:}"
    case "$port" in ''|*[!0-9]*) return 1 ;; esac
    [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || return 1
    case "$h" in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac
    return 0
}
relay_env() { # 输出传给二进制的环境赋值(固定目标/白名单;旧二进制忽略不影响语音)
    printf 'RELAY_TARGET=%s RELAY_ALLOW=%s' "$(relay_target)" "$(relay_allow)"
}
# 脱离父进程会话启动：网页 CGI/SSH 退出时 SIGHUP 不能带走中继。
# busybox 未必有 nohup，优先 setsid，其次 nohup，都没有才裸 &（stdin 已断、输出已重定向）。
detach_prefix() {
    if command -v setsid >/dev/null 2>&1; then printf 'setsid\n'
    elif command -v nohup >/dev/null 2>&1; then printf 'nohup\n'
    else printf '\n'; fi
}
relay_pid() {
    b="$(relay_bin)"
    # /proc 扫 cmdline 认二进制路径，不靠 pid 文件（已有部署没 pid 文件）
    for p in /proc/[0-9]*; do
        [ -r "$p/cmdline" ] || continue
        cmd="$(tr '\0' ' ' < "$p/cmdline" 2>/dev/null)"
        case " $cmd " in *" $b "*|*" $b") printf '%s\n' "${p#/proc/}"; return ;; esac
    done
}
extras_bin() {
    for c in /data/extras/udp-relay/udp-relay-slim-* /tmp/extras/udp-relay/udp-relay-slim-*; do
        [ -x "$c" ] && { printf '%s\n' "$c"; return; }
    done
}
autostart_state() {
    command -v "$UCI_BIN" >/dev/null 2>&1 || { echo unknown; return; }
    v="$("$UCI_BIN" -q get firewall.voice_udp_relay.enabled 2>/dev/null || true)"
    [ "$v" = "1" ] && echo on || echo off
}
valid_addr() { # 只许回环/私网/tailnet，拒绝 0.0.0.0 与公网
    ip="${1%:*}"; port="${1##*:}"
    case "$port" in ''|*[!0-9]*) return 1 ;; esac
    [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || return 1
    case "$ip" in
        127.*|10.*|192.168.*|100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) return 0 ;;
        172.1[6-9].*|172.2[0-9].*|172.3[01].*) return 0 ;;
        *) return 1 ;;
    esac
}
ensure_token() {
    tf="$(token_file)"
    [ -s "$tf" ] && return 0
    mkdir -p "$(dirname "$tf")" || return 1
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -hex 16 > "$tf" 2>/dev/null
    else
        head -c 32 /dev/urandom | od -An -tx1 2>/dev/null | tr -d ' \n' > "$tf"
    fi
    [ -s "$tf" ] || { echo "token 生成失败（没 openssl/od）。" >&2; return 1; }
    chmod 600 "$tf"
    echo "已生成新 token（存 $tf，600，不回显；客户端要用同一份）。"
}
write_start_sh() { # 开机自启脚本与已有部署同形态
    b="$(relay_bin)"; dir="$(dirname "$b")"
    cat > "$dir/start.sh" <<EOF
#!/bin/sh
# RuiNyanRouter udp-relay 开机自启（UCI firewall include 调用）
[ -x "$b" ] || exit 0
for p in /proc/[0-9]*; do
    cmd="\$(tr '\\0' ' ' < "\$p/cmdline" 2>/dev/null)"
    case " \$cmd " in *" $b "*|*" $b") exit 0 ;; esac
done
DETACH=""
command -v setsid >/dev/null 2>&1 && DETACH="setsid"
[ -z "\$DETACH" ] && command -v nohup >/dev/null 2>&1 && DETACH="nohup"
RELAY_TOKEN="\$(cat "$(token_file)" 2>/dev/null)" RELAY_TARGET="$(relay_target)" RELAY_ALLOW="$(relay_allow)" \$DETACH "$b" "$(relay_addr)" </dev/null >> "$dir/relay.log" 2>&1 &
EOF
    chmod 700 "$dir/start.sh"
}
set_autostart() { # set_autostart on|off
    command -v "$UCI_BIN" >/dev/null 2>&1 || { echo "没找到 uci，开机自启没改。"; return 0; }
    if [ "$1" = "on" ]; then
        write_start_sh
        "$UCI_BIN" set firewall.voice_udp_relay=include
        "$UCI_BIN" set firewall.voice_udp_relay.type=script
        "$UCI_BIN" set firewall.voice_udp_relay.path="$(dirname "$(relay_bin)")/start.sh"
        "$UCI_BIN" set firewall.voice_udp_relay.enabled=1
    else
        "$UCI_BIN" set firewall.voice_udp_relay.enabled=0 2>/dev/null || true
    fi
    "$UCI_BIN" commit firewall
}
do_start() {
    b="$(relay_bin)"
    if [ ! -x "$b" ]; then
        echo "中继二进制不在（$b）。源码在 tools/udp-relay/main.go，自己编译："
        echo "  GOOS=linux GOARCH=arm64 go build -o udp-relay main.go"
        echo "放好后 set bin <路径> 再 start。不自动下载二进制。"
        return 1
    fi
    valid_addr "$(relay_addr)" || { echo "监听地址不合规：$(relay_addr)（只许回环/局域网/tailnet）。" >&2; return 1; }
    pid="$(relay_pid)"
    if [ -n "$pid" ]; then echo "UDP 中继已在跑（pid $pid，$(relay_addr)），不重复启。"; return 0; fi
    ensure_token || return 1
    dir="$(dirname "$b")"; mkdir -p "$dir"
    # shellcheck disable=SC2086
    RELAY_TOKEN="$(cat "$(token_file)")" RELAY_TARGET="$(relay_target)" RELAY_ALLOW="$(relay_allow)" $(detach_prefix) "$b" "$(relay_addr)" </dev/null >> "$dir/relay.log" 2>&1 &
    sleep 1
    pid="$(relay_pid)"
    if [ -n "$pid" ]; then
        state_set manual_stop 0; state_set last_result running
        log_msg "started pid=$pid addr=$(relay_addr)"
        echo "UDP 中继已启（pid $pid，监听 $(relay_addr)，token 鉴权）。"
    else
        echo "启动失败，看 $dir/relay.log。" >&2; return 1
    fi
}
do_stop() {
    pid="$(relay_pid)"
    state_set manual_stop 1
    if [ -z "$pid" ]; then echo "UDP 中继没在跑。"; return 0; fi
    kill "$pid" 2>/dev/null
    sleep 1
    if [ -n "$(relay_pid)" ]; then kill -9 "$pid" 2>/dev/null; sleep 1; fi
    state_set last_result stopped; log_msg "stopped pid=$pid"
    echo "UDP 中继已停（走它的语音/UDP 会断）。"
}
usage() {
    cat <<'EOF'
用法: udp-relay.sh <命令>
  status              状态：二进制/运行/监听/开机自启
  enable|disable      开关（默认关；enable=开机自启+守护拉起，disable=停+关自启）
  start|stop          手动启停（stop 后守护 tick 不自动拉回，start 恢复）
  restart             重启
  set addr <ip:端口>  监听地址（只许回环/局域网/tailnet，默认 127.0.0.1:1056）
  set port <端口>     只改监听端口（IP 不变）
  set target <host:端口|off> 固定转发目标（off=客户端每连接指定，语音模式）
  set allow <前缀,前缀|off>  目标 IP 前缀白名单（off=不限）
  set bin <路径>      中继二进制路径
  token-rotate --confirm  换新 token（旧 token 立即失效，客户端要同步换）
  autostart on|off --confirm  开机自启开关（与 enable 分开管）
  migrate --confirm   切到软件包版 udp-relay（先装包；失败自动回退旧二进制）
  migrate --dry-run   只看迁移计划，不动正在跑的中继
  tick                cron 用：已 enable 且没手动停、进程不在才拉起
EOF
}
case "${1:-status}" in
    status)
        b="$(relay_bin)"; pid="$(relay_pid)"; a="$(relay_addr)"
        echo "tool=$TOOL"
        echo "enabled=$(cfg_get enabled 0)"
        echo "bin=$b"
        echo "present=$([ -x "$b" ] && echo 1 || echo 0)"
        echo "running=$([ -n "$pid" ] && echo 1 || echo 0)"
        [ -n "$pid" ] && echo "pid=$pid"
        echo "addr=$(relay_addr)"
        echo "listen_port=${a##*:}" 2>/dev/null || true
        echo "target=$(relay_target)"
        echo "mode=$([ -n "$(relay_target)" ] && echo fixed-target || echo per-connection)"
        echo "allow=$(relay_allow)"
        echo "adopted=$([ "$b" = /data/voice-udp-relay/voice-udp-relay ] && echo voice-udp-relay || echo own)"
        echo "extras_bin=$(extras_bin)"
        echo "extras_installed=$([ -n "$(extras_bin)" ] && echo 1 || echo 0)"
        echo "autostart=$(autostart_state)"
        echo "token_file=$(token_file)（内容不回显）"
        ;;
    enable)
        cfg_set enabled 1; set_autostart on
        echo "udp-relay 已启用（开机自启+守护 tick）。"
        do_start ;;
    disable)
        cfg_set enabled 0; set_autostart off; do_stop
        echo "udp-relay 已关闭（开机自启已关）。" ;;
    start) do_start ;;
    stop) do_stop ;;
    restart) do_stop; state_set manual_stop 0; do_start ;;
    set)
        case "${2:-}" in
            addr)
                valid_addr "${3:-}" || { echo "地址不合规：${3:-}（只许回环/局域网/tailnet ip:端口）。" >&2; exit 2; }
                cfg_set addr "$3"; echo "监听地址已设 $3（restart 生效；已有部署改地址前先确认客户端也改）。" ;;
            bin)
                [ -n "${3:-}" ] || { echo "用法: set bin <路径>" >&2; exit 2; }
                cfg_set bin "$3"; echo "二进制路径已设 $3。" ;;
            port)
                case "${3:-}" in ''|*[!0-9]*) echo "端口不合规：${3:-}" >&2; exit 2 ;; esac
                [ "$3" -ge 1 ] && [ "$3" -le 65535 ] || { echo "端口超出范围：$3" >&2; exit 2; }
                ip="$(relay_addr)"; ip="${ip%:*}"
                cfg_set addr "$ip:$3"; echo "监听端口已设 $3（$ip:$3，restart 生效）。" ;;
            target)
                if [ "${3:-}" = "off" ]; then cfg_set target ""; echo "固定目标已关（客户端每连接指定目标）。";
                else valid_target "${3:-}" || { echo "目标不合规：${3:-}（host:端口）" >&2; exit 2; }
                     cfg_set target "$3"; echo "固定目标已设 $3（restart 生效；需新版二进制，旧版忽略此项仍按连接指定）。"; fi ;;
            allow)
                if [ "${3:-}" = "off" ]; then cfg_set allow ""; echo "目标白名单已关。";
                else case "${3:-}" in ''|*[!0-9.,]*) echo "白名单不合规：${3:-}（IP前缀逗号分隔）" >&2; exit 2 ;; esac
                     cfg_set allow "$3"; echo "目标白名单已设 $3（restart 生效）。"; fi ;;
            *) echo "用法: set addr|port|target|allow|bin <值>" >&2; exit 2 ;;
        esac ;;
    token-rotate)
        [ "${2:-}" = "--confirm" ] || { echo "换 token 会让旧 token 立即失效，客户端要同步换。确认加 --confirm。" >&2; exit 2; }
        tf="$(token_file)"; rm -f "$tf"; ensure_token || exit 1
        log_msg "token rotated"
        echo "token 已换新（存 $tf，600，不回显）。restart 后生效，客户端同步换同一份。" ;;
    autostart)
        [ "${3:-}" = "--confirm" ] || { echo "改开机自启须确认：autostart on|off --confirm" >&2; exit 2; }
        case "${2:-}" in
            on) set_autostart on; echo "开机自启已开。" ;;
            off) set_autostart off; echo "开机自启已关（当前进程不动）。" ;;
            *) echo "用法: autostart on|off --confirm" >&2; exit 2 ;;
        esac ;;
    migrate)
        eb="$(extras_bin)"; cur="$(relay_bin)"
        if [ "${2:-}" = "--dry-run" ]; then
            echo "迁移计划：当前 $cur（running=$([ -n "$(relay_pid)" ] && echo 1 || echo 0)）"
            echo "软件包版：${eb:-未装（先去软件包页装 udp-relay）}"
            echo "切换时短暂重启中继，token/监听/目标不变，失败回退 $cur。"
            exit 0
        fi
        [ "${2:-}" = "--confirm" ] || { echo "迁移须确认：migrate --confirm（先 migrate --dry-run 看计划）" >&2; exit 2; }
        [ -n "$eb" ] || { echo "软件包版还没装：先去软件包页装 udp-relay，现有中继不动。" >&2; exit 1; }
        [ "$cur" = "$eb" ] && { echo "已经在用软件包版（$eb）。"; exit 0; }
        old_bin="$(cfg_get bin '')"
        cfg_set bin "$eb"
        do_stop >/dev/null 2>&1; state_set manual_stop 0
        if do_start; then
            set_autostart "$(autostart_state | sed 's/on/on/;s/off/off/;s/unknown/off/')" >/dev/null 2>&1 || true
            log_msg "migrated to extras bin $eb"
            echo "已切到软件包版 $eb，旧部署 $cur 保留未删。"
        else
            cfg_set bin "$old_bin"
            state_set manual_stop 0; do_start || true
            echo "软件包版启动失败，已回退 $cur。" >&2; exit 1
        fi ;;
    tick)
        if ! is_enabled; then echo "udp-relay 默认关，tick 不执行。"; exit 0; fi
        [ "$(state_get manual_stop 0)" = "1" ] && { echo "手动停过，tick 不拉回。"; exit 0; }
        [ -n "$(relay_pid)" ] && { echo "中继在跑。"; exit 0; }
        log_msg "tick: 进程不在，拉起"
        do_start ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
