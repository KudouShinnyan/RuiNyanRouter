#!/bin/sh
# RuiNyanRouter device-control：设备管控（禁网/限速）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 device-watch.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"device-watch","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="device-control"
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
TC_BIN="${TC_BIN:-tc}"
RULES="$CONFIG_DIR/device-control.rules"
usage(){ cat <<'EOF'
用法: device-control.sh <命令>
  status                 状态（默认关）
  enable|disable         开关管控生效（默认关；关=撤下全部规则）
  block <MAC|IP> [分钟]  禁网（0/不填=长期；到期 tick 自动解除）
  unblock <MAC|IP>       解除禁网
  limit <IP> <kbps>      限速下行（tc HTB，需 tc；0=解除）
  list                   列管控名单
  apply [--dry-run]      把名单落到 iptables/tc（需 enable）
  clear                  撤下全部规则（名单保留）
  tick                   cron 用：解除到期禁网并 apply
注意：硬件加速可能绕过 iptables/tc，禁了还通先关硬件加速再测；
主人设备别禁，禁错 SSH 里 clear 恢复。
EOF
}
valid_target(){ case "$1" in *[!0-9a-fA-F.:]*) return 1;; *:*:*:*:*:*) [ ${#1} -eq 17 ];; *.*.*.*) echo "$1"|awk -F. 'NF==4{for(i=1;i<=4;i++)if($i<0||$i>255)exit 1;exit 0}{exit 1}';; *) return 1;; esac; }
norm(){ printf '%s' "$1"|tr 'A-Z' 'a-z'; }
rules_touch(){ mkdir -p "$CONFIG_DIR"; [ -f "$RULES" ]||:>"$RULES"; chmod 600 "$RULES"; }
do_block(){ t="$(norm "${1:-}")"; mins="${2:-0}"
  valid_target "$t" || { echo "目标格式不对（MAC 或 IPv4）：$1" >&2; return 2; }
  case "$mins" in *[!0-9]*|'') echo "分钟要数字" >&2; return 2;; esac
  exp=0; [ "$mins" -gt 0 ] && exp=$(( $(now_epoch)+mins*60 ))
  rules_touch; grep -v "^block $t " "$RULES" > "$RULES.tmp" || true; mv "$RULES.tmp" "$RULES"
  echo "block $t $exp" >> "$RULES"; chmod 600 "$RULES"
  echo "已登记禁网 $t$([ "$exp" -gt 0 ] && echo "（${mins}分钟后到期）")。$(is_enabled && echo '正在 apply…' || echo '默认关，enable 后 apply 才生效。')"
  is_enabled && do_apply; }
do_unblock(){ t="$(norm "${1:-}")"; rules_touch
  grep -v "^block $t " "$RULES" > "$RULES.tmp" || true; mv "$RULES.tmp" "$RULES"; chmod 600 "$RULES"
  echo "已解除 $t"; is_enabled && do_apply; }
do_limit(){ ip="${1:-}"; kbps="${2:-}"
  valid_target "$ip" || { echo "限速只认 IPv4" >&2; return 2; }
  case "$kbps" in *[!0-9]*|'') echo "kbps 要数字（0=解除）" >&2; return 2;; esac
  rules_touch; grep -v "^limit $ip " "$RULES" > "$RULES.tmp" || true; mv "$RULES.tmp" "$RULES"
  [ "$kbps" -gt 0 ] && echo "limit $ip $kbps" >> "$RULES"; chmod 600 "$RULES"
  echo "已登记限速 $ip ${kbps}kbps。$(is_enabled || echo '默认关，enable 后 apply 才生效。')"
  is_enabled && do_apply; }
ipt_rule(){ # ipt_rule <目标> 输出 iptables 参数
  case "$1" in *:*) echo "-m mac --mac-source $1";; *) echo "-s $1";; esac; }
do_apply(){ dry=0; [ "${1:-}" = "--dry-run" ] && dry=1
  if [ "$dry" = 0 ] && ! is_enabled; then echo "默认关，先 enable（或 apply --dry-run 只看命令）。" >&2; return 1; fi
  rules_touch; now="$(now_epoch)"
  cmds="$IPTABLES_BIN -N RUINYAN_CONTROL 2>/dev/null; $IPTABLES_BIN -F RUINYAN_CONTROL"
  while read -r kind target val; do
    [ "$kind" = block ] || continue
    [ "$val" -gt 0 ] && [ "$val" -le "$now" ] && continue
    cmds="$cmds
$IPTABLES_BIN -A RUINYAN_CONTROL $(ipt_rule "$target") -j DROP"
  done < "$RULES"
  cmds="$cmds
$IPTABLES_BIN -C FORWARD -j RUINYAN_CONTROL 2>/dev/null || $IPTABLES_BIN -I FORWARD 1 -j RUINYAN_CONTROL"
  # 限速：br-lan 下行 HTB，按 IP 分类（tc 不在就明说跳过）
  if grep -q '^limit ' "$RULES"; then
    if command -v "$TC_BIN" >/dev/null 2>&1 || [ "$dry" = 1 ]; then
      dev="$(cfg_get lan_dev br-lan)"
      cmds="$cmds
$TC_BIN qdisc del dev $dev root 2>/dev/null; $TC_BIN qdisc add dev $dev root handle 1: htb default 999
$TC_BIN class add dev $dev parent 1: classid 1:999 htb rate 1000mbit"
      n=10
      while read -r kind target val; do [ "$kind" = limit ] || continue; n=$((n+1))
        cmds="$cmds
$TC_BIN class add dev $dev parent 1: classid 1:$n htb rate ${val}kbit ceil ${val}kbit
$TC_BIN filter add dev $dev protocol ip parent 1: prio 1 u32 match ip dst $target flowid 1:$n"
      done < "$RULES"
    else echo "本机没 tc，限速跳过（禁网照常）。" >&2; fi
  fi
  if [ "$dry" = 1 ]; then echo "[dry-run] 将执行："; printf '%s\n' "$cmds"; return 0; fi
  printf '%s\n' "$cmds" | sh && { state_set last_result applied; state_set last_check "$(now_str)"; echo "管控规则已落（硬件加速机型可能绕过，实测为准）。"; }
}
do_clear(){ "$IPTABLES_BIN" -D FORWARD -j RUINYAN_CONTROL 2>/dev/null; "$IPTABLES_BIN" -F RUINYAN_CONTROL 2>/dev/null
  dev="$(cfg_get lan_dev br-lan)"; command -v "$TC_BIN" >/dev/null 2>&1 && "$TC_BIN" qdisc del dev "$dev" root 2>/dev/null
  state_set last_result cleared; echo "规则已撤（名单保留，apply 可恢复）。"; }
do_tick(){ tick_gate || return 1; now="$(now_epoch)"; rules_touch
  awk -v now="$now" '!($1=="block" && $3>0 && $3<=now)' "$RULES" > "$RULES.tmp"; mv "$RULES.tmp" "$RULES"; chmod 600 "$RULES"
  do_apply; }
case "${1:-status}" in
  status) base_status; rules_touch; echo "rules=$(grep -c . "$RULES" || true)";;
  enable) base_cmd enable; do_apply;;
  disable) base_cmd disable; do_clear;;
  block) shift; do_block "$@";;
  unblock) shift; do_unblock "$@";;
  limit) shift; do_limit "$@";;
  list) rules_touch; cat "$RULES";;
  apply) shift; do_apply "$@";;
  clear) do_clear;;
  tick) do_tick;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
