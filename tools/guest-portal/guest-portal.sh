#!/bin/sh
# RuiNyanRouter guest-portal：访客兑换码 portal
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 device-watch.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"device-watch","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="guest-portal"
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


CODES="$CONFIG_DIR/guest-portal.codes"
IPTABLES_BIN="${IPTABLES_BIN:-iptables}"
usage(){ cat <<'EOF'
用法: guest-portal.sh <命令>
  status                 状态（默认关，实验）
  enable|disable         开关（默认关；disable 撤规则）
  gen [数量] [小时]      生成兑换码（默认 1 个/24 小时）
  list                   列码与状态
  redeem <码> <MAC>      兑换：放行该 MAC（portal 页调用同一逻辑）
  revoke <MAC>           撤销放行
  apply [--dry-run]      落 iptables（需 enable；默认只放行已兑换）
  tick                   cron 用：清理过期放行
实验功能：默认拒绝链只管转发流量，配错可能断访客网；
主人设备 MAC 先 set owner_mac 豁免。码靠手动发/自动发卡。
EOF
}
codes_touch(){ mkdir -p "$CONFIG_DIR"; [ -f "$CODES" ]||:>"$CODES"; chmod 600 "$CODES"; }
do_gen(){ n="${1:-1}"; hours="${2:-24}"; codes_touch
  i=0; while [ "$i" -lt "$n" ]; do
    code="$(head -c 6 /dev/urandom 2>/dev/null | od -An -tx1 | tr -d ' \n' | tr 'a-f' 'A-F')"
    [ -n "$code" ] || code="C$(date +%s)$i"
    echo "$code unused $hours" >> "$CODES"; echo "$code"; i=$((i+1)); done; chmod 600 "$CODES"; }
do_redeem(){ code="${1:-}"; mac="$(printf '%s' "${2:-}"|tr 'A-Z' 'a-z')"
  codes_touch
  line="$(grep "^$code unused " "$CODES" || true)"
  [ -n "$line" ] || { echo "码无效或已用。" >&2; return 1; }
  hours="$(echo "$line"|awk '{print $3}')"; exp=$(( $(now_epoch)+hours*3600 ))
  grep -v "^$code " "$CODES" > "$CODES.tmp" || true; mv "$CODES.tmp" "$CODES"
  echo "$code used-by $mac $exp" >> "$CODES"; chmod 600 "$CODES"
  echo "兑换成功，$mac 放行 ${hours} 小时。"; is_enabled && do_apply; }
do_apply(){ dry=0; [ "${1:-}" = "--dry-run" ] && dry=1
  if [ "$dry" = 0 ] && ! is_enabled; then echo "默认关，先 enable（或 --dry-run）。" >&2; return 1; fi
  codes_touch; now="$(now_epoch)"; owner="$(cfg_get owner_mac '')"
  cmds="$IPTABLES_BIN -N RUINYAN_GUEST 2>/dev/null; $IPTABLES_BIN -F RUINYAN_GUEST"
  [ -n "$owner" ] && cmds="$cmds
$IPTABLES_BIN -A RUINYAN_GUEST -m mac --mac-source $owner -j RETURN"
  while read -r code st mac exp; do
    [ "$st" = "used-by" ] || continue; [ "$exp" -gt "$now" ] || continue
    cmds="$cmds
$IPTABLES_BIN -A RUINYAN_GUEST -m mac --mac-source $mac -j RETURN"
  done < "$CODES"
  cmds="$cmds
$IPTABLES_BIN -A RUINYAN_GUEST -j DROP
$IPTABLES_BIN -C FORWARD -j RUINYAN_GUEST 2>/dev/null || $IPTABLES_BIN -I FORWARD 1 -j RUINYAN_GUEST"
  if [ "$dry" = 1 ]; then echo "[dry-run] 将执行（注意末尾 DROP 只应挂访客网段，挂全网会断未兑换设备）："; printf '%s\n' "$cmds"; return 0; fi
  printf '%s\n' "$cmds" | sh && echo "访客放行规则已落（硬件加速可能绕过）。"; }
do_clear(){ "$IPTABLES_BIN" -D FORWARD -j RUINYAN_GUEST 2>/dev/null; "$IPTABLES_BIN" -F RUINYAN_GUEST 2>/dev/null; echo "访客规则已撤。"; }
case "${1:-status}" in
  status) base_status; codes_touch; echo "owner_mac=$(cfg_get owner_mac '')"; echo "codes=$(grep -c . "$CODES" || true)";;
  enable) base_cmd enable;;
  disable) base_cmd disable; do_clear;;
  set) [ "${2:-}" = owner_mac ] && { cfg_set owner_mac "$(printf '%s' "${3:-}"|tr 'A-Z' 'a-z')"; echo ok; } || { echo "set 只认 owner_mac" >&2; exit 2; };;
  gen) shift; do_gen "$@";;
  list) codes_touch; cat "$CODES";;
  redeem) shift; do_redeem "$@";;
  revoke) mac="$(printf '%s' "${2:-}"|tr 'A-Z' 'a-z')"; codes_touch
    grep -v "used-by $mac " "$CODES" > "$CODES.tmp" || true; mv "$CODES.tmp" "$CODES"; chmod 600 "$CODES"
    echo "已撤销 $mac"; is_enabled && do_apply;;
  apply) shift; do_apply "$@";;
  tick) tick_gate || exit 1; do_apply;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
