#!/bin/sh
# RuiNyanRouter udp-relay：UDP-over-TCP 中继卡片（管理层）
# 给 UDP 出不去的环境用：客户端 TCP 连中继，中继代发 UDP（如 Discord 语音）。
# 多条中继规则列表管理：每条规则（名称/监听/目标/协议）一个二进制实例，
# 逐条启用/停用/编辑/删除，互不干扰；预置 Discord 语音一条。
# 旧单条配置（conf 里 addr/target/allow/enabled）首次运行自动迁移成
# 列表第一条，参数不丢、正在跑的进程不打断。token 全规则共用一份
# （存文件 600 不回显），只绑回环/局域网/tailnet。
# 默认关：工具 enable 才开机自启+守护 tick 拉起已启用规则。
# 已有部署（/data/voice-udp-relay/）自动认领不打断。
set -u
TOOL="udp-relay"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
LOG_DIR="${RUINYAN_ROUTER_LOG:-/tmp/ruinyan-router}"
CONF="$CONFIG_DIR/$TOOL.conf"
STATE="$STATE_DIR/$TOOL.state"
RULES="$CONFIG_DIR/$TOOL.rules"
kv_get() {
    if [ -f "$1" ]; then
        _kv="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"
        [ -n "$_kv" ] && { printf '%s\n' "$_kv"; return; }
    fi
    printf '%s\n' "$3"
}
kv_set() {
    mkdir -p "$(dirname "$1")" || return 1
    _kt="$1.tmp.$$"
    if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$_kt" || true; else : > "$_kt"; fi
    printf '%s=%s\n' "$2" "$3" >> "$_kt"
    chmod 600 "$_kt"; mv "$_kt" "$1"; chmod 600 "$1"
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
    _rb="$(cfg_get bin '')"
    [ -n "$_rb" ] && { printf '%s\n' "$_rb"; return; }
    for c in /data/voice-udp-relay/voice-udp-relay \
             /data/extras/udp-relay/udp-relay /data/extras/udp-relay/udp-relay-slim-* \
             /tmp/extras/udp-relay/udp-relay /tmp/extras/udp-relay/udp-relay-slim-* \
             /data/ruinyan-router/udp-relay/udp-relay; do
        [ -x "$c" ] && { printf '%s\n' "$c"; return; }
    done
    printf '%s\n' /data/ruinyan-router/udp-relay/udp-relay
}
token_file() {
    _tf="$(cfg_get token_file '')"
    [ -n "$_tf" ] && { printf '%s\n' "$_tf"; return; }
    _tb="$(relay_bin)"
    printf '%s\n' "$(dirname "$_tb")/token"
}
extras_bin() {
    for c in /data/extras/udp-relay/udp-relay /data/extras/udp-relay/udp-relay-slim-* /tmp/extras/udp-relay/udp-relay /tmp/extras/udp-relay/udp-relay-slim-*; do
        [ -x "$c" ] && { printf '%s\n' "$c"; return; }
    done
}
autostart_state() {
    command -v "$UCI_BIN" >/dev/null 2>&1 || { echo unknown; return; }
    v="$("$UCI_BIN" -q get firewall.voice_udp_relay.enabled 2>/dev/null || true)"
    [ "$v" = "1" ] && echo on || echo off
}
valid_addr() { # 只许回环/私网/tailnet，拒绝 0.0.0.0 与公网
    _ip="${1%:*}"; _port="${1##*:}"
    case "$_port" in ''|*[!0-9]*) return 1 ;; esac
    [ "$_port" -ge 1 ] && [ "$_port" -le 65535 ] || return 1
    case "$_ip" in
        127.*|10.*|192.168.*|100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) return 0 ;;
        172.1[6-9].*|172.2[0-9].*|172.3[01].*) return 0 ;;
        *) return 1 ;;
    esac
}
valid_target() { # host:port,host 为 IP 或域名
    _h="${1%:*}"; _port="${1##*:}"
    case "$_port" in ''|*[!0-9]*) return 1 ;; esac
    [ "$_port" -ge 1 ] && [ "$_port" -le 65535 ] || return 1
    case "$_h" in ''|*[!A-Za-z0-9._-]*) return 1 ;; esac
    return 0
}
valid_allow() { # 空=不限；逗号分隔目标 IP 前缀（v4/v6 前缀字符）
    [ -z "$1" ] && return 0
    case "$1" in *[!0-9A-Fa-f:.,]*) return 1 ;; esac
    return 0
}
valid_name() {
    [ -n "$1" ] || return 1
    case "$1" in *'|'*) return 1 ;; esac
    [ "${#1}" -le 96 ] || return 1
    return 0
}
valid_proto() { [ "$1" = "per-connection" ] || [ "$1" = "fixed" ]; }

# ---- 规则表：id|name|addr|target|allow|proto|enabled|note ----
# proto=per-connection 客户端每连接 AUTH 指定目标（语音模式，target 空）；
# proto=fixed 固定目标 target=host:port（DNS 等）。
rule_field() { printf '%s' "$1" | cut -d'|' -f"$2"; }
first_rule() { [ -f "$RULES" ] && sed -n '1p' "$RULES"; }
rule_line() { # rule_line <id>
    [ -f "$RULES" ] || return 0
    while IFS= read -r _rl; do
        [ "$(rule_field "$_rl" 1)" = "$1" ] && { printf '%s\n' "$_rl"; return; }
    done < "$RULES"
}
rules_count() { [ -f "$RULES" ] && grep -c . "$RULES" || echo 0; }
# 旧单条配置迁移：rules 文件不存在时，把 conf 的 addr/target/allow/enabled
# 转成第一条（语音模式命名 Discord 语音并标用途）；正在跑/已自启的也算启用。
# 只写规则文件，不动正在跑的进程与 token。
ensure_rules() {
    [ -f "$RULES" ] && return 0
    mkdir -p "$CONFIG_DIR" || return 1
    _ea="$(cfg_get addr 127.0.0.1:1056)"
    _et="$(cfg_get target '')"
    _el="$(cfg_get allow '')"
    _en=0
    is_enabled && _en=1
    [ "$(autostart_state)" = "on" ] && _en=1
    [ -n "$(any_relay_pid)" ] && _en=1
    if [ -n "$_et" ]; then
        _eline="r1|固定目标中继|$_ea|$_et|$_el|fixed|$_en|由旧单条配置迁移（固定目标）"
    else
        _eline="dc-voice|Discord 语音|$_ea||$_el|per-connection|$_en|预置：Discord/游戏语音 UDP-over-TCP，客户端每连接指定目标"
    fi
    printf '%s\n' "$_eline" > "$RULES.tmp.$$" && chmod 600 "$RULES.tmp.$$" \
        && mv "$RULES.tmp.$$" "$RULES"
    if [ "$(state_get manual_stop 0)" = "1" ]; then
        state_set "manual_stop_$(rule_field "$_eline" 1)" 1
    fi
    log_msg "rules migrated: $(rule_field "$_eline" 1) addr=$_ea enabled=$_en"
}
# 第一条规则同步回旧 conf 键（status/旧命令/其他消费者兼容）
sync_legacy_conf() {
    _sl="$(first_rule)"; [ -n "$_sl" ] || return 0
    cfg_set addr "$(rule_field "$_sl" 3)"
    cfg_set target "$(rule_field "$_sl" 4)"
    cfg_set allow "$(rule_field "$_sl" 5)"
}
rewrite_rules() { # stdin 新内容 -> 原子替换
    mkdir -p "$CONFIG_DIR" || return 1
    cat > "$RULES.tmp.$$" && chmod 600 "$RULES.tmp.$$" && mv "$RULES.tmp.$$" "$RULES"
}
update_rule_line() { # update_rule_line <id> <新行>
    while IFS= read -r _ul; do
        if [ "$(rule_field "$_ul" 1)" = "$1" ]; then printf '%s\n' "$2";
        else printf '%s\n' "$_ul"; fi
    done < "$RULES" | rewrite_rules
}
remove_rule_line() { # remove_rule_line <id>
    while IFS= read -r _dl; do
        [ "$(rule_field "$_dl" 1)" = "$1" ] || printf '%s\n' "$_dl"
    done < "$RULES" | rewrite_rules
}
set_rule_enabled() { # set_rule_enabled <id> <0|1>
    line="$(rule_line "$1")"; [ -n "$line" ] || return 1
    update_rule_line "$1" "$(rule_field "$line" 1)|$(rule_field "$line" 2)|$(rule_field "$line" 3)|$(rule_field "$line" 4)|$(rule_field "$line" 5)|$(rule_field "$line" 6)|$2|$(rule_field "$line" 8)"
}
addr_taken() { # addr_taken <addr> [排除id]
    while IFS= read -r _al; do
        [ "$(rule_field "$_al" 3)" = "$1" ] && [ "$(rule_field "$_al" 1)" != "${2:-}" ] && return 0
    done < "$RULES"
    return 1
}
next_rule_id() {
    n=1
    while [ -n "$(rule_line "r$n")" ]; do n=$((n+1)); done
    printf 'r%s\n' "$n"
}

# 脱离父进程会话启动：网页 CGI/SSH 退出时 SIGHUP 不能带走中继。
# busybox 未必有 nohup，优先 setsid，其次 nohup，都没有才裸 &（stdin 已断、输出已重定向）。
detach_prefix() {
    if command -v setsid >/dev/null 2>&1; then printf 'setsid\n'
    elif command -v nohup >/dev/null 2>&1; then printf 'nohup\n'
    else printf '\n'; fi
}
# 认进程：/proc 扫 cmdline，二进制路径（当前 bin/认领的语音部署/软件包版）
# + 监听地址参数都对上才算这条规则的实例，不靠 pid 文件。
rule_pid() { # rule_pid <addr>
    for _b in "$(relay_bin)" /data/voice-udp-relay/voice-udp-relay "$(extras_bin)"; do
        [ -n "$_b" ] || continue
        for _p in /proc/[0-9]*; do
            [ -r "$_p/cmdline" ] || continue
            _cmd="$(cat "$_p/cmdline" 2>/dev/null | tr '\0' ' ')"
            case " $_cmd " in
                *" $_b $1 "*) printf '%s\n' "${_p#/proc/}"; return ;;
            esac
            # 旧部署无参启动（默认 127.0.0.1:1056）也认
            if [ "$1" = "127.0.0.1:1056" ]; then
                case " $_cmd " in *" $_b ") printf '%s\n' "${_p#/proc/}"; return ;; esac
            fi
        done
    done
}
any_relay_pid() {
    _b="$(relay_bin)"
    for _p in /proc/[0-9]*; do
        [ -r "$_p/cmdline" ] || continue
        _cmd="$(cat "$_p/cmdline" 2>/dev/null | tr '\0' ' ')"
        case " $_cmd " in *" $_b "*|*" $_b") printf '%s\n' "${_p#/proc/}"; return ;; esac
    done
}
relay_pid() { # 兼容旧口径：第一条规则的 pid，没有规则退 any
    _pl="$(first_rule)"
    if [ -n "$_pl" ]; then rule_pid "$(rule_field "$_pl" 3)";
    else any_relay_pid; fi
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
rule_log_file() { # 第一条（语音）沿用 relay.log，其余 relay-<id>.log
    _ld="$(dirname "$(relay_bin)")"
    _lf="$(first_rule)"
    if [ -n "$_lf" ] && [ "$(rule_field "$_lf" 1)" = "$1" ]; then
        printf '%s\n' "$_ld/relay.log"
    else
        printf '%s\n' "$_ld/relay-$1.log"
    fi
}
start_rule() { # start_rule <规则行>
    id="$(rule_field "$1" 1)"; name="$(rule_field "$1" 2)"
    addr="$(rule_field "$1" 3)"; target="$(rule_field "$1" 4)"
    allow="$(rule_field "$1" 5)"; proto="$(rule_field "$1" 6)"
    b="$(relay_bin)"
    if [ ! -x "$b" ]; then
        echo "中继二进制不在（$b）。去软件包页装 udp-relay（C 版，旧版 Release 保留可回退，仓内只留 C 版），" >&2
        echo "或把现成二进制放好后 set bin <路径> 再 start。不自动下载二进制。" >&2
        return 1
    fi
    valid_addr "$addr" || { echo "规则 $name 监听地址不合规：$addr（只许回环/局域网/tailnet）。" >&2; return 1; }
    pid="$(rule_pid "$addr")"
    if [ -n "$pid" ]; then echo "规则「$name」已在跑（pid $pid，$addr），不重复启。"; return 0; fi
    ensure_token || return 1
    dir="$(dirname "$b")"; mkdir -p "$dir"
    [ "$proto" = "fixed" ] || target=""
    # shellcheck disable=SC2086
    RELAY_TOKEN="$(cat "$(token_file)")" RELAY_TARGET="$target" RELAY_ALLOW="$allow" $(detach_prefix) "$b" "$addr" </dev/null >> "$(rule_log_file "$id")" 2>&1 &
    sleep 1
    pid="$(rule_pid "$addr")"
    if [ -n "$pid" ]; then
        state_set "manual_stop_$id" 0; state_set last_result running
        log_msg "started rule=$id pid=$pid addr=$addr"
        echo "规则「$name」已启（pid $pid，监听 $addr，token 鉴权）。"
    else
        echo "规则「$name」启动失败，看 $(rule_log_file "$id")。" >&2; return 1
    fi
}
stop_rule() { # stop_rule <规则行>
    id="$(rule_field "$1" 1)"; name="$(rule_field "$1" 2)"; addr="$(rule_field "$1" 3)"
    pid="$(rule_pid "$addr")"
    state_set "manual_stop_$id" 1
    if [ -z "$pid" ]; then echo "规则「$name」没在跑。"; return 0; fi
    kill "$pid" 2>/dev/null
    sleep 1
    if [ -n "$(rule_pid "$addr")" ]; then kill -9 "$pid" 2>/dev/null; sleep 1; fi
    state_set last_result stopped; log_msg "stopped rule=$id pid=$pid"
    echo "规则「$name」已停（走它的语音/UDP 会断）。"
}
# 启动集合：已启用规则；一条都没启用时手动 start 退第一条（旧单条行为）
start_set() {
    ensure_rules
    any_en=0
    while IFS= read -r line; do
        [ "$(rule_field "$line" 7)" = "1" ] && any_en=1
    done < "$RULES"
    rc=0; started=0
    while IFS= read -r line; do
        if [ "$any_en" = "1" ]; then
            [ "$(rule_field "$line" 7)" = "1" ] || continue
        else
            [ "$started" = "0" ] || continue
        fi
        started=1
        start_rule "$line" || rc=1
    done < "$RULES"
    [ "$started" = "1" ] || { echo "还没有中继规则，先 rule-add 添加。" >&2; return 1; }
    state_set manual_stop 0
    return $rc
}
stop_all() {
    ensure_rules
    state_set manual_stop 1
    while IFS= read -r line; do
        [ -n "$(rule_pid "$(rule_field "$line" 3)")" ] && stop_rule "$line"
        state_set "manual_stop_$(rule_field "$line" 1)" 1
    done < "$RULES"
    echo "UDP 中继已停（走它的语音/UDP 会断）。"
}
do_start() { start_set; }
do_stop() { stop_all; }
write_start_sh() { # 开机自启脚本：逐条拉已启用规则（与已有部署同形态）
    b="$(relay_bin)"; dir="$(dirname "$b")"
    mkdir -p "$dir"
    {
        echo '#!/bin/sh'
        echo '# RuiNyanRouter udp-relay 开机自启（UCI firewall include 调用，多规则）'
        echo "[ -x \"$b\" ] || exit 0"
        echo 'DETACH=""'
        echo 'command -v setsid >/dev/null 2>&1 && DETACH="setsid"'
        echo '[ -z "$DETACH" ] && command -v nohup >/dev/null 2>&1 && DETACH="nohup"'
        ensure_rules
        while IFS= read -r _wl; do
            [ "$(rule_field "$_wl" 7)" = "1" ] || continue
            id="$(rule_field "$_wl" 1)"; addr="$(rule_field "$_wl" 3)"
            target="$(rule_field "$_wl" 4)"; allow="$(rule_field "$_wl" 5)"
            [ "$(rule_field "$_wl" 6)" = "fixed" ] || target=""
            logf="$(rule_log_file "$id")"
            # 值都过 valid_* 校验（无引号/空格），可直接嵌入
            cat <<EOF
# rule $id
_running=0
for p in /proc/[0-9]*; do
    cmd="\$(cat "\$p/cmdline" 2>/dev/null | tr '\\0' ' ')"
    case " \$cmd " in *" $b $addr "*) _running=1 ;; esac
done
[ "\$_running" = "0" ] && RELAY_TOKEN="\$(cat "$(token_file)" 2>/dev/null)" RELAY_TARGET="$target" RELAY_ALLOW="$allow" \$DETACH "$b" "$addr" </dev/null >> "$logf" 2>&1 &
EOF
        done < "$RULES"
    } > "$dir/start.sh.tmp.$$" && chmod 700 "$dir/start.sh.tmp.$$" \
        && mv "$dir/start.sh.tmp.$$" "$dir/start.sh"
}
refresh_autostart() { # 自启开着时规则变更同步 start.sh
    [ "$(autostart_state)" = "on" ] && write_start_sh
    return 0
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
# 规则字段校验（add/edit 共用）：name addr target allow proto
validate_rule() {
    valid_name "$1" || { echo "规则名称不合规（不能为空、不能带 |）。" >&2; return 2; }
    valid_addr "$2" || { echo "监听地址不合规：$2（只许回环/局域网/tailnet ip:端口）。" >&2; return 2; }
    valid_proto "$5" || { echo "协议只认 per-connection（每连接指定）或 fixed（固定目标）。" >&2; return 2; }
    if [ "$5" = "fixed" ]; then
        valid_target "$3" || { echo "固定目标不合规：$3（host:端口）。" >&2; return 2; }
    fi
    valid_allow "$4" || { echo "白名单不合规：$4（IP前缀逗号分隔，空=不限）。" >&2; return 2; }
    return 0
}
usage() {
    cat <<'EOF'
用法: udp-relay.sh <命令>
  status              状态：二进制/运行/规则数/开机自启（旧单条键=第一条规则）
  rules               规则列表（机读行 rule|id|名称|监听|目标|白名单|协议|启用|运行|用途）
  rule-add <名称> <ip:端口> <目标|off> <白名单|off> <per-connection|fixed> [启用0|1]
  rule-edit <id> <名称> <ip:端口> <目标|off> <白名单|off> <per-connection|fixed>
  rule-remove <id>    删规则（在跑先停）
  rule-enable <id>    启用并启动这条规则
  rule-disable <id>   停用并停止这条规则
  enable|disable      工具开关（默认关；enable=开机自启+守护拉起已启用规则，disable=全停+关自启）
  start|stop          手动启停全部（已启用规则；没启用规则时启第一条。stop 后 tick 不拉回）
  restart             重启全部
  set addr <ip:端口>  改第一条规则监听（兼容旧命令，只许回环/局域网/tailnet）
  set port <端口>     只改第一条规则端口
  set target <host:端口|off> 第一条规则固定目标（off=每连接指定，语音模式）
  set allow <前缀,前缀|off>  第一条规则目标白名单（off=不限）
  set bin <路径>      中继二进制路径
  token-rotate --confirm  换新 token（全规则共用，旧 token 立即失效，客户端同步换）
  autostart on|off --confirm  开机自启开关（与 enable 分开管）
  migrate --confirm   切到软件包版 udp-relay（先装包；失败自动回退旧二进制）
  migrate --dry-run   只看迁移计划，不动正在跑的中继
  tick                cron 用：已 enable 时拉起不在跑的已启用规则（手动停的不拉）
EOF
}
case "${1:-status}" in
    status)
        ensure_rules
        b="$(relay_bin)"; line="$(first_rule)"
        addr=""; target=""; allow=""; proto="per-connection"
        if [ -n "$line" ]; then
            addr="$(rule_field "$line" 3)"; target="$(rule_field "$line" 4)"
            allow="$(rule_field "$line" 5)"; proto="$(rule_field "$line" 6)"
        fi
        running=0; pid=""; en_count=0; run_count=0
        while IFS= read -r l; do
            [ "$(rule_field "$l" 7)" = "1" ] && en_count=$((en_count+1))
            p="$(rule_pid "$(rule_field "$l" 3)")"
            if [ -n "$p" ]; then
                running=1; run_count=$((run_count+1))
                [ -n "$pid" ] || pid="$p"
            fi
        done < "$RULES"
        echo "tool=$TOOL"
        echo "enabled=$(cfg_get enabled 0)"
        echo "bin=$b"
        echo "present=$([ -x "$b" ] && echo 1 || echo 0)"
        echo "running=$running"
        [ -n "$pid" ] && echo "pid=$pid"
        echo "addr=$addr"
        echo "listen_port=${addr##*:}"
        echo "target=$target"
        echo "mode=$([ "$proto" = "fixed" ] && echo fixed-target || echo per-connection)"
        echo "allow=$allow"
        echo "rules=$(rules_count)"
        echo "rules_enabled=$en_count"
        echo "rules_running=$run_count"
        echo "adopted=$([ "$b" = /data/voice-udp-relay/voice-udp-relay ] && echo voice-udp-relay || echo own)"
        echo "extras_bin=$(extras_bin)"
        echo "extras_installed=$([ -n "$(extras_bin)" ] && echo 1 || echo 0)"
        echo "autostart=$(autostart_state)"
        echo "token_file=$(token_file)（内容不回显）"
        ;;
    rules)
        ensure_rules
        while IFS= read -r l; do
            p="$(rule_pid "$(rule_field "$l" 3)")"
            printf 'rule|%s|%s|%s|%s|%s|%s|%s|%s|%s\n' \
                "$(rule_field "$l" 1)" "$(rule_field "$l" 2)" "$(rule_field "$l" 3)" \
                "$(rule_field "$l" 4)" "$(rule_field "$l" 5)" "$(rule_field "$l" 6)" \
                "$(rule_field "$l" 7)" "$([ -n "$p" ] && echo 1 || echo 0)" \
                "$(rule_field "$l" 8)"
        done < "$RULES"
        ;;
    rule-add)
        ensure_rules
        name="${2:-}"; addr="${3:-}"; target="${4:-}"; allow="${5:-}"
        proto="${6:-per-connection}"; en="${7:-0}"
        [ "$target" = "off" ] && target=""
        [ "$allow" = "off" ] && allow=""
        [ "$proto" = "per-connection" ] && target=""
        validate_rule "$name" "$addr" "$target" "$allow" "$proto" || exit 2
        if addr_taken "$addr"; then echo "监听地址已被其他规则占用：$addr" >&2; exit 2; fi
        case "$en" in 0|1) ;; *) echo "启用标记只认 0/1。" >&2; exit 2 ;; esac
        id="$(next_rule_id)"
        printf '%s|%s|%s|%s|%s|%s|%s|%s\n' "$id" "$name" "$addr" "$target" "$allow" "$proto" "$en" "" >> "$RULES"
        chmod 600 "$RULES"; sync_legacy_conf; refresh_autostart
        echo "规则已添加：$name（$id，$addr，$proto）。"
        if [ "$en" = "1" ]; then cfg_set enabled 1; start_rule "$(rule_line "$id")"; fi
        ;;
    rule-edit)
        ensure_rules
        id="${2:-}"; old="$(rule_line "$id")"
        [ -n "$old" ] || { echo "没有这条规则：$id" >&2; exit 2; }
        name="${3:-}"; addr="${4:-}"; target="${5:-}"; allow="${6:-}"; proto="${7:-per-connection}"
        [ "$target" = "off" ] && target=""
        [ "$allow" = "off" ] && allow=""
        [ "$proto" = "per-connection" ] && target=""
        validate_rule "$name" "$addr" "$target" "$allow" "$proto" || exit 2
        if addr_taken "$addr" "$id"; then echo "监听地址已被其他规则占用：$addr" >&2; exit 2; fi
        en="$(rule_field "$old" 7)"; note="$(rule_field "$old" 8)"
        was_running=0; [ -n "$(rule_pid "$(rule_field "$old" 3)")" ] && was_running=1
        update_rule_line "$id" "$id|$name|$addr|$target|$allow|$proto|$en|$note"
        sync_legacy_conf; refresh_autostart
        echo "规则已更新：$name（$id，$addr，$proto）。"
        # 在跑且转发参数变了才重启这条，其余规则不动
        if [ "$was_running" = "1" ] && { [ "$(rule_field "$old" 3)" != "$addr" ] \
            || [ "$(rule_field "$old" 4)" != "$target" ] \
            || [ "$(rule_field "$old" 5)" != "$allow" ] \
            || [ "$(rule_field "$old" 6)" != "$proto" ]; }; then
            stop_rule "$old" >/dev/null
            state_set "manual_stop_$id" 0
            start_rule "$(rule_line "$id")"
        fi
        ;;
    rule-remove)
        ensure_rules
        id="${2:-}"; line="$(rule_line "$id")"
        [ -n "$line" ] || { echo "没有这条规则：$id" >&2; exit 2; }
        [ -n "$(rule_pid "$(rule_field "$line" 3)")" ] && stop_rule "$line"
        remove_rule_line "$id"
        sync_legacy_conf; refresh_autostart
        echo "规则已删除：$(rule_field "$line" 2)（$id）。"
        ;;
    rule-enable)
        ensure_rules
        id="${2:-}"; line="$(rule_line "$id")"
        [ -n "$line" ] || { echo "没有这条规则：$id" >&2; exit 2; }
        set_rule_enabled "$id" 1
        cfg_set enabled 1
        refresh_autostart
        start_rule "$(rule_line "$id")"
        ;;
    rule-disable)
        ensure_rules
        id="${2:-}"; line="$(rule_line "$id")"
        [ -n "$line" ] || { echo "没有这条规则：$id" >&2; exit 2; }
        set_rule_enabled "$id" 0
        stop_rule "$(rule_line "$id")"
        refresh_autostart
        echo "规则已停用：$(rule_field "$line" 2)（$id）。"
        ;;
    enable)
        ensure_rules
        # 一条规则都没启用时启用第一条（旧单条 enable 行为）
        any_en=0
        while IFS= read -r l; do [ "$(rule_field "$l" 7)" = "1" ] && any_en=1; done < "$RULES"
        if [ "$any_en" = "0" ]; then
            line="$(first_rule)"
            [ -n "$line" ] && set_rule_enabled "$(rule_field "$line" 1)" 1
        fi
        cfg_set enabled 1; set_autostart on
        echo "udp-relay 已启用（开机自启+守护 tick）。"
        do_start ;;
    disable)
        cfg_set enabled 0; set_autostart off; do_stop
        echo "udp-relay 已关闭（开机自启已关，规则启用标记保留）。" ;;
    start) do_start ;;
    stop) do_stop ;;
    restart)
        ensure_rules
        while IFS= read -r l; do
            [ -n "$(rule_pid "$(rule_field "$l" 3)")" ] && stop_rule "$l" >/dev/null
            state_set "manual_stop_$(rule_field "$l" 1)" 0
        done < "$RULES"
        state_set manual_stop 0
        do_start ;;
    set)
        ensure_rules
        line="$(first_rule)"
        [ -n "$line" ] || { echo "还没有中继规则，先 rule-add 添加。" >&2; exit 2; }
        id="$(rule_field "$line" 1)"; name="$(rule_field "$line" 2)"
        addr="$(rule_field "$line" 3)"; target="$(rule_field "$line" 4)"
        allow="$(rule_field "$line" 5)"; proto="$(rule_field "$line" 6)"
        en="$(rule_field "$line" 7)"; note="$(rule_field "$line" 8)"
        case "${2:-}" in
            addr)
                valid_addr "${3:-}" || { echo "地址不合规：${3:-}（只许回环/局域网/tailnet ip:端口）。" >&2; exit 2; }
                if addr_taken "$3" "$id"; then echo "监听地址已被其他规则占用：$3" >&2; exit 2; fi
                addr="$3"; msg="监听地址已设 $3（restart 生效；已有部署改地址前先确认客户端也改）。" ;;
            bin)
                [ -n "${3:-}" ] || { echo "用法: set bin <路径>" >&2; exit 2; }
                cfg_set bin "$3"; echo "二进制路径已设 $3。"; exit 0 ;;
            port)
                case "${3:-}" in ''|*[!0-9]*) echo "端口不合规：${3:-}" >&2; exit 2 ;; esac
                [ "$3" -ge 1 ] && [ "$3" -le 65535 ] || { echo "端口超出范围：$3" >&2; exit 2; }
                ip="${addr%:*}"; addr="$ip:$3"
                if addr_taken "$addr" "$id"; then echo "监听地址已被其他规则占用：$addr" >&2; exit 2; fi
                msg="监听端口已设 $3（$addr，restart 生效）。" ;;
            target)
                if [ "${3:-}" = "off" ]; then target=""; proto="per-connection"
                    msg="固定目标已关（客户端每连接指定目标）。"
                else valid_target "${3:-}" || { echo "目标不合规：${3:-}（host:端口）" >&2; exit 2; }
                     target="$3"; proto="fixed"
                     msg="固定目标已设 $3（restart 生效；需新版二进制，旧版忽略此项仍按连接指定）。"; fi ;;
            allow)
                if [ "${3:-}" = "off" ]; then allow=""; msg="目标白名单已关。"
                else case "${3:-}" in ''|*[!0-9.,]*) echo "白名单不合规：${3:-}（IP前缀逗号分隔）" >&2; exit 2 ;; esac
                     allow="$3"; msg="目标白名单已设 $3（restart 生效）。"; fi ;;
            *) echo "用法: set addr|port|target|allow|bin <值>" >&2; exit 2 ;;
        esac
        update_rule_line "$id" "$id|$name|$addr|$target|$allow|$proto|$en|$note"
        sync_legacy_conf; refresh_autostart
        echo "$msg" ;;
    token-rotate)
        [ "${2:-}" = "--confirm" ] || { echo "换 token 会让旧 token 立即失效，客户端要同步换。确认加 --confirm。" >&2; exit 2; }
        tf="$(token_file)"; rm -f "$tf"; ensure_token || exit 1
        log_msg "token rotated"
        echo "token 已换新（存 $tf，600，不回显）。全部规则 restart 后生效，客户端同步换同一份。" ;;
    autostart)
        [ "${3:-}" = "--confirm" ] || { echo "改开机自启须确认：autostart on|off --confirm" >&2; exit 2; }
        case "${2:-}" in
            on) set_autostart on; echo "开机自启已开。" ;;
            off) set_autostart off; echo "开机自启已关（当前进程不动）。" ;;
            *) echo "用法: autostart on|off --confirm" >&2; exit 2 ;;
        esac ;;
    migrate)
        ensure_rules
        eb="$(extras_bin)"; cur="$(relay_bin)"
        if [ "${2:-}" = "--dry-run" ]; then
            echo "迁移计划：当前 $cur（running=$([ -n "$(any_relay_pid)" ] && echo 1 || echo 0)，规则 $(rules_count) 条）"
            echo "软件包版：${eb:-未装（先去软件包页装 udp-relay）}"
            echo "切换时短暂重启中继，token/监听/目标/规则不变，失败回退 $cur。"
            exit 0
        fi
        [ "${2:-}" = "--confirm" ] || { echo "迁移须确认：migrate --confirm（先 migrate --dry-run 看计划）" >&2; exit 2; }
        [ -n "$eb" ] || { echo "软件包版还没装：先去软件包页装 udp-relay，现有中继不动。" >&2; exit 1; }
        [ "$cur" = "$eb" ] && { echo "已经在用软件包版（$eb）。"; exit 0; }
        old_bin="$(cfg_get bin '')"
        cfg_set bin "$eb"
        # 停全部在跑规则后用新二进制拉起（规则/token 不变）
        while IFS= read -r l; do
            [ -n "$(rule_pid "$(rule_field "$l" 3)")" ] && stop_rule "$l" >/dev/null
            state_set "manual_stop_$(rule_field "$l" 1)" 0
        done < "$RULES"
        state_set manual_stop 0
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
        ensure_rules
        any_en=0
        while IFS= read -r l; do [ "$(rule_field "$l" 7)" = "1" ] && any_en=1; done < "$RULES"
        if [ "$any_en" = "0" ]; then
            [ "$(state_get manual_stop 0)" = "1" ] && { echo "手动停过，tick 不拉回。"; exit 0; }
            line="$(first_rule)"
            [ -n "$line" ] && [ -z "$(rule_pid "$(rule_field "$line" 3)")" ] && {
                log_msg "tick: 进程不在，拉起"; start_rule "$line"; }
            exit 0
        fi
        while IFS= read -r l; do
            [ "$(rule_field "$l" 7)" = "1" ] || continue
            id="$(rule_field "$l" 1)"
            [ "$(state_get "manual_stop_$id" 0)" = "1" ] && continue
            if [ -z "$(rule_pid "$(rule_field "$l" 3)")" ]; then
                log_msg "tick: 规则 $id 进程不在，拉起"
                start_rule "$l"
            fi
        done < "$RULES"
        ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
