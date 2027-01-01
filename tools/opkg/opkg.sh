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
INSTALL_DIR="$(cd "$CONFIG_DIR/.." 2>/dev/null && pwd || echo /data/ruinyan-router)"
# 多根：data(/data) + extra-<分区>(已挂扩展分区) + ram(/tmp)。每包选根，
# 依赖跨根复用只认各根 usr/lib/opkg/status 账本，不看文件在不在。
roots_list() { # name<TAB>path；顺序走全站优先级：data>外接>挂载扩展>ram
    printf 'data\t%s\n' "$ROOT"
    lib="$(dirname "$0")/../lib/storage-priority.sh"
    [ -n "${OPKG_MOUNTS_FILE:-}" ] && MOUNTS_FILE="$OPKG_MOUNTS_FILE"
    if [ -f "$lib" ]; then
        . "$lib"
        RUINYAN_INSTALL_DIR="$INSTALL_DIR" sp_external_mounts | while IFS="$(printf '\t')" read -r ekind dev mp; do
            [ -d "$mp" ] || continue
            rn="external-$(basename "$mp" | tr -cd 'A-Za-z0-9_-')"
            printf '%s\t%s\n' "$rn" "$mp/ruinyan-router/opkg-root"
        done
        RUINYAN_INSTALL_DIR="$INSTALL_DIR" sp_extra_mounts | while IFS="$(printf '\t')" read -r name mp; do
            printf 'extra-%s\t%s\n' "$name" "$mp/ruinyan-router/opkg-root"
        done
    else
        for d in "$INSTALL_DIR"/extra/*/; do
            [ -d "$d" ] || continue
            mp="${d%/}"
            grep -q " $mp " "${OPKG_MOUNTS_FILE:-/proc/mounts}" 2>/dev/null || continue
            printf 'extra-%s\t%s\n' "$(basename "$mp")" "$mp/ruinyan-router/opkg-root"
        done
    fi
    printf 'ram\t%s\n' "${OPKG_RAM_ROOT:-/tmp/ruinyan-opkg-root}"
}
root_path() { roots_list | awk -F '\t' -v n="$1" '$1==n{print $2;exit}'; }
pkg_root_name() { # 包在哪个根的账本里
    roots_list | while IFS="$(printf '\t')" read -r rn rp; do
        [ -f "$rp/usr/lib/opkg/status" ] && grep -qx "Package: $1" "$rp/usr/lib/opkg/status" && { printf '%s\n' "$rn"; break; }
    done
}
set_root_for_pkg() { rn="$(pkg_root_name "$1")"; [ -n "$rn" ] && ROOT="$(root_path "$rn")"; }
set_root_named() { # set_root_named <根名>：根存在才切 ROOT
    [ -n "${1:-}" ] || return 0
    rp="$(root_path "$1")"; [ -n "$rp" ] && ROOT="$rp"
}
all_status() { roots_list | while IFS="$(printf '\t')" read -r rn rp; do [ -f "$rp/usr/lib/opkg/status" ] && cat "$rp/usr/lib/opkg/status"; echo; done; }
all_status_marked() { roots_list | while IFS="$(printf '\t')" read -r rn rp; do
    [ -f "$rp/usr/lib/opkg/status" ] || continue
    printf 'Root: %s\n' "$rn"; cat "$rp/usr/lib/opkg/status"; echo
done; }
roots_detail() { # TSV: 根名 路径 可用KB 总KB（路径不存在取最近已存在父目录量空间）
    roots_list | while IFS="$(printf '\t')" read -r rn rp; do
        q="$rp"; while [ ! -d "$q" ] && [ "$q" != "/" ]; do q="$(dirname "$q")"; done
        set -- $(df -k "$q" 2>/dev/null | awk 'NR==2{print $4, $2}')
        printf '%s\t%s\t%s\t%s\n' "$rn" "$rp" "${1:-0}" "${2:-0}"
    done
}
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
# 镜像源：默认官方，国内镜像路径与官方一致（releases/<版本>/packages/<架构>/...），
# 2026-12-31 逐个 HEAD 查证 24.10.2 包索引可达（北外 302 跳清华，curl -L 跟随）。
mirror_base() {
    case "$(cfg_get mirror official)" in
        tuna) echo "https://mirrors.tuna.tsinghua.edu.cn/openwrt" ;;
        bfsu) echo "https://mirrors.bfsu.edu.cn/openwrt" ;;
        ustc) echo "https://mirrors.ustc.edu.cn/openwrt" ;;
        aliyun) echo "https://mirrors.aliyun.com/openwrt" ;;
        nju) echo "https://mirror.nju.edu.cn/openwrt" ;;
        sjtu) echo "https://mirror.sjtu.edu.cn/openwrt" ;;
        *) echo "https://downloads.openwrt.org" ;;
    esac
}
mirror_valid() { case "$1" in official|tuna|bfsu|ustc|aliyun|nju|sjtu) return 0 ;; *) return 1 ;; esac; }
ensure_conf() {
    mkdir -p "$ROOT/etc" "$ROOT/usr/lib/opkg/lists" "$ROOT/tmp" "$DATA_DIR"
    roots_list | while IFS="$(printf '\t')" read -r rn rp; do mkdir -p "$rp/etc" "$rp/usr/lib/opkg/info" 2>/dev/null; done
    rel="$(cfg_get release 24.10.2)"; arch="$(feed_arch)"; tgt="$(target_path)"
    base="$(mirror_base)/releases/$rel"
    {
        roots_list | while IFS="$(printf '\t')" read -r rn rp; do echo "dest $rn $rp"; done
        echo "dest root $ROOT"
        echo "lists_dir ext $ROOT/usr/lib/opkg/lists"
        echo "option overlay_root $ROOT"; echo "option check_signature 0"
        echo "arch all 1"; echo "arch noarch 1"; echo "arch $arch 10"
        [ -n "$tgt" ] && echo "src/gz openwrt_core $base/targets/$tgt/packages"
        for f in base packages luci routing telephony; do
            echo "src/gz openwrt_$f $base/packages/$arch/$f"
        done
    } > "$DATA_DIR/opkg.conf"
    # 预置 libc 种子：只作依赖判定，musl 用系统自带，不往独立目录装；
    # 版本不写死固件假版本，已装列表不显示它（见 list-installed-detail）
    if [ ! -f "$ROOT/usr/lib/opkg/status" ]; then
        printf 'Package: libc\nVersion: 1.2.5\nStatus: install ok installed\nArchitecture: %s\nInstalled-Time: 1700000000\nDescription: system musl seed for dependency checks only\n\n' "$arch" > "$ROOT/usr/lib/opkg/status"
        mkdir -p "$ROOT/usr/lib/opkg/info"; : > "$ROOT/usr/lib/opkg/info/libc.list"
    fi
}
regen_shortcuts() {
    # 装/卸包后刷新终端 shim（快捷命令启用着才做，失败不影响装包结果）
    sc="$(dirname "$0")/../shell-shortcuts/shell-shortcuts.sh"
    [ -f "$sc" ] && sh "$sc" regen >/dev/null 2>&1 || true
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
# --- opkg 包开机服务适配 ---
# 解析独立目录 etc/init.d：rc.common/procd/uci 用垫片跑，普通
# start/stop 脚本路径重写到独立目录。enable 登记 + UCI include
# 开机按 START 顺序拉起；disable/卸载停。兼容不了明说不硬跑。
SVC_REG="$DATA_DIR/services.enabled"
SVC_RUN="$DATA_DIR/run"
svc_valid() { case "$1" in ''|*[!A-Za-z0-9_.-]*|.*) return 1;; esac; [ "${#1}" -le 64 ]; }
svc_file() {
    if [ -f "$ROOT/etc/init.d/$1" ]; then printf '%s/etc/init.d/%s\n' "$ROOT" "$1"; return; fi
    roots_list | while IFS="$(printf '\t')" read -r rn rp; do
        [ -f "$rp/etc/init.d/$1" ] && { printf '%s/etc/init.d/%s\n' "$rp" "$1"; break; }
    done
    printf '%s/etc/init.d/%s\n' "$ROOT" "$1"
}
svc_start_order() { v="$(sed -n 's/^START=//p' "$(svc_file "$1")" 2>/dev/null | tail -1 | tr -dc '0-9')"; echo "${v:-99}"; }
svc_stop_order() { v="$(sed -n 's/^STOP=//p' "$(svc_file "$1")" 2>/dev/null | tail -1 | tr -dc '0-9')"; echo "${v:-10}"; }
svc_enabled() { [ -f "$SVC_REG" ] && grep -qx "$1" "$SVC_REG"; }
svc_compat() { # 输出 yes|partial|no + 原因
    f="$(svc_file "$1")"; [ -f "$f" ] || { echo "no 没有 init 脚本，不是服务包"; return; }
    case "$1" in kmod-*) echo "no 内核模块服务本机用不了"; return;; esac
    if grep -Eq 'ubus|netifd|procd_add_jail|/lib/modules|insmod|modprobe|systemctl' "$f"; then
        echo "no 依赖 ubus/netifd/内核模块/systemd，本机没有，适配不了"; return
    fi
    if grep -q 'USE_PROCD=1\|start_service\|procd_open_instance' "$f"; then
        echo "yes procd 服务，垫片拉起（无 procd 守护/自动重启）"; return
    fi
    if grep -Eq '^start\(\)|^stop\(\)|rc\.common' "$f"; then
        echo "yes rc.common/普通 init 脚本，路径重写到独立目录"; return
    fi
    echo "partial init 脚本形态不常见，启停按 start/stop 参数试，失败看日志"
}
svc_pid() { cat "$SVC_RUN/$1.pid" 2>/dev/null; }
svc_running() { p="$(svc_pid "$1")"; [ -n "$p" ] && kill -0 "$p" 2>/dev/null; }
svc_env_path() { echo "$ROOT/usr/bin:$ROOT/usr/sbin:$ROOT/bin:$ROOT/sbin:$PATH"; }
# 生成运行脚本：垫片函数 + 路径重写后的 init 脚本 + 动作分发
svc_gen_runner() {
    name="$1"; f="$(svc_file "$name")"; mkdir -p "$SVC_RUN" "$ROOT/etc/config"
    out="$SVC_RUN/$name.runner.sh"
    {
        echo '#!/bin/sh'
        echo "# RuiNyanRouter opkg service runner: $name"
        echo "ROOT='$ROOT'; DATA_DIR='$DATA_DIR'; SVC_RUN='$SVC_RUN'; NAME='$name'"
        cat <<'SHIM'
export IPKG_INSTROOT="$ROOT" LD_LIBRARY_PATH="$ROOT/usr/lib:$ROOT/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export PATH="$ROOT/usr/bin:$ROOT/usr/sbin:$ROOT/bin:$ROOT/sbin:$PATH"
PROCD_CMD=""; CONFIG_NAME=""
logger() { echo "[opkg:$NAME] $*"; }
config_load() { CONFIG_NAME="$1"; }
# UCI 配置文件解析：config/option/list，够 config_get 用
config_get() { # config_get <变量> <段> <选项> [默认]
    _f="$ROOT/etc/config/${CONFIG_NAME:-$NAME}"; _sec=""; _val="${4:-}"
    if [ -f "$_f" ]; then
        while read -r _k _a _b _rest; do
            case "$_k" in
                config) _sec="$(printf '%s' "$_b" | tr -d "'\"")"; [ -z "$_sec" ] && _sec="$(printf '%s' "$_a" | tr -d "'\"")" ;;
                option) _o="$(printf '%s' "$_a" | tr -d "'\"")"
                    if [ "$_sec" = "$2" ] && [ "$_o" = "$3" ]; then
                        _val="$(printf '%s %s' "$_b" "$_rest" | tr -d "'\"" | sed 's/ *$//')"
                    fi ;;
            esac
        done < "$_f"
    fi
    eval "$1=\$_val"
}
config_get_bool() { config_get "$1" "$2" "$3" "${4:-0}"; eval "_v=\$$1"; case "$_v" in 1|on|true|yes|enabled) eval "$1=1";; *) eval "$1=0";; esac; }
config_foreach() { # config_foreach <函数> <类型>：逐段调用（段名传参）
    _f="$ROOT/etc/config/${CONFIG_NAME:-$NAME}"; [ -f "$_f" ] || return 0
    while read -r _k _a _b _rest; do
        [ "$_k" = "config" ] || continue
        _t="$(printf '%s' "$_a" | tr -d "'\"")"; _s="$(printf '%s' "$_b" | tr -d "'\"")"
        [ "$_t" = "$2" ] && "$1" "${_s:-$_t}"
    done < "$_f"
}
uci() { # 只读垫片：uci get <包>.<段>.<选项>
    case "$1" in
        get) _p="$2"; CONFIG_NAME="${_p%%.*}"; _r="${_p#*.}"; config_get _v "${_r%%.*}" "${_r#*.}" ""; echo "$_v" ;;
        *) echo "uci $* 本机垫片只读，写操作跳过" >&2; return 0 ;;
    esac
}
procd_open_instance() { PROCD_CMD=""; }
procd_set_param() { [ "$1" = "command" ] && { shift; PROCD_CMD="$*"; }; }
procd_append_param() { [ "$1" = "command" ] && { shift; PROCD_CMD="$PROCD_CMD $*"; }; }
procd_close_instance() {
    [ -n "$PROCD_CMD" ] || return 0
    # 命令首词绝对路径重写到独立目录（存在才换）
    set -- $PROCD_CMD; _c="$1"; shift
    case "$_c" in /usr/bin/*|/usr/sbin/*|/bin/*|/sbin/*)
        [ -x "$ROOT$_c" ] && _c="$ROOT$_c" ;; esac
    mkdir -p "$SVC_RUN"
    nohup "$_c" "$@" >>"$SVC_RUN/$NAME.log" 2>&1 &
    echo $! > "$SVC_RUN/$NAME.pid"
    echo "$NAME 已拉起 pid=$! cmd=$_c $*"
}
procd_add_reload_trigger() { :; }
procd_add_interface_trigger() { :; }
procd_add_data() { :; }
procd_close_data() { :; }
service_start() { _c="$1"; shift; case "$_c" in /usr/bin/*|/usr/sbin/*|/bin/*|/sbin/*) [ -x "$ROOT$_c" ] && _c="$ROOT$_c";; esac
    nohup "$_c" "$@" >>"$SVC_RUN/$NAME.log" 2>&1 & echo $! > "$SVC_RUN/$NAME.pid"; echo "$NAME 已拉起 pid=$!"; }
service_stop() { [ -f "$SVC_RUN/$NAME.pid" ] && kill "$(cat "$SVC_RUN/$NAME.pid")" 2>/dev/null; rm -f "$SVC_RUN/$NAME.pid"; }
SHIM
        # init 脚本本体：去 shebang/rc.common 引用，绝对路径重写
        sed -e '1{/^#!/d;}' \
            -e '/rc\.common/d' \
            -e "s|/usr/bin/|$ROOT/usr/bin/|g" -e "s|/usr/sbin/|$ROOT/usr/sbin/|g" \
            -e "s|/etc/config/|$ROOT/etc/config/|g" -e "s|/etc/init.d/|$ROOT/etc/init.d/|g" \
            -e "s|/var/run/|$SVC_RUN/|g" -e "s|/var/log/|/tmp/ruinyan-router/|g" \
            "$f"
        cat <<'DISP'
case "${1:-start}" in
    start|boot)
        if command -v start_service >/dev/null 2>&1; then start_service
        elif command -v start >/dev/null 2>&1; then start
        elif command -v boot >/dev/null 2>&1; then boot
        else echo "$NAME init 脚本没有 start/start_service，拉不起来" >&2; exit 1; fi ;;
    stop)
        if command -v stop_service >/dev/null 2>&1; then stop_service
        elif command -v stop >/dev/null 2>&1; then stop; fi
        service_stop ;;
    restart) "$0" stop; sleep 1; "$0" start ;;
    reload) if command -v reload_service >/dev/null 2>&1; then reload_service; else "$0" restart; fi ;;
    *) echo "runner 只认 start|stop|restart|reload" >&2; exit 2 ;;
esac
DISP
    } > "$out.tmp.$$" && chmod 700 "$out.tmp.$$" && mv "$out.tmp.$$" "$out"
    echo "$out"
}
svc_start() {
    name="$1"; set_root_named "${2:-}"; [ -n "${2:-}" ] || set_root_for_pkg "$name"
    svc_valid "$name" || { echo "服务名不合法" >&2; return 2; }
    c="$(svc_compat "$name")"; case "$c" in no*) echo "$name 兼容不了：${c#no }" >&2; return 1;; esac
    svc_running "$name" && { echo "$name 已在运行 pid=$(svc_pid "$name")"; return 0; }
    runner="$(svc_gen_runner "$name")"
    PATH="$(svc_env_path)" LD_LIBRARY_PATH="$ROOT/usr/lib:$ROOT/lib" sh "$runner" start
}
svc_stop() {
    name="$1"; set_root_named "${2:-}"; [ -n "${2:-}" ] || set_root_for_pkg "$name"
    svc_valid "$name" || { echo "服务名不合法" >&2; return 2; }
    if [ -f "$SVC_RUN/$name.runner.sh" ]; then
        PATH="$(svc_env_path)" sh "$SVC_RUN/$name.runner.sh" stop 2>/dev/null || true
    fi
    p="$(svc_pid "$name")"; [ -n "$p" ] && kill "$p" 2>/dev/null
    rm -f "$SVC_RUN/$name.pid"; echo "$name 已停"
}
svc_register_boot() {
    mkdir -p "$CONFIG_DIR" "$DATA_DIR"
    self="$(cd "$(dirname "$0")" 2>/dev/null && pwd)/$(basename "$0")"
    wrapper="$CONFIG_DIR/boot-opkg-services.sh"
    printf '#!/bin/sh\n# RuiNyanRouter opkg services\nexec sh %s boot\n' "$self" > "$wrapper.tmp.$$" \
        && chmod 700 "$wrapper.tmp.$$" && mv "$wrapper.tmp.$$" "$wrapper" || return 1
    if command -v "${UCI_BIN:-uci}" >/dev/null 2>&1; then
        "${UCI_BIN:-uci}" set firewall.ruinyan_opkg_services=include >/dev/null 2>&1 \
            && "${UCI_BIN:-uci}" set firewall.ruinyan_opkg_services.path="$wrapper" >/dev/null 2>&1 \
            && "${UCI_BIN:-uci}" set firewall.ruinyan_opkg_services.enabled=1 >/dev/null 2>&1 \
            && "${UCI_BIN:-uci}" commit firewall >/dev/null 2>&1 \
            && echo "开机拉起已登记（UCI include firewall.ruinyan_opkg_services）。" \
            || echo "开机登记失败（uci 写不进），重启后手动 opkg.sh boot。" >&2
    else echo "本机没有 uci，开机拉起没登记，重启后手动 opkg.sh boot。" >&2; fi
}
svc_unregister_boot() {
    [ "$(cfg_get ram_restore 0)" = "1" ] && return 0 # RAM 恢复还要开机入口
    command -v "${UCI_BIN:-uci}" >/dev/null 2>&1 && {
        "${UCI_BIN:-uci}" -q delete firewall.ruinyan_opkg_services >/dev/null 2>&1
        "${UCI_BIN:-uci}" commit firewall >/dev/null 2>&1; }
    rm -f "$CONFIG_DIR/boot-opkg-services.sh"
}
svc_enable() {
    name="$1"; set_root_named "${2:-}"; [ -n "${2:-}" ] || set_root_for_pkg "$name"
    svc_valid "$name" || { echo "服务名不合法" >&2; return 2; }
    is_enabled || { echo "opkg 卡没启用，先启用（默认关）。" >&2; return 1; }
    c="$(svc_compat "$name")"; case "$c" in no*) echo "$name 兼容不了：${c#no }" >&2; return 1;; esac
    mkdir -p "$DATA_DIR"; touch "$SVC_REG"
    svc_enabled "$name" || echo "$name" >> "$SVC_REG"
    svc_register_boot
    echo "$name 已登记开机自启（START=$(svc_start_order "$name")，${c#* }）"
    svc_start "$name" "${2:-}"
}
svc_boot_on() { # 只登记开机自启不拉起，网页勾选实时生效
    name="$1"; set_root_named "${2:-}"; [ -n "${2:-}" ] || set_root_for_pkg "$name"
    svc_valid "$name" || { echo "服务名不合法" >&2; return 2; }
    is_enabled || { echo "opkg 卡没启用，先启用（默认关）。" >&2; return 1; }
    c="$(svc_compat "$name")"; case "$c" in no*) echo "$name 兼容不了：${c#no }" >&2; return 1;; esac
    mkdir -p "$DATA_DIR"; touch "$SVC_REG"; svc_enabled "$name" || echo "$name" >> "$SVC_REG"
    svc_register_boot; ram_restore_sync; echo "$name 开机自启已开（当前运行状态不变）"
}
svc_boot_off() { # 只摘开机登记不停当前服务
    name="$1"; svc_valid "$name" || { echo "服务名不合法" >&2; return 2; }
    [ -f "$SVC_REG" ] && { grep -vx "$name" "$SVC_REG" > "$SVC_REG.tmp" || true; mv "$SVC_REG.tmp" "$SVC_REG"; }
    ram_restore_sync
    [ -s "$SVC_REG" ] || svc_unregister_boot
    echo "$name 开机自启已关（当前运行状态不变）"
}
svc_disable() {
    name="$1"; svc_stop "$name" "${2:-}"
    [ -f "$SVC_REG" ] && { grep -vx "$name" "$SVC_REG" > "$SVC_REG.tmp" || true; mv "$SVC_REG.tmp" "$SVC_REG"; }
    [ -s "$SVC_REG" ] || svc_unregister_boot
    echo "$name 开机自启已取消"
}
svc_list() {
    found=0
    for f in "$ROOT"/etc/init.d/*; do
        [ -f "$f" ] || continue; found=1; name="$(basename "$f")"
        en=off; svc_enabled "$name" && en=on
        st=stopped; svc_running "$name" && st="running pid=$(svc_pid "$name")"
        echo "$name start=$(svc_start_order "$name") stop=$(svc_stop_order "$name") boot=$en state=$st compat=$(svc_compat "$name")"
    done
    [ "$found" = "1" ] || echo "独立目录里还没有带 init 脚本的包（装了服务包才有）"
}
svc_boot() {
    is_enabled || exit 0
    [ -f "$SVC_REG" ] || exit 0
    # 按 START 升序拉起
    while read -r name; do
        [ -n "$name" ] || continue
        if ram_restore_on && [ -f "$RAM_RESTORE_LIST" ] && awk -F '\t' -v p="$name" '$1==p{f=1} END{exit !f}' "$RAM_RESTORE_LIST"; then
            continue # RAM 包等重装完由 ram_restore_boot 按登记顺序拉起
        fi
        echo "$(svc_start_order "$name") $name"
    done < "$SVC_REG" | sort -n | while read -r _ord name; do
        svc_start "$name" || echo "$name 开机拉起失败，看 $SVC_RUN/$name.log" >&2
    done
}
svc_stop_all() {
    [ -f "$SVC_REG" ] || return 0
    while read -r name; do [ -n "$name" ] && echo "$(svc_stop_order "$name") $name"; done < "$SVC_REG" \
        | sort -rn | while read -r _ord name; do svc_stop "$name"; done
}

# --- opkg 已装包通用使用界面（use-probe 等）---
# 只探测独立目录里已装包的命令/子命令/配置/端口/网页/cron/日志，
# 探测不到的类别不输出，不冒充；probe 本身不改包状态。
use_clean() { printf '%s' "$1" | tr '\t\r\n' '   ' | sed 's/^ *//; s/ *$//'; }
use_list_file() { printf '%s/usr/lib/opkg/info/%s.list\n' "$ROOT" "$1"; }
use_status_has() {
    [ -f "$ROOT/usr/lib/opkg/status" ] || return 1
    awk -v p="$1" '/^Package:[ \t]*/ { v=$0; sub(/^Package:[ \t]*/,"",v); if (v==p) f=1 }
        END { exit(f?0:1) }' "$ROOT/usr/lib/opkg/status"
}
use_pkg_check() { if [ -n "${USE_ROOT:-}" ]; then set_root_named "$USE_ROOT"; else set_root_for_pkg "$1"; fi
    svc_valid "$1" || { echo "包名不合法：$1" >&2; return 2; }
    if [ -f "$(use_list_file "$1")" ] || use_status_has "$1"; then return 0; fi
    echo "包 $1 没装（独立目录里查不到），先装了再用。" >&2; return 1
}
use_list_entries() { # info/<pkg>.list 归一成相对路径，去重保序；无 list（libc 等预置）为空
    # 真机 opkg offline root 的 .list 写带 $ROOT 前缀的绝对路径，先剥前缀
    local f root; f="$(use_list_file "$1")"; [ -f "$f" ] || return 0
    root="${ROOT%/}"
    awk -v root="$root" '{ line=$0
        if (root != "" && index(line, root "/") == 1) line=substr(line, length(root)+2)
        sub(/^\.\//, "", line); sub(/^\//, "", line); sub(/\/$/, "", line)
        if (line != "" && !seen[line]++) print line }' "$f"
}
use_meta_field() { # use_meta_field <pkg> <Version|Description>：status 优先，control 兜底
    local pkg="$1" field="$2" f any val
    for f in "$ROOT/usr/lib/opkg/status" "$ROOT/usr/lib/opkg/info/$pkg.control"; do
        [ -f "$f" ] || continue
        any=0; case "$f" in *.control) any=1 ;; esac
        val="$(awk -v pkg="$pkg" -v field="$field" -v any="$any" '
            BEGIN { RS=""; FS="\n" }
            { match_pkg=any; val=""; cur=""
              for (i=1;i<=NF;i++) { line=$i
                if (line ~ /^Package:[ \t]*/) { v=line; sub(/^Package:[ \t]*/,"",v)
                    match_pkg=(v==pkg); cur="Package" }
                else if (line ~ /^[ \t]/) { if (cur==field) { t=line
                    sub(/^[ \t]+/,"",t); val=val " " t } }
                else { k=line; sub(/:.*/,"",k); cur=k
                    if (k==field) { v=line; sub(/^[^:]*:[ \t]*/,"",v); val=v } } }
              if (match_pkg && val!="") { print val; exit } }' "$f")"
        [ -n "$val" ] && { printf '%s\n' "$val"; return 0; }
    done
    return 0
}
use_file_size() { wc -c < "$1" 2>/dev/null | tr -d ' '; }
use_is_text() { [ ! -s "$1" ] || grep -Iq '^' "$1" 2>/dev/null; }
RUN_RC=0; RUN_TIMED_OUT=0
use_run_capture() { # use_run_capture <秒> <输出文件> <命令...>；stdin 关、TERM=dumb、独立目录 PATH/LD
    local secs="$1" out="$2" start end rc pid watcher flag
    shift 2; RUN_TIMED_OUT=0; RUN_RC=0
    : > "$out" || return 1
    start="$(date +%s)"
    if command -v timeout >/dev/null 2>&1; then
        # busybox timeout 只认 -t 秒，GNU 只认位置参数（与 api.sh 同判法）
        if timeout -t 1 true 2>/dev/null; then
            TERM=dumb IPKG_INSTROOT="$ROOT" PATH="$(svc_env_path)" \
                LD_LIBRARY_PATH="$ROOT/usr/lib:$ROOT/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
                timeout -t "$secs" "$@" </dev/null >"$out" 2>&1; rc=$?
        else
            TERM=dumb IPKG_INSTROOT="$ROOT" PATH="$(svc_env_path)" \
                LD_LIBRARY_PATH="$ROOT/usr/lib:$ROOT/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
                timeout "$secs" "$@" </dev/null >"$out" 2>&1; rc=$?
        fi
    else
        flag="$out.timed"; rm -f "$flag"
        TERM=dumb IPKG_INSTROOT="$ROOT" PATH="$(svc_env_path)" \
            LD_LIBRARY_PATH="$ROOT/usr/lib:$ROOT/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
            "$@" </dev/null >"$out" 2>&1 & pid=$!
        ( sleep "$secs"; : > "$flag"; kill -TERM "$pid" 2>/dev/null
          sleep 1; kill -KILL "$pid" 2>/dev/null ) >/dev/null 2>&1 & watcher=$!
        wait "$pid"; rc=$?
        kill "$watcher" 2>/dev/null; wait "$watcher" 2>/dev/null
        [ -f "$flag" ] && { RUN_TIMED_OUT=1; rm -f "$flag"; }
    fi
    end="$(date +%s)"
    if [ "$RUN_TIMED_OUT" != "1" ] && [ $((end-start)) -ge "$secs" ]; then
        case "$rc" in 124|143|137) RUN_TIMED_OUT=1 ;; esac
    fi
    RUN_RC="$rc"; return 0
}
use_bin_entries() { # list 里 bin 目录下的文件（相对路径）
    use_list_entries "$1" | awk -F/ \
        '($1=="usr" && ($2=="bin" || $2=="sbin") && NF==3) || (($1=="bin" || $1=="sbin") && NF==2)'
}
use_parse_subs() { # use_parse_subs <命令名> <help文件> -> sub TSV（每命令最多20）
    awk -v cmd="$1" '
        function clean(s) { gsub(/\t/," ",s); gsub(/\r/,"",s)
            sub(/^ +/,"",s); sub(/ +$/,"",s); return s }
        function noise(w) { return (w=="options" || w=="option" || w=="commands" || \
            w=="command" || w=="usage" || w=="arguments" || w=="argument" || \
            w=="flags" || w=="flag" || w=="args" || w=="arg" || \
            w=="parameters" || w=="parameter" || \
            w=="is" || w=="are" || w=="was" || w=="were" || w=="be" || \
            w=="the" || w=="a" || w=="an" || w=="and" || w=="or" || \
            w=="for" || w=="to" || w=="of" || w=="in" || w=="on" || \
            w=="at" || w=="by" || w=="with" || w=="from" || w=="as") }
        function add(w,d) {
            sub(/[,;:]$/,"",w)
            if (w !~ /^[a-z][a-z0-9_-]*$/ || noise(w)) return
            if (!(w in seen)) { seen[w]=1; order[++n]=w; desc[w]=clean(d) }
            else if (desc[w]=="" && d!="") desc[w]=clean(d) }
        function add_pipe(s,d,   m,parts,i) { m=split(s,parts,"|")
            for (i=1;i<=m;i++) add(parts[i],d) }
        function braces(line,   s,inner) { s=line
            while (match(s,/\{[a-z][a-z0-9_|-]*\}/)) {
                inner=substr(s,RSTART+1,RLENGTH-2); add_pipe(inner,"")
                s=substr(s,RSTART+RLENGTH) } }
        BEGIN { in_cmd=0; n=0; first_ind=-1 }
        { line=$0; sub(/\r$/,"",line); braces(line)
          low=tolower(line); t=low; sub(/^[ \t]+/,"",t)
          if (t ~ /^(available[ \t]+)?(sub)?commands?:/) {
              in_cmd=1; first_ind=-1
              rest=line; sub(/^[^:]*:[ \t]*/,"",rest)
              if (rest ~ /^[a-z][a-z0-9_-]*([,| \t]+[a-z][a-z0-9_-]*)*$/) {
                  m=split(rest,parts,/[,| \t]+/)
                  for (i=1;i<=m;i++) add(parts[i],"") }
              next }
          if (in_cmd) {
              if (line ~ /^[ \t]*$/) { in_cmd=0; next }
              if (t ~ /^(options|usage|examples?|arguments|flags|description|notes?):/) {
                  in_cmd=0
              } else {
                  match(line,/^[ \t]*/); ind=RLENGTH
                  if (first_ind<0) first_ind=ind
                  if (ind > first_ind+6) next
                  s=line; sub(/^[ \t]+/,"",s)
                  tok=s; sub(/[ \t].*/,"",tok)
                  rest=s; sub(/^[^ \t]+[ \t]*/,"",rest); if (rest==s) rest=""
                  sub(/:$/,"",tok); sub(/^[-:][ \t]*/,"",rest)
                  if (tok ~ /\|/) add_pipe(tok,rest); else add(tok,rest)
                  next } }
          if (t ~ /^usage:/) {
              s=line; sub(/^[^:]*:[ \t]*/,"",s)
              m=split(s,parts,/[ \t]+/); first_plain=1
              for (i=1;i<=m;i++) { tok=parts[i]; bt=tok; gsub(/[\[\]<>]/,"",bt)
                  if (bt ~ /\|/) { add_pipe(bt,""); continue }
                  if (tok ~ /^-/ || tok ~ /^[\[<]/ || i==1) continue
                  if (first_plain) { add(bt,""); first_plain=0 } }
              next }
          s=line; sub(/^[ \t]+/,"",s); m=split(s,parts,/[ \t]+/)
          if (m>=2 && parts[1]==cmd) {
              tok=parts[2]; gsub(/[\[\]<>]/,"",tok)
              if (tok ~ /\|/) add_pipe(tok,"")
              else if (parts[2] !~ /^-/ && parts[2] !~ /^[\[<]/) {
                  rest=s; sub(/^[^ \t]+[ \t]+[^ \t]+[ \t]*/,"",rest)
                  if (rest==s) rest=""
                  sub(/^[-:][ \t]*/,"",rest)
                  # "mosquitto version 2.0.23" 是版本行不是子命令；version/help 不从此规则认
                  if (tok!="version" && tok!="help" && rest !~ /^[0-9]/) add(tok,rest) } } }
        END { for (i=1;i<=n && i<=20;i++) { d=desc[order[i]]
                if (length(d)>120) d=substr(d,1,120)
                printf "sub\t%s\t%s\t%s\n", cmd, order[i], d } }' "$2"
}
use_ver_arg() { # use_ver_arg <help文件> <help参数> -> 看版本用的参数（探不到为空，不猜）
    # 只按 help 文本解析，不试跑 -v 这类可能启动服务的参数（mosquitto -v 是 verbose）
    local f="$1" helparg="$2"
    [ -s "$f" ] || return 0
    if grep -qE '(^|[^A-Za-z0-9_-])--version([^A-Za-z0-9_-]|$)' "$f"; then echo --version; return; fi
    if grep -qE '(^|[^A-Za-z0-9_-])-version([^A-Za-z0-9_-]|$)' "$f"; then echo -version; return; fi
    if grep -qE '(^|[[:space:],])-V([[:space:],:]|$)' "$f"; then echo -V; return; fi
    if grep -qiE '(^|[[:space:],])-v([[:space:],:].*version|[^A-Za-z0-9_-]*$)' "$f"; then echo -v; return; fi
    # 没版本参数但 help 头部带版本号（如 mosquitto -h 首行）：看版本走 help 参数
    if [ -n "$helparg" ] && head -n 5 "$f" | grep -qiE 'version|[0-9]+\.[0-9]+'; then
        echo "$helparg"; return
    fi
    return 0
}
use_conf_entries() { # -> 相对路径<TAB>uci|conf（最多10，文本配置才算；UCI优先、小文件次之、超限最后）
    local pkg="$1" rel kind f svcname rank seq=0; svcname="$(use_svc_name "$pkg")"
    use_list_entries "$pkg" | while IFS= read -r rel; do
        kind=""
        case "$rel" in
            etc/init.d/*|etc/crontabs/*|*.crt|*.key|*.pem|*.der) continue ;;
            etc/config/*)
                case "${rel#etc/config/}" in */*) continue ;; *) kind=uci ;; esac ;;
            etc/"$pkg"/*|etc/"$pkg".d/*|etc/default/"$pkg"|etc/default/"$pkg".*)
                kind=conf ;;
            etc/"$svcname"/*|etc/"$svcname".d/*)
                [ -n "$svcname" ] && kind=conf ;;
            etc/*.conf|etc/*.cfg|etc/*.ini|etc/*.yaml|etc/*.yml|etc/*.toml)
                case "${rel#etc/}" in */*) continue ;; *) kind=conf ;; esac ;;
        esac
        [ -n "$kind" ] || continue
        f="$ROOT/$rel"
        [ -f "$f" ] && [ ! -L "$f" ] || continue
        use_is_text "$f" || continue
        # 排序：UCI 优先，其次可编辑小文件，超限大文件最后（默认选中能编辑的）
        if [ "$kind" = "uci" ]; then rank=0
        elif [ "$(use_file_size "$f")" -le 6000 ]; then rank=1
        else rank=2; fi
        seq=$((seq+1))
        printf '%s\t%s\t%s\t%s\n' "$rank" "$seq" "$rel" "$kind"
    done | sort -t "$(printf '\t')" -k1,1n -k2,2n | head -n 10 \
        | while IFS="$(printf '\t')" read -r rank seq rel kind; do
            printf '%s\t%s\n' "$rel" "$kind"
          done
}
use_listening_ports() { # 运行中服务 pid（含子进程）监听端口 -> 端口<TAB>listening
    local pkg="$1" pid pids inodes ports p fd link
    svc_running "$pkg" || return 0
    pid="$(svc_pid "$pkg")"
    pids="$(awk -v root="$pid" '
        { n=split(FILENAME,a,"/"); p=a[n-1]; line=$0
          sub(/^.*\) /,"",line); split(line,f," "); pp[p]=f[2] }
        END { q[1]=root; seen[root]=1; head=1; tail=1
          while (head<=tail) { cur=q[head++]; print cur
              for (p in pp) if (pp[p]==cur && !(p in seen)) {
                  seen[p]=1; q[++tail]=p } } }' /proc/[0-9]*/stat 2>/dev/null)"
    [ -n "$pids" ] || pids="$pid"
    inodes=""
    for p in $pids; do
        for fd in /proc/"$p"/fd/*; do
            link="$(readlink "$fd" 2>/dev/null)" || continue
            case "$link" in socket:\[*\])
                link="${link#socket:\[}"; inodes="$inodes ${link%\]}" ;; esac
        done
    done
    ports=""
    if [ -n "$inodes" ]; then
        ports="$(awk -v inodes="$inodes" '
            function hex(s,   v,i,c) { v=0
                for (i=1;i<=length(s);i++) { c=substr(s,i,1)
                    v=v*16+index("0123456789ABCDEF",toupper(c))-1 } return v }
            BEGIN { n=split(inodes,a," "); for (i=1;i<=n;i++) want[a[i]]=1 }
            FNR>1 && ($10 in want) {
                udp=(FILENAME ~ /udp/)
                if ((udp && $4=="07") || (!udp && $4=="0A")) {
                    split($2,la,":"); printf "%d\tlistening\n", hex(la[2]) } }' \
            /proc/net/tcp /proc/net/tcp6 /proc/net/udp /proc/net/udp6 2>/dev/null)"
    fi
    if [ -z "$ports" ] && command -v ss >/dev/null 2>&1; then
        ports="$(ss -tlnp 2>/dev/null | awk -v pids="$pids" '
            BEGIN { n=split(pids,a," "); for (i=1;i<=n;i++) want[a[i]]=1 }
            NR>1 { for (p in want) if (index($0,"pid=" p ",") || index($0,"pid=" p ")")) {
                addr=$4; sub(/.*:/,"",addr)
                if (addr ~ /^[0-9]+$/) printf "%d\tlistening\n", addr } }')"
    fi
    if [ -z "$ports" ] && command -v netstat >/dev/null 2>&1; then
        ports="$(netstat -tlnp 2>/dev/null | awk -v pids="$pids" '
            BEGIN { n=split(pids,a," "); for (i=1;i<=n;i++) want[a[i]]=1 }
            { pid=$7; sub(/\/.*/,"",pid)
              if (pid in want) { addr=$4; sub(/.*:/,"",addr)
                  if (addr ~ /^[0-9]+$/) printf "%d\tlistening\n", addr } }')"
    fi
    [ -n "$ports" ] && printf '%s\n' "$ports"
    return 0
}
use_config_ports() { # use_config_ports <conf清单文件> -> 端口<TAB>config
    local rel kind
    while IFS="$(printf '\t')" read -r rel kind; do
        [ -f "$ROOT/$rel" ] || continue
        awk '
            function emit(p) { if (p>=1 && p<=65535) printf "%d\tconfig\n", p }
            function lastnum(s,   last) { last=""
                while (match(s,/[0-9]+/)) { last=substr(s,RSTART,RLENGTH)
                    s=substr(s,RSTART+RLENGTH) } return last }
            { line=$0; sub(/[ \t]#.*/,"",line); low=tolower(line)
              if (low ~ /^[ \t]*[#;]/ || low ~ /port_range|port-range/) next
              if (low ~ /^[ \t]*option[ \t]+[a-z0-9_]*(port|listen)[a-z0-9_]*[ \t]+/) {
                  emit(lastnum(line)); next }
              if (low ~ /(^|[^a-z0-9_])[a-z0-9_]*(port|listen)[a-z0-9_]*[ \t"'"'"']*[:=]/) {
                  s=line; sub(/^[^:=]*[:=]/,"",s); emit(lastnum(s)); next }
              if (low ~ /^[ \t]*listen[ \t]+/) emit(lastnum(line)) }' "$ROOT/$rel"
    done < "$1"
}
use_init_ports() { # init 脚本里明确形态的端口 -> 端口<TAB>init（谨慎认）
    local f; f="$(svc_file "$1")"; [ -f "$f" ] || return 0
    awk '
        function emit(p) { if (p>=1 && p<=65535) printf "%d\tinit\n", p }
        function lastnum(s,   last) { last=""
            while (match(s,/[0-9]+/)) { last=substr(s,RSTART,RLENGTH)
                s=substr(s,RSTART+RLENGTH) } return last }
        { line=$0; low=tolower(line)
          if (low ~ /config_get[ \t].*port/) { emit(lastnum(line)); next }
          s=line
          while (match(s,/[Pp][Oo][Rr][Tt][ \t]*=[ \t]*"?[0-9]+/)) {
              emit(lastnum(substr(s,RSTART,RLENGTH))); s=substr(s,RSTART+RLENGTH) }
          s=line
          while (match(s,/:[0-9]+/)) {
              num=substr(s,RSTART+1,RLENGTH-1)
              before=(RSTART>1) ? substr(s,RSTART-1,1) : ""
              head=substr(s,1,RSTART-1)
              if (before==" " || before=="\t" || before=="=" || before=="\"" || \
                  before=="(" || head ~ /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ || \
                  low ~ /listen|bind|http|addr|-p[ \t]/) emit(num)
              s=substr(s,RSTART+RLENGTH) } }' "$f"
}
use_svc_name() { # 包文件清单里 etc/init.d/<名> 的服务名（可与包名不同，如 mosquitto-nossl->mosquitto）
    use_list_entries "$1" | awk -F/ '$1=="etc" && $2=="init.d" && NF==3 && $3!="" {print $3; exit}'
}
use_managed_by() { # 工具托管的服务不双头启停：mosquitto 由 MQTT 工具管（启用着或实例在跑才算）
    case "$1" in mosquitto|mosquitto-*) ;; *) return 0 ;; esac
    if [ "$(sed -n 's/^enabled=//p' "$CONFIG_DIR/mqtt.conf" 2>/dev/null | tail -1)" = "1" ] \
       || [ -f /tmp/ruinyan-router/mqtt.pid ]; then echo mqtt; fi
}
use_zh_desc() { # 已知包一句中文用途，未知不编（英文原文照旧展示）
    case "$1" in
        mosquitto|mosquitto-*) echo "MQTT 消息服务器：设备/程序之间发订阅消息" ;;
        librt|libpthread|libstdcpp*|libgcc*) echo "基础运行库：别的程序依赖它，本身没界面" ;;
        libc) echo "系统 C 库（musl）：几乎所有程序的基础依赖" ;;
        jq) echo "JSON 处理工具：查改 JSON 数据" ;;
        curl) echo "命令行下载/请求网址工具" ;;
        wget*|uclient-fetch) echo "命令行下载工具" ;;
        htop) echo "终端里看进程和资源占用" ;;
        nano|vim*) echo "终端文本编辑器" ;;
        iperf3) echo "测两台设备之间的网络速度" ;;
        tcpdump) echo "抓包看网络流量" ;;
        socat) echo "端口/串口转发工具" ;;
        ttyd) echo "把终端开成网页" ;;
        aria2*) echo "多协议下载器" ;;
        nginx*) echo "网页服务器/反向代理" ;;
        dnsmasq*) echo "DNS/DHCP 小服务器" ;;
        openvpn*) echo "OpenVPN 隧道客户端/服务端" ;;
        wireguard-tools|wg) echo "WireGuard 组网工具" ;;
        git*) echo "版本管理工具" ;;
        ffmpeg*) echo "音视频转码处理工具" ;;
        smartmontools|smartctl) echo "看硬盘健康状态" ;;
        hdparm) echo "看/调硬盘参数" ;;
        python3*) echo "Python 解释器" ;;
        node*) echo "Node.js 运行时" ;;
        luci-*) echo "LuCI 网页界面包（本机没 LuCI，界面用不了）" ;;
        kmod-*) echo "内核模块（绑本机内核）" ;;
        *) echo "" ;;
    esac
}
use_compat_judge() { # use_compat_judge <pkg> <deps> -> "<yes|partial|no>\t<原因>"：架构+依赖真判
    local pkg="$1" deps="$2" arch want d missing=""
    arch="$(pkg_field "$pkg" Architecture)"; want="$(feed_arch)"
    case "$pkg" in kmod-*) printf 'no\t内核模块绑本机内核，装了也用不了\n'; return ;; esac
    case " $deps " in *" kmod-"*|*" kernel "*|*" kernel,"*)
        printf 'no\t依赖内核模块，本机内核对不上\n'; return ;; esac
    if [ -n "$arch" ] && [ "$arch" != "all" ] && [ "$arch" != "noarch" ] && [ "$arch" != "$want" ]; then
        printf 'no\t架构 %s 与本机 %s 对不上\n' "$arch" "$want"; return
    fi
    for d in $(printf '%s' "$deps" | tr ',' ' '); do
        d="${d%%(*}"; [ -n "$d" ] || continue
        if all_status | grep -qx "Package: $d"; then continue; fi
        case "$d" in libc|librt|libpthread) continue ;; esac # 系统 musl 自带
        missing="$missing $d"
    done
    if [ -n "$missing" ]; then
        printf 'partial\t缺依赖：%s（装上依赖再用）\n' "${missing# }"; return
    fi
    case "$pkg" in luci-*)
        printf 'partial\t带 LuCI 界面，本机没 LuCI 界面用不了，底层程序看依赖包\n'; return ;; esac
    printf 'yes\t架构 %s 对得上，依赖齐全\n' "${arch:-$want}"
}
use_probe() {
    local pkg="$1" tmp entries bins confs subs help rel cmd got count kind sys_cron names line
    local svc run boot compat ver desc svcname managed compat_detail zh
    use_pkg_check "$pkg" || return $?
    tmp="/tmp/ruinyan-opkg-probe.$$"
    entries="$tmp.entries"; bins="$tmp.bins"; confs="$tmp.confs"
    subs="$tmp.subs"; help="$tmp.help"
    use_list_entries "$pkg" > "$entries"
    svc=0; run=0; boot=0; svcname="$(use_svc_name "$pkg")"; managed=""
    deps="$(pkg_field "$pkg" Depends)"
    compat="$(use_compat_judge "$pkg" "$deps")"
    compat_detail="${compat#*	}"; compat="${compat%%	*}"
    if [ -n "$svcname" ]; then
        svc=1
        sc="$(svc_compat "$svcname")"
        case "${sc%% *}" in no) compat=no; compat_detail="${sc#no }" ;;
            partial) [ "$compat" = "yes" ] && { compat=partial; compat_detail="${sc#partial }"; } ;; esac
        svc_running "$svcname" && run=1
        svc_enabled "$svcname" && boot=1
        managed="$(use_managed_by "$pkg")"
        if [ -n "$managed" ]; then
            # 托管工具的实例状态：mqtt pid 文件在且进程活=运行中，工具启用=开机自启
            mp="$(cat /tmp/ruinyan-router/mqtt.pid 2>/dev/null)"
            [ -n "$mp" ] && kill -0 "$mp" 2>/dev/null && run=1
            [ "$(sed -n 's/^enabled=//p' "$CONFIG_DIR/mqtt.conf" 2>/dev/null | tail -1)" = "1" ] && boot=1
        fi
    fi
    ver="$(use_clean "$(use_meta_field "$pkg" Version)")"
    desc="$(use_clean "$(use_meta_field "$pkg" Description)")"
    zh="$(use_zh_desc "$pkg")"
    size="$(pkg_field "$pkg" Installed-Size)"; newver="$(pkg_newver "$pkg")"
    printf 'meta\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$(use_clean "$pkg")" "$ver" "$svc" "$run" "$boot" "$compat" "$desc" \
        "$(use_clean "$size")" "$(use_clean "$newver")" "$(use_clean "$svcname")" \
        "$(use_clean "$managed")" "$(use_clean "$compat_detail")" "$(use_clean "$zh")"
    [ -n "$deps" ] && printf 'deps\t%s\n' "$(use_clean "$deps")"
    printf 'files\t%s\n' "$(wc -l < "$entries" | tr -d ' ')"
    head -n 100 "$entries" | while IFS= read -r rel; do printf 'file\t%s\n' "$(use_clean "$rel")"; done
    # 命令 + 子命令：--help 失败（无输出/报错）再试 -h，各 2 秒超时
    # help 认干净输出：带 unknown option 的不算（mosquitto --help 报错再打 usage），换 -h
    use_bin_entries "$pkg" > "$bins"; : > "$subs"; count=0
    while IFS= read -r rel && [ "$count" -lt 8 ]; do
        [ -x "$ROOT/$rel" ] || continue
        count=$((count+1)); cmd="${rel##*/}"; got=0; helparg=""; verarg=""
        for tryarg in --help -h; do
            use_run_capture 2 "$help" "$ROOT/$rel" "$tryarg"
            if [ "$RUN_TIMED_OUT" != "1" ] && [ -s "$help" ] && \
               ! grep -qiE 'unknown option|unrecognized option|invalid option|illegal option|no such option' "$help"; then
                got=1; helparg="$tryarg"; break
            fi
            [ "$RUN_TIMED_OUT" = "1" ] && break
        done
        [ "$got" = "1" ] && verarg="$(use_ver_arg "$help" "$helparg")"
        printf 'bin\t%s\t%s\t%s\t%s\t%s\n' "$(use_clean "$cmd")" "$(use_clean "$rel")" "$got" "$helparg" "$verarg"
        if [ "$got" = "1" ]; then
            head -c 20000 "$help" > "$help.trim" && mv "$help.trim" "$help"
            use_parse_subs "$cmd" "$help" >> "$subs"
        fi
    done < "$bins"
    cat "$subs"
    # 配置
    use_conf_entries "$pkg" > "$confs"
    while IFS="$(printf '\t')" read -r rel kind; do
        printf 'conf\t%s\t%s\t%s\n' "$(use_clean "$rel")" \
            "$(use_file_size "$ROOT/$rel")" "$kind"
    done < "$confs"
    # 网页端口：监听 > 配置 > init，同端口只报一条
    { use_listening_ports "$pkg"; use_config_ports "$confs"; use_init_ports "$pkg"; } \
        | awk -F '\t' '$1>=1 && $1<=65535 && !seen[$1]++ { printf "web\t%s\t%s\n", $1, $2 }'
    # 网页目录：www/htdocs 组件或 luci 目录，取顶层去重最多5
    awk -F/ '
        { dir=""
          if ($1=="www") dir="www"
          else if ($1=="usr" && $2=="lib" && $3=="lua" && $4=="luci") dir="usr/lib/lua/luci"
          else { for (i=1;i<NF;i++) if ($i=="www" || $i=="htdocs") {
                     dir=$1; for (j=2;j<=i;j++) dir=dir "/" $j; break } }
          if (dir!="" && !seen[dir]++ && ++n<=5) printf "www\t%s\n", dir }' "$entries"
    # cron：包内 crontabs + 系统 crontab 里含包名/命令名的行
    { awk '/^etc\/crontabs\//' "$entries" | while IFS= read -r rel; do
          [ -f "$ROOT/$rel" ] && cat "$ROOT/$rel"
      done
      sys_cron="${OPKG_SYSTEM_CRONTAB:-/etc/crontabs/root}"
      if [ -f "$sys_cron" ]; then
          names="$pkg $(awk -F/ '{print $NF}' "$bins" | tr '\n' ' ')"
          awk -v names="$names" '
              BEGIN { n=split(names,a," ") }
              { for (i=1;i<=n;i++) if (a[i]!="" && index($0,a[i])) { print; next } }' \
              "$sys_cron"
      fi
    } | sed 's/^[ \t]*//; s/[ \t]*$//' | grep -v '^$' | grep -v '^#' \
      | tr '\t' ' ' | awk '!seen[$0]++' | head -n 20 \
      | while IFS= read -r line; do printf 'cron\t%s\n' "$(use_clean "$line")"; done
    # 日志
    if [ -f "$SVC_RUN/$pkg.log" ]; then
        printf 'log\t%s\t%s\n' "$(use_clean "$pkg.log")" "$(use_file_size "$SVC_RUN/$pkg.log")"
    fi
    awk '/^var\/log\//' "$entries" | head -n 10 | while IFS= read -r rel; do
        [ -f "$ROOT/$rel" ] && printf 'log\t%s\t%s\n' \
            "$(use_clean "$rel")" "$(use_file_size "$ROOT/$rel")"
    done
    rm -f "$entries" "$bins" "$confs" "$subs" "$help"
    return 0
}
use_conf_path_check() { # use_conf_path_check <pkg> <相对路径>：list 内、etc/ 下、无 ..、无软链
    local pkg="$1" rel="$2" rest comp prefix
    case "$rel" in ''|/*|*//*|../*|*/../*|*/..|..)
        echo "配置路径不合法：$rel" >&2; return 2 ;;
    esac
    case "$rel" in etc/*) ;; *)
        echo "只能编辑 etc/ 下的配置：$rel" >&2; return 2 ;; esac
    use_list_entries "$pkg" | grep -qxF "$rel" || {
        echo "$rel 不在这个包的文件清单里，不能编辑。" >&2; return 1; }
    rest="$rel"; prefix=""
    while [ -n "$rest" ]; do
        comp="${rest%%/*}"
        if [ "$comp" = "$rest" ]; then rest=""; else rest="${rest#*/}"; fi
        prefix="${prefix:+$prefix/}$comp"
        if [ -L "$ROOT/$prefix" ]; then
            echo "$rel 经过软链接，不能网页编辑。" >&2; return 1
        fi
    done
    return 0
}
use_conf_get() {
    local pkg="$1" rel="$2" f size
    use_pkg_check "$pkg" || return $?
    use_conf_path_check "$pkg" "$rel" || return $?
    f="$ROOT/$rel"
    [ -f "$f" ] || { echo "配置文件不在了：$rel" >&2; return 1; }
    size="$(use_file_size "$f")"
    if [ "$size" -gt 6000 ]; then
        echo "配置文件太大（$size 字节，上限6000），不能网页编辑，请用终端改。" >&2
        return 1
    fi
    use_is_text "$f" || { echo "不是文本配置，不能网页编辑：$rel" >&2; return 1; }
    cat "$f"
}
use_conf_set() { # use_conf_set <pkg> <相对路径> <base64>
    local pkg="$1" rel="$2" b64="$3" f tmp size dest
    use_pkg_check "$pkg" || return $?
    use_conf_path_check "$pkg" "$rel" || return $?
    case "$b64" in *[!A-Za-z0-9+/=]*)
        echo "配置内容不是合法的 base64，没保存。" >&2; return 2 ;; esac
    tmp="/tmp/ruinyan-opkg-conf.$$"
    if ! printf '%s' "$b64" | base64 -d > "$tmp" 2>/dev/null; then
        rm -f "$tmp"; echo "配置内容解码失败，没保存。" >&2; return 2
    fi
    size="$(use_file_size "$tmp")"
    if [ "$size" -gt 6000 ]; then
        rm -f "$tmp"
        echo "配置内容太大（$size 字节，上限6000），没保存。" >&2; return 1
    fi
    use_is_text "$tmp" || { rm -f "$tmp"
        echo "配置内容不是文本，没保存。" >&2; return 2; }
    f="$ROOT/$rel"
    if [ -f "$f" ]; then
        cp "$f" "$f.bak-rr" && chmod 600 "$f.bak-rr" || {
            rm -f "$tmp"; echo "备份原配置失败，没保存。" >&2; return 1; }
    fi
    mkdir -p "$(dirname "$f")" || { rm -f "$tmp"; return 1; }
    dest="$f.tmp-rr.$$"; rm -f "$dest"
    # 先 cp -p 原文件再截断写入：权限原样保留，不靠 stat；新文件默认600
    if [ -f "$f" ]; then cp -p "$f" "$dest" || { rm -f "$tmp" "$dest"; return 1; }
    else : > "$dest" && chmod 600 "$dest" || { rm -f "$tmp" "$dest"; return 1; }; fi
    if is_mountpoint "$f"; then
        # bind mount 挂载点不能 rename 顶掉，原地截断写入落持久目录
        cat "$tmp" > "$f" && rm -f "$tmp" "$dest" && {
            printf '保存成功：%s（bind mount 持久配置，原地写入）\n' "$rel"
            [ -f "$(svc_file "$pkg")" ] && echo "重启服务后生效（使用界面里停/启，或 opkg.sh use-stop/use-start $pkg）。"
            return 0; }
        rm -f "$tmp" "$dest"; echo "保存失败：$rel 写不进去。" >&2; return 1
    fi
    if cat "$tmp" > "$dest" && mv "$dest" "$f"; then
        rm -f "$tmp"
        printf '保存成功：%s（原文件备份为 %s.bak-rr）\n' "$rel" "$rel"
        if [ -f "$(svc_file "$pkg")" ]; then
            echo "重启服务后生效（使用界面里停/启，或 opkg.sh use-stop/use-start $pkg）。"
        fi
        return 0
    fi
    rm -f "$tmp" "$dest"; echo "保存失败：$rel 写不进去。" >&2; return 1
}
use_run() { # use_run <pkg> <命令名> <子命令或-> <参数串>
    local pkg="$1" cmd="$2" sub="${3:--}" params="${4:-}" rel found tmp size rc core
    use_pkg_check "$pkg" || return $?
    case "$cmd" in ''|*/*|.*|*[!A-Za-z0-9_.-]*)
        echo "命令名不合法：$cmd" >&2; return 2 ;; esac
    found=""
    while IFS= read -r rel; do
        [ "${rel##*/}" = "$cmd" ] && { found="$rel"; break; }
    done <<EOF
$(use_bin_entries "$pkg")
EOF
    [ -n "$found" ] || {
        echo "命令 $cmd 不在这个包的 bin 清单里，不能跑。" >&2; return 1; }
    [ -x "$ROOT/$found" ] || {
        echo "命令 $found 不可执行，跑不了。" >&2; return 1; }
    case "$sub" in ''|-) sub="-" ;;
        ---*) echo "子命令不合法：$sub" >&2; return 2 ;;
        *)
            core="$(printf '%s' "$sub" | sed 's/^-*//')"
            case "$core" in ''|*[!A-Za-z0-9_-]*)
                echo "子命令不合法：$sub" >&2; return 2 ;; esac
            [ "${#sub}" -le 64 ] || { echo "子命令太长。" >&2; return 2; } ;;
    esac
    case "$params" in *';'*|*'|'*|*'&'*|*'$'*|*'`'*|*'>'*|*'<'*|*"
"*)
        echo "参数里不能带 shell 元字符（; | & \$ \` > < 换行），没跑。" >&2
        return 2 ;;
    esac
    [ "${#params}" -le 2000 ] || { echo "参数太长，没跑。" >&2; return 2; }
    set -f
    # 参数串简单空格拆分，不 eval、不拼 shell（元字符已拒、glob 已关）
    # shellcheck disable=SC2086
    set -- $params
    set +f
    tmp="/tmp/ruinyan-opkg-run.$$"
    if [ "$sub" = "-" ]; then
        use_run_capture 15 "$tmp" "$ROOT/$found" "$@"
    else
        use_run_capture 15 "$tmp" "$ROOT/$found" "$sub" "$@"
    fi
    rc="$RUN_RC"; size="$(use_file_size "$tmp")"
    head -c 7000 "$tmp"
    [ "$size" -gt 7000 ] && printf '\n…（输出太长，已截断到约7000字节）\n'
    rm -f "$tmp"
    if [ "$RUN_TIMED_OUT" = "1" ]; then
        echo "运行超时（15秒）：可能交互式/常驻，网页里跑不了，请用终端。" >&2
        return 124
    fi
    return "$rc"
}
use_log() {
    local pkg="$1"
    use_pkg_check "$pkg" || return $?
    if [ -f "$SVC_RUN/$pkg.log" ]; then
        tail -n 100 "$SVC_RUN/$pkg.log"
    else
        echo "没探测到日志（$SVC_RUN/$pkg.log 不存在，服务可能还没跑过）。"
    fi
    return 0
}

# 孤儿依赖：Auto-Installed 且不被任何手动包(传递)依赖的包。
# 没标 Auto-Installed 的一律当手动装的根，不误删；libc 等预置/系统包保护。
pkg_field() { # pkg_field <pkg> <字段>：status 里取
    all_status | awk -v pkg="$1" -v fld="$2:" '$0=="Package: "pkg{f=1;next} /^Package: /{f=0} f&&index($0,fld)==1{sub("^"fld" ","");print;exit}' 
}
pkg_newver() { run_opkg list-upgradable 2>/dev/null | awk -v p="$1" '$1==p{print $NF;exit}'; }

# RAM 重启重新下载：与软件包页 extras 的 RAM 开机恢复是两份清单，不互串。
# 清单 $CONFIG_DIR/opkg-ram-restore.list（包名<TAB>版本），开关存 opkg.conf ram_restore。
RAM_RESTORE_LIST="$CONFIG_DIR/opkg-ram-restore.list"
RAM_RESTORE_LOG="$CONFIG_DIR/opkg-ram-restore.log"
ram_restore_on() { [ "$(cfg_get ram_restore 0)" = "1" ]; }
RAM_ETC_DIR="$CONFIG_DIR/opkg-ram-etc"
is_mountpoint() { grep -q " $1 " "${OPKG_MOUNTS_FILE:-/proc/mounts}" 2>/dev/null; }
ram_etc_target() { echo "$(root_path ram)/etc"; }
ram_etc_mount() { # 单挂载：持久 config/opkg-ram-etc/ 整体 bind 到 RAM 根 etc/
    target="$(ram_etc_target)"
    is_mountpoint "$target" && return 0
    mkdir -p "$RAM_ETC_DIR" "$target"
    if [ -z "$(ls -A "$RAM_ETC_DIR" 2>/dev/null)" ] && [ -n "$(ls -A "$target" 2>/dev/null)" ]; then
        cp -a "$target/." "$RAM_ETC_DIR/" 2>/dev/null # 首次开启：当前 RAM etc 迁入持久
    fi
    if "${MOUNT_BIN:-mount}" --bind "$RAM_ETC_DIR" "$target" 2>/dev/null; then
        echo "RAM etc 已 bind mount 持久目录（配置/init 脚本重启不丢）"; return 0
    fi
    echo "bind mount 失败：RAM etc 配置不保留，重启丢。" >&2; return 1
}
ram_etc_umount() {
    target="$(ram_etc_target)"
    if is_mountpoint "$target"; then
        "${UMOUNT_BIN:-umount}" "$target" 2>/dev/null || "${UMOUNT_BIN:-umount}" -l "$target" 2>/dev/null \
            || { echo "umount 失败：$target（先别动 etc）" >&2; return 1; }
    fi
    return 0
}
ram_etc_migrate_off() { # 关开关：umount 后 etc 迁回 RAM、删持久份不分叉
    target="$(ram_etc_target)"
    ram_etc_umount || return 1
    if [ -d "$RAM_ETC_DIR" ]; then
        mkdir -p "$target"; cp -a "$RAM_ETC_DIR/." "$target/" 2>/dev/null
        rm -rf "$RAM_ETC_DIR"
        echo "RAM etc 已迁回 RAM（重启丢）"
    fi
}
ram_etc_prune() { # 清单外残留：etc 里不属于任何 RAM 已装包的文件，列出/--confirm 删
    target="$(ram_etc_target)"; rp="$(root_path ram)"; confirm="${1:-}"; found=0
    [ -d "$target" ] || { echo "RAM etc 不存在，没残留。"; return 0; }
    for f in $(cd "$target" && find . -type f | sed 's|^\./||'); do
        owned=0
        for lst in "$rp/usr/lib/opkg/info"/*.list; do
            [ -f "$lst" ] || continue
            grep -qx "/etc/$f" "$lst" && { owned=1; break; }
            grep -qx "$rp/etc/$f" "$lst" && { owned=1; break; }
        done
        [ "$owned" = 1 ] && continue
        found=1
        if [ "$confirm" = "--confirm" ]; then rm -f "$target/$f" && echo "已清残留 etc/$f"
        else echo "残留 etc/$f（不属于已装包）"; fi
    done
    [ "$found" = 0 ] && echo "没有清单外残留。"
    [ "$confirm" != "--confirm" ] && [ "$found" = 1 ] && echo "确认清理：opkg.sh ram-etc-prune --confirm（网页 RAM 行清理残留）。"
    return 0
}
ram_restore_sync() { # 开着才记：清单 包名<TAB>版本<TAB>自启(0/1) + etc 单 bind mount
    ram_restore_on || return 0
    mkdir -p "$CONFIG_DIR"
    rp="$(root_path ram)"; tmp="$RAM_RESTORE_LIST.tmp.$$"; : > "$tmp"
    if [ -f "$rp/usr/lib/opkg/status" ]; then
        awk '/^Package: /{pkg=$2} /^Version: /{ver=$2} /^$/{if(pkg!="")printf "%s\t%s\n",pkg,ver; pkg="";ver=""} END{if(pkg!="")printf "%s\t%s\n",pkg,ver}' \
            "$rp/usr/lib/opkg/status" | while IFS="$(printf '\t')" read -r pkg ver; do
            b=0; svc_enabled "$pkg" && b=1
            printf '%s\t%s\t%s\n' "$pkg" "$ver" "$b"
        done > "$tmp"
    fi
    chmod 600 "$tmp"; mv "$tmp" "$RAM_RESTORE_LIST"
    ram_etc_mount
}
ram_restore_forget() { # 卸载 RAM 包同步移出恢复清单（etc 文件正常删、走挂载落持久）
    [ -f "$RAM_RESTORE_LIST" ] || return 0
    tmp="$RAM_RESTORE_LIST.tmp.$$"
    awk -F '	' -v p="$1" '$1!=p' "$RAM_RESTORE_LIST" > "$tmp" && chmod 600 "$tmp" && mv "$tmp" "$RAM_RESTORE_LIST"
}
ram_restore_count() { [ -f "$RAM_RESTORE_LIST" ] && grep -c . "$RAM_RESTORE_LIST" || echo 0; }
ram_restore_boot() { # 开机：更新源→重装 RAM 包→恢复配置→按登记顺序 enable 并拉起自启服务
    ram_restore_on || return 0
    [ -s "$RAM_RESTORE_LIST" ] || return 0
    mkdir -p "$CONFIG_DIR"
    {
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] RAM 恢复开始（$(ram_restore_count) 个包）"
        ok=0; tries=0
        while [ $tries -lt 5 ]; do
            if run_opkg update; then ok=1; break; fi
            tries=$((tries+1)); echo "更新源失败，第 $tries 次重试…"; sleep 20
        done
        if [ "$ok" != 1 ]; then echo "更新源一直失败，RAM 恢复放弃（不阻塞开机），日志在此。"; return 0; fi
        done_list="$CONFIG_DIR/.ram-restore-done.$$"; : > "$done_list"
        ram_etc_mount || echo "etc 没挂上，配置按 RAM 现状走（重启丢）"
        while IFS="$(printf '\t')" read -r pkg ver boot; do
            [ -n "$pkg" ] || continue
            if [ -n "$ver" ] && run_opkg -d ram install "$pkg=$ver"; then echo "已恢复 $pkg $ver"; echo "$pkg" >> "$done_list"
            elif run_opkg -d ram install "$pkg"; then echo "已恢复 $pkg（清单版本 $ver 装不上，装了源里现行版）"; echo "$pkg" >> "$done_list"
            else echo "恢复失败 $pkg $ver（源里可能没了），不拉起它的服务"; fi
        done < "$RAM_RESTORE_LIST"
        regen_shortcuts
        while IFS="$(printf '\t')" read -r pkg ver boot; do
            [ "$boot" = "1" ] || continue
            if grep -qx "$pkg" "$done_list"; then
                echo "恢复自启并拉起 $pkg…"
                svc_enable "$pkg" ram || echo "$pkg 自启恢复失败，看服务日志"
            else echo "$pkg 没装回来，自启不拉起"; fi
        done < "$RAM_RESTORE_LIST"
        rm -f "$done_list"
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] RAM 恢复结束"
    } >> "$RAM_RESTORE_LOG" 2>&1
    tail -n 200 "$RAM_RESTORE_LOG" > "$RAM_RESTORE_LOG.tmp.$$" && mv "$RAM_RESTORE_LOG.tmp.$$" "$RAM_RESTORE_LOG"
}
orphan_detail_list() { # TSV: 包名 大小 根；跨根建图，依赖认任意根同名包（保守不误删）
    all_status_marked | awk '
      function flush(){ if(pkg!=""){n++; name[n]=pkg; root[n]=curroot; dep[n]=deps;
          auto[n]=isauto; ess[n]=isess; size[n]=sz} pkg="";deps="";isauto=0;isess=0;sz=0 }
      /^Root: /{flush(); curroot=$2; next}
      /^Package: /{flush(); pkg=$2}
      /^Depends: /{sub(/^Depends: /,""); deps=$0}
      /^Auto-Installed: yes/{isauto=1}
      /^Essential: yes/{isess=1}
      /^Installed-Size: /{sz=$2}
      /^$/{flush()}
      END{flush();
        for(i=1;i<=n;i++) if(!auto[i]||ess[i]||name[i]=="libc") need[i]=1
        changed=1; while(changed){changed=0;
          for(i=1;i<=n;i++) if(need[i]){m=split(dep[i],ds,",");
            for(j=1;j<=m;j++){d=ds[j];
              gsub(/^[ \t]+|[ \t]+$/,"",d); sub(/[ \t]*\(.*/,"",d); sub(/\|.*/,"",d);
              if(d=="") continue
              for(k=1;k<=n;k++) if(name[k]==d && !need[k]){need[k]=1; changed=1}}}}
        for(i=1;i<=n;i++)
          if(auto[i] && !ess[i] && name[i]!="libc" && !need[i])
            printf "%s\t%s\t%s\n", name[i], size[i], root[i]}
    '
}
orphan_list() { orphan_detail_list | cut -f1 | sort -u; }
orphan_remove_one() { # orphan_remove_one <包> <根> --confirm：删前复核仍是该根孤儿
    pkg="$1"; rn="${2:-}"; confirm="${3:-}"
    case "$pkg" in libc|kernel|busybox|base-files) echo "系统包 $pkg 不删。" >&2; return 1;; esac
    if [ "$confirm" != "--confirm" ]; then echo "确认删除走：opkg.sh orphan-remove $pkg $rn --confirm（网页孤儿弹窗行内删）。"; return 0; fi
    is_enabled || { echo "opkg 卡没启用。" >&2; return 1; }
    hit="$(orphan_detail_list | awk -F '\t' -v p="$pkg" -v r="$rn" '$1==p && (r=="" || $3==r){print; exit}')"
    [ -n "$hit" ] || { echo "$pkg 现在不是${rn:+ $rn 根的}孤儿依赖（可能已被依赖或已删），不删。" >&2; return 1; }
    rn="$(printf '%s' "$hit" | cut -f3)"
    set_root_named "$rn"
    [ -f "$(svc_file "$pkg")" ] && svc_disable "$pkg" "$rn"
    echo "清理 $pkg（$rn 根）…"
    run_opkg -d "$rn" remove "$pkg" || return 1
    regen_shortcuts
    echo "已删孤儿依赖 $pkg（$rn 根）。"
}
orphans_clean() {
    list="$(orphan_detail_list)"
    if [ -z "$list" ]; then echo "没有孤儿依赖，不用清理。"; return 0; fi
    echo "孤儿依赖（自动装的、现在没包依赖它们）："
    printf '%s\n' "$list" | awk -F '\t' '{printf "%s（%s 根）\n", $1, $3}'
    if [ "${1:-}" != "--confirm" ]; then
        echo "确认清理走：opkg.sh orphans-clean --confirm（网页「孤儿依赖」弹窗删全部）。系统包/手动装的包不在名单里，不会误删。"
        return 0
    fi
    fail=0
    printf '%s\n' "$list" | while IFS="$(printf '\t')" read -r pkg _sz rn; do
        orphan_remove_one "$pkg" "$rn" --confirm || echo "FAIL $pkg" 
    done > /tmp/ruinyan-orphans-clean.$$
    cat /tmp/ruinyan-orphans-clean.$$
    grep -q '^FAIL ' /tmp/ruinyan-orphans-clean.$$ && fail=1
    rm -f /tmp/ruinyan-orphans-clean.$$
    [ "$fail" = 0 ] && echo "孤儿依赖清理完成。" || { echo "有包没清掉，看上面输出。" >&2; return 1; }
}
lists_mtime() { # 索引最新文件 epoch，没更新过输出 0
    newest=0
    for f in "$ROOT/usr/lib/opkg/lists"/*; do
        [ -f "$f" ] || continue
        m="$(stat -c %Y "$f" 2>/dev/null || echo 0)"
        [ "$m" -gt "$newest" ] 2>/dev/null && newest="$m"
    done
    echo "$newest"
}

upgradable_detail() { # TSV: 包名 当前版本 新版本 根（管全部分区）
    upg="$(run_opkg list-upgradable 2>/dev/null)"
    [ -n "$upg" ] || return 0
    roots_list | while IFS="$(printf '\t')" read -r rn rp; do
        [ -f "$rp/usr/lib/opkg/status" ] || continue
        awk '/^Package: /{pkg=$2} /^Version: /{ver=$2} /^$/{if(pkg!="")printf "%s\t%s\n",pkg,ver; pkg="";ver=""} END{if(pkg!="")printf "%s\t%s\n",pkg,ver}' \
            "$rp/usr/lib/opkg/status" | while IFS="$(printf '\t')" read -r pkg ver; do
            newver="$(printf '%s\n' "$upg" | awk -v p="$pkg" '$1==p{print $NF;exit}')"
            [ -n "$newver" ] && [ "$newver" != "$ver" ] && printf '%s\t%s\t%s\t%s\n' "$pkg" "$ver" "$newver" "$rn"
        done
    done
}
upgrade_all() {
    list="$(upgradable_detail)"
    if [ -z "$list" ]; then echo "已是最新，没有可更新的包。"; return 0; fi
    echo "可更新："; printf '%s\n' "$list" | awk -F '\t' '{printf "%s %s -> %s（%s 根）\n",$1,$2,$3,$4}'
    if [ "${1:-}" != "--confirm" ]; then
        echo "确认全部更新走：opkg.sh upgrade-all --confirm（网页「更新包」弹窗）。"; return 0
    fi
    fail=0
    printf '%s\n' "$list" | while IFS="$(printf '\t')" read -r pkg ver newver rn; do
        echo "更新 $pkg（$rn 根）$ver -> $newver…"
        run_opkg -d "$rn" upgrade "$pkg" || echo "FAIL $pkg"
    done > /tmp/ruinyan-opkg-upgrade.$$
    cat /tmp/ruinyan-opkg-upgrade.$$
    grep -q '^FAIL ' /tmp/ruinyan-opkg-upgrade.$$ && fail=1
    rm -f /tmp/ruinyan-opkg-upgrade.$$
    regen_shortcuts; ram_restore_sync
    [ "$fail" = 0 ] && echo "全部更新完成。" || { echo "有包更新失败，看上面输出。" >&2; return 1; }
}
search_detail() { # TSV: 包名 版本 大小 描述；优先解析本地 lists 索引，不逐包 info
    kw="$1"; ensure_conf
    lists="$ROOT/usr/lib/opkg/lists"
    if ls "$lists"/* >/dev/null 2>&1; then
        { for f in "$lists"/*; do gzip -dc "$f" 2>/dev/null || cat "$f"; echo; done; } | awk -v kw="$kw" '
          function flush(){ if(pkg!=""){ low=tolower(pkg " " desc)
              if(index(low,tolower(kw)) && !seen[pkg]++){
                gsub(/\t/," ",desc); printf "%s\t%s\t%s\t%s\n",pkg,ver,size,desc } }
            pkg="";ver="";size=0;desc="";cur="" }
          /^Package: /{flush(); pkg=$2; cur="Package"; next}
          /^Version: /{ver=$2; cur="Version"; next}
          /^Size: /{size=$2; cur="Size"; next}
          /^Installed-Size: /{if(!size)size=$2; cur="Installed-Size"; next}
          /^Description: /{sub(/^Description: /,""); desc=$0; cur="Description"; next}
          /^ /{if(cur=="Description"){t=$0; sub(/^ +/,"",t); desc=desc " " t} next}
          /^$/{flush(); next}
          {cur=""}
          END{flush()}' 2>/dev/null | head -n 50
        return 0
    fi
    run_opkg find "$kw" 2>/dev/null | head -n 50 | awk -F ' - ' \
        'NF>=2{desc=""; for(i=3;i<=NF;i++)desc=desc (i>3?" - ":"") $i;
          printf "%s\t%s\t0\t%s\n",$1,$2,desc}'
}

# 系统自带同名命令探测：只查系统目录（不算 opkg 独立目录/shim）。
# 自带不等于能用、也不能无脑拦：命中只返回需确认状态，用户确认后
# 带 --force-builtin 再装。包名带 -nossl/-ssl 后缀的（如 mosquitto-nossl
# 装出的命令叫 mosquitto）连同去后缀名一起查。
# 输出 TSV：builtin=<路径>\t<版本可空> 或 builtin=none
builtin_check() { # builtin_check <包名>
    pkg="$1"; names="$pkg"
    case "$pkg" in *-nossl) names="$pkg ${pkg%-nossl}" ;; *-ssl) names="$pkg ${pkg%-ssl}" ;; esac
    for n in $names; do
        for d in ${SYS_BIN_DIRS:-/usr/bin /usr/sbin /bin /sbin}; do
            if [ -x "$d/$n" ]; then
                ver=""
                if [ -f "${SYS_OPKG_STATUS:-/usr/lib/opkg/status}" ]; then
                    ver="$(awk -v p="$n" '/^Package: /{f=($2==p)} f&&/^Version: /{print $2;exit}' "${SYS_OPKG_STATUS:-/usr/lib/opkg/status}" 2>/dev/null)"
                    [ -n "$ver" ] || ver="$(awk -v p="$pkg" '/^Package: /{f=($2==p)} f&&/^Version: /{print $2;exit}' "${SYS_OPKG_STATUS:-/usr/lib/opkg/status}" 2>/dev/null)"
                fi
                printf 'builtin=%s\t%s\n' "$d/$n" "$ver"; return 0
            fi
        done
    done
    echo "builtin=none"
}

case "${1:-status}" in
    status)
        echo "tool=$TOOL"; echo "enabled=$(cfg_get enabled 0)"
        echo "arch=$(feed_arch)"; echo "release=$(cfg_get release 24.10.2)"; echo "root=$ROOT"
        echo "mirror=$(cfg_get mirror official)"; echo "mirror_base=$(mirror_base)"
        echo "lists_mtime=$(lists_mtime)"
        echo "ram_restore=$(cfg_get ram_restore 0)"; echo "ram_restore_count=$(ram_restore_count)"
        if bin="$(find_bin)"; then echo "bin=installed $bin"; ensure_conf
            echo "installed_count=$(run_opkg list-installed 2>/dev/null | grep -vc '^libc -' )"
            run_opkg list-installed 2>/dev/null | head -30
        else echo "bin=missing 去软件包装 opkg"; fi; echo "--- services ---"; svc_list ;;
    enable) kv_set "$CONF" enabled 1; echo "enabled=1" ;;
    disable) svc_stop_all; svc_unregister_boot; kv_set "$CONF" enabled 0; echo "enabled=0（opkg 服务已停、开机登记已摘）" ;;
    update)
        # 可带镜像源参数（网页下拉框选的）：与当前生效不同先换源再更新，相同直接更新
        if [ -n "${2:-}" ]; then
            mirror_valid "$2" || { echo "镜像源不认：$2（official|tuna|bfsu|ustc|aliyun|nju|sjtu）" >&2; exit 2; }
            if [ "$2" != "$(cfg_get mirror official)" ]; then
                kv_set "$CONF" mirror "$2"; ensure_conf; echo "mirror=$2（已切换）"; echo "mirror_base=$(mirror_base)"
            fi
        fi
        is_enabled || { echo "opkg 卡没启用，先启用（默认关）。" >&2; exit 1; }; run_opkg update ;;
    search|find) run_opkg find "${2:?用法: search <关键词>}" | head -50 ;;
    search-detail) search_detail "${2:?用法: search-detail <关键词>}" ;;
    upgradable-detail) upgradable_detail ;;
    upgrade-all) is_enabled || { echo "opkg 卡没启用。" >&2; exit 1; }; upgrade_all "${2:-}" ;;
    list) run_opkg list | head -100 ;;
    list-installed) run_opkg list-installed ;;
    list-installed-detail) # TSV: 包名 版本 服务 运行 自启 大小 新版本 根
        upg="$(run_opkg list-upgradable 2>/dev/null)"
        roots_list | while IFS="$(printf '\t')" read -r rn rp; do
            [ -f "$rp/usr/lib/opkg/status" ] || continue
            awk '/^Package: /{pkg=$2} /^Version: /{ver=$2} /^Installed-Size: /{size=$2} /^$/{if(pkg!="")printf "%s\t%s\t%s\n",pkg,ver,size; pkg="";ver="";size=""} END{if(pkg!="")printf "%s\t%s\t%s\n",pkg,ver,size}' "$rp/usr/lib/opkg/status" | while IFS="$(printf '\t')" read -r pkg ver size; do
                # libc 预置种子（空 list、无实际文件）不进已装列表，依赖判定照旧
                if [ "$pkg" = "libc" ] && [ ! -s "$rp/usr/lib/opkg/info/libc.list" ]; then continue; fi
                svc=0; run=0; boot=0
                svcname="$(awk '{ if (match($0, /(^|\/)etc\/init\.d\/[^\/]+$/)) { n=split($0,a,"/"); print a[n]; exit } }' "$rp/usr/lib/opkg/info/$pkg.list" 2>/dev/null)"
                [ -n "$svcname" ] && svc=1
                [ -n "$svcname" ] && svc_running "$svcname" && run=1
                [ -n "$svcname" ] && svc_enabled "$svcname" && boot=1
                managed="$(use_managed_by "$pkg")"
                if [ -n "$managed" ]; then
                    # 工具托管：状态跟随工具实例，不看 init 服务（没跑不等于已停止）
                    run=0; boot=0
                    mp="$(cat /tmp/ruinyan-router/mqtt.pid 2>/dev/null)"
                    [ -n "$mp" ] && kill -0 "$mp" 2>/dev/null && run=1
                    [ "$(sed -n 's/^enabled=//p' "$CONFIG_DIR/mqtt.conf" 2>/dev/null | tail -1)" = "1" ] && boot=1
                fi
                newver="$(printf '%s\n' "$upg" | awk -v p="$pkg" '$1==p{print $NF;exit}')"
                rr=0; if [ "$rn" = "ram" ] && ram_restore_on && [ -f "$RAM_RESTORE_LIST" ] && awk -F '\t' -v p="$pkg" '$1==p{f=1} END{exit !f}' "$RAM_RESTORE_LIST"; then rr=1; fi
                printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$pkg" "$ver" "$svc" "$run" "$boot" "${size:-0}" "$newver" "$rn" "$rr" "$managed"
            done
        done ;;
    roots) roots_list ;;
    roots-detail) roots_detail ;;
    builtin-check) builtin_check "${2:?用法: builtin-check <包名>}" ;;
    conflict) # conflict <包> <根>：同包已在别的根/依赖已在别的根
        pkg="${2:?}"; want="${3:-data}"; cur="$(pkg_root_name "$pkg")"
        if [ -n "$cur" ] && [ "$cur" != "$want" ]; then echo "conflict=same-pkg $pkg 已装在 $cur 根，装到 $want 会有两份"; exit 3; fi
        deps="$(run_opkg info "$pkg" 2>/dev/null | sed -n 's/^Depends: //p' | head -1 | tr ',' ' ')"
        for d in $deps; do d="${d%%(*}"; rn="$(pkg_root_name "$d")"
            [ -n "$rn" ] && [ "$rn" != "$want" ] && echo "reuse=$d@$rn（依赖已在 $rn 根，跨根复用不重装）"
        done
        echo "conflict=none" ;;
    info) run_opkg info "${2:?用法: info <包名>}" ;;
    compat) compat "${2:?用法: compat <包名>}" ;;
    install)
        is_enabled || { echo "opkg 卡没启用，先启用（默认关）。" >&2; exit 1; }
        pkg="${2:?用法: install <包名> [根] [--force-builtin] [--force-conflict]}"
        dest="data"; force_builtin=0; force_conflict=0
        for a in "${3:-}" "${4:-}" "${5:-}" "${6:-}"; do case "$a" in
            "") ;; --force-builtin) force_builtin=1 ;; --force-conflict) force_conflict=1 ;;
            *) dest="$a" ;; esac; done
        [ -n "$(root_path "$dest")" ] || { echo "根不认：$dest（opkg.sh roots 看可选根）" >&2; exit 2; }
        if [ "$force_conflict" != 1 ]; then
            cur="$(pkg_root_name "$pkg")"
            if [ -n "$cur" ] && [ "$cur" != "$dest" ]; then
                echo "conflict=same-pkg $pkg 已装在 $cur 根，装到 $dest 会有两份。确认要装加 --force-conflict。" >&2; exit 3
            fi
        fi
        # 撞自带命令不无脑拦：自带不等于能用（固件改版个例），
        # 返回需确认状态，网页弹窗/命令行加 --force-builtin 才装。
        # 已在任一根账本里的照旧走升级/冲突逻辑，不重复确认。
        if [ "$force_builtin" != 1 ] && [ -z "$(pkg_root_name "$pkg")" ]; then
            bc="$(builtin_check "$pkg")"
            case "$bc" in
                builtin=none) ;;
                builtin=*)
                    sysbin="$(printf '%s' "$bc" | sed 's/^builtin=//' | cut -f1)"
                    sysver="$(printf '%s' "$bc" | cut -f2)"
                    if [ -n "$sysver" ]; then
                        echo "need-confirm=builtin pkg=$pkg version=$sysver path=$sysbin" >&2
                        echo "系统里已有 $pkg（$sysver，$sysbin），再装一份到所选位置会和系统版并存，确定装吗？确认后加 --force-builtin 再运行。" >&2
                    else
                        echo "need-confirm=builtin pkg=$pkg path=$sysbin" >&2
                        echo "系统里已有 $pkg（$sysbin），再装一份到所选位置会和系统版并存，确定装吗？确认后加 --force-builtin 再运行。" >&2
                    fi
                    exit 4 ;;
            esac
        fi
        c="$(compat "$pkg")"; echo "$c"
        case "$c" in compat=no*) echo "已拦下：这个包本机用不了。" >&2; exit 1 ;; esac
        run_opkg -d "$dest" install "$pkg" && { regen_shortcuts; ram_restore_sync; [ -f "$(svc_file "$pkg")" ] && echo "服务包：opkg.sh service enable $pkg 登记开机自启（默认不自启）"; svc_list | head -20; } ;;
    remove) # remove <包> [--autoremove] [--purge-conffiles] 默认保留配置
        is_enabled || { echo "opkg 卡没启用。" >&2; exit 1; }
        pkg="${2:?用法: remove <包名> [--autoremove] [--purge-conffiles]}"; shift 2
        autoremove=0; purge=0; rmroot=""
        for a in "$@"; do case "$a" in
            "") ;;
            --autoremove) autoremove=1 ;;
            --purge-conffiles) purge=1 ;;
            --root=*) rmroot="${a#--root=}" ;;
            *) echo "未知参数：$a（--autoremove|--purge-conffiles|--root=<根>）" >&2; exit 2 ;;
        esac; done
        if [ -n "$rmroot" ]; then set_root_named "$rmroot"; else set_root_for_pkg "$pkg"; rmroot="$(pkg_root_name "$pkg")"; fi
        conffiles=""
        [ "$purge" = 1 ] && [ -f "$ROOT/usr/lib/opkg/info/$pkg.conffiles" ] && conffiles="$(cat "$ROOT/usr/lib/opkg/info/$pkg.conffiles")"
        [ -f "$(svc_file "$pkg")" ] && svc_disable "$pkg" "$rmroot"
        if [ -n "$rmroot" ]; then
            if [ "$autoremove" = 1 ]; then run_opkg -d "$rmroot" remove --autoremove "$pkg"; else run_opkg -d "$rmroot" remove "$pkg"; fi
        elif [ "$autoremove" = 1 ]; then run_opkg remove --autoremove "$pkg"; else run_opkg remove "$pkg"; fi || exit 1
        if [ "$purge" = 1 ]; then
            printf '%s\n' "$conffiles" | while IFS= read -r cf; do
                case "$cf" in /etc/*|/usr/etc/*) rm -f "$ROOT$cf" && echo "已清配置 $cf" ;; esac
            done
        else echo "配置保留（conffiles 没动）。"; fi
        regen_shortcuts; ram_restore_sync; ram_restore_forget "$pkg"
        if [ "$autoremove" != 1 ]; then o="$(orphan_list)"; [ -n "$o" ] && { echo "卸载后有孤儿依赖（自动装的、没包依赖了）："; printf '%s\n' "$o"; echo "确认清理：网页「孤儿依赖」弹窗，或 opkg.sh orphans-clean --confirm。"; }; fi; true ;;
    orphans) orphan_list ;;
    orphans-detail) orphan_detail_list ;;
    orphan-remove) orphan_remove_one "${2:?用法: orphan-remove <包> [根] --confirm}" "${3:-}" "${4:-}" ;;
    orphans-clean) is_enabled || { echo "opkg 卡没启用。" >&2; exit 1; }; orphans_clean "${2:-}" ;;
    upgrade) is_enabled || { echo "opkg 卡没启用。" >&2; exit 1; }
        if [ -n "${3:-}" ]; then run_opkg -d "$3" upgrade "${2:-}" && regen_shortcuts && ram_restore_sync
        else run_opkg upgrade "${2:-}" && regen_shortcuts && ram_restore_sync; fi ;;
    set-release) kv_set "$CONF" release "${2:?用法: set-release <版本如24.10.2>}"; echo "release=$2" ;;
    set-mirror)
        mirror_valid "${2:-}" || { echo "镜像源不认：$2（official|tuna|bfsu|ustc|aliyun|nju|sjtu）" >&2; exit 2; }
        kv_set "$CONF" mirror "$2"; ensure_conf; echo "mirror=$2"; echo "mirror_base=$(mirror_base)" ;;
    mirror-update)
        mirror_valid "${2:-}" || { echo "镜像源不认：$2（official|tuna|bfsu|ustc|aliyun|nju|sjtu）" >&2; exit 2; }
        kv_set "$CONF" mirror "$2"; ensure_conf; echo "mirror=$2"; echo "mirror_base=$(mirror_base)"
        is_enabled || { echo "镜像已保存；opkg 卡没启用，先启用再更新源。" >&2; exit 1; }
        run_opkg update ;;
    set-arch) kv_set "$CONF" arch "${2:?用法: set-arch <feed架构>}"; echo "arch=$2" ;;
    set-target) kv_set "$CONF" target "${2:?用法: set-target <target路径>}"; echo "target=$2" ;;
    use-status) # 已装包通用使用状态：有 init 脚本看进程
        p="${2:?用法: use-status <包名>}"; run_opkg status "$p" | head -8
        ls "$ROOT/etc/init.d/" 2>/dev/null | head -20 ;;
    use-start|use-stop)
        p="${2:?用法: use-start <包名> [根]}"; USE_ROOT="${3:-}" use_pkg_check "$p" || exit $?
        sn="$(use_svc_name "$p")"; [ -n "$sn" ] || { echo "$p 没有常驻服务（文件清单里没 init 脚本）。" >&2; exit 1; }
        mg="$(use_managed_by "$p")"
        [ -n "$mg" ] && { echo "$p 的服务由 $mg 工具管理，去对应工具卡启停，这里不双头控制。" >&2; exit 1; }
        if [ "$1" = "use-start" ]; then svc_start "$sn" "${3:-}"; else svc_stop "$sn" "${3:-}"; fi ;;
    use-probe) USE_ROOT="${3:-}" use_probe "${2:?用法: use-probe <包名> [根]}" ;;
    use-conf-get) [ $# -ge 3 ] || { echo "用法: use-conf-get <包名> <相对路径> [根]" >&2; exit 2; }; USE_ROOT="${4:-}" use_conf_get "$2" "$3" ;;
    use-conf-set) [ $# -ge 4 ] || { echo "用法: use-conf-set <包名> <相对路径> <base64> [根]" >&2; exit 2; }; USE_ROOT="${5:-}" use_conf_set "$2" "$3" "$4" ;;
    use-run) [ $# -ge 3 ] || { echo "用法: use-run <包名> <命令名> [子命令或-] [参数串] [根]" >&2; exit 2; }; USE_ROOT="${6:-}" use_run "$2" "$3" "${4:--}" "${5:-}" ;;
    use-log) USE_ROOT="${3:-}" use_log "${2:?用法: use-log <包名> [根]}" ;;
    service)
        sub="${2:-list}"; name="${3:-}"
        case "$sub" in
            list) svc_list ;;
            status) [ -n "$name" ] && svc_list | grep "^$name " || svc_list ;;
            enable) svc_enable "$name" "${4:-}" ;;
            boot-on) svc_boot_on "$name" "${4:-}" ;;
            boot-off) svc_boot_off "$name" "${4:-}" ;;
            disable) svc_disable "$name" "${4:-}" ;;
            start) svc_start "$name" "${4:-}" ;;
            stop) svc_stop "$name" "${4:-}" ;;
            restart) svc_stop "$name" "${4:-}"; svc_start "$name" "${4:-}" ;;
            *) echo "用法: opkg.sh service list|status [名]|enable|disable|start|stop|restart <名>" >&2; exit 2 ;;
        esac ;;
    ram-restore-on) kv_set "$CONF" ram_restore 1
        if ! ram_etc_mount; then kv_set "$CONF" ram_restore 0; echo "etc 挂不上，开关没启用。" >&2; exit 1; fi
        ram_restore_sync; svc_register_boot
        echo "ram_restore=1（重启后按清单重新下载到 RAM、etc 持久，已登记 $(ram_restore_count) 个包）" ;;
    ram-restore-off)
        ram_etc_migrate_off || exit 1
        kv_set "$CONF" ram_restore 0
        [ -s "$SVC_REG" ] || svc_unregister_boot
        echo "ram_restore=0（停开机恢复、配置迁回 RAM 重启丢，当前 RAM 包不卸载）" ;;
    ram-restore-status) echo "ram_restore=$(cfg_get ram_restore 0)"; echo "ram_restore_count=$(ram_restore_count)"
        [ -f "$RAM_RESTORE_LIST" ] && cat "$RAM_RESTORE_LIST" ;;
    ram-restore-boot) ram_restore_boot; echo "ram-restore-boot done（日志 $RAM_RESTORE_LOG）" ;;
    ram-etc-prune) ram_etc_prune "${2:-}" ;;
    boot) ( ram_restore_boot ) & svc_boot ;;
    *) echo "用法: opkg.sh status|enable|disable|update|search <词>|list|list-installed|info <包>|compat <包>|install <包>|remove <包>|orphans|orphans-detail|orphan-remove <包> [根] --confirm|orphans-clean [--confirm]|search-detail <词>|roots-detail|upgrade [包]|set-release|set-mirror|mirror-update|set-arch|set-target|use-status|use-start|use-stop|use-probe <包>|use-conf-get <包> <路径>|use-conf-set <包> <路径> <base64>|use-run <包> <命令> [子命令] [参数]|use-log <包>|service list|enable|disable|boot-on|boot-off|start|stop|restart|boot" >&2; exit 2 ;;
esac
