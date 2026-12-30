#!/bin/sh
# RuiNyanRouter network-settings：网络设置（DHCP/LAN IP/IPv6/DMZ/UPnP/AP模式）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 network-settings.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"network-settings","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="network-settings"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
LOG_DIR="${RUINYAN_ROUTER_LOG:-/tmp/ruinyan-router}"
CONF="$CONFIG_DIR/$TOOL.conf"
STATE="$STATE_DIR/$TOOL.state"

kv_get() { # kv_get <文件> <键> <默认>
    if [ -f "$1" ]; then
        v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"
        [ -n "$v" ] && { printf '%s\n' "$v"; return; }
    fi
    printf '%s\n' "$3"
}
kv_set() { # kv_set <文件> <键> <值>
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
now_epoch() { date +%s; }
now_str() { date '+%Y-%m-%d %H:%M:%S'; }
log_msg() {
    mkdir -p "$LOG_DIR" 2>/dev/null || return 0
    f="$LOG_DIR/$TOOL.log"
    [ -f "$f" ] && [ "$(wc -c < "$f" 2>/dev/null || echo 0)" -gt 65536 ] && mv "$f" "$f.1" 2>/dev/null
    printf '%s %s\n' "$(now_str)" "$1" >> "$f" 2>/dev/null || true
}
notify() { # notify <文本>；只在已 enable 时由调用方触发
    log_msg "notify: $1"
    if [ -n "${RUINYAN_NOTIFY_CMD:-}" ] && [ -x "$RUINYAN_NOTIFY_CMD" ]; then
        "$RUINYAN_NOTIFY_CMD" "$TOOL" "$1" >/dev/null 2>&1 || true
        return 0
    fi
    url="$(cfg_get webhook_url '')"
    [ -n "$url" ] || return 0
    esc="$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\n' ' ')"
    body="{\"tool\":\"$TOOL\",\"text\":\"$esc\"}"
    if command -v curl >/dev/null 2>&1; then
        curl -fsS -m 5 -H 'Content-Type: application/json' -d "$body" "$url" >/dev/null 2>&1 || true
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 5 --header='Content-Type: application/json' --post-data="$body" -O /dev/null "$url" 2>/dev/null || true
    fi
}
# 状态变化才提醒（边沿触发防刷屏）；未 enable 只记状态不发
edge_alert() { # edge_alert <键> <新状态> <提醒文本>
    old="$(state_get "$1" '')"
    state_set "$1" "$2"
    # 首次就异常要报；首次正常不报"恢复"（没坏过）
    if [ "$old" != "$2" ] && is_enabled; then
        if [ -n "$old" ]; then notify "$3"
        else case "$2" in ok|clean) ;; *) notify "$3" ;; esac; fi
    fi
}
tick_gate() {
    if ! is_enabled; then
        echo "$TOOL 默认关，tick 不执行。先 enable 再挂 cron。"
        return 1
    fi
    return 0
}
base_status() {
    echo "tool=$TOOL"
    echo "enabled=$(cfg_get enabled 0)"
    echo "last_check=$(state_get last_check never)"
    echo "last_result=$(state_get last_result unknown)"
}
base_cmd() { # 处理 enable/disable，命中返回 0
    case "$1" in
        enable) cfg_set enabled 1; echo "$TOOL 已启用（tick/通知生效）。" ;;
        disable) cfg_set enabled 0; echo "$TOOL 已关闭（手动命令仍可当场跑）。" ;;
        *) return 1 ;;
    esac
    return 0
}

UCI_BIN="${UCI_BIN:-uci}"
usage(){ cat <<'EOF'
用法: network-settings.sh <命令>（默认关，改设置须 enable + --confirm）
  status                 只读：DHCP 池/租约、LAN IP、WAN 方式、IPv6、DMZ、UPnP、模式
  enable|disable         开关本工具（默认关）
  set-dhcp <起始> <数量> <租约如12h> --confirm   DHCP 地址池（只写 UCI）
  set-lan-ip <IP> --confirm    改 LAN IP（只写 UCI 不重启；重启/重连后
                               管理地址变新 IP，先记好，改错有线也进不去）
  set-ipv6 on|off --confirm    IPv6 开关（wan6/dhcpv6，只写 UCI）
  dmz <内网IP>|off --confirm   DMZ 主机（UCI firewall，只动 ruinyan_dmz 段；
                               全端口暴露，没公网 IP 时外网也连不进来）
  upnp on|off --confirm        UPnP 开关（固件装了 miniupnpd 才有，没有明说）
  set-mode router|ap --confirm 路由/AP 模式（只写 UCI 不重启；AP 模式
                               LAN 改 DHCP 客户端、关 DHCP 服务，重启生效，
                               改错可能要重置，先确认上级路由能发地址）
  set-mode repeater            中继模式：只给计划说明，不自动改（见输出）
  set-wan dhcp --confirm       WAN 上网方式 DHCP（改前备份 UCI，只写不重启）
  set-wan pppoe <账号> <密码> --confirm
                               WAN PPPoE（密码只写 UCI 不回显，改前备份）
  set-wan static <IP> <掩码> <网关> [DNS] --confirm
                               WAN 静态 IP（改前备份，只写 UCI 不重启）
  firewall                     防火墙/安全状态（只读）
  set-wan-ping on|off --confirm  WAN 口 ping 开关（改前备份）
  factory-reset                恢复出厂入口说明（不自研乱擦，见输出）
  remote                       远程管理状态（只读；公网远程管理不做，
                               用 Tailscale/tailnet 进，见输出）
  apply --confirm              重启 dnsmasq/firewall 使 DHCP/DMZ/UPnP 生效
                               （LAN IP/模式/IPv6 要重启路由器才稳）
EOF
}

valid_ip(){ echo "$1" | awk -F. 'NF==4{for(i=1;i<=4;i++){if($i!~/^[0-9]+$/||$i<0||$i>255)exit 1}exit 0}{exit 1}'; }
valid_mac(){ case "$(printf '%s' "$1"|tr 'A-Z' 'a-z')" in [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) return 0;; *) return 1;; esac; }
need_confirm(){ for a in "$@"; do [ "$a" = "--confirm" ] && return 0; done
  echo "这是改网络的危险操作，须加 --confirm（网页里会弹确认）。" >&2; return 1; }
need_enabled(){ is_enabled || { echo "$TOOL 默认关，先 enable（启用本身也要确认）。" >&2; return 1; }; }

uci_ok(){ command -v "$UCI_BIN" >/dev/null 2>&1 || { echo "没找到 uci，这台固件用不了本工具。" >&2; return 1; }; }
uget(){ "$UCI_BIN" -q get "$1" 2>/dev/null; }
guard(){ need_enabled && need_confirm "$@" && uci_ok; }
backup_uci(){ # 危险改动前备份相关 UCI，留回滚路
  d="$CONFIG_DIR/uci-backup"; mkdir -p "$d" 2>/dev/null || return 0
  ts="$(date '+%Y%m%d%H%M%S')"
  for f in network dhcp firewall wireless; do
    [ -f "/etc/config/$f" ] && cp "/etc/config/$f" "$d/$f.$ts" 2>/dev/null
  done
  ls -t "$d" 2>/dev/null | tail -n +21 | while read -r old; do rm -f "$d/$old"; done
  echo "改前已备份 UCI 到 $d（回滚：把对应文件拷回 /etc/config/ 后重启）。"
}
do_status(){ base_status; uci_ok || return 1
  echo "dhcp_start=$(uget dhcp.lan.start) dhcp_limit=$(uget dhcp.lan.limit) dhcp_leasetime=$(uget dhcp.lan.leasetime) dhcp_ignore=$(uget dhcp.lan.ignore)"
  echo "lan_proto=$(uget network.lan.proto) lan_ip=$(uget network.lan.ipaddr) lan_netmask=$(uget network.lan.netmask)"
  echo "wan_proto=$(uget network.wan.proto) wan6_disabled=$(uget network.wan6.disabled)"
  echo "wan_username=$(uget network.wan.username)"
  echo "wan_ipaddr=$(uget network.wan.ipaddr) wan_netmask=$(uget network.wan.netmask) wan_gateway=$(uget network.wan.gateway) wan_dns=$(uget network.wan.dns)"
  echo "wan_ping_on=$([ -n "$(uget firewall.ruinyan_wan_ping.proto)" ] && echo on || echo off)"
  echo "ipv6_on=$([ "$(uget network.wan6.disabled)" = "1" ] && echo off || echo on)"
  echo "mode=$([ "$(uget dhcp.lan.ignore)" = "1" ] && echo ap || echo router)"
  echo "dmz_dest=$(uget firewall.ruinyan_dmz.dest_ip)"
  if [ -n "$(uget upnpd.config.enabled)" ]; then echo "upnp_enabled=$(uget upnpd.config.enabled)"
  elif [ -e "${UPNPD_INIT:-/etc/init.d/miniupnpd}" ]; then echo "upnp=installed-no-uci"
  else echo "upnp=not-installed"; fi
  echo "mode_hint=$([ "$(uget dhcp.lan.ignore)" = "1" ] && echo ap-like || echo router-like)"
  echo "note=改动只写 UCI，apply/重启才生效"; }
case "${1:-status}" in
  status) do_status;;
  enable|disable) base_cmd "$1";;
  set-dhcp) guard "$@" || exit 1; backup_uci; start="$2"; limit="$3"; lease="$4"
    case "$start" in ''|*[!0-9]*) echo "起始要数字（如 100）" >&2; exit 2;; esac
    case "$limit" in ''|*[!0-9]*) echo "数量要数字（如 150）" >&2; exit 2;; esac
    case "$lease" in *[!0-9smhd]*|'') echo "租约如 12h/30m/7d" >&2; exit 2;; esac
    [ "$start" -ge 2 ] && [ $((start+limit)) -le 254 ] || { echo "地址池超出网段（start+limit<=254）" >&2; exit 2; }
    "$UCI_BIN" set "dhcp.lan.start=$start"; "$UCI_BIN" set "dhcp.lan.limit=$limit"
    "$UCI_BIN" set "dhcp.lan.leasetime=$lease"; "$UCI_BIN" commit dhcp
    echo "DHCP 池已写 UCI（起始 .$start 共 $limit 个，租约 $lease；apply 重启 dnsmasq 生效，静态绑定别落进池里冲突）。";;
  set-lan-ip) guard "$@" || exit 1; backup_uci; ip="$2"
    valid_ip "$ip" || { echo "IP 格式不对" >&2; exit 2; }
    case "$ip" in 192.168.*|10.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*) ;;
      *) echo "LAN IP 只许私网地址（192.168/10/172.16-31），拒绝 $ip" >&2; exit 2;; esac
    "$UCI_BIN" set "network.lan.ipaddr=$ip"; "$UCI_BIN" set "network.lan.proto=static"
    "$UCI_BIN" commit network
    echo "LAN IP 已写 UCI 为 $ip（没重启、当前连接不断；重启后管理地址变 http://$ip/，DHCP 池/静态绑定记得跟着改网段）。";;
  set-ipv6) guard "$@" || exit 1
    case "$2" in on) v=0;; off) v=1;; *) echo "只认 on/off" >&2; exit 2;; esac
    "$UCI_BIN" set "network.wan6.disabled=$v"
    "$UCI_BIN" set "dhcp.lan.dhcpv6=$([ "$v" = 1 ] && echo disabled || echo server)"
    "$UCI_BIN" commit network; "$UCI_BIN" commit dhcp
    echo "IPv6=$2 已写 UCI（重启路由器最稳；关 IPv6 后纯 v6 服务用不了）。";;
  dmz) guard "$@" || exit 1
    if [ "$2" = "off" ]; then
      "$UCI_BIN" delete firewall.ruinyan_dmz 2>/dev/null; "$UCI_BIN" commit firewall
      echo "DMZ 已删（apply 重载防火墙生效）。"
    else
      valid_ip "$2" || { echo "DMZ 目标要内网 IP 或 off" >&2; exit 2; }
      "$UCI_BIN" set firewall.ruinyan_dmz=redirect
      "$UCI_BIN" set firewall.ruinyan_dmz.name=ruinyan_dmz
      "$UCI_BIN" set firewall.ruinyan_dmz.src=wan
      "$UCI_BIN" set firewall.ruinyan_dmz.dest=lan
      "$UCI_BIN" set "firewall.ruinyan_dmz.dest_ip=$2"
      "$UCI_BIN" set firewall.ruinyan_dmz.proto=all
      "$UCI_BIN" commit firewall
      echo "DMZ 已写 UCI 指向 $2（apply 生效；该机全端口暴露公网，没公网 IP/CGNAT 时外网连不进来；能用端口转发就别用 DMZ）。"
    fi;;
  upnp) guard "$@" || exit 1
    case "$2" in on) v=1;; off) v=0;; *) echo "只认 on/off" >&2; exit 2;; esac
    if [ -z "$(uget upnpd.config.enabled)" ] && ! "$UCI_BIN" -q get upnpd.config >/dev/null 2>&1; then
      echo "固件没装 miniupnpd（无 upnpd UCI 配置），UPnP 开关用不了；暴露情况可用 exposure-audit 查。" >&2; exit 1; fi
    "$UCI_BIN" set "upnpd.config.enabled=$v"; "$UCI_BIN" commit upnpd
    echo "UPnP=$2 已写 UCI（apply 生效；开 UPnP 等于让内网程序自己开端口，介意就关着）。";;
  set-mode) mode="$2"
    if [ "$mode" = "repeater" ]; then
      cat <<'PLAN'
中继模式计划（不自动改）：无线中继要固件驱动支持 STA+AP 并发，
原厂固件常锁死，通用 UCI 硬改容易断联锁门外。要做先在官方
后台看有没有中继/桥接选项；没有就用有线 AP 模式（set-mode ap）
或 Mesh 硬件。本工具不硬凑。
PLAN
      exit 0; fi
    guard "$@" || exit 1; backup_uci
    case "$mode" in
      ap)
        "$UCI_BIN" set network.lan.proto=dhcp
        "$UCI_BIN" set dhcp.lan.ignore=1
        "$UCI_BIN" commit network; "$UCI_BIN" commit dhcp
        echo "AP 模式已写 UCI（LAN 改 DHCP 客户端+关 DHCP 服务，没重启；重启后地址由上级路由发，先去上级后台找新 IP，改错可能要重置）。";;
      router)
        "$UCI_BIN" set network.lan.proto=static
        [ -n "$(uget network.lan.ipaddr)" ] || "$UCI_BIN" set network.lan.ipaddr=192.168.1.1
        "$UCI_BIN" set dhcp.lan.ignore=0
        "$UCI_BIN" commit network; "$UCI_BIN" commit dhcp
        echo "路由模式已写 UCI（LAN 静态+开 DHCP 服务，没重启；重启生效，WAN 口记得接上级/光猫）。";;
      *) echo "mode 只认 router/ap/repeater" >&2; exit 2;;
    esac;;

  set-wan) guard "$@" || exit 1; backup_uci
    case "$2" in
      dhcp) "$UCI_BIN" set network.wan.proto=dhcp
        "$UCI_BIN" delete network.wan.username 2>/dev/null
        "$UCI_BIN" delete network.wan.password 2>/dev/null
        "$UCI_BIN" commit network
        echo "WAN 已写 UCI 为 DHCP（没重启；重启/重拨后生效，改错断网时有线进后台改回或用备份回滚）。";;
      pppoe) [ -n "${3:-}" ] && [ -n "${4:-}" ] || { echo "PPPoE 要账号和密码（密码只写 UCI 不回显）" >&2; exit 2; }
        "$UCI_BIN" set network.wan.proto=pppoe
        "$UCI_BIN" set "network.wan.username=$3"
        "$UCI_BIN" set "network.wan.password=$4"
        "$UCI_BIN" commit network
        echo "WAN 已写 UCI 为 PPPoE（账号已存、密码不回显；没重启，重启/重拨生效）。";;
      static) valid_ip "${3:-}" && valid_ip "${4:-}" && valid_ip "${5:-}" \
          || { echo "静态 IP 要 IP/掩码/网关三项合法地址" >&2; exit 2; }
        "$UCI_BIN" set network.wan.proto=static
        "$UCI_BIN" set "network.wan.ipaddr=$3"
        "$UCI_BIN" set "network.wan.netmask=$4"
        "$UCI_BIN" set "network.wan.gateway=$5"
        [ -n "${6:-}" ] && [ "$6" != "--confirm" ] && "$UCI_BIN" set "network.wan.dns=$6"
        "$UCI_BIN" commit network
        echo "WAN 已写 UCI 为静态 IP $3（没重启；重启生效，填错会断网，用备份回滚）。";;
      *) echo "set-wan 只认 dhcp/pppoe/static" >&2; exit 2;;
    esac;;
  firewall) uci_ok || exit 1
    echo "wan_input=$(uget firewall.@defaults[0].input) wan_forward=$(uget firewall.@defaults[0].forward)"
    echo "dmz_dest=$(uget firewall.ruinyan_dmz.dest_ip)"
    echo "upnp=$(uget upnpd.config.enabled)"
    echo "note=端口转发/DMZ/UPnP/MAC过滤/家长控制在各自卡片；暴露面用 exposure-audit 查";;
  set-wan-ping) guard "$@" || exit 1; backup_uci
    case "$2" in on) v=ACCEPT;; off) v=DROP;; *) echo "只认 on/off" >&2; exit 2;; esac
    # 只动我们自己的 ruinyan_wan_ping 规则段，不改固件默认规则
    "$UCI_BIN" set firewall.ruinyan_wan_ping=rule
    "$UCI_BIN" set firewall.ruinyan_wan_ping.name=ruinyan_wan_ping
    "$UCI_BIN" set firewall.ruinyan_wan_ping.src=wan
    "$UCI_BIN" set firewall.ruinyan_wan_ping.proto=icmp
    "$UCI_BIN" set "firewall.ruinyan_wan_ping.target=$v"
    "$UCI_BIN" commit firewall
    echo "WAN ping=$2 已写 UCI（apply 重载防火墙生效；关 ping 不影响正常上网）。";;
  factory-reset)
    echo "恢复出厂：本工具不自研擦除，只给入口说明。"
    echo "官方路子：官方后台 系统设置>恢复出厂，或长按机身 Reset 键（看说明书时长）。"
    if command -v firstboot >/dev/null 2>&1; then
      echo "检测到固件有 firstboot 命令（官方机制），要用的话 SSH 里手动执行并确认，本卡不代跑。"
    else
      echo "没检测到 firstboot，走官方后台/Reset 键。"
    fi
    echo "恢复前先用 config-backup 备份；恢复后 SSH/米家绑定/我们的工具都要重来。";;
  remote)
    echo "远程管理：公网远程管理不做（把管理界面暴露公网太危险）。"
    echo "现有路子：Tailscale/tailnet 里打开网页界面（只绑局域网+tailnet），"
    echo "或 SSH 经 tailnet。官方 App 的云远程绑厂商账号，本仓不接。";;
  apply) guard "$@" || exit 1
    [ -x "${DNSMASQ_INIT:-/etc/init.d/dnsmasq}" ] && "${DNSMASQ_INIT:-/etc/init.d/dnsmasq}" restart >/dev/null 2>&1 && echo "dnsmasq 已重启。"
    [ -x "${FIREWALL_INIT:-/etc/init.d/firewall}" ] && "${FIREWALL_INIT:-/etc/init.d/firewall}" reload >/dev/null 2>&1 && echo "防火墙已重载。"
    echo "DHCP/DMZ/UPnP 改动已生效；LAN IP/模式/IPv6 请重启路由器。"
    state_set last_check "$(now_str)"; state_set last_result applied;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
