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
    rel="$(cfg_get release 24.10.2)"; arch="$(feed_arch)"; tgt="$(target_path)"
    base="$(mirror_base)/releases/$rel"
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
svc_file() { printf '%s/etc/init.d/%s\n' "$ROOT" "$1"; }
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
    name="$1"; svc_valid "$name" || { echo "服务名不合法" >&2; return 2; }
    c="$(svc_compat "$name")"; case "$c" in no*) echo "$name 兼容不了：${c#no }" >&2; return 1;; esac
    svc_running "$name" && { echo "$name 已在运行 pid=$(svc_pid "$name")"; return 0; }
    runner="$(svc_gen_runner "$name")"
    PATH="$(svc_env_path)" LD_LIBRARY_PATH="$ROOT/usr/lib:$ROOT/lib" sh "$runner" start
}
svc_stop() {
    name="$1"; svc_valid "$name" || { echo "服务名不合法" >&2; return 2; }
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
    command -v "${UCI_BIN:-uci}" >/dev/null 2>&1 && {
        "${UCI_BIN:-uci}" -q delete firewall.ruinyan_opkg_services >/dev/null 2>&1
        "${UCI_BIN:-uci}" commit firewall >/dev/null 2>&1; }
    rm -f "$CONFIG_DIR/boot-opkg-services.sh"
}
svc_enable() {
    name="$1"; svc_valid "$name" || { echo "服务名不合法" >&2; return 2; }
    is_enabled || { echo "opkg 卡没启用，先启用（默认关）。" >&2; return 1; }
    c="$(svc_compat "$name")"; case "$c" in no*) echo "$name 兼容不了：${c#no }" >&2; return 1;; esac
    mkdir -p "$DATA_DIR"; touch "$SVC_REG"
    svc_enabled "$name" || echo "$name" >> "$SVC_REG"
    svc_register_boot
    echo "$name 已登记开机自启（START=$(svc_start_order "$name")，${c#* }）"
    svc_start "$name"
}
svc_boot_on() { # 只登记开机自启不拉起，网页勾选实时生效
    name="$1"; svc_valid "$name" || { echo "服务名不合法" >&2; return 2; }
    is_enabled || { echo "opkg 卡没启用，先启用（默认关）。" >&2; return 1; }
    c="$(svc_compat "$name")"; case "$c" in no*) echo "$name 兼容不了：${c#no }" >&2; return 1;; esac
    mkdir -p "$DATA_DIR"; touch "$SVC_REG"; svc_enabled "$name" || echo "$name" >> "$SVC_REG"
    svc_register_boot; echo "$name 开机自启已开（当前运行状态不变）"
}
svc_boot_off() { # 只摘开机登记不停当前服务
    name="$1"; svc_valid "$name" || { echo "服务名不合法" >&2; return 2; }
    [ -f "$SVC_REG" ] && { grep -vx "$name" "$SVC_REG" > "$SVC_REG.tmp" || true; mv "$SVC_REG.tmp" "$SVC_REG"; }
    [ -s "$SVC_REG" ] || svc_unregister_boot
    echo "$name 开机自启已关（当前运行状态不变）"
}
svc_disable() {
    name="$1"; svc_stop "$name"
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

case "${1:-status}" in
    status)
        echo "tool=$TOOL"; echo "enabled=$(cfg_get enabled 0)"
        echo "arch=$(feed_arch)"; echo "release=$(cfg_get release 24.10.2)"; echo "root=$ROOT"
        echo "mirror=$(cfg_get mirror official)"; echo "mirror_base=$(mirror_base)"
        if bin="$(find_bin)"; then echo "bin=installed $bin"; ensure_conf
            echo "installed_count=$(run_opkg list-installed 2>/dev/null | wc -l)"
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
    list) run_opkg list | head -100 ;;
    list-installed) run_opkg list-installed ;;
    list-installed-detail) # TSV: 包名 版本 有服务 运行中 开机自启（网页对话框列表用）
        run_opkg list-installed 2>/dev/null | while IFS= read -r line; do
            pkg="${line%% - *}"; ver="${line#* - }"; [ "$ver" = "$line" ] && ver=""
            svc=0; run=0; boot=0
            [ -f "$(svc_file "$pkg")" ] && svc=1
            svc_running "$pkg" && run=1
            svc_enabled "$pkg" && boot=1
            printf '%s\t%s\t%s\t%s\t%s\n' "$pkg" "$ver" "$svc" "$run" "$boot"
        done ;;
    info) run_opkg info "${2:?用法: info <包名>}" ;;
    compat) compat "${2:?用法: compat <包名>}" ;;
    install)
        is_enabled || { echo "opkg 卡没启用，先启用（默认关）。" >&2; exit 1; }
        pkg="${2:?用法: install <包名>}"
        c="$(compat "$pkg")"; echo "$c"
        case "$c" in compat=no*) echo "已拦下：这个包本机用不了。" >&2; exit 1 ;; esac
        run_opkg install "$pkg" && { [ -f "$(svc_file "$pkg")" ] && echo "服务包：opkg.sh service enable $pkg 登记开机自启（默认不自启）"; svc_list | head -20; } ;;
    remove) is_enabled || { echo "opkg 卡没启用。" >&2; exit 1; }; [ -f "$(svc_file "${2:-}")" ] && svc_disable "$2"; run_opkg remove "${2:?用法: remove <包名>}" ;;
    upgrade) is_enabled || { echo "opkg 卡没启用。" >&2; exit 1; }; run_opkg upgrade "${2:-}" && regen_shortcuts ;;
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
    use-start) svc_start "${2:?用法: use-start <包名>}" ;;
    use-stop) svc_stop "${2:?用法: use-stop <包名>}" ;;
    service)
        sub="${2:-list}"; name="${3:-}"
        case "$sub" in
            list) svc_list ;;
            status) [ -n "$name" ] && svc_list | grep "^$name " || svc_list ;;
            enable) svc_enable "$name" ;;
            boot-on) svc_boot_on "$name" ;;
            boot-off) svc_boot_off "$name" ;;
            disable) svc_disable "$name" ;;
            start) svc_start "$name" ;;
            stop) svc_stop "$name" ;;
            restart) svc_stop "$name"; svc_start "$name" ;;
            *) echo "用法: opkg.sh service list|status [名]|enable|disable|start|stop|restart <名>" >&2; exit 2 ;;
        esac ;;
    boot) svc_boot ;;
    *) echo "用法: opkg.sh status|enable|disable|update|search <词>|list|list-installed|info <包>|compat <包>|install <包>|remove <包>|upgrade [包]|set-release|set-mirror|mirror-update|set-arch|set-target|use-status|use-start|use-stop|service list|enable|disable|boot-on|boot-off|start|stop|restart|boot" >&2; exit 2 ;;
esac
