#!/bin/sh
# RuiNyanRouter 网页管理界面：轻量静态页 + busybox httpd CGI 小接口。
# 默认关：没启用不启动；只绑局域网与 tailnet 地址，不绑 0.0.0.0；
# 要登录，默认密码 ruinyan（网页配置页改密码验旧密码；忘了密码
# SSH 里 reset-password 一键回默认）；端口默认 18080（配置页或
# set-port 可改），启动前检测占用、被占自动顺延找空闲端口并明说
# 实际端口，不跟官方界面打架。SSH 里 enable 后 start 即可。hosts/提醒通道逻辑与
# 网页共用 config-lib.sh。
set -u
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
CONFIG="$CONFIG_DIR/web-ui.conf"
STATE_DIR="${RUINYAN_ROUTER_WEB_STATE:-/tmp/ruinyan-router}"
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
  enable          启用（默认关，启用后才能 start）
  disable         关闭并停掉
  set-password    修改登录密码（默认 ruinyan；交互输入，或 WEB_UI_PASSWORD 环境变量）
  reset-password  忘了密码时一键重置回默认 ruinyan（SSH root 兜底，
                  不验旧密码；重置后登录请马上在配置页改掉）
  hosts-show      看当前 hosts 与是否已挂载 dnsmasq
  hosts-apply     校验并挂载 hosts 到 dnsmasq（网页保存没挂上时 SSH 补挂）
  hosts-rollback  回滚 hosts 到最近一份备份
  notify-test <webhook|telegram|pushplus>  测试发送提醒通道
  set-port <端口> 改端口（1024-65535，配置页也能改；重启后生效）
  start           启动（只绑局域网+tailnet，端口默认 $PORT_DEFAULT，
                  被占用自动顺延找空闲端口并明说实际端口）
  stop            停掉
EOF
}

case "${1:-status}" in
    status)
        echo "enabled=$(cfg_get enabled 0)"
        echo "port=$(cfg_get port $PORT_DEFAULT)"
        actual="$(own_running_port)"
        echo "actual_port=${actual:-$(cfg_get port $PORT_DEFAULT)}"
        echo "password_set=$([ -n "$(cfg_get password_sha256 '')" ] && echo yes || echo no)"
        if [ -n "$actual" ]; then echo "running=yes"; else echo "running=no"; fi
        ;;
    set-port)
        need_lib
        set_web_port "${2:-}" || exit 1
        actual="$(own_running_port)"
        [ -n "$actual" ] && echo "当前还在跑实际端口 $actual，stop 再 start 后换新端口。"
        true
        ;;
    enable) cfg_set enabled 1; echo "已启用。start 后用默认密码 ruinyan 登录，按需 set-password 修改。" ;;
    disable)
        cfg_set enabled 0
        "$0" stop >/dev/null 2>&1 || true
        echo "已关闭。"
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
        rm -f "$STATE_DIR/web-session"
        echo "密码已重置为默认 ruinyan，现有登录会话已失效。"
        echo "用 ruinyan 登录后请马上到配置页改掉；网页没启用/没启动的话先 enable 再 start。"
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
        case "${2:-}" in webhook|telegram|pushplus) ;; *)
            echo "用法: web-ui.sh notify-test <webhook|telegram|pushplus>" >&2; exit 2 ;; esac
        notify_send "$2" "RuiNyanRouter 测试提醒" \
            "通道 $2 测试发送，收到说明配置通了。$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" \
            || exit 1
        ;;
    start)
        [ "$(cfg_get enabled 0)" = "1" ] || { echo "网页界面默认关，没启用不启动。先 enable。" >&2; exit 1; }
        if [ -z "$(cfg_get password_sha256 '')" ]; then
            cfg_set password_sha256 "$(sha256_of ruinyan)" || exit 1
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
        # uhttpd 不默认认 index.html，显式 -I；busybox httpd 不认 -I
        index_opt=""; [ "$server" = uhttpd ] && index_opt="-I index.html"
        # shellcheck disable=SC2086
        $server -h "$SELF_DIR/www" $index_opt $binds || { echo "启动失败（$server）" >&2; exit 1; }
        # httpd 自后台；记监听端口供 stop 按端口找
        echo "$port" > "$STATE_DIR/web-ui.port"
        echo "已启动（$server），实际端口 $port: $binds（官方界面端口不受影响）"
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
        rm -f "$PID_FILE" "$STATE_DIR/web-ui.port" "$STATE_DIR/web-session"
        echo "已停。"
        ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
