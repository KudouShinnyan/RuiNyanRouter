#!/bin/sh
# RuiNyanRouter opkg：OpenWrt 包管理器卡。包全装独立目录
# config/extras/opkg/root，不碰系统根目录；默认关（启用须确认）。
# 兼容性自动判：按依赖判，kmod-*/kernel 依赖=内核模块本机用不了，
# luci-* 带 LuCI 界面（本机没 LuCI 只能装文件）、其余可装。
set -u
TOOL="opkg"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
DATA_DIR="${OPKG_DIR:-$CONFIG_DIR/extras/opkg}"
ROOT="$DATA_DIR/root"
kv_get() { if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"; [ -n "$v" ] && { printf '%s\n' "$v"; return; }; fi; printf '%s\n' "$3"; }
kv_set() { mkdir -p "$(dirname "$1")"; tmp="$1.tmp.$$"; if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi; printf '%s=%s\n' "$2" "$3" >> "$tmp"; chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"; }
cfg_get() { kv_get "$CONF" "$1" "$2"; }
is_enabled() { [ "$(cfg_get enabled 0)" = "1" ]; }
find_bin() {
    if [ -n "${OPKG_BIN:-}" ] && [ -x "${OPKG_BIN}" ]; then printf '%s\n' "$OPKG_BIN"; return 0; fi
    d="$(kv_get "$CONFIG_DIR/extras.conf" dir_opkg '')"
    for cand in ${d:+\"$d/opkg\"} "${EXTRAS_DIR:-/data/extras}/opkg/opkg" "/tmp/extras/opkg/opkg"; do
        [ -x "$cand" ] && { printf '%s\n' "$cand"; return 0; }
    done; return 1
}
# 架构映射：本机 uname -> OpenWrt feed arch + target 源
feed_arch() {
    a="$(cfg_get arch '')"; [ -n "$a" ] && { printf '%s\n' "$a"; return; }
    case "$(uname -m)" in
        aarch64|arm64) echo aarch64_cortex-a53 ;;
        armv7l|armv7) echo arm_cortex-a7_neon-vfpv4 ;;
        x86_64) echo x86_64 ;;
        i686|i386) echo i386_pentium4 ;;
        mipsel|mips) echo mipsel_24kc ;;
        *) uname -m ;;
    esac
}
target_path() {
    t="$(cfg_get target '')"; [ -n "$t" ] && { printf '%s\n' "$t"; return; }
    case "$(uname -m)" in
        aarch64|arm64) echo mediatek/filogic ;;
        x86_64) echo x86/64 ;;
        *) echo "" ;;
    esac
}
ensure_conf() {
    mkdir -p "$ROOT/etc" "$ROOT/usr/lib/opkg/lists" "$ROOT/tmp" "$DATA_DIR"
    rel="$(cfg_get release 24.10.2)"; arch="$(feed_arch)"; tgt="$(target_path)"
    base="https://downloads.openwrt.org/releases/$rel"
    {
        echo "dest root $ROOT"; echo "dest ram $ROOT/tmp"
        echo "lists_dir ext $ROOT/usr/lib/opkg/lists"
        echo "option overlay_root $ROOT"; echo "option check_signature 0"
        echo "arch all 1"; echo "arch noarch 1"; echo "arch $arch 10"
        [ -n "$tgt" ] && echo "src/gz openwrt_core $base/targets/$tgt/packages"
        for f in base packages luci routing telephony; do
            echo "src/gz openwrt_$f $base/packages/$arch/$f"
        done
    } > "$DATA_DIR/opkg.conf"
    # 预置 libc 已装：依赖判定靠它，musl 用系统自带的，不往独立目录装
    if [ ! -f "$ROOT/usr/lib/opkg/status" ]; then
        printf 'Package: libc\nVersion: 1.2.5-r4\nStatus: install ok installed\nArchitecture: %s\nInstalled-Time: 1700000000\n\n' "$arch" > "$ROOT/usr/lib/opkg/status"
        mkdir -p "$ROOT/usr/lib/opkg/info"; : > "$ROOT/usr/lib/opkg/info/libc.list"
    fi
}
run_opkg() {
    bin="$(find_bin)" || { echo "opkg 二进制还没装：去「软件包」里装 opkg，装好再用这张卡。" >&2; return 1; }
    ensure_conf
    # busybox wget 不支持 https：shim 转 curl；OPKG_CONF_DIR 指空目录，
    # 不读系统 /etc/opkg/*.conf（小米旧源会串进来）
    mkdir -p "$DATA_DIR/shim" "$DATA_DIR/confdir"
    if [ ! -x "$DATA_DIR/shim/wget" ]; then
        cat > "$DATA_DIR/shim/wget" <<'SHIM'
#!/bin/sh
out=""; url=""
while [ $# -gt 0 ]; do case "$1" in
  -O) out="$2"; shift 2 ;; --timeout) shift 2 ;; -Y) shift 2 ;;
  -q|--no-check-certificate) shift ;; *) url="$1"; shift ;;
esac; done
if command -v curl >/dev/null 2>&1; then exec curl -fsSL -o "$out" "$url"; fi
exec /bin/wget -q -O "$out" "$url"
SHIM
        chmod +x "$DATA_DIR/shim/wget"
    fi
    PATH="$DATA_DIR/shim:$PATH" OPKG_CONF_DIR="$DATA_DIR/confdir" LD_LIBRARY_PATH="$ROOT/usr/lib:$ROOT/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" "$bin" -f "$DATA_DIR/opkg.conf" "$@"
}
# 兼容性自动判：看包本身与依赖（不逐个核查，按规则判）
compat() {
    pkg="$1"; info="$(run_opkg info "$pkg" 2>/dev/null)"
    [ -n "$info" ] || { echo "compat=unknown 没找到这个包，先更新源再看"; return 1; }
    deps="$(printf '%s\n' "$info" | sed -n 's/^Depends: //p' | head -1)"
    case " $pkg $deps " in
        *" kmod-"*|*" kernel "*|*" kernel,"*) echo "compat=no 内核模块依赖本机内核，装了也用不了"; return 0 ;;
    esac
    case "$pkg" in
        luci-*) echo "compat=partial 带 LuCI 界面的包，本机没 LuCI，文件能装界面用不了，底层程序看它依赖的包"; return 0 ;;
    esac
    echo "compat=yes 可装到独立目录，运行走系统 musl + 独立目录库"
}
case "${1:-status}" in
    status)
        echo "tool=$TOOL"; echo "enabled=$(cfg_get enabled 0)"
        echo "arch=$(feed_arch)"; echo "release=$(cfg_get release 24.10.2)"; echo "root=$ROOT"
        if bin="$(find_bin)"; then echo "bin=installed $bin"; ensure_conf
            echo "installed_count=$(run_opkg list-installed 2>/dev/null | wc -l)"
            run_opkg list-installed 2>/dev/null | head -30
        else echo "bin=missing 去软件包装 opkg"; fi ;;
    enable) kv_set "$CONF" enabled 1; echo "enabled=1" ;;
    disable) kv_set "$CONF" enabled 0; echo "enabled=0" ;;
    update) is_enabled || { echo "opkg 卡没启用，先启用（默认关）。" >&2; exit 1; }; run_opkg update ;;
    search|find) run_opkg find "${2:?用法: search <关键词>}" | head -50 ;;
    list) run_opkg list | head -100 ;;
    list-installed) run_opkg list-installed ;;
    info) run_opkg info "${2:?用法: info <包名>}" ;;
    compat) compat "${2:?用法: compat <包名>}" ;;
    install)
        is_enabled || { echo "opkg 卡没启用，先启用（默认关）。" >&2; exit 1; }
        pkg="${2:?用法: install <包名>}"
        c="$(compat "$pkg")"; echo "$c"
        case "$c" in compat=no*) echo "已拦下：这个包本机用不了。" >&2; exit 1 ;; esac
        run_opkg install "$pkg" ;;
    remove) is_enabled || { echo "opkg 卡没启用。" >&2; exit 1; }; run_opkg remove "${2:?用法: remove <包名>}" ;;
    upgrade) is_enabled || { echo "opkg 卡没启用。" >&2; exit 1; }; run_opkg upgrade "${2:-}" ;;
    set-release) kv_set "$CONF" release "${2:?用法: set-release <版本如24.10.2>}"; echo "release=$2" ;;
    set-arch) kv_set "$CONF" arch "${2:?用法: set-arch <feed架构>}"; echo "arch=$2" ;;
    set-target) kv_set "$CONF" target "${2:?用法: set-target <target路径>}"; echo "target=$2" ;;
    use-status) # 已装包通用使用状态：有 init 脚本看进程
        p="${2:?用法: use-status <包名>}"; run_opkg status "$p" | head -8
        ls "$ROOT/etc/init.d/" 2>/dev/null | head -20 ;;
    use-start|use-stop)
        p="${2:?用法: use-start <包名>}"; act="${1#use-}"
        if [ -x "$ROOT/etc/init.d/$p" ]; then
            LD_LIBRARY_PATH="$ROOT/usr/lib:$ROOT/lib" IPKG_INSTROOT="$ROOT" "$ROOT/etc/init.d/$p" "$act" 2>&1 | head -20
        else echo "$p 没有 init 脚本，命令行程序直接跑 $ROOT/usr/bin/$p（库在 $ROOT/usr/lib）"; fi ;;
    *) echo "用法: opkg.sh status|enable|disable|update|search <词>|list|list-installed|info <包>|compat <包>|install <包>|remove <包>|upgrade [包]|set-release|set-arch|set-target|use-status|use-start|use-stop" >&2; exit 2 ;;
esac
