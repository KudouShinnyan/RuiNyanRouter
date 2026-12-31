#!/bin/sh
# RuiNyanRouter 终端快捷命令：busybox ash 没有 .bash_alias，
# 登录 shell 读 /etc/profile（并循环 /etc/profile.d/*.sh），
# 交互非登录 shell 读 $ENV 文件。本工具默认关，enable 后：
#   1. 在安装目录 bin/ 生成短命令包装（opkg、ruinyan-router、rr、
#      rr-<工具名> 等，指向各工具包装脚本，不裸跑二进制）；
#   2. 写 /etc/profile.d/ruinyan-router.sh 注入 PATH 与 ENV，
#      SSH 登录与交互 shell 都生效；alias 文件在 config 里可自加；
#   3. /etc 重启不持久的机型走 UCI firewall include 开机恢复
#      （与网页界面/SSH 自动恢复同机制）。
# disable 摘 profile.d、UCI 登记与 bin 包装，保留 config 与自加 alias。
set -u
TOOL="shell-shortcuts"
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="${RUINYAN_INSTALL_DIR:-$(cd "$SELF_DIR/../.." && pwd)}"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-$ROOT/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
DATA_DIR="$CONFIG_DIR/$TOOL"
BIN_DIR="${RUINYAN_BIN_DIR:-$ROOT/bin}"
PROFILE_D="${RUINYAN_PROFILE_D:-/etc/profile.d}"
PROFILE_FILE="$PROFILE_D/ruinyan-router.sh"
UCI_BIN="${UCI_BIN:-uci}"
MARK="# RuiNyanRouter shell-shortcuts"
OPKG_ROOT="${OPKG_ROOT:-$CONFIG_DIR/extras/opkg/root}"

kv_get() { if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"; [ -n "$v" ] && { printf '%s\n' "$v"; return; }; fi; printf '%s\n' "$3"; }
kv_set() { mkdir -p "$(dirname "$1")"; tmp="$1.tmp.$$"; if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi; printf '%s=%s\n' "$2" "$3" >> "$tmp"; chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"; }
cfg_get() { kv_get "$CONF" "$1" "$2"; }
is_enabled() { [ "$(cfg_get enabled 0)" = "1" ]; }

# 短命令表：名字 目标脚本（相对安装目录）。rr-<工具名> 另行全量生成，
# 不与系统命令撞名；裸名字只给 curated 几个常用且系统没有的。
shortcuts() {
    cat <<EOF
ruinyan-router ruinyan-router.sh
rr ruinyan-router.sh
opkg tools/opkg/opkg.sh
extras tools/extras/extras.sh
clash tools/clash-card/clash-card.sh
web-ui tools/web-ui/web-ui.sh
tailscale-card tools/tailscale-card/tailscale-card.sh
ssh-client tools/ssh-client/ssh-client.sh
firmware-plus tools/firmware-plus/firmware-plus.sh
shell-shortcuts tools/shell-shortcuts/shell-shortcuts.sh
EOF
    # tailscale-start：有 /data/tailscale-start.sh 才带入口，没有不强加
    [ -f "${TAILSCALE_START:-/data/tailscale-start.sh}" ] && echo "tailscale-start ${TAILSCALE_START:-/data/tailscale-start.sh}"
    for d in "$ROOT"/tools/*/; do
        name="$(basename "$d")"
        [ -f "$d$name.sh" ] && echo "rr-$name tools/$name/$name.sh"
    done
}

gen_bin() {
    mkdir -p "$BIN_DIR" || return 1
    shortcuts | while read -r name target; do
        case "$target" in /*) [ -f "$target" ] || continue ;; *) [ -f "$ROOT/$target" ] || continue; target="$ROOT/$target" ;; esac
        {
            echo '#!/bin/sh'
            echo "$MARK"
            echo "exec sh \"$target\" \"\$@\""
        } > "$BIN_DIR/$name.tmp.$$" && chmod 755 "$BIN_DIR/$name.tmp.$$" \
            && mv "$BIN_DIR/$name.tmp.$$" "$BIN_DIR/$name"
    done
    # opkg 独立目录装的包：bin 里生成 shim（带 LD_LIBRARY_PATH 指独立目录库），
    # 终端直接敲包名。撞 curated/系统命令名的跳过，不遮系统命令。
    for d in "$OPKG_ROOT/usr/bin" "$OPKG_ROOT/usr/sbin" "$OPKG_ROOT/bin" "$OPKG_ROOT/sbin"; do
        [ -d "$d" ] || continue
        for f in "$d"/*; do
            [ -x "$f" ] && [ -f "$f" ] || continue
            name="$(basename "$f")"
            case "$name" in *[!A-Za-z0-9._-]*) continue ;; esac
            [ -e "$BIN_DIR/$name" ] && continue
            for sysd in /bin /sbin /usr/bin /usr/sbin; do [ -e "$sysd/$name" ] && continue 2; done
            {
                echo '#!/bin/sh'
                echo "$MARK opkg-shim"
                echo "LD_LIBRARY_PATH=\"$OPKG_ROOT/usr/lib:$OPKG_ROOT/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}\" exec \"$f\" \"\$@\""
            } > "$BIN_DIR/$name.tmp.$$" && chmod 755 "$BIN_DIR/$name.tmp.$$" \
                && mv "$BIN_DIR/$name.tmp.$$" "$BIN_DIR/$name"
        done
    done
}

# alias 文件：生成默认 alias + 载入用户自加 aliases.local.sh（不覆盖）。
gen_aliases() {
    mkdir -p "$DATA_DIR" || return 1
    {
        echo "$MARK aliases（ash 交互 shell 经 ENV 载入；自加 alias 写 aliases.local.sh）"
        echo "alias rr='$BIN_DIR/ruinyan-router'"
        echo "alias opkg='$BIN_DIR/opkg'"
        echo "alias rr-tools='$BIN_DIR/ruinyan-router tools'"
        echo "[ -f \"$DATA_DIR/aliases.local.sh\" ] && . \"$DATA_DIR/aliases.local.sh\""
    } > "$DATA_DIR/aliases.sh.tmp.$$" && mv "$DATA_DIR/aliases.sh.tmp.$$" "$DATA_DIR/aliases.sh"
    [ -f "$DATA_DIR/aliases.local.sh" ] || {
        echo "# 自加 alias 写这里，enable/disable/恢复出厂前都不会被覆盖（恢复出厂会清 config）" \
            > "$DATA_DIR/aliases.local.sh"
    }
}

# profile 片段：持久副本在 config，enable/boot 时装到 /etc/profile.d。
gen_profile() {
    mkdir -p "$DATA_DIR" || return 1
    {
        echo "$MARK"
        echo "case \":\$PATH:\" in *\":$BIN_DIR:\"*) ;; *) export PATH=\"$BIN_DIR:$OPKG_ROOT/usr/bin:$OPKG_ROOT/usr/sbin:$OPKG_ROOT/bin:$OPKG_ROOT/sbin:\$PATH\" ;; esac"
        echo "export ENV=\"$DATA_DIR/aliases.sh\""
        echo "[ -f \"$DATA_DIR/aliases.sh\" ] && . \"$DATA_DIR/aliases.sh\""
    } > "$DATA_DIR/profile.sh.tmp.$$" && mv "$DATA_DIR/profile.sh.tmp.$$" "$DATA_DIR/profile.sh"
}

install_profile() {
    gen_profile || return 1
    mkdir -p "$PROFILE_D" 2>/dev/null || { echo "建不了 $PROFILE_D，SSH 登录注入没装上（网页终端仍走 bin PATH）。" >&2; return 1; }
    cp "$DATA_DIR/profile.sh" "$PROFILE_FILE" 2>/dev/null \
        || { echo "写 $PROFILE_FILE 失败，SSH 登录注入没装上。" >&2; return 1; }
    chmod 644 "$PROFILE_FILE" 2>/dev/null
}

register_boot() {
    mkdir -p "$CONFIG_DIR" || return 1
    wrapper="$CONFIG_DIR/boot-shell-shortcuts.sh"
    printf '#!/bin/sh\n%s\nexec sh %s boot\n' "$MARK" "$SELF_DIR/shell-shortcuts.sh" \
        > "$wrapper.tmp.$$" && chmod 700 "$wrapper.tmp.$$" && mv "$wrapper.tmp.$$" "$wrapper" || return 1
    if command -v "$UCI_BIN" >/dev/null 2>&1; then
        "$UCI_BIN" set firewall.ruinyan_shell_shortcuts=include >/dev/null 2>&1 \
            && "$UCI_BIN" set firewall.ruinyan_shell_shortcuts.path="$wrapper" >/dev/null 2>&1 \
            && "$UCI_BIN" set firewall.ruinyan_shell_shortcuts.enabled=1 >/dev/null 2>&1 \
            && "$UCI_BIN" commit firewall >/dev/null 2>&1 \
            && echo "开机恢复已登记（UCI include firewall.ruinyan_shell_shortcuts）。" \
            || echo "开机恢复登记失败（uci 写不进），重启后需手动 enable。" >&2
    else
        echo "本机没有 uci：开机恢复没登记，重启后手动 shell-shortcuts.sh enable。" >&2
    fi
}

unregister_boot() {
    if command -v "$UCI_BIN" >/dev/null 2>&1; then
        "$UCI_BIN" -q delete firewall.ruinyan_shell_shortcuts >/dev/null 2>&1 \
            && "$UCI_BIN" commit firewall >/dev/null 2>&1
    fi
    rm -f "$CONFIG_DIR/boot-shell-shortcuts.sh"
}

remove_bin() {
    [ -d "$BIN_DIR" ] || return 0
    for f in "$BIN_DIR"/*; do
        [ -f "$f" ] || continue
        grep -qF "$MARK" "$f" 2>/dev/null && rm -f "$f"
    done
    rmdir "$BIN_DIR" 2>/dev/null || true
}

do_enable() {
    kv_set "$CONF" enabled 1
    gen_bin || { echo "bin 短命令生成失败。" >&2; return 1; }
    gen_aliases
    install_profile
    register_boot
    echo "enabled=1"
    echo "短命令在 $BIN_DIR：opkg / ruinyan-router / rr / rr-<工具名> 等（list 看全表）。"
    echo "新开 SSH 登录即生效；已开着的会话跑一次：. $PROFILE_FILE"
    echo "网页终端直接可用（PATH 已带 bin）。"
}

do_disable() {
    kv_set "$CONF" enabled 0
    rm -f "$PROFILE_FILE"
    unregister_boot
    remove_bin
    echo "enabled=0"
    echo "profile 注入、开机恢复与 bin 短命令已摘；config 与自加 alias 保留。"
    echo "已开着的 SSH 会话 PATH 里还留着 bin 目录，关掉重开即干净。"
}

case "${1:-status}" in
    status)
        echo "tool=$TOOL"; echo "enabled=$(cfg_get enabled 0)"
        echo "bin_dir=$BIN_DIR"
        if [ -x "$BIN_DIR/opkg" ]; then echo "bin=installed $(ls "$BIN_DIR" 2>/dev/null | wc -l) 个短命令"; else echo "bin=missing"; fi
        if [ -f "$PROFILE_FILE" ]; then echo "profile=installed $PROFILE_FILE"; else echo "profile=missing"; fi
        echo "aliases=$DATA_DIR/aliases.sh（自加: aliases.local.sh）"
        if [ -f "$PROFILE_FILE" ] && grep -qF "$BIN_DIR" "$PROFILE_FILE"; then echo "path_inject=on（$BIN_DIR + opkg 独立目录 bin/sbin）"; else echo "path_inject=off"; fi
        echo "opkg_root=$OPKG_ROOT"
        echo "opkg_shims=$(grep -l 'opkg-shim' "$BIN_DIR"/* 2>/dev/null | wc -l)"
        echo "custom_aliases=$(grep -c 'rr-managed' "$DATA_DIR/aliases.local.sh" 2>/dev/null || echo 0)"
        ;;
    list)
        echo "== 短命令 =="
        shortcuts | while read -r name target; do
            case "$target" in /*) [ -f "$target" ] && echo "$name -> $target" ;; *) [ -f "$ROOT/$target" ] && echo "$name -> $target" ;; esac
        done
        ;;
    alias-list)
        echo "默认 alias: rr, opkg, rr-tools"
        grep 'rr-managed' "$DATA_DIR/aliases.local.sh" 2>/dev/null | sed 's/ # rr-managed$//'
        ;;
    alias-add)
        name="${2:-}"; shift 2 2>/dev/null; cmd="$*"
        case "$name" in ''|*[!A-Za-z0-9_-]*|[0-9-]*)
            echo "alias 名不合法（字母/数字/下划线/连字符，字母或下划线开头）。" >&2; exit 2 ;; esac
        case "$cmd" in ''|*\;*|*'&'*|*'|'*|*'`'*|*'$('*|*'>'*|*'<'*|*"'"*|*'"'*|*'\\'*)
            echo "alias 命令不合法（不许 ; & | 反引号 \$() 重定向 引号 反斜杠，防注入）。" >&2; exit 2 ;; esac
        mkdir -p "$DATA_DIR"; gen_aliases
        tmp="$DATA_DIR/aliases.local.sh.tmp.$$"
        grep -v "^alias $name=.*# rr-managed" "$DATA_DIR/aliases.local.sh" > "$tmp" 2>/dev/null || true
        printf "alias %s='%s' # rr-managed\n" "$name" "$cmd" >> "$tmp"
        mv "$tmp" "$DATA_DIR/aliases.local.sh"
        echo "alias $name='$cmd' 已存（新会话生效，已开会话跑 . $DATA_DIR/aliases.sh）"
        ;;
    alias-remove)
        name="${2:-}"
        case "$name" in ''|*[!A-Za-z0-9_-]*) echo "alias 名不合法。" >&2; exit 2 ;; esac
        tmp="$DATA_DIR/aliases.local.sh.tmp.$$"
        grep -v "^alias $name=.*# rr-managed" "$DATA_DIR/aliases.local.sh" > "$tmp" 2>/dev/null || true
        mv "$tmp" "$DATA_DIR/aliases.local.sh" 2>/dev/null
        echo "alias $name 已删（新会话生效）"
        ;;
    regen)
        is_enabled || { echo "快捷命令未启用，不生成。" >&2; exit 1; }
        gen_bin; gen_aliases; install_profile; echo "已重新生成 bin 短命令与 opkg shim。"
        ;;
    enable) do_enable ;;
    disable) do_disable ;;
    boot)
        # 开机钩子：启用着才恢复 bin 与 profile.d（/etc 重启不持久）
        is_enabled || exit 0
        gen_bin; gen_aliases; install_profile
        ;;
    *)
        echo "用法: shell-shortcuts.sh status|list|enable|disable|regen|alias-list|alias-add <名> <命令>|alias-remove <名>" >&2; exit 2 ;;
esac
