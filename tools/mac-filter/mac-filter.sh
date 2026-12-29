#!/bin/sh
# RuiNyanRouter mac-filter：MAC 过滤黑白名单（防蹭网）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 mac-filter.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"mac-filter","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="mac-filter"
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

IPTABLES_BIN="${IPTABLES_BIN:-iptables}"
RULES="$CONFIG_DIR/mac-filter.rules"
usage(){ cat <<'EOF'
用法: mac-filter.sh <命令>（默认关，实验）
  status                 状态：模式/名单数/主人 MAC
  enable|disable         开关（默认关；disable 撤下过滤链）
  set mode blacklist|whitelist   黑名单=名单内断网；白名单=只许名单内
                                 无线上网（防蹭网，配错会把自己也拦，
                                 必须先 set owner 自己的 MAC）
  set owner <MAC>        主人设备 MAC（白名单永远放行，防锁门外）
  add <MAC>              名单加一个
  remove <MAC>           名单删一个
  list                   列名单
  apply [--dry-run]      落 iptables 自有链（只拦无线 wl+ 转发）
  tick                   cron 用（每 5 分钟重落，重启后恢复）
注意：MAC 可伪造，随机 MAC 设备每次换地址，白名单会误伤；
硬件加速可能绕过。真防蹭网靠强密码+WPA2/WPA3，本工具是辅助。
EOF
}

valid_ip(){ echo "$1" | awk -F. 'NF==4{for(i=1;i<=4;i++){if($i!~/^[0-9]+$/||$i<0||$i>255)exit 1}exit 0}{exit 1}'; }
valid_mac(){ case "$(printf '%s' "$1"|tr 'A-Z' 'a-z')" in [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) return 0;; *) return 1;; esac; }
need_confirm(){ for a in "$@"; do [ "$a" = "--confirm" ] && return 0; done
  echo "这是改网络的危险操作，须加 --confirm（网页里会弹确认）。" >&2; return 1; }
need_enabled(){ is_enabled || { echo "$TOOL 默认关，先 enable（启用本身也要确认）。" >&2; return 1; }; }

rules_touch(){ mkdir -p "$CONFIG_DIR"; [ -f "$RULES" ]||:>"$RULES"; chmod 600 "$RULES"; }
do_apply(){ dry=0; [ "${1:-}" = "--dry-run" ] && dry=1
  if [ "$dry" = 0 ] && ! is_enabled; then echo "默认关，先 enable（或 apply --dry-run 只看）。" >&2; return 1; fi
  mode="$(cfg_get mode blacklist)"; owner="$(cfg_get owner '')"; rules_touch
  if [ "$mode" = "whitelist" ] && [ -z "$owner" ]; then
    echo "白名单模式必须先 set owner <自己的MAC>，不然可能把自己锁门外。拒绝 apply。" >&2; return 1; fi
  cmds="$IPTABLES_BIN -N RUINYAN_MACFILTER 2>/dev/null; $IPTABLES_BIN -F RUINYAN_MACFILTER"
  if [ "$mode" = "blacklist" ]; then
    while read -r mac; do valid_mac "$mac" || continue
      cmds="$cmds
$IPTABLES_BIN -A RUINYAN_MACFILTER -i wl+ -m mac --mac-source $mac -j DROP"
    done < "$RULES"
  else
    cmds="$cmds
$IPTABLES_BIN -A RUINYAN_MACFILTER -i wl+ -m mac --mac-source $owner -j RETURN"
    while read -r mac; do valid_mac "$mac" || continue
      cmds="$cmds
$IPTABLES_BIN -A RUINYAN_MACFILTER -i wl+ -m mac --mac-source $mac -j RETURN"
    done < "$RULES"
    cmds="$cmds
$IPTABLES_BIN -A RUINYAN_MACFILTER -i wl+ -j DROP"
  fi
  cmds="$cmds
$IPTABLES_BIN -C FORWARD -j RUINYAN_MACFILTER 2>/dev/null || $IPTABLES_BIN -I FORWARD 1 -j RUINYAN_MACFILTER"
  if [ "$dry" = 1 ]; then echo "[dry-run] 模式=$mode 将执行："; printf '%s\n' "$cmds"; return 0; fi
  printf '%s\n' "$cmds" | sh
  state_set last_check "$(now_str)"; state_set last_result "applied-$mode"
  echo "MAC 过滤已落（$mode，只拦无线转发；硬件加速可能绕过）。"; }
do_clear(){ "$IPTABLES_BIN" -D FORWARD -j RUINYAN_MACFILTER 2>/dev/null
  "$IPTABLES_BIN" -F RUINYAN_MACFILTER 2>/dev/null; echo "过滤链已撤（名单保留）。"; }
case "${1:-status}" in
  status) base_status; rules_touch
    echo "mode=$(cfg_get mode blacklist)"; echo "owner=$(cfg_get owner '')"
    echo "rules=$(grep -c . "$RULES" || true)";;
  enable) base_cmd enable; do_apply || echo "已启用但 apply 没落（看上面原因），修好再 apply。";;
  disable) base_cmd disable; do_clear;;
  set) case "${2:-}" in
      mode) case "${3:-}" in blacklist|whitelist) cfg_set mode "$3"; echo "模式=$3（enable/apply 生效）";;
          *) echo "mode 只认 blacklist/whitelist" >&2; exit 2;; esac;;
      owner) mac="$(printf '%s' "${3:-}"|tr 'A-Z' 'a-z')"
        valid_mac "$mac" || { echo "MAC 格式不对" >&2; exit 2; }
        cfg_set owner "$mac"; echo "主人 MAC 已设（白名单永远放行）。";;
      *) echo "set 只认 mode/owner" >&2; exit 2;; esac;;
  add) mac="$(printf '%s' "${2:-}"|tr 'A-Z' 'a-z')"
    valid_mac "$mac" || { echo "MAC 格式不对" >&2; exit 2; }
    rules_touch; grep -qx "$mac" "$RULES" || echo "$mac" >> "$RULES"; chmod 600 "$RULES"
    echo "已加 $mac。"; is_enabled && do_apply;;
  remove) mac="$(printf '%s' "${2:-}"|tr 'A-Z' 'a-z')"; rules_touch
    grep -vx "$mac" "$RULES" > "$RULES.tmp" || true; mv "$RULES.tmp" "$RULES"; chmod 600 "$RULES"
    echo "已删 $mac。"; is_enabled && do_apply;;
  list) rules_touch; cat "$RULES";;
  apply) shift; do_apply "$@";; 
  tick) tick_gate || exit 1; do_apply;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
