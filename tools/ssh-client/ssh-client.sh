#!/bin/sh
# RuiNyanRouter ssh-client：用路由器自带 dbclient（dropbear）连其他 SSH 主机。
# 默认关：enable 后才能连（网页启用须确认）；主机列表/密钥只存本机 600，
# 不入仓、不回显私钥/密码。远程命令终端式单条执行、30 秒超时、审计落 state；
# 按主机记住远程当前路径，提示符显示，cd 下一条还接着。
set -u
TOOL="ssh-client"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
CONF="$CONFIG_DIR/$TOOL.conf"
HOSTS="$CONFIG_DIR/$TOOL.hosts"
KEY_DIR="$CONFIG_DIR/$TOOL-keys"
DBCLIENT="${DBCLIENT_BIN:-dbclient}"
DROPBEARKEY="${DROPBEARKEY_BIN:-dropbearkey}"
SSH_BIN="${SSH_BIN:-ssh}"
SSH_KEYGEN="${SSH_KEYGEN_BIN:-ssh-keygen}"

kv_get() { if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"; [ -n "$v" ] && { printf '%s\n' "$v"; return; }; fi; printf '%s\n' "$3"; }
kv_set() { mkdir -p "$(dirname "$1")" || return 1; tmp="$1.tmp.$$"
    if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi
    printf '%s=%s\n' "$2" "$3" >> "$tmp"; chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"; }
cfg_get() { kv_get "$CONF" "$1" "$2"; }
is_enabled() { [ "$(cfg_get enabled 0)" = "1" ]; }
valid_name() { case "$1" in ''|*[!A-Za-z0-9_.-]*) return 1;; *) return 0;; esac; }
valid_host() { case "$1" in ''|*[!A-Za-z0-9_.:-]*|-*) return 1;; *) return 0;; esac; }
valid_user() { case "$1" in ''|*[!A-Za-z0-9_.-]*|-*) return 1;; *) return 0;; esac; }
valid_port() { case "$1" in ''|*[!0-9]*) return 1;; esac; [ "$1" -ge 1 ] && [ "$1" -le 65535 ]; }
host_line() { [ -f "$HOSTS" ] && awk -F'\t' -v n="$1" '$1==n{print; exit}' "$HOSTS"; }
key_path() { printf '%s/%s.key' "$KEY_DIR" "$1"; }
pub_path() { printf '%s/%s.pub' "$KEY_DIR" "$1"; }
pass_path() { printf '%s/%s.pass' "$KEY_DIR" "$1"; }
hist_file() { printf '%s/%s-%s.history' "$STATE_DIR" "$TOOL" "$1"; }
cwd_file() { printf '%s/%s-%s.cwd' "$STATE_DIR" "$TOOL" "$1"; }
remote_cwd() { f="$(cwd_file "$1")"; if [ -f "$f" ]; then cat "$f"; else printf '~'; fi; }
audit() { mkdir -p "$STATE_DIR" 2>/dev/null || return 0
    printf '%s host=%s rc=%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$2" \
        "$(printf '%s' "$3" | tr '\n' ' ')" >> "$STATE_DIR/$TOOL-audit.log" 2>/dev/null || true
    chmod 600 "$STATE_DIR/$TOOL-audit.log" 2>/dev/null; }
client_kind() {
    if command -v "$DBCLIENT" >/dev/null 2>&1; then echo dbclient
    elif command -v "$SSH_BIN" >/dev/null 2>&1; then echo ssh
    else echo none; fi
}
need_enabled() { is_enabled || { echo "$TOOL 默认关，先 enable（网页启用须确认）再连。"; exit 1; }; }
# 单引号包裹远程片段
sq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

cmd_status() {
    echo "tool=$TOOL"; echo "enabled=$(cfg_get enabled 0)"
    echo "client=$(client_kind)"
    n=0; [ -f "$HOSTS" ] && n="$(grep -c . "$HOSTS" 2>/dev/null || echo 0)"
    echo "hosts=$n"
    cmd_list
}
cmd_list() {
    [ -f "$HOSTS" ] || { echo "（暂无主机，先添加）"; return 0; }
    while IFS="$(printf '\t')" read -r name host port user; do
        [ -n "$name" ] || continue
        k="无密钥无密码"
        [ -f "$(key_path "$name")" ] && k="密钥"
        [ -f "$(pass_path "$name")" ] && { [ "$k" = "密钥" ] && k="密钥+密码" || k="密码"; }
        echo "$name  $user@$host:$port  $k  路径=$(remote_cwd "$name")"
    done < "$HOSTS"
}
cmd_add() { # add <名字> <主机> <端口> <用户>
    valid_name "${1:-}" || { echo "名字只能字母数字_.-"; exit 1; }
    valid_host "${2:-}" || { echo "主机不合法（IP 或域名）"; exit 1; }
    valid_port "${3:-22}" || { echo "端口不合法"; exit 1; }
    valid_user "${4:-root}" || { echo "用户名不合法"; exit 1; }
    mkdir -p "$CONFIG_DIR" "$KEY_DIR"; chmod 700 "$KEY_DIR" 2>/dev/null
    tmp="$HOSTS.tmp.$$"
    if [ -f "$HOSTS" ]; then awk -F'\t' -v n="$1" '$1!=n' "$HOSTS" > "$tmp"; else : > "$tmp"; fi
    printf '%s\t%s\t%s\t%s\n' "$1" "$2" "${3:-22}" "${4:-root}" >> "$tmp"
    chmod 600 "$tmp"; mv "$tmp" "$HOSTS"; chmod 600 "$HOSTS"
    echo "已存主机 $1（${4:-root}@$2:${3:-22}）。可用密钥（生成后把公钥加到对方 ~/.ssh/authorized_keys）或保存密码登录。"
}
cmd_remove() {
    valid_name "${1:-}" || { echo "名字不合法"; exit 1; }
    [ -f "$HOSTS" ] && { tmp="$HOSTS.tmp.$$"; awk -F'\t' -v n="$1" '$1!=n' "$HOSTS" > "$tmp"; chmod 600 "$tmp"; mv "$tmp" "$HOSTS"; }
    rm -f "$(key_path "$1")" "$(pub_path "$1")" "$(pass_path "$1")" "$(cwd_file "$1")" "$(hist_file "$1")"
    echo "已删主机 $1（密钥、密码和记住的路径一并删）。"
}
cmd_keygen() { # keygen <名字> [--force]
    valid_name "${1:-}" || { echo "名字不合法"; exit 1; }
    [ -n "$(host_line "$1")" ] || { echo "先添加主机 $1"; exit 1; }
    mkdir -p "$KEY_DIR"; chmod 700 "$KEY_DIR" 2>/dev/null
    if [ -f "$(key_path "$1")" ] && [ "${2:-}" != "--force" ]; then
        echo "已有密钥，不覆盖（要换先删主机重加，或命令行 keygen $1 --force）。公钥："; cmd_pubkey "$1"; return 0
    fi
    rm -f "$(key_path "$1")" "$(pub_path "$1")"
    if command -v "$DROPBEARKEY" >/dev/null 2>&1; then
        # 老 dropbear 只认 rsa 且失败也可能退 0：生成后验公钥，不行换 rsa 重来
        for _t in ed25519 rsa; do
            rm -f "$(key_path "$1")" "$(pub_path "$1")"
            if [ "$_t" = rsa ]; then "$DROPBEARKEY" -t rsa -s 2048 -f "$(key_path "$1")" >/dev/null 2>&1
            else "$DROPBEARKEY" -t ed25519 -f "$(key_path "$1")" >/dev/null 2>&1; fi
            "$DROPBEARKEY" -y -f "$(key_path "$1")" 2>/dev/null | grep -E '^(ssh|ecdsa)-' | head -n 1 > "$(pub_path "$1")"
            [ -s "$(pub_path "$1")" ] && break
        done
        [ -s "$(pub_path "$1")" ] || { echo "dropbearkey 生成失败"; exit 1; }
    elif command -v "$SSH_KEYGEN" >/dev/null 2>&1; then
        "$SSH_KEYGEN" -t ed25519 -N '' -f "$(key_path "$1")" -C "ruinyan-router-$1" >/dev/null 2>&1 \
            || { echo "ssh-keygen 生成失败"; exit 1; }
        mv "$(key_path "$1").pub" "$(pub_path "$1")" 2>/dev/null
    else echo "本机没有 dropbearkey/ssh-keygen，生成不了；可导入已有私钥。"; exit 1; fi
    chmod 600 "$(key_path "$1")"; chmod 644 "$(pub_path "$1")" 2>/dev/null
    echo "密钥已生成。把下面公钥加到对方 ~/.ssh/authorized_keys："; cmd_pubkey "$1"
}
cmd_pubkey() {
    valid_name "${1:-}" || { echo "名字不合法"; exit 1; }
    [ -s "$(pub_path "$1")" ] && cat "$(pub_path "$1")" || echo "（还没公钥，先生成密钥）"
}
cmd_key_import() { # key-import <名字> <私钥文本，\n 表示换行>
    valid_name "${1:-}" || { echo "名字不合法"; exit 1; }
    [ -n "$(host_line "$1")" ] || { echo "先添加主机 $1"; exit 1; }
    [ -n "${2:-}" ] || { echo "私钥为空"; exit 1; }
    mkdir -p "$KEY_DIR"; chmod 700 "$KEY_DIR" 2>/dev/null
    printf '%s\n' "$2" | sed 's/\\n/\n/g' > "$(key_path "$1")"
    chmod 600 "$(key_path "$1")"; rm -f "$(pub_path "$1")"
    echo "私钥已导入 $1（只存本机 600，不回显）。"
}
cmd_password_set() { # password-set <名字> <密码>（只存本机 600，不回显）
    valid_name "${1:-}" || { echo "名字不合法"; exit 1; }
    [ -n "$(host_line "$1")" ] || { echo "先添加主机 $1"; exit 1; }
    [ -n "${2:-}" ] || { echo "密码为空"; exit 1; }
    mkdir -p "$KEY_DIR"; chmod 700 "$KEY_DIR" 2>/dev/null
    printf '%s' "$2" > "$(pass_path "$1")"; chmod 600 "$(pass_path "$1")"
    echo "密码已保存 $1（只存本机 600，不回显；有密钥时优先密钥，密钥失败不自动降级）。"
}
cmd_password_clear() {
    valid_name "${1:-}" || { echo "名字不合法"; exit 1; }
    rm -f "$(pass_path "$1")"; echo "已删 $1 保存的密码。"
}
cmd_history() {
    valid_name "${1:-}" || { echo "名字不合法"; exit 1; }
    if [ -f "$(hist_file "$1")" ]; then nl -ba "$(hist_file "$1")" 2>/dev/null || cat "$(hist_file "$1")"
    else echo "（暂无历史）"; fi
}
# 远程执行：cd 到记住的路径跑命令，末尾标记带回新路径
cmd_run() { # run <名字> <命令...>
    need_enabled
    name="${1:-}"; shift 2>/dev/null || true
    valid_name "$name" || { echo "名字不合法"; exit 1; }
    line="$(host_line "$name")"; [ -n "$line" ] || { echo "没有主机 $name，先添加"; exit 1; }
    host="$(printf '%s' "$line" | cut -f2)"; port="$(printf '%s' "$line" | cut -f3)"; user="$(printf '%s' "$line" | cut -f4)"
    cmd="$*"; [ -n "$cmd" ] || cmd="pwd"
    case "$cmd" in
        exit|quit|logout) echo "[$user@$host 已断开（终端式单条执行，本来就没常驻连接）]"; return 0 ;;
        history) cmd_history "$name"; return 0 ;;
        clear) echo "[$user@$host:$(remote_cwd "$name")\$]"; return 0 ;;
    esac
    if [ ! -f "$(key_path "$name")" ] && [ ! -f "$(pass_path "$name")" ]; then
        echo "主机 $name 还没密钥也没密码：生成密钥把公钥加到对方，或保存密码。"; exit 1
    fi
    cwd="$(remote_cwd "$name")"
    remote="cd $(sq "$cwd") 2>/dev/null || cd ~; $cmd; __rc=\$?; printf '\\n__RR_PWD__%s\\n' \"\$PWD\"; exit \$__rc"
    kind="$(client_kind)"
    out=""
    if [ "$kind" = "dbclient" ]; then
        if [ -f "$(key_path "$name")" ]; then
            out="$(run_timeout 30 "$DBCLIENT" -y -y -p "$port" -i "$(key_path "$name")" "$user@$host" "$remote" </dev/null 2>&1; echo "__RR_RC__$?")"
        else
            # dbclient 官方支持 DROPBEAR_PASSWORD 环境变量喂密码，不进命令行参数
            out="$(DROPBEAR_PASSWORD="$(cat "$(pass_path "$name")")" run_timeout 30 "$DBCLIENT" -y -y -p "$port" "$user@$host" "$remote" </dev/null 2>&1; echo "__RR_RC__$?")"
        fi
    elif [ "$kind" = "ssh" ]; then
        if [ -f "$(key_path "$name")" ]; then
            out="$(run_timeout 30 "$SSH_BIN" -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8 -p "$port" -i "$(key_path "$name")" "$user@$host" "$remote" </dev/null 2>&1; echo "__RR_RC__$?")"
        else
            mkdir -p "$STATE_DIR"; ask="$STATE_DIR/$TOOL-askpass.$$"
            printf '#!/bin/sh\ncat %s\n' "$(sq "$(pass_path "$name")")" > "$ask"; chmod 700 "$ask"
            out="$(DISPLAY=:0 SSH_ASKPASS="$ask" SSH_ASKPASS_REQUIRE=force run_timeout 30 "$SSH_BIN" -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8 -o PreferredAuthentications=password,keyboard-interactive -o PubkeyAuthentication=no -p "$port" "$user@$host" "$remote" </dev/null 2>&1; echo "__RR_RC__$?")"
            rm -f "$ask"
        fi
    else echo "本机没有 dbclient/ssh，连不了。"; exit 1; fi
    rc="$(printf '%s' "$out" | sed -n 's/^__RR_RC__//p' | tail -n 1)"; case "$rc" in ''|*[!0-9]*) rc=1;; esac
    newpwd="$(printf '%s' "$out" | sed -n 's/^__RR_PWD__//p' | tail -n 1)"
    out="$(printf '%s' "$out" | sed '/^__RR_RC__/d; /^__RR_PWD__/d' | head -c 16000)"
    if [ -n "$newpwd" ]; then mkdir -p "$STATE_DIR"; printf '%s' "$newpwd" > "$(cwd_file "$name")"; cwd="$newpwd"
    elif [ "$rc" = "0" ]; then rc=1; out="$out
（没连通：检查密码对不对，或公钥是否已加到对方 authorized_keys、主机端口对不对）"; fi
    audit "$name" "$rc" "$cmd"
    mkdir -p "$STATE_DIR"; printf '%s\n' "$cmd" >> "$(hist_file "$name")"
    tail -n 100 "$(hist_file "$name")" > "$(hist_file "$name").tmp" && mv "$(hist_file "$name").tmp" "$(hist_file "$name")"
    chmod 600 "$(hist_file "$name")" 2>/dev/null
    echo "$user@$host:$cwd\$ $cmd"
    [ -n "$out" ] && printf '%s\n' "$out"
    echo "[$name 路径=$cwd 退出码=$rc]"
    [ "$rc" = "0" ]
}
run_timeout() { secs="$1"; shift
    if ! command -v timeout >/dev/null 2>&1; then "$@"; return; fi
    if timeout -t 1 true 2>/dev/null; then timeout -t "$secs" "$@"; else timeout "$secs" "$@"; fi
}
case "${1:-status}" in
    status) cmd_status ;;
    enable) kv_set "$CONF" enabled 1; echo "$TOOL 已启用（能连已存主机，命令有审计）。" ;;
    disable) kv_set "$CONF" enabled 0; echo "$TOOL 已关闭。" ;;
    list) cmd_list ;;
    add) shift; cmd_add "$@" ;;
    remove) shift; cmd_remove "$@" ;;
    keygen) shift; cmd_keygen "$@" ;;
    pubkey) shift; cmd_pubkey "$@" ;;
    key-import) shift; cmd_key_import "$@" ;;
    test) shift; cmd_run "${1:-}" "echo 连通; pwd; uname -a" ;;
    connect) shift; cmd_run "${1:-}" "echo 已连接; whoami; hostname; pwd" ;;
    password-set) shift; cmd_password_set "$@" ;;
    password-clear) shift; cmd_password_clear "$@" ;;
    history) shift; cmd_history "$@" ;;
    run) shift; cmd_run "$@" ;;
    logs) tail -n 50 "$STATE_DIR/$TOOL-audit.log" 2>/dev/null || echo "（暂无审计）" ;;
    tick) is_enabled || echo "$TOOL 默认关，tick 不执行。" ;;
    *) echo "用法: $0 status|enable|disable|list|add 名字 主机 端口 用户|remove 名字|keygen 名字|pubkey 名字|key-import 名字 私钥|password-set 名字 密码|password-clear 名字|connect 名字|test 名字|run 名字 命令|history 名字|logs"; exit 1 ;;
esac
