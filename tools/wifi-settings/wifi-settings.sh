#!/bin/sh
# RuiNyanRouter wifi-settings：WiFi 设置（SSID/密码/信道/频宽/功率/隐藏/漫游）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 wifi-settings.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"wifi-settings","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="wifi-settings"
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
用法: wifi-settings.sh <命令>（默认关，改设置须 enable + --confirm）
  status                 只读列 WiFi 段：SSID/加密/信道/频宽/功率/隐藏（密码不回显）
  enable|disable         开关本工具（默认关）
  set-ssid <段> <名称> --confirm        改 SSID（只写 UCI，不自动生效）
  set-key <段> <密码> --confirm         改密码 8-63 位（不回显不记日志，只写 UCI）
  set-channel <设备段> <信道|auto> --confirm
  set-htmode <设备段> <HT20|HT40|VHT20|VHT40|VHT80|HE20|HE40|HE80|HE160> --confirm
  set-txpower <设备段> <dBm 0-30> --confirm
  set-hidden <段> on|off --confirm      隐藏 SSID
  set-roaming <段> on|off --confirm     802.11r/k/v 漫游开关（固件不支持会无效）
  set-same-ssid <名称> --confirm        双频同名（伪双频合一：同 SSID，
                                        不是厂商的智能选频/漫游引导）
  apply --confirm        重载 WiFi 使上面的改动生效（无线会短暂断开）
改 SSID/密码后已连设备要用新名字/密码重连；先想好再 apply。
段名从 status 里看（主网/访客段都在，访客密码也在这里改）。
EOF
}

valid_ip(){ echo "$1" | awk -F. 'NF==4{for(i=1;i<=4;i++){if($i!~/^[0-9]+$/||$i<0||$i>255)exit 1}exit 0}{exit 1}'; }
valid_mac(){ case "$(printf '%s' "$1"|tr 'A-Z' 'a-z')" in [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) return 0;; *) return 1;; esac; }
need_confirm(){ for a in "$@"; do [ "$a" = "--confirm" ] && return 0; done
  echo "这是改网络的危险操作，须加 --confirm（网页里会弹确认）。" >&2; return 1; }
need_enabled(){ is_enabled || { echo "$TOOL 默认关，先 enable（启用本身也要确认）。" >&2; return 1; }; }

uci_ok(){ command -v "$UCI_BIN" >/dev/null 2>&1 || { echo "没找到 uci，这台固件用不了本工具。" >&2; return 1; }; }
sec_exists(){ "$UCI_BIN" -q get "wireless.$1" >/dev/null 2>&1; }
sec_get(){ "$UCI_BIN" -q get "wireless.$1.$2" 2>/dev/null; }
wifi_reload(){
  if [ -n "${WIFI_RELOAD_CMD:-}" ]; then "$WIFI_RELOAD_CMD"
  elif command -v wifi >/dev/null 2>&1; then wifi reload >/dev/null 2>&1 || wifi >/dev/null 2>&1
  else echo "找不到 wifi 命令，已改 UCI 但没重载。" >&2; return 1; fi; }
do_status(){ base_status; uci_ok || return 1
  "$UCI_BIN" show wireless 2>/dev/null | awk '
    function unq(v){ gsub(/^'\''|'\''$/,"",v); return v }
    /^wireless\.[^.=]+=wifi-device/ { sec=$0; sub(/^wireless\./,"",sec); sub(/=.*/,"",sec); dev[sec]=1 }
    /^wireless\.[^.=]+=wifi-iface/ { sec=$0; sub(/^wireless\./,"",sec); sub(/=.*/,"",sec); iface[sec]=1 }
    { line=$0; sub(/^wireless\./,"",line); eq=index(line,"="); kv=substr(line,1,eq-1);
      dot=index(kv,"."); if (dot==0) next; sec=substr(kv,1,dot-1); key=substr(kv,dot+1);
      if (key=="key" || key=="password") next
      val[sec SUBSEP key]=unq(substr(line,eq+1)) }
    END { for (s in dev) printf "device %s channel=%s htmode=%s txpower=%s band=%s disabled=%s\n", s,
            val[s SUBSEP "channel"], val[s SUBSEP "htmode"], val[s SUBSEP "txpower"],
            val[s SUBSEP "band"], val[s SUBSEP "disabled"]
          for (s in iface) printf "iface %s ssid=%s encryption=%s network=%s device=%s hidden=%s disabled=%s roaming_r=%s\n", s,
            val[s SUBSEP "ssid"], val[s SUBSEP "encryption"], val[s SUBSEP "network"],
            val[s SUBSEP "device"], val[s SUBSEP "hidden"], val[s SUBSEP "disabled"],
            val[s SUBSEP "ieee80211r"] }' | sort
  echo "note=密码不回显；改动只写 UCI，apply 才重载生效"; }
guard(){ need_enabled && need_confirm "$@" && uci_ok; }
case "${1:-status}" in
  status) do_status;;
  enable|disable) base_cmd "$1";;
  set-ssid) guard "$@" || exit 1; sec="$2"; name="$3"
    sec_exists "$sec" || { echo "段 $sec 不存在，先 status 看段名。" >&2; exit 2; }
    [ -n "$name" ] && [ "${#name}" -le 32 ] || { echo "SSID 要 1-32 字符" >&2; exit 2; }
    "$UCI_BIN" set "wireless.$sec.ssid=$name" && "$UCI_BIN" commit wireless
    echo "段 $sec SSID 已写 UCI（未生效，apply 重载后设备要用新名字重连）。";;
  set-key) guard "$@" || exit 1; sec="$2"; key="$3"
    sec_exists "$sec" || { echo "段 $sec 不存在。" >&2; exit 2; }
    [ "${#key}" -ge 8 ] && [ "${#key}" -le 63 ] || { echo "密码要 8-63 位" >&2; exit 2; }
    "$UCI_BIN" set "wireless.$sec.key=$key" && "$UCI_BIN" commit wireless
    echo "段 $sec 密码已写 UCI（不回显；未生效，apply 后设备要用新密码重连）。";;
  set-channel) guard "$@" || exit 1; sec="$2"; ch="$3"
    sec_exists "$sec" || { echo "设备段 $sec 不存在。" >&2; exit 2; }
    case "$ch" in auto) ;; ''|*[!0-9]*) echo "信道要数字或 auto" >&2; exit 2;;
      *) [ "$ch" -ge 1 ] && [ "$ch" -le 196 ] || { echo "信道超出范围" >&2; exit 2; };; esac
    "$UCI_BIN" set "wireless.$sec.channel=$ch" && "$UCI_BIN" commit wireless
    echo "段 $sec 信道已写 UCI（apply 生效；选信道前可先用 channel-scan 看占用）。";;
  set-htmode) guard "$@" || exit 1; sec="$2"; mode="$3"
    sec_exists "$sec" || { echo "设备段 $sec 不存在。" >&2; exit 2; }
    case "$mode" in HT20|HT40|VHT20|VHT40|VHT80|HE20|HE40|HE80|HE160) ;;
      *) echo "频宽只认 HT20/HT40/VHT20/VHT40/VHT80/HE20/HE40/HE80/HE160" >&2; exit 2;; esac
    "$UCI_BIN" set "wireless.$sec.htmode=$mode" && "$UCI_BIN" commit wireless
    echo "段 $sec 频宽已写 UCI（apply 生效；硬件不支持的档位会被固件忽略）。";;
  set-txpower) guard "$@" || exit 1; sec="$2"; dbm="$3"
    sec_exists "$sec" || { echo "设备段 $sec 不存在。" >&2; exit 2; }
    case "$dbm" in ''|*[!0-9]*) echo "功率要 0-30 的数字（dBm）" >&2; exit 2;; esac
    [ "$dbm" -le 30 ] || { echo "功率要 0-30 dBm" >&2; exit 2; }
    "$UCI_BIN" set "wireless.$sec.txpower=$dbm" && "$UCI_BIN" commit wireless
    echo "段 $sec 功率已写 UCI（apply 生效；超法规/硬件上限会被钳制）。";;
  set-hidden|set-roaming) guard "$@" || exit 1; cmd="$1"; sec="$2"; onoff="$3"
    sec_exists "$sec" || { echo "段 $sec 不存在。" >&2; exit 2; }
    case "$onoff" in on) v=1;; off) v=0;; *) echo "只认 on/off" >&2; exit 2;; esac
    if [ "$cmd" = "set-hidden" ]; then
      "$UCI_BIN" set "wireless.$sec.hidden=$v" && "$UCI_BIN" commit wireless
      echo "段 $sec 隐藏 SSID=$onoff 已写 UCI（apply 生效；隐藏后新设备要手动输名字）。"
    else
      "$UCI_BIN" set "wireless.$sec.ieee80211r=$v"
      "$UCI_BIN" set "wireless.$sec.ieee80211k=$v"
      "$UCI_BIN" set "wireless.$sec.ieee80211v=$v"
      "$UCI_BIN" commit wireless
      echo "段 $sec 802.11r/k/v=$onoff 已写 UCI（apply 生效；固件/驱动不支持则无效，多 AP 漫游才用得上）。"
    fi;;
  set-same-ssid) guard "$@" || exit 1; name="$2"
    [ -n "$name" ] && [ "${#name}" -le 32 ] || { echo "SSID 要 1-32 字符" >&2; exit 2; }
    n=0
    for sec in $("$UCI_BIN" show wireless 2>/dev/null | sed -n "s/^wireless\.\([^.=]*\)\.network='lan'.*/\1/p"); do
      "$UCI_BIN" set "wireless.$sec.ssid=$name"; n=$((n+1)); done
    [ "$n" -gt 0 ] || { echo "没找到主网段（network=lan）。" >&2; exit 1; }
    "$UCI_BIN" commit wireless
    echo "已把 $n 个主网段 SSID 统一成同名（伪双频合一，apply 生效；选频靠设备自己，不是厂商智能引导）。"
    echo "提醒：双频密码也要一致设备才好漫游，逐段 set-key 设成一样。";;
  apply) guard "$@" || exit 1; wifi_reload && echo "WiFi 已重载，改动生效（无线短暂断开过）。"
    state_set last_check "$(now_str)"; state_set last_result applied;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
