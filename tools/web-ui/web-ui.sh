#!/bin/sh
# RuiNyanRouter 网页管理界面：轻量静态页 + busybox httpd CGI 小接口。
# 安装后默认开（仅此项例外，其他工具仍默认关），可手动 disable；
# 开机自启走 UCI firewall include（enable/start 时登记、disable 时摘）；
# 只绑局域网与 tailnet 地址，不绑 0.0.0.0；
# 要登录，默认密码 ruinyan（网页配置页改密码验旧密码；忘了密码
# SSH 里 reset-password 一键回默认）；端口默认 18080（配置页或
# set-port 可改），启动前检测占用、被占自动顺延找空闲端口并明说
# 实际端口，不跟官方界面打架。SSH 里 enable 后 start 即可。hosts/提醒通道逻辑与
# 网页共用 config-lib.sh。
set -u
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SELF_DIR/../.." 2>/dev/null && pwd)"
# 持久目录按安装位置走：装哪用哪（Padavan /etc/storage、梅林 /jffs 等），
# /data 旧装法保持不变；写不进的目录不用。
if [ -z "${RUINYAN_ROUTER_CONFIG:-}" ] && [ ! -w /data ] && [ -w "$ROOT_DIR" ]; then
    CONFIG_DIR="$ROOT_DIR/config"
else
    CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
fi
CONFIG="$CONFIG_DIR/web-ui.conf"
STATE_DIR="${RUINYAN_ROUTER_WEB_STATE:-/tmp/ruinyan-router}"
# 会话在 /data 持久目录（与 api.sh 同口径），重启/停网页不踢登录；
# 只有 reset-password / 关只读才清对应会话。旧 /tmp 一并清防残留。
if [ -n "${RUINYAN_ROUTER_SESSION_STATE:-}" ]; then
    SESSION_STATE_DIR="$RUINYAN_ROUTER_SESSION_STATE"
elif [ -n "${RUINYAN_ROUTER_WEB_STATE:-}" ]; then
    SESSION_STATE_DIR="$RUINYAN_ROUTER_WEB_STATE"
else
    SESSION_STATE_DIR="${RUINYAN_ROUTER_STATE:-$(dirname "$CONFIG_DIR")/state}/web"
fi
PID_FILE="$STATE_DIR/web-ui.pid"
PORT_DEFAULT=18080

cfg_get() { # cfg_get <键> <默认>
    if [ -f "$CONFIG" ]; then
        v="$(sed -n "s/^$1=//p" "$CONFIG" | tail -n 1)"
        [ -n "$v" ] && { printf '%s\n' "$v"; return; }
    fi
    printf '%s\n' "$2"
}
cfg_set() { # cfg_set <键> <值>
    mkdir -p "$CONFIG_DIR" || return 1
    tmp="$CONFIG.tmp.$$"
    if [ -f "$CONFIG" ]; then grep -v "^$1=" "$CONFIG" > "$tmp" || true; else : > "$tmp"; fi
    printf '%s=%s\n' "$1" "$2" >> "$tmp"
    chmod 600 "$tmp"; mv "$tmp" "$CONFIG"; chmod 600 "$CONFIG"
}
sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then printf '%s' "$1" | sha256sum | awk '{print $1}';
    elif command -v openssl >/dev/null 2>&1; then printf '%s' "$1" | openssl dgst -sha256 | awk '{print $NF}';
    else echo "缺 sha256sum/openssl，没法存密码哈希" >&2; return 1; fi
}
# 只许私网/tailnet 地址：10/8、172.16/12、192.168/16、100.64/10
is_private_ip() {
    case "$1" in
        10.*|192.168.*) return 0 ;;
        172.1[6-9].*|172.2[0-9].*|172.3[01].*) return 0 ;;
        100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) return 0 ;;
        *) return 1 ;;
    esac
}
detect_lan_ip() {
    ip="$(uci -q get network.lan.ipaddr 2>/dev/null || true)"
    [ -n "$ip" ] && { printf '%s\n' "$ip"; return; }
    ip route 2>/dev/null | awk '/default/{print $3; exit}'
}
detect_tailnet_ip() {
    ip -4 addr 2>/dev/null | awk '/inet 100\./{sub(/\/.*/,"",$2); print $2; exit}'
}

valid_web_port() {
    case "$1" in ''|*[!0-9]*) return 1 ;; esac
    [ "$1" -ge 1024 ] && [ "$1" -le 65535 ]
}
port_in_use() { # port_in_use <端口>：有进程在监听返回 0
    if command -v netstat >/dev/null 2>&1; then
        netstat -tln 2>/dev/null | awk -v p=":$1" '$4 ~ p"$" {f=1} END{exit !f}'
    elif command -v ss >/dev/null 2>&1; then
        ss -tln 2>/dev/null | awk -v p=":$1" '$4 ~ p"$" {f=1} END{exit !f}'
    else
        return 1
    fi
}
# 自己已在跑的实际端口（状态文件记的端口仍被监听才算），没跑回空
own_running_port() {
    p="$(cat "$STATE_DIR/web-ui.port" 2>/dev/null || true)"
    [ -n "$p" ] && port_in_use "$p" || return 0
    # 状态文件可能残留、端口已被别的进程占了：能看到监听 PID 时
    # 核对是不是 httpd，不是就不算自己在跑（照常顺延启动）
    pid="$(netstat -tlnp 2>/dev/null | awk -v q=":$p" '$4 ~ q"$" {v=$NF; sub(/\/.*/,"",v); print v; exit}')"
    case "$pid" in ''|*[!0-9]*) printf '%s\n' "$p"; return 0 ;; esac
    if tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | grep -q 'httpd'; then
        printf '%s\n' "$p"
    fi
}
# pick_free_port <起始端口>：从起始往后最多顺延 20 个找空闲
pick_free_port() {
    p="$1"; end=$((p + 20)); [ "$end" -gt 65535 ] && end=65535
    while [ "$p" -le "$end" ]; do
        port_in_use "$p" || { printf '%s\n' "$p"; return 0; }
        p=$((p + 1))
    done
    return 1
}

# hosts/提醒通道与网页共用一份逻辑；lib 缺失时基础命令照常，
# 相关子命令明确报错。
LIB="$SELF_DIR/config-lib.sh"
[ -f "$LIB" ] || LIB="/data/ruinyan-router/web-ui/config-lib.sh"
HAVE_LIB=0
if [ -f "$LIB" ]; then
    # shellcheck disable=SC1090
    . "$LIB" && HAVE_LIB=1
fi
need_lib() {
    [ "$HAVE_LIB" = "1" ] || { echo "config-lib.sh 缺失，重新部署 web-ui 目录" >&2; exit 1; }
}

usage() {
    cat <<EOF
用法: web-ui.sh <命令>
  status          状态（启用/端口/绑定/是否在跑）
  enable          启用（默认关，启用后才能 start；同时写入
                  ruinyan.home 映射指向局域网 IP 并挂 dnsmasq）
  disable [--remove-home|--keep-home]
                  关闭并停掉；默认保留 ruinyan.home 映射，
                  --remove-home 同时移除我们的映射条目
  home-host [status|ensure|remove]
                  看/写入/移除 ruinyan.home 映射（局域网打开方式；
                  Tailscale 侧用 MagicDNS 名/tailnet IP 同端口）
  set-password    修改登录密码（默认 ruinyan；交互输入，或 WEB_UI_PASSWORD 环境变量）
  set-readonly-password
                  设置只读密码（只能看不能改；交互输入，或 WEB_UI_READONLY_PASSWORD）
  disable-readonly
                  关闭只读账号并踢掉只读会话
  wizard-reset    重新打开首次设置向导（下次管理员登录弹出）
  reset-password  忘了密码时一键重置回默认 ruinyan（SSH root 兜底，
                  不验旧密码；重置后登录请马上在配置页改掉）
  hosts-show      看当前 hosts 与是否已挂载 dnsmasq
  hosts-apply     校验并挂载 hosts 到 dnsmasq（网页保存没挂上时 SSH 补挂）
  hosts-rollback  回滚 hosts 到最近一份备份
  notify-test <通道>                 测试发送提醒通道（webhook/telegram/pushplus/qq/discord/clawbot/wecom/dingtalk/feishu/bark/email）
  set-port <端口> 改端口（1024-65535，配置页也能改；重启后生效）
  start           启动（只绑局域网+tailnet，端口默认 $PORT_DEFAULT，
                  被占用自动顺延找空闲端口并明说实际端口）
  stop            停掉
  tick            cron 用：api.sh 执行位自愈（丢了补 755，没丢静默）
EOF
}

# enable/start 时确保 ruinyan.home 映射；冲突/没挂上只明说不拦网页。
# 参数为实际生效端口（start 顺延后/已运行的实际端口），没给用配置端口；
# 显示完整地址：局域网 IP、ruinyan.home、MagicDNS、tailnet IP。
ensure_home_host() {
    port="${1:-$(cfg_get port $PORT_DEFAULT)}"
    if [ "$HAVE_LIB" != "1" ]; then
        echo "config-lib.sh 缺失，ruinyan.home 映射没写（网页仍可用 IP 打开）"
        return 0
    fi
    home_host_ensure || true
    lan_ip="$(home_host_lan_ip)"
    echo "局域网域名（内网用）:"
    echo "http://ruinyan.home:$port/"
    if [ -n "$lan_ip" ]; then
        echo "局域网地址（内网用）:"
        echo "http://$lan_ip:$port/"
    fi
    ts_info="$(home_host_tailnet_info)"
    ts_dns="$(printf '%s' "$ts_info" | cut -f1)"
    ts_ip="$(printf '%s' "$ts_info" | cut -f2)"
    ts_subnet="$(printf '%s' "$ts_info" | cut -f3)"
    if [ -n "$ts_dns" ]; then
        echo "tailnet 地址（外网装 Tailscale 用，MagicDNS）:"
        echo "http://$ts_dns:$port/"
    fi
    if [ -n "$ts_ip" ]; then
        echo "tailnet IP（外网装 Tailscale 用）:"
        echo "http://$ts_ip:$port/"
    fi
    if [ -n "$ts_dns" ] || [ -n "$ts_ip" ]; then
        echo "外网装对应平台 Tailscale 客户端，登同一账号后用 tailnet 地址打开；内网不用 tailnet 地址。"
        if [ "$ts_subnet" = "yes" ] && [ -n "$lan_ip" ]; then
            echo "子网路由已生效，外网经 Tailscale 用局域网地址也行:"
            echo "http://$lan_ip:$port/"
        fi
    fi
    # 没装 Tailscale 就只展示局域网 IP+域名，不硬凑 tailnet 地址、不提外网
}

# api.sh 执行位自愈：手动部署覆盖运行中文件会把执行位带成 644，
# uhttpd CGI 全 403、登录报「连不上路由器接口」。tick 每 5 分钟
# 检查一次，丢了才补（没丢不写盘不刷日志）；www 父目录同理，
# uhttpd 降权 nobody 需可穿越。
other_x() { # other_x <路径>：其他人有执行/穿越位返回 0
    _m="$(stat -c %a "$1" 2>/dev/null || true)"
    case "$_m" in ''|*[!0-9]*) [ -x "$1" ]; return ;; esac
    case "${_m#${_m%?}}" in 1|3|5|7) return 0 ;; *) return 1 ;; esac
}
heal_web_perms() {
    _api="$SELF_DIR/www/cgi-bin/api.sh"
    if [ -f "$_api" ] && ! other_x "$_api"; then
        chmod 755 "$_api" 2>/dev/null || true
    fi
    for _d in "$SELF_DIR" "$SELF_DIR/www" "$SELF_DIR/www/cgi-bin"; do
        if [ -d "$_d" ] && ! other_x "$_d"; then
            chmod a+rx "$_d" 2>/dev/null || true
        fi
    done
}
CRONTAB_FILE="${RUINYAN_CRONTAB_FILE:-/etc/crontabs/root}"
cron_tick_sync() { # cron_tick_sync <on|off>：挂/摘自愈 tick 行，只动带标记的行
    _marker='# RuiNyanRouter tool:web-ui'
    # 已挂好就不重写 crontab（tick 每 5 分钟跑，防磨闪存）
    if [ "$1" = "on" ] && [ -f "$CRONTAB_FILE" ] \
        && grep -qF "sh $SELF_DIR/web-ui.sh tick" "$CRONTAB_FILE" 2>/dev/null; then
        return 0
    fi
    [ -f "$CRONTAB_FILE" ] || [ "$1" = "on" ] || return 0
    mkdir -p "$(dirname "$CRONTAB_FILE")" 2>/dev/null || return 0
    [ -f "$CRONTAB_FILE" ] || : > "$CRONTAB_FILE" 2>/dev/null || return 0
    _tmp="$CRONTAB_FILE.ruinyan-tmp.$$"
    grep -vF "$_marker" "$CRONTAB_FILE" > "$_tmp" 2>/dev/null || true
    if [ "$1" = "on" ]; then
        printf '*/5 * * * * sh %s/web-ui.sh tick >/dev/null 2>&1 %s\n' "$SELF_DIR" "$_marker" >> "$_tmp"
    fi
    cat "$_tmp" > "$CRONTAB_FILE" 2>/dev/null || true
    rm -f "$_tmp"
}

register_autostart() {
    # UCI firewall include 开机拉起（与 router-ssh 同机制）；wrapper 放
    # 持久 CONFIG_DIR，指向本脚本 boot。没 uci 就明说不假装已自启。
    mkdir -p "$CONFIG_DIR" || return 1
    wrapper="$CONFIG_DIR/boot-web-ui.sh"
    printf '#!/bin/sh\nexec sh %s/web-ui.sh boot\n' "$SELF_DIR" > "$wrapper.tmp.$$" \
        && chmod 700 "$wrapper.tmp.$$" && mv "$wrapper.tmp.$$" "$wrapper" || return 1
    if command -v uci >/dev/null 2>&1; then
        uci set firewall.ruinyan_web_ui=include >/dev/null 2>&1 \
            && uci set firewall.ruinyan_web_ui.path="$wrapper" >/dev/null 2>&1 \
            && uci set firewall.ruinyan_web_ui.enabled=1 >/dev/null 2>&1 \
            && uci commit firewall >/dev/null 2>&1 \
            && echo "开机自启已登记（UCI include firewall.ruinyan_web_ui）。" \
            || echo "开机自启登记失败（uci 写不进），重启后需手动 start。" >&2
    else
        echo "本机没有 uci：开机自启没登记，重启后手动 web-ui.sh start。" >&2
    fi
    cron_tick_sync on
}
unregister_autostart() {
    if command -v uci >/dev/null 2>&1; then
        uci -q delete firewall.ruinyan_web_ui >/dev/null 2>&1 && uci commit firewall >/dev/null 2>&1
        echo "开机自启已摘（UCI include firewall.ruinyan_web_ui）。"
    fi
    rm -f "$CONFIG_DIR/boot-web-ui.sh"
    cron_tick_sync off
}

case "${1:-status}" in
    boot)
        # 开机钩子：默认开就拉起（start 内含 hosts 挂载核查），
        # 手动关过的不拉；失败明说不假装运行。
        if [ "$(cfg_get enabled 1)" != "1" ]; then
            echo "网页界面已被手动关闭，开机不拉起。"; exit 0
        fi
        if [ -n "$(own_running_port)" ]; then
            echo "网页界面已在运行。"; ensure_home_host "$(own_running_port)"; exit 0
        fi
        # 开机时 LAN/tailnet 可能还没就绪，短重试几次
        n=0
        while [ "$n" -lt 6 ]; do
            if "$0" start; then exit 0; fi
            n=$((n+1)); sleep 5
        done
        echo "网页界面开机拉起失败：看日志，手动 web-ui.sh start 重试。" >&2
        exit 1
        ;;
    status)
        echo "enabled=$(cfg_get enabled 1)"
        echo "port=$(cfg_get port $PORT_DEFAULT)"
        actual="$(own_running_port)"
        echo "actual_port=${actual:-$(cfg_get port $PORT_DEFAULT)}"
        echo "password_set=$([ -n "$(cfg_get password_sha256 '')" ] && echo yes || echo no)"
        echo "readonly_enabled=$([ -n "$(cfg_get readonly_password_sha256 '')" ] && echo yes || echo no)"
        echo "wizard_done=$(cfg_get wizard_done unknown)"
        if [ -n "$actual" ]; then echo "running=yes"; else echo "running=no"; fi
        if [ "$HAVE_LIB" = "1" ]; then
            hh="$(home_host_state)"
            echo "home_host=ruinyan.home"
            echo "home_host_state=$(printf '%s' "$hh" | cut -f1)"
            echo "lan_ip=$(printf '%s' "$hh" | cut -f2)"
            echo "lan_url=http://ruinyan.home:${actual:-$(cfg_get port $PORT_DEFAULT)}/"
            ts_info="$(home_host_tailnet_info)"
            ts_dns="$(printf '%s' "$ts_info" | cut -f1)"
            ts_ip="$(printf '%s' "$ts_info" | cut -f2)"
            [ -n "$ts_dns" ] && echo "tailscale_url=http://$ts_dns:${actual:-$(cfg_get port $PORT_DEFAULT)}/"
            [ -z "$ts_dns" ] && [ -n "$ts_ip" ] && echo "tailscale_url=http://$ts_ip:${actual:-$(cfg_get port $PORT_DEFAULT)}/"
            ts_subnet="$(printf '%s' "$ts_info" | cut -f3)"
            [ -n "$ts_subnet" ] && echo "subnet_route=$ts_subnet"
        fi
        true
        ;;
    set-port)
        need_lib
        set_web_port "${2:-}" || exit 1
        actual="$(own_running_port)"
        [ -n "$actual" ] && echo "当前还在跑实际端口 $actual，stop 再 start 后换新端口。"
        true
        ;;
    enable)
        cfg_set enabled 1
        echo "已启用。start 后用默认密码 ruinyan 登录，按需 set-password 修改。"
        register_autostart
        ensure_home_host
        ;;
    disable)
        remove_home=0
        case "${2:-}" in
            ""|--keep-home) ;;
            --remove-home) remove_home=1 ;;
            *) echo "用法: web-ui.sh disable [--remove-home|--keep-home]" >&2; exit 2 ;;
        esac
        cfg_set enabled 0
        unregister_autostart
        "$0" stop >/dev/null 2>&1 || true
        echo "已关闭。"
        if [ "$remove_home" = "1" ]; then
            need_lib
            home_host_remove; rc=$?
            [ "$rc" = "0" ] || [ "$rc" = "2" ] || exit 1
        else
            echo "ruinyan.home 映射保留（再启用不用重写）；要移除跑 disable --remove-home 或 home-host remove。"
        fi
        ;;
    home-host)
        need_lib
        case "${2:-status}" in
            status)
                hh="$(home_host_state)"
                echo "ruinyan.home 状态: $(printf '%s' "$hh" | cut -f1)"
                echo "局域网 IP: $(printf '%s' "$hh" | cut -f2)"
                echo "我们的 hosts: $(printf '%s' "$hh" | cut -f3)"
                echo "米家 hosts: $(printf '%s' "$hh" | cut -f4)"
                if hosts_applied; then echo "dnsmasq 挂载: 已挂载"; else echo "dnsmasq 挂载: 未挂载"; fi
                port="$(cfg_get port $PORT_DEFAULT)"
                echo "局域网域名（内网用）:"
                echo "http://ruinyan.home:$port/"
                ts_info="$(home_host_tailnet_info)"
                ts_dns="$(printf '%s' "$ts_info" | cut -f1)"
                ts_ip="$(printf '%s' "$ts_info" | cut -f2)"
                ts_subnet="$(printf '%s' "$ts_info" | cut -f3)"
                if [ -n "$ts_dns" ]; then echo "tailnet 地址（外网装 Tailscale 用，MagicDNS）:"; echo "http://$ts_dns:$port/"; fi
                if [ -n "$ts_ip" ]; then echo "tailnet IP（外网装 Tailscale 用）:"; echo "http://$ts_ip:$port/"; fi
                if [ -n "$ts_dns" ] || [ -n "$ts_ip" ]; then echo "外网装对应平台 Tailscale 客户端，登同一账号后用 tailnet 地址打开；内网不用 tailnet 地址。"; fi
                if [ -n "$ts_dns" ] || [ -n "$ts_ip" ]; then
                    echo "ruinyan.home 经 tailnet 打开需 Tailscale 后台 Split DNS 把 home 域指向路由器 DNS 且子网路由已批准（子网路由广播: ${ts_subnet:-未知}）。"
                fi
                ;;
            ensure) home_host_ensure; rc=$?; [ "$rc" = "0" ] || exit 1 ;;
            remove) home_host_remove; rc=$?; [ "$rc" = "0" ] || [ "$rc" = "2" ] || exit 1 ;;
            *) echo "用法: web-ui.sh home-host [status|ensure|remove]" >&2; exit 2 ;;
        esac
        ;;
    set-password)
        pw="${WEB_UI_PASSWORD:-}"
        if [ -z "$pw" ]; then
            printf '输入登录密码: ' >&2; stty -echo 2>/dev/null || true
            IFS= read -r pw; stty echo 2>/dev/null || true; echo >&2
        fi
        [ -n "$pw" ] || { echo "密码不能为空" >&2; exit 1; }
        cfg_set password_sha256 "$(sha256_of "$pw")" || exit 1
        echo "密码已设置（只存哈希，配置 600）。"
        ;;
    reset-password)
        # 忘了密码的兜底：能 SSH 进来本身就是 root 权限，不验旧密码，
        # 一键回默认 ruinyan 并踢掉现有会话；不自动启用/启动网页。
        cfg_set password_sha256 "$(sha256_of ruinyan)" || exit 1
        cfg_set wizard_done 0; cfg_set wizard_step 0
        rm -rf "$SESSION_STATE_DIR/web-sessions" "$SESSION_STATE_DIR/web-session" \
            /tmp/ruinyan-router/web-sessions /tmp/ruinyan-router/web-session
        echo "密码已重置为默认 ruinyan，现有登录会话已失效。"
        echo "用 ruinyan 登录后请马上到配置页改掉；网页没启用/没启动的话先 enable 再 start。"
        ;;
    set-readonly-password)
        need_lib
        pw="${WEB_UI_READONLY_PASSWORD:-}"
        if [ -z "$pw" ]; then
            printf '输入只读密码: ' >&2; stty -echo 2>/dev/null || true
            IFS= read -r pw; stty echo 2>/dev/null || true; echo >&2
        fi
        set_readonly_password "$pw" || exit 1
        for d in "$SESSION_STATE_DIR/web-sessions" /tmp/ruinyan-router/web-sessions; do
            for f in "$d"/*; do
                [ -f "$f" ] && [ "$(cat "$f" 2>/dev/null)" = "readonly" ] && rm -f "$f"
            done
        done
        ;;
    disable-readonly)
        need_lib
        disable_readonly || exit 1
        for d in "$SESSION_STATE_DIR/web-sessions" /tmp/ruinyan-router/web-sessions; do
            for f in "$d"/*; do
                [ -f "$f" ] && [ "$(cat "$f" 2>/dev/null)" = "readonly" ] && rm -f "$f"
            done
        done
        ;;
    wizard-reset)
        need_lib
        wizard_set 0 0 || exit 1
        echo "下次管理员登录会弹出首次向导。"
        ;;
    hosts-show)
        need_lib
        echo "hosts 文件: $HOSTS_FILE"
        if hosts_applied; then echo "dnsmasq 挂载: 已挂载"; else echo "dnsmasq 挂载: 未挂载"; fi
        if [ -f "$HOSTS_FILE" ]; then cat "$HOSTS_FILE"; else echo "（还没有 hosts 文件，网页配置页里编辑保存）"; fi
        sys_hosts="$(system_hosts_path)"
        if [ -n "$sys_hosts" ]; then
            echo "米家 hosts（只读，保存时以它为基准去重）: $sys_hosts（$(hosts_entry_count "$sys_hosts") 条）"
        fi
        bak="$(hosts_latest_backup)"
        [ -n "$bak" ] && echo "最近备份: $bak"
        true
        ;;
    hosts-apply)
        need_lib
        hosts_mount; rc=$?
        [ "$rc" = "0" ] || exit 1
        ;;
    hosts-rollback)
        need_lib
        hosts_rollback; rc=$?
        [ "$rc" != "1" ] || exit 1
        ;;
    notify-test)
        need_lib
        case "${2:-}" in webhook|telegram|pushplus|qq|discord|clawbot|wecom|dingtalk|feishu|bark|email) ;; *)
            echo "用法: web-ui.sh notify-test <webhook|telegram|pushplus|qq|discord|clawbot|wecom|dingtalk|feishu|bark|email>" >&2; exit 2 ;; esac
        notify_send "$2" "RuiNyanRouter 测试提醒" \
            "通道 $2 测试发送，收到说明配置通了。$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" \
            || exit 1
        ;;
    start)
        [ "$(cfg_get enabled 1)" = "1" ] || { echo "网页界面已被手动关闭，先 enable 再 start。" >&2; exit 1; }
        if [ -z "$(cfg_get password_sha256 '')" ]; then
            cfg_set password_sha256 "$(sha256_of ruinyan)" || exit 1
            cfg_set wizard_done 0; cfg_set wizard_step 0
            echo "登录密码用默认 ruinyan，按需 set-password 修改。"
        fi
        # 小米原厂 busybox 常没 httpd applet，OpenWrt 系有 uhttpd；优先 uhttpd
        if command -v uhttpd >/dev/null 2>&1; then server=uhttpd
        elif command -v busybox >/dev/null 2>&1; then server="busybox httpd"
        else echo "缺 uhttpd/busybox httpd，没法启动" >&2; exit 1; fi
        configured_port="$(cfg_get port $PORT_DEFAULT)"
        valid_web_port "$configured_port" \
            || { echo "配置端口不合法: $configured_port（须 1024-65535，set-port 改一个）" >&2; exit 1; }
        actual="$(own_running_port)"
        if [ -n "$actual" ]; then
            echo "网页界面已在运行，实际端口 $actual（配置端口 $configured_port）。要换端口先 stop 再 start。"
            ensure_home_host "$actual"
            exit 0
        fi
        port="$(pick_free_port "$configured_port")" \
            || { echo "端口 $configured_port 起连续 21 个都被占用，set-port 换个端口再 start" >&2; exit 1; }
        if [ "$port" != "$configured_port" ]; then
            echo "端口 $configured_port 被占用，自动顺延到空闲端口 $port（配置未改，配置页/set-port 可改）。"
        fi
        lan="${WEB_UI_LAN_IP:-$(detect_lan_ip)}"
        tailnet="${WEB_UI_TAILNET_IP:-$(detect_tailnet_ip)}"
        binds=""
        for ip in $lan $tailnet; do
            [ -n "$ip" ] || continue
            is_private_ip "$ip" || { echo "拒绝绑定非私网地址: $ip" >&2; exit 1; }
            binds="$binds -p $ip:$port"
        done
        [ -n "$binds" ] || { echo "没检测到局域网/tailnet 地址，不启动（不绑 0.0.0.0）" >&2; exit 1; }
        # userspace Tailscale 没 tun 接口、tailnet 地址绑不上，入站由
        # tailscaled 转发到本机回环；多绑 127.0.0.1 tailnet 才进得来
        binds="$binds -p 127.0.0.1:$port"
        mkdir -p "$STATE_DIR"
        # uhttpd 降权到 nobody 读文件：www 及其父目录都要可穿越/可读，
        # 部署拷贝常把权限带成 2770/660，只 chmod www 漏父目录照样 403
        chmod a+rx "$SELF_DIR" 2>/dev/null || true
        chmod -R a+rX "$SELF_DIR/www" 2>/dev/null || true
        # a+rX 的大 X 只给已有执行位的文件加，api.sh 若解压成 644 仍跑不了 CGI
        chmod 755 "$SELF_DIR/www/cgi-bin/api.sh" 2>/dev/null || true
        heal_web_perms
        # uhttpd 不默认认 index.html，显式 -I；busybox httpd 不认 -I
        index_opt=""; [ "$server" = uhttpd ] && index_opt="-I index.html"
        # shellcheck disable=SC2086
        $server -h "$SELF_DIR/www" $index_opt $binds || { echo "启动失败（$server）" >&2; exit 1; }
        # httpd 自后台；记监听端口供 stop 按端口找
        echo "$port" > "$STATE_DIR/web-ui.port"
        echo "已启动（$server），实际端口 $port: $binds（官方界面端口不受影响）"
        register_autostart
        ensure_home_host "$port"
        ;;
    stop)
        port="$(cat "$STATE_DIR/web-ui.port" 2>/dev/null || cfg_get port $PORT_DEFAULT)"
        # 只杀监听本端口的 httpd，不误杀官方界面
        # busybox netstat 列数与桌面版不同，PID 在最后一列；取 $7 会拿到 0，
        # kill 0 是杀整个进程组（真机实测把 SSH 会话一起断了）
        for pid in $(netstat -tlnp 2>/dev/null | awk -v p=":$port" '$4 ~ p"$" {v=$NF; sub(/\/.*/,"",v); print v}' | sort -u); do
            case "$pid" in ''|*[!0-9]*|0|1) continue ;; esac
            kill "$pid" 2>/dev/null || true
        done
        rm -rf "$PID_FILE" "$STATE_DIR/web-ui.port"  # 会话保留，重启网页不踢登录
        echo "已停。"
        ;;
    tick)
        [ "$(cfg_get enabled 1)" = "1" ] || exit 0
        heal_web_perms
        cron_tick_sync on
        ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
