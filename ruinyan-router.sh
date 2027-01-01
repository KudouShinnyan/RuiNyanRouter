#!/bin/sh
# RuiNyanRouter 管理器入口：工具列表与转发。各工具默认关
# （自动/定时/通知需在工具里 enable，手动命令当场执行）。
set -u
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"

usage() {
    cat <<'EOF'
用法: ruinyan-router.sh [命令]（无参=整包安装）
  install               整包安装：curl 拉到 /tmp 跑这个，自动装到探测到的持久目录
  update [--confirm]    更新本体：拉仓库最新整包覆盖程序文件，保留 config/state/custom/备份
  tools                 列工具与状态
  tailscale <参数...>   转发 Tailscale 卡片（status/install/update/...）
  ssh-restore           SSH 自动恢复安装说明入口（--dry-run 先看）
  web <参数...>         网页管理界面（默认关，enable/set-password/start）
  reset-password        重置网页密码回默认 ruinyan（SSH 兜底）
  net <参数...>         断网/延迟监测（默认关）
  devices <参数...>     设备在线检测（默认关）
  wol <参数...>         远程唤醒电脑
  backup <参数...>      配置备份（定时默认关）
  power <参数...>       停电/重启来电提醒（默认关）
  temp <参数...>        温度过热告警（默认关）
  audit <参数...>       UPnP/端口暴露审计（默认关）
  fw-ssh <参数...>      固件更新与 SSH 固化检测（默认关）
  wifi-qr <参数...>     WiFi 二维码分享页
  channel <参数...>     WiFi 信道扫描建议（默认关）
  net-diag <参数...>    网络诊断（纯手动，无启用开关）
  traffic <参数...>     流量统计（定时采样默认关）
  control <参数...>     设备管控禁网/限速（默认关）
  ddns <参数...>        DDNS（默认关）
  dns-filter <参数...>  DNS 广告过滤（默认关）
  speed <参数...>       定时测速（默认关）
  topology <参数...>    网络拓扑图
  share <参数...>       临时文件快传（默认关）
  guest <参数...>       访客兑换码 portal（实验，默认关）
  mqtt <参数...>        MQTT mosquitto 管理（默认关）
  pxe <参数...>         PXE 网络启动（实验，默认关）
  guest-ssid <参数...>  访客 SSID 定时开关（默认关）
  custom <参数...>      自定义脚本/二进制（主人专属，默认关）
  udp-relay <参数...>   UDP 中继卡片（默认关）
  forward <参数...>     端口转发（默认关）
  reboot <参数...>      定时重启（默认关）
  logs <参数...>        日志查看（默认关，只读）
  fw-api <参数...>      固件API/兼容模式（默认关，auto跟固件选）
  wifi-sched <参数...>  主 WiFi 定时开关（默认关）
  led <参数...>         指示灯夜间关灯（默认关）
  wifi-set <参数...>    WiFi 设置 SSID/密码/信道等（默认关，须确认）
  net-set <参数...>     网络设置 DHCP/LAN/IPv6/DMZ/UPnP/AP（默认关，须确认）
  parental <参数...>    家长控制时段断网/限速（默认关）
  mac-filter <参数...>  MAC 黑白名单防蹭网（实验，默认关）
  qos <参数...>         QoS 总带宽封顶（实验，默认关）
  usb <参数...>         USB 存储/Samba/FTP 启停（默认关）
  vpn <参数...>         VPN 客户端已有配置启停（默认关）
  fw-update <参数...>   固件版本检查（默认关，不自动升级）
  clash <参数...>       Clash 卡片精简内核管理（默认关，订阅不入仓）
  autostart <参数...>   统一自启管理（默认关，特殊项只看不动）
  tasks <参数...>       任务管理器（默认关，结束进程须确认）
  autostart <参数...>   统一自启管理（默认关，特殊项只看不动）
  tasks <参数...>       任务管理器（默认关，结束进程须确认）
  backups <参数...>     备份管理（默认关，手动备份可命名/逐份删除恢复）
  backups <参数...>     备份管理（默认关，手动备份可命名/逐份删除恢复）
  shortcuts <参数...>   终端快捷命令 ruinyan 入口（opkg 保留 PATH）（默认关，enable 后 SSH/网页终端生效）
  uninstall [--dry-run] [--purge] --confirm [--confirm-delete-config]
                        卸载本体：停服务、摘 cron、卸 hosts 挂载、删程序；
                        默认保留 config/state/custom/备份，--purge 连配置全删
                        （须再加 --confirm-delete-config）。Tailscale 本体与
                        SSH 自动恢复保留不动。
  factory-reset [--dry-run] --confirm --confirm-delete-config
                        恢复出厂：停全部工具、摘定时、卸 hosts 挂载，
                        清空 config/state/custom/备份（程序与已装软件包
                        保留），网页回默认开/默认密码 ruinyan/端口
                        18080 并重启。Tailscale 与 SSH 自动恢复不动。
  help                  本说明
EOF
}

# 整包安装：curl 先拉本脚本到 /tmp（所有固件通用），install 探测持久目录、
# 拉整包解压过去，安装日志写清位置。已在安装目录里跑则只报位置。
# 顺序与 router-tailscale 一致：/data、OpenWrt /overlay（overlayfs 挂载点，
# fstype 不误杀以试写为准）、Padavan /etc/storage、梅林 /jffs、Entware /opt、外置。
# 空间门槛 8MB（整包+配置状态预留）：不够跳下一个，df 查不到不误杀，
# 已有安装的目录不查空间，防闪存紧把现行安装探测没了。
persist_avail_kb() {
    df -kP "$1" 2>/dev/null | awk 'NR==2 && $4 ~ /^[0-9]+$/ {print $4; exit}' || true
}
probe_persist_dir() {
    for d in /data /overlay /etc/storage /jffs /opt /mnt/sda1 /mnt/usb; do
        [ -d "$d" ] || continue
        fstype=$(awk -v m="$d" '$2==m{print $3}' /proc/mounts 2>/dev/null | tail -n 1)
        case "$fstype" in tmpfs|ramfs) continue ;; esac
        probe="$d/.ruinyan-probe.$$"
        ( : > "$probe" ) 2>/dev/null || continue
        rm -f "$probe"
        if [ ! -f "$d/ruinyan-router/ruinyan-router.sh" ]; then
            avail=$(persist_avail_kb "$d")
            [ -n "$avail" ] && [ "$avail" -lt 8192 ] && continue
        fi
        echo "$d"; return 0
    done
    return 1
}
fetch_overlay() { # fetch_overlay <dest>：拉整包覆盖程序文件，保留 config/state/custom/备份
    dest="$1"
    url_path="KudouShinnyan/RuiNyanRouter/archive/refs/heads/main.tar.gz"
    tarball="/tmp/ruinyan-router-main.tar.gz"
    ok=0
    for m in ${MIRRORS:-https://gh-proxy.com/https://github.com/ https://ghproxy.net/https://github.com/ https://mirror.ghproxy.com/https://github.com/ DIRECT}; do
        if [ "$m" = "DIRECT" ]; then url="https://codeload.github.com/$url_path"; else url="$m$url_path"; fi
        echo "拉整包：$url"
        if curl -fL --connect-timeout 10 --max-time 300 -o "$tarball" "$url" 2>/dev/null && [ -s "$tarball" ]; then ok=1; break; fi
    done
    [ "$ok" = "1" ] || { echo "整包拉取失败：镜像和直连都试过了，连不上或超时。现有文件没动。" >&2; return 1; }
    stage="/tmp/ruinyan-router-stage.$$"
    rm -rf "$stage"; mkdir -p "$stage" || return 1
    tar -xzf "$tarball" -C "$stage" 2>/dev/null || { echo "整包解压失败。现有文件没动。" >&2; rm -rf "$stage"; return 1; }
    src=$(echo "$stage"/*/); src=${src%/}
    [ -f "$src/ruinyan-router.sh" ] || { echo "整包内容不对（没管理器脚本）。现有文件没动。" >&2; rm -rf "$stage"; return 1; }
    mkdir -p "$dest" || { rm -rf "$stage"; return 1; }
    # 覆盖程序文件，保留已有 config/state/custom/备份（bin/已装软件包不在整包里，不动）
    for item in "$src"/* "$src"/.[!.]*; do
        [ -e "$item" ] || continue
        name=$(basename "$item")
        case "$name" in config|state|custom|backup) [ -e "$dest/$name" ] && continue ;; esac
        rm -rf "$dest/$name"; cp -r "$item" "$dest/$name"
    done
    # 整包里脚本执行位可能丢（GitHub tarball 按仓内 mode，api.sh 等曾 644），
    # 解压后统一补 755，不然 uhttpd 跑不了 CGI、登录接口直接失败
    find "$dest" -name '*.sh' -exec chmod 755 {} + 2>/dev/null || chmod 755 "$dest/ruinyan-router.sh" "$dest/tools/web-ui/www/cgi-bin/api.sh" 2>/dev/null
    rm -rf "$stage" "$tarball"
}
do_install() {
    if [ -d "$SELF_DIR/tools" ] && [ -f "$SELF_DIR/tools/web-ui/web-ui.sh" ]; then
        echo "已安装在：$SELF_DIR（管理器 $SELF_DIR/ruinyan-router.sh）"
        echo "更新到仓库最新：ruinyan update --confirm（或 sh $SELF_DIR/ruinyan-router.sh update --confirm）"
        echo "网页界面：sh $SELF_DIR/tools/web-ui/web-ui.sh start"
        return 0
    fi
    base="${RUINYAN_PERSIST_BASE:-$(probe_persist_dir || echo /tmp)}"
    dest="$base/ruinyan-router"
    if [ "$base" = "/tmp" ]; then
        echo "没探测到持久目录，不装到 /tmp（重启就没）；装外置存储后重跑 install。" >&2
        return 1
    fi
    fetch_overlay "$dest" || return 1
    echo "安装完成，位置：$dest"
    echo "管理器：$dest/ruinyan-router.sh（/tmp 那份重启会没，日常用这个路径）"
    echo "下一步开网页界面：sh $dest/tools/web-ui/web-ui.sh enable && sh $dest/tools/web-ui/web-ui.sh start"
}
do_update() {
    confirm=0; dest=""
    for a in "$@"; do
        case "$a" in
            --confirm) confirm=1 ;;
            --dest=*) dest="${a#--dest=}" ;;
            *) echo "未知参数：$a（用法: update [--confirm]）" >&2; return 2 ;;
        esac
    done
    [ -n "$dest" ] || dest="${RUINYAN_INSTALL_DIR:-$SELF_DIR}"
    case "$dest" in ''|/|/data|/etc|/usr|/tmp)
        echo "安装目录异常（$dest），拒绝更新。先用 install 装好。" >&2; return 2 ;; esac
    if [ ! -f "$dest/ruinyan-router.sh" ] || [ ! -d "$dest/tools" ]; then
        echo "$dest 不像 RuiNyanRouter 安装目录，没装好先跑 install。" >&2; return 2
    fi
    echo "更新 RuiNyanRouter 本体（$dest）：拉仓库最新整包覆盖程序文件，"
    echo "保留 config/state/custom/备份与已装软件包，网页界面更新后自动重启。"
    if [ "$confirm" != "1" ]; then
        if [ -t 0 ]; then
            printf "确认更新？[y/N] "; read ans || ans=""
            case "$ans" in y|Y|yes|YES) ;; *) echo "已取消更新。"; return 0 ;; esac
        else
            echo "没带 --confirm，不更新。确认要更新再加 --confirm。" >&2; return 2
        fi
    fi
    # 更新会覆盖正在跑的脚本本身：先拷到 /tmp 再执行后半段，防 shell 读到一半文件变了
    if [ -z "${RUINYAN_UPDATE_TMP:-}" ]; then
        tmp_script="/tmp/ruinyan-update.$$.sh"
        cp "$0" "$tmp_script" || { echo "拷更新脚本到 /tmp 失败，没更新。" >&2; return 1; }
        RUINYAN_UPDATE_TMP=1 exec sh "$tmp_script" update --confirm --dest="$dest"
    fi
    fetch_overlay "$dest" || return 1
    echo "更新完成，位置：$dest（配置/状态/自定义/备份已保留）"
    # 网页界面在跑就重启吃新文件；没在跑不动它。测试可跳过
    if [ "${RUINYAN_UPDATE_NO_WEB_RESTART:-0}" != "1" ] && [ -f "$dest/tools/web-ui/web-ui.sh" ]; then
        if sh "$dest/tools/web-ui/web-ui.sh" status 2>/dev/null | grep -q "运行中\|在跑\|running"; then
            sh "$dest/tools/web-ui/web-ui.sh" stop >/dev/null 2>&1 || true
            if sh "$dest/tools/web-ui/web-ui.sh" start >/dev/null 2>&1; then
                echo "网页界面已重启，强刷页面看新版。"
            else
                echo "网页界面重启失败，SSH 里跑 ruinyan web start 手动拉起。" >&2
            fi
        fi
    fi
}

forward() { # forward <工具目录名> <参数...>
    tool="$1"; shift
    exec sh "$SELF_DIR/tools/$tool/$tool.sh" "$@"
}

do_uninstall() {
    keep=1; confirm=0; purge_confirm=0; dry=0
    for a in "$@"; do
        case "$a" in
            --keep-config) keep=1 ;;
            --purge) keep=0 ;;
            --confirm) confirm=1 ;;
            --confirm-delete-config) purge_confirm=1 ;;
            --dry-run) dry=1 ;;
            *) echo "未知参数：$a（用法: uninstall [--dry-run] [--purge] --confirm [--confirm-delete-config]）" >&2; return 2 ;;
        esac
    done
    install_dir="${RUINYAN_INSTALL_DIR:-$SELF_DIR}"
    case "$install_dir" in ''|/|/data|/etc|/usr|/tmp)
        echo "安装目录异常（$install_dir），拒绝卸载。" >&2; return 2 ;; esac
    if [ ! -f "$install_dir/ruinyan-router.sh" ] && [ ! -d "$install_dir/tools" ]; then
        echo "$install_dir 不像 RuiNyanRouter 安装目录（没管理器/工具目录），拒绝卸载。" >&2; return 2
    fi
    config_dir="${RUINYAN_ROUTER_CONFIG:-$install_dir/config}"
    crontab_file="${RUINYAN_CRONTAB_FILE:-/etc/crontabs/root}"
    echo "卸载 RuiNyanRouter 本体（$install_dir）："
    echo "  1. 停全部工具服务（网页界面/快传/MQTT/禁网限速/访客/DNS过滤/PXE/流量记账等 disable 清理）"
    echo "  2. 摘 crontab 里带 RuiNyanRouter 标记的定时行（系统行保留）"
    echo "  3. 卸 dnsmasq hosts 挂载（我们的 hosts + DNS 过滤表）并重启 dnsmasq"
    if [ "$keep" = "1" ]; then
        echo "  4. 删程序文件，保留 config/state/custom/备份（重装免重新配置）"
    else
        echo "  4. 连配置/状态/自定义脚本/备份一起全删（卸干净，不可恢复）"
    fi
    echo "  Tailscale 本体与 SSH 自动恢复（/data/router-ssh）保留不动，避免断联锁门外。"
    if [ "$dry" = "1" ]; then echo "[dry-run] 只看计划，没动任何东西。"; return 0; fi
    if [ "$confirm" != "1" ]; then
        echo "没带 --confirm，不卸载。确认要卸再加 --confirm。" >&2; return 2
    fi
    if [ "$keep" = "0" ] && [ "$purge_confirm" != "1" ]; then
        echo "--purge 连配置全删，须再加 --confirm-delete-config 二次确认。" >&2; return 2
    fi
    # 脚本在安装目录里会被删，先拷到 /tmp 再执行后半段
    if [ -z "${RUINYAN_UNINSTALL_TMP:-}" ]; then
        tmp_script="/tmp/ruinyan-uninstall.$$.sh"
        cp "$0" "$tmp_script" || { echo "拷卸载脚本到 /tmp 失败，没卸载。" >&2; return 1; }
        args="--confirm"; [ "$keep" = "1" ] && args="$args --keep-config" || args="$args --purge --confirm-delete-config"
        RUINYAN_UNINSTALL_TMP=1 RUINYAN_INSTALL_DIR="$install_dir" exec sh "$tmp_script" uninstall $args
    fi
    # 1. 停服务：先有网络副作用的，后普通工具，网页界面最后（卸它自己）
    for t in file-share mqtt device-control guest-portal dns-filter pxe \
             net-monitor device-watch config-backup power-notify temp-alert \
             exposure-audit firmware-ssh-check channel-scan ddns speedtest \
             guest-ssid custom-scripts traffic-stats udp-relay port-forward scheduled-reboot log-viewer firmware-api wifi-schedule led-control wifi-settings network-settings parental-control mac-filter qos usb-share vpn-client firmware-update clash-card single-proxy extras genshin-helper starrail-helper zzz-helper bh3-helper wos-redeem wjdr-redeem subscribe-watch stock-watch git-sync cloud-sync cert-manager dns-record update-sentinel notify-center config-rollback service-watchdog lan-sentinel presence family-home traffic-insight migrate acme fail2ban firmware-plus opkg ssh-client shell-shortcuts autostart task-manager file-manager log-center connections cron-manager storage-clean backup-manager boost wan-import store-accel; do
        script="$install_dir/tools/$t/$t.sh"
        [ -f "$script" ] || continue
        [ "$t" = "traffic-stats" ] && sh "$script" teardown --confirm >/dev/null 2>&1
        sh "$script" disable >/dev/null 2>&1 || true
    done
    for script in "$install_dir/web-ui/web-ui.sh" "$install_dir/tools/web-ui/web-ui.sh"; do
        [ -f "$script" ] && { sh "$script" disable >/dev/null 2>&1 || true; break; }
    done
    echo "服务已停。"
    # 2. cron 标记行
    if [ -f "$crontab_file" ] && grep -qF '# RuiNyanRouter tool:' "$crontab_file" 2>/dev/null; then
        cron_tmp="$crontab_file.ruinyan-tmp.$$"
        grep -vF '# RuiNyanRouter tool:' "$crontab_file" > "$cron_tmp" 2>/dev/null || true
        cat "$cron_tmp" > "$crontab_file" 2>/dev/null && echo "cron 定时行已摘。" || echo "cron 写失败，标记行需手动清。"
        rm -f "$cron_tmp"
    else
        echo "cron 无 RuiNyanRouter 标记行。"
    fi
    # 3. hosts 挂载
    uci_bin="${UCI_BIN:-uci}"; dnsmasq_init="${DNSMASQ_INIT:-/etc/init.d/dnsmasq}"
    if command -v "$uci_bin" >/dev/null 2>&1; then
        "$uci_bin" del_list "dhcp.@dnsmasq[0].addnhosts=$config_dir/hosts" 2>/dev/null
        "$uci_bin" del_list "dhcp.@dnsmasq[0].addnhosts=$config_dir/dns-filter.hosts" 2>/dev/null
        "$uci_bin" commit dhcp 2>/dev/null
        [ -x "$dnsmasq_init" ] && "$dnsmasq_init" restart >/dev/null 2>&1
        echo "hosts 挂载已卸，dnsmasq 已重启。"
    else
        echo "没找到 uci，hosts 挂载没卸（文件删了挂载指向空文件不影响解析）。"
    fi
    # 4. 删文件
    rm -rf /tmp/ruinyan-share /tmp/ruinyan-router
    if [ "$keep" = "1" ]; then
        rm -rf "$install_dir/tools" "$install_dir/bin" "$install_dir/web-ui" "$install_dir/tailscale-card" \
               "$install_dir/docs" "$install_dir/ruinyan-router.sh" \
               "$install_dir/README.md" "$install_dir/LICENSE" "$install_dir/NOTICE" \
               "$install_dir/selftest.sh" "$install_dir/.gitignore"
        echo "程序已删，配置保留在 $install_dir（config/state/custom/备份）。"
    else
        rm -rf "$install_dir"
        echo "已卸干净：$install_dir 全部删除。"
    fi
    echo "卸载完成。Tailscale 与 SSH 自动恢复保留，如需一并卸走各自的卸载。"
}


do_factory_reset() {
    confirm=0; purge_confirm=0; dry=0
    for a in "$@"; do
        case "$a" in
            --confirm) confirm=1 ;;
            --confirm-delete-config) purge_confirm=1 ;;
            --dry-run) dry=1 ;;
            *) echo "未知参数：$a（用法: factory-reset [--dry-run] --confirm --confirm-delete-config）" >&2; return 2 ;;
        esac
    done
    install_dir="${RUINYAN_INSTALL_DIR:-$SELF_DIR}"
    case "$install_dir" in ''|/|/data|/etc|/usr|/tmp)
        echo "安装目录异常（$install_dir），拒绝恢复出厂。" >&2; return 2 ;; esac
    if [ ! -f "$install_dir/ruinyan-router.sh" ] && [ ! -d "$install_dir/tools" ]; then
        echo "$install_dir 不像 RuiNyanRouter 安装目录（没管理器/工具目录），拒绝恢复出厂。" >&2; return 2
    fi
    config_dir="${RUINYAN_ROUTER_CONFIG:-$install_dir/config}"
    case "$config_dir" in ''|/|/data|/etc|/usr|/tmp|"$install_dir")
        echo "配置目录异常（$config_dir），拒绝恢复出厂。" >&2; return 2 ;; esac
    crontab_file="${RUINYAN_CRONTAB_FILE:-/etc/crontabs/root}"
    echo "恢复 RuiNyanRouter 出厂设置（$install_dir）："
    echo "  1. 停全部工具服务（网页界面除外，最后重启回默认）"
    echo "  2. 摘 crontab 里带 RuiNyanRouter 标记的定时行（系统行保留）"
    echo "  3. 卸 dnsmasq hosts 挂载（我们的 hosts + DNS 过滤表）并重启 dnsmasq"
    echo "  4. 清空 config/state/custom/备份（工具配置、提醒通道、hosts、"
    echo "     登记数据、自定义脚本、备份全删，不可恢复）"
    echo "  5. 网页界面回默认：开、密码 ruinyan、端口 18080、首次向导重开，并重启"
    echo "  程序文件与已装软件包保留；Tailscale 本体与 SSH 自动恢复"
    echo "  （/data/router-ssh）不动，避免断联锁门外。"
    if [ "$dry" = "1" ]; then echo "[dry-run] 只看计划，没动任何东西。"; return 0; fi
    if [ "$confirm" != "1" ]; then
        echo "没带 --confirm，不恢复出厂。确认要清再加 --confirm。" >&2; return 2
    fi
    if [ "$purge_confirm" != "1" ]; then
        echo "清空配置不可恢复，须再加 --confirm-delete-config 二次确认。" >&2; return 2
    fi
    # 1. 停工具（不含网页界面与 Tailscale 卡：前者最后重启，后者不动）
    for t in file-share mqtt device-control guest-portal dns-filter pxe \
             net-monitor device-watch config-backup power-notify temp-alert \
             exposure-audit firmware-ssh-check channel-scan ddns speedtest \
             guest-ssid custom-scripts traffic-stats udp-relay port-forward scheduled-reboot log-viewer firmware-api wifi-schedule led-control wifi-settings network-settings parental-control mac-filter qos usb-share vpn-client firmware-update clash-card single-proxy extras genshin-helper starrail-helper zzz-helper bh3-helper wos-redeem wjdr-redeem subscribe-watch stock-watch git-sync cloud-sync cert-manager dns-record update-sentinel notify-center config-rollback service-watchdog lan-sentinel presence family-home traffic-insight migrate acme fail2ban firmware-plus opkg ssh-client shell-shortcuts autostart task-manager file-manager log-center connections cron-manager storage-clean backup-manager boost wan-import store-accel; do
        script="$install_dir/tools/$t/$t.sh"
        [ -f "$script" ] || continue
        [ "$t" = "traffic-stats" ] && sh "$script" teardown --confirm >/dev/null 2>&1
        sh "$script" disable >/dev/null 2>&1 || true
    done
    echo "工具服务已停。"
    # 2. cron 标记行
    if [ -f "$crontab_file" ] && grep -qF '# RuiNyanRouter tool:' "$crontab_file" 2>/dev/null; then
        cron_tmp="$crontab_file.ruinyan-tmp.$$"
        grep -vF '# RuiNyanRouter tool:' "$crontab_file" > "$cron_tmp" 2>/dev/null || true
        cat "$cron_tmp" > "$crontab_file" 2>/dev/null && echo "cron 定时行已摘。" || echo "cron 写失败，标记行需手动清。"
        rm -f "$cron_tmp"
    else
        echo "cron 无 RuiNyanRouter 标记行。"
    fi
    # 3. hosts 挂载
    uci_bin="${UCI_BIN:-uci}"; dnsmasq_init="${DNSMASQ_INIT:-/etc/init.d/dnsmasq}"
    if command -v "$uci_bin" >/dev/null 2>&1; then
        "$uci_bin" del_list "dhcp.@dnsmasq[0].addnhosts=$config_dir/hosts" 2>/dev/null
        "$uci_bin" del_list "dhcp.@dnsmasq[0].addnhosts=$config_dir/dns-filter.hosts" 2>/dev/null
        "$uci_bin" commit dhcp 2>/dev/null
        [ -x "$dnsmasq_init" ] && "$dnsmasq_init" restart >/dev/null 2>&1
        echo "hosts 挂载已卸，dnsmasq 已重启。"
    else
        echo "没找到 uci，hosts 挂载没卸（文件删了挂载指向空文件不影响解析）。"
    fi
    # 4. 清配置（只清我们自己的；Tailscale/SSH 目录不在这里）
    rm -rf "$config_dir" "$install_dir/state" "$install_dir/custom" \
           "$install_dir/backup" /tmp/ruinyan-share
    rm -rf "${RUINYAN_ROUTER_WEB_STATE:-/tmp/ruinyan-router}/web-sessions" \
           "${RUINYAN_ROUTER_WEB_STATE:-/tmp/ruinyan-router}/web-session"
    mkdir -p "$config_dir" && chmod 700 "$config_dir" 2>/dev/null
    echo "配置已清空。"
    # 5. 网页回默认并重启（测试可 RUINYAN_FACTORY_NO_RESTART=1 跳过重启）
    web_script=""
    for cand in "$install_dir/tools/web-ui/web-ui.sh" "$install_dir/web-ui/web-ui.sh"; do
        [ -f "$cand" ] && { web_script="$cand"; break; }
    done
    if [ -n "$web_script" ]; then
        RUINYAN_ROUTER_CONFIG="$config_dir" sh "$web_script" reset-password >/dev/null 2>&1 || true
        RUINYAN_ROUTER_CONFIG="$config_dir" sh "$web_script" enable >/dev/null 2>&1 || true
        if [ "${RUINYAN_FACTORY_NO_RESTART:-0}" != "1" ]; then
            RUINYAN_ROUTER_CONFIG="$config_dir" sh "$web_script" stop >/dev/null 2>&1 || true
            RUINYAN_ROUTER_CONFIG="$config_dir" sh "$web_script" start || \
                echo "网页界面重启失败，SSH 里跑 web-ui.sh start 手动拉起。" >&2
        fi
    else
        echo "没找到网页界面脚本，默认配置没写（程序不完整，重装本体）。" >&2
    fi
    echo "恢复出厂完成：用默认密码 ruinyan 登录网页（端口 18080），请马上改密码。"
    echo "Tailscale 与 SSH 自动恢复未动。"
}


case "${1:-install}" in
    install) do_install ;;
    update) shift; do_update "$@" ;;
    tools)
        echo "tailscale-card    已实装（包装层，逻辑在 tailscale-start.sh）"
        echo "router-ssh        已实装（开机时序未重启验证）"
        echo "web-ui            已实装（默认关，只绑局域网+tailnet；配置页改端口/改密码/hosts/提醒通道）"
        echo "net-monitor       已实装（默认关，断网/延迟监测）"
        echo "device-watch      已实装（默认关，设备在线检测）"
        echo "wol               已实装（远程唤醒，无常驻）"
        echo "config-backup     已实装（定时默认关，配置备份）"
        echo "power-notify      已实装（默认关，来电/重启提醒）"
        echo "temp-alert        已实装（默认关，温度告警）"
        echo "exposure-audit    已实装（默认关，暴露审计）"
        echo "firmware-ssh-check 已实装（默认关，固件/SSH固化检测）"
        echo "wifi-qr           已实装（WiFi 二维码页，无常驻）"
        echo "channel-scan      已实装（默认关，信道扫描建议）"
        echo "net-diag          已实装（纯手动，网络诊断）"
        echo "traffic-stats     已实装（定时采样默认关，流量统计）"
        echo "device-control    已实装（默认关，禁网/限速）"
        echo "ddns              已实装（默认关）"
        echo "dns-filter        已实装（默认关，DNS 过滤）"
        echo "speedtest         已实装（默认关，定时测速）"
        echo "topology          已实装（拓扑图，无常驻）"
        echo "file-share        已实装（默认关，临时快传）"
        echo "guest-portal      实验（默认关，访客兑换码）"
        echo "mqtt              已实装管理层（默认关，需 mosquitto）"
        echo "pxe               实验（默认关，PXE）"
        echo "guest-ssid        已实装（默认关，访客 SSID 定时开关）"
        echo "custom-scripts    已实装（主人专属，默认关，自定义脚本/二进制）"
        echo "udp-relay         已实装（默认关，UDP 中继卡片）"
        echo "port-forward      已实装（默认关，端口转发）"
        echo "scheduled-reboot  已实装（默认关，定时重启）"
        echo "log-viewer        已实装（默认关，日志查看只读）"
        echo "firmware-api      已实装（默认关，固件API/兼容可切换）"
        echo "wifi-schedule     已实装（默认关，主 WiFi 定时开关）"
        echo "led-control       已实装（默认关，指示灯夜间关灯）"
        echo "wifi-settings     已实装（默认关，WiFi 设置须确认）"
        echo "network-settings  已实装（默认关，网络设置须确认）"
        echo "parental-control  已实装（默认关，家长控制）"
        echo "mac-filter        实验（默认关，MAC 黑白名单）"
        echo "qos               实验（默认关，总带宽封顶）"
        echo "usb-share         已实装（默认关，USB/Samba/FTP）"
        echo "vpn-client        已实装（默认关，VPN 已有配置启停）"
        echo "firmware-update   已实装（默认关，固件版本检查）"
        echo "clash-card        已实装（默认关，订阅代理 mihomo/sing-box，订阅不入仓）"
        echo "single-proxy      已实装（默认关，单节点代理 xray/hysteria/shadowsocks-rust/gost）"
        echo "extras            已实装（默认关，Extras 组件按需拉取/删除）"
        echo "genshin-helper    已实装（默认关，原神自动兑换+签到，二进制在 Extras）"
        echo "starrail-helper   已实装（默认关，星铁自动兑换+签到，二进制在 Extras）"
        echo "zzz-helper        已实装（默认关，绝区零自动兑换+签到，二进制在 Extras）"
        echo "bh3-helper        已实装（默认关，崩坏三自动兑换+签到，二进制在 Extras）"
        echo "wos-redeem        已实装（默认关，寒霜自动兑换，二进制在 Extras）"
        echo "wjdr-redeem       已实装（默认关，无尽自动兑换，二进制在 Extras）"
        echo "subscribe-watch   已实装（默认关，订阅巡检，二进制在 Extras）"
        echo "stock-watch       已实装（默认关，股票盯盘只提醒不下单，二进制在 Extras）"
                echo "git-sync           已实装（默认关，Git 仓库同步）"
        echo "cloud-sync         已实装（默认关，云同步）"
        echo "cert-manager       已实装（默认关，证书管家）"
        echo "dns-record         已实装（默认关，DNS 记录管家）"
        echo "update-sentinel    已实装（默认关，更新哨兵）"
        echo "notify-center      已实装（默认关，通知中心）"
        echo "config-rollback    已实装（默认关，配置确认/回滚）"
        echo "service-watchdog   已实装（默认关，服务看门狗（按需勾选））"
        echo "lan-sentinel       已实装（默认关，局域网哨兵）"
        echo "presence           已实装（默认关，在家/离家）"
        echo "family-home        已实装（默认关，家庭首页）"
        echo "traffic-insight    已实装（默认关，流量洞察）"
        echo "migrate            已实装（默认关，一键迁移）"
        echo "shell-shortcuts   已实装（默认关，终端快捷命令 bin+profile 注入）"
        echo "autostart         已实装（默认关，统一自启管理）"
        echo "task-manager      已实装（默认关，任务管理器）"
        echo "file-manager      已实装（默认关，文件管理器）"
        echo "log-center        已实装（默认关，日志中心）"
        echo "connections       已实装（默认关，连接查看）"
        echo "cron-manager      已实装（默认关，定时任务管理）"
        echo "storage-clean     已实装（默认关，存储清理）"
        echo "backup-manager    已实装（默认关，备份管理：手动备份/逐份删除恢复/保留N份）"
        echo "boost             已实装（默认关，一键加速限时优先）"
        echo "wan-import        已实装（默认关，旧路由迁移引导）"
        echo "store-accel       已实装（默认关，应用商店加速）"
        echo "其余规划见 docs/tools-status.md 状态表。"
        ;;
    tailscale) shift; forward tailscale-card "$@" ;;
    ssh-restore)
        shift
        exec sh "$SELF_DIR/tools/router-ssh/install-router-ssh.sh" "$@"
        ;;
    web) shift; forward web-ui "$@" ;;
    reset-password) shift; forward web-ui reset-password "$@" ;;
    net) shift; forward net-monitor "$@" ;;
    devices) shift; forward device-watch "$@" ;;
    wol) shift; forward wol "$@" ;;
    backup) shift; forward config-backup "$@" ;;
    power) shift; forward power-notify "$@" ;;
    temp) shift; forward temp-alert "$@" ;;
    audit) shift; forward exposure-audit "$@" ;;
    fw-ssh) shift; forward firmware-ssh-check "$@" ;;
    wifi-qr) shift; forward wifi-qr "$@" ;;
    channel) shift; forward channel-scan "$@" ;;
    net-diag) shift; forward net-diag "$@" ;;
    traffic) shift; forward traffic-stats "$@" ;;
    control) shift; forward device-control "$@" ;;
    ddns) shift; forward ddns "$@" ;;
    dns-filter) shift; forward dns-filter "$@" ;;
    speed) shift; forward speedtest "$@" ;;
    topology) shift; forward topology "$@" ;;
    share) shift; forward file-share "$@" ;;
    guest) shift; forward guest-portal "$@" ;;
    mqtt) shift; forward mqtt "$@" ;;
    pxe) shift; forward pxe "$@" ;;
    guest-ssid) shift; forward guest-ssid "$@" ;;
    custom) shift; forward custom-scripts "$@" ;;
    udp-relay) shift; forward udp-relay "$@" ;;
    forward) shift; forward port-forward "$@" ;;
    reboot) shift; forward scheduled-reboot "$@" ;;
    logs) shift; forward log-viewer "$@" ;;
    fw-api) shift; forward firmware-api "$@";;
    wifi-sched) shift; forward wifi-schedule "$@";;
    led) shift; forward led-control "$@";;
    wifi-set) shift; forward wifi-settings "$@";;
    net-set) shift; forward network-settings "$@";;
    parental) shift; forward parental-control "$@";;
    mac-filter) shift; forward mac-filter "$@";;
    qos) shift; forward qos "$@";;
    usb) shift; forward usb-share "$@";;
    vpn) shift; forward vpn-client "$@";;
    fw-update) shift; forward firmware-update "$@" ;;
    clash) shift; forward clash-card "$@" ;;
    single-proxy) shift; forward single-proxy "$@" ;;
    extras) shift; forward extras "$@" ;;
    genshin-helper) shift; forward genshin-helper "$@" ;;
    starrail-helper) shift; forward starrail-helper "$@" ;;
    zzz-helper) shift; forward zzz-helper "$@" ;;
    bh3-helper) shift; forward bh3-helper "$@" ;;
    wos-redeem) shift; forward wos-redeem "$@" ;;
    wjdr-redeem) shift; forward wjdr-redeem "$@" ;;
    subscribe-watch) shift; forward subscribe-watch "$@" ;;
    stock-watch) shift; forward stock-watch "$@" ;;
    git-sync) shift; forward git-sync "$@" ;;
    cloud-sync) shift; forward cloud-sync "$@" ;;
    cert-manager) shift; forward cert-manager "$@" ;;
    dns-record) shift; forward dns-record "$@" ;;
    update-sentinel) shift; forward update-sentinel "$@" ;;
    notify-center) shift; forward notify-center "$@" ;;
    config-rollback) shift; forward config-rollback "$@" ;;
    service-watchdog) shift; forward service-watchdog "$@" ;;
    lan-sentinel) shift; forward lan-sentinel "$@" ;;
    presence) shift; forward presence "$@" ;;
    family-home) shift; forward family-home "$@" ;;
    traffic-insight) shift; forward traffic-insight "$@" ;;
    migrate) shift; forward migrate "$@" ;;
    shortcuts) shift; forward shell-shortcuts "$@" ;;
    autostart) shift; forward autostart "$@" ;;
    tasks) shift; forward task-manager "$@" ;;
    files) shift; forward file-manager "$@" ;;
    log-center) shift; forward log-center "$@" ;;
    connections) shift; forward connections "$@" ;;
    cron) shift; forward cron-manager "$@" ;;
    storage) shift; forward storage-clean "$@" ;;
    backups) shift; forward backup-manager "$@" ;;
    boost) shift; forward boost "$@" ;;
    wan-import) shift; forward wan-import "$@" ;;
    store-accel) shift; forward store-accel "$@" ;;
    uninstall) shift; do_uninstall "$@" ;;
    factory-reset) shift; do_factory_reset "$@" ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
