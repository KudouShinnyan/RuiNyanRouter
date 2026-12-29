#!/bin/sh
# RuiNyanRouter usb-share：USB 存储与 Samba/FTP 启停
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 usb-share.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"usb-share","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="usb-share"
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

MOUNTS_FILE="${MOUNTS_FILE:-/proc/mounts}"
usage(){ cat <<'EOF'
用法: usb-share.sh <命令>（默认关）
  status                 USB/外置存储挂载与容量、Samba/FTP 是否装了
  list                   列挂载点（/mnt /media /usb 下或 /dev/sd*）
  enable|disable         开关本工具（默认关；disable 停 Samba/FTP 服务）
  samba on|off --confirm 启停固件自带 Samba（没装明说，不自动装包）
  ftp on|off --confirm   启停固件自带 FTP（vsftpd，没装明说）
说明：只管固件已装的服务，不下载安装软件包（小闪存装不下
也容易砖）。没插 USB 时 status 明说无外置存储，不报错。
分享目录/账号去固件后台或 UCI samba4 配置里设，本工具只启停。
EOF
}

valid_ip(){ echo "$1" | awk -F. 'NF==4{for(i=1;i<=4;i++){if($i!~/^[0-9]+$/||$i<0||$i>255)exit 1}exit 0}{exit 1}'; }
valid_mac(){ case "$(printf '%s' "$1"|tr 'A-Z' 'a-z')" in [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) return 0;; *) return 1;; esac; }
need_confirm(){ for a in "$@"; do [ "$a" = "--confirm" ] && return 0; done
  echo "这是改网络的危险操作，须加 --confirm（网页里会弹确认）。" >&2; return 1; }
need_enabled(){ is_enabled || { echo "$TOOL 默认关，先 enable（启用本身也要确认）。" >&2; return 1; }; }

mounts(){ awk '$2 ~ /^\/(mnt|media|usb)(\/|$)/ || $1 ~ /^\/dev\/sd/ {print $1, $2}' "$MOUNTS_FILE" 2>/dev/null | sort -u; }
svc_init(){ for c in "${SAMBA_INIT:-}" /etc/init.d/samba4 /etc/init.d/samba; do
    [ -n "$c" ] && [ -x "$c" ] && { printf '%s' "$c"; return; }; done; }
ftp_init(){ for c in "${FTP_INIT:-}" /etc/init.d/vsftpd /etc/init.d/pure-ftpd; do
    [ -n "$c" ] && [ -x "$c" ] && { printf '%s' "$c"; return; }; done; }
do_list(){ m="$(mounts)"
  if [ -z "$m" ]; then echo "无外置存储（没插 USB 或没挂载）。"; return 0; fi
  printf '%s\n' "$m" | while read -r dev mp; do
    "${DF_BIN:-df}" -k "$mp" 2>/dev/null | awk -v dev="$dev" -v mp="$mp" 'NR==2{
      printf "%s %s total_kb=%s used_kb=%s avail_kb=%s\n", dev, mp, $2, $3, $4}'
  done; }
svc_ctl(){ name="$1"; init="$2"; onoff="$3"
  need_enabled || return 1; need_confirm "$@" || return 1
  [ -n "$init" ] || { echo "固件没装 $name 服务，本工具不自动装包；要用先在固件软件源里装。" >&2; return 1; }
  case "$onoff" in
    on) "$init" enable >/dev/null 2>&1; "$init" start && echo "$name 已启动（只建议局域网用，别映射公网）。";;
    off) "$init" stop; "$init" disable >/dev/null 2>&1; echo "$name 已停止。";;
    *) echo "只认 on/off" >&2; return 2;;
  esac; }
case "${1:-status}" in
  status) base_status; do_list
    echo "samba=$([ -n "$(svc_init)" ] && echo installed || echo not-installed)"
    echo "ftp=$([ -n "$(ftp_init)" ] && echo installed || echo not-installed)";;
  list) do_list;;
  enable) base_cmd enable; echo "提醒：samba/ftp 启停还要逐个 --confirm。";;
  disable) base_cmd disable
    [ -n "$(svc_init)" ] && "$(svc_init)" stop >/dev/null 2>&1
    [ -n "$(ftp_init)" ] && "$(ftp_init)" stop >/dev/null 2>&1
    echo "Samba/FTP 服务已停（装着的才停）。";;
  samba) svc_ctl Samba "$(svc_init)" "${2:-}" "$@";;
  ftp) svc_ctl FTP "$(ftp_init)" "${2:-}" "$@";;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
