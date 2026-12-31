#!/bin/sh
# RuiNyanRouter custom-scripts：自定义脚本/二进制（主人专属）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 device-watch.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"device-watch","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="custom-scripts"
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


CUSTOM_DIR="${RUINYAN_CUSTOM_DIR:-/data/ruinyan-router/custom}"
REGISTRY="$CONFIG_DIR/custom-scripts.registry"
AUDIT="$STATE_DIR/custom-scripts.audit"
usage(){ cat <<'EOF'
用法: custom-scripts.sh <命令>   （主人专属，默认关）
  status                 状态与已登记脚本数
  enable|disable         总开关（默认关；关着不能跑、tick 不执行）
  list                   列脚本（名字/类型/定时/大小/sha256 前 12 位）
  add <名字> <文件>      把脚本文件收进来（存 custom 目录 700，名字字母数字_-）
  add-binary <名字> <绝对路径>  登记已有二进制（原地不动，不复制）
  schedule <名字> <HH:MM|off>   每天定时跑（tick 每分钟查，同分钟不重复）
  set timeout <秒>       单次运行超时（默认 60，上限 600）
  run <名字> --confirm   手动跑（必须已 enable 且带 --confirm；网页跑也一样）
  remove <名字> --confirm  删登记（收进来的脚本文件一并删；二进制只删登记）
  audit [行数]           看审计日志（谁/何时/跑了什么/结果）
  boot-enable <名字> [顺序]  登记开机自启（默认顺序 90）
  boot-disable <名字>    取消开机自启
  boot                   开机钩子：按顺序跑已登记脚本（须 enable）
  tick                   cron 用：已 enable 才跑到点脚本
护栏：默认关、运行二次确认、名字白名单、超时杀掉、每次运行记审计。
脚本以 root 跑，等于把路由器交给它——只放自己信得过的。
网页只能列/跑/设定时/删，添加脚本走 SSH（网页不收脚本内容）。
EOF
}
valid_name(){ case "$1" in ''|*[!A-Za-z0-9_-]*|-*|_*) return 1;; esac; [ "${#1}" -le 32 ]; }
reg_touch(){ mkdir -p "$CONFIG_DIR" "$CUSTOM_DIR" "$STATE_DIR"; chmod 700 "$CUSTOM_DIR" 2>/dev/null
  [ -f "$REGISTRY" ] || : > "$REGISTRY"; chmod 600 "$REGISTRY"; }
# registry 行：name|kind|path|schedule|boot(顺序数字或off)
reg_get(){ reg_touch; awk -F'|' -v n="$1" '$1==n{print; exit}' "$REGISTRY"; }
reg_put(){ reg_touch; grep -v "^$1|" "$REGISTRY" > "$REGISTRY.tmp" || true
  printf '%s|%s|%s|%s|%s\n' "$1" "$2" "$3" "$4" "${5:-off}" >> "$REGISTRY.tmp"
  mv "$REGISTRY.tmp" "$REGISTRY"; chmod 600 "$REGISTRY"; }
reg_del(){ reg_touch; grep -v "^$1|" "$REGISTRY" > "$REGISTRY.tmp" || true
  mv "$REGISTRY.tmp" "$REGISTRY"; chmod 600 "$REGISTRY"; }
audit_log(){ mkdir -p "$STATE_DIR"
  [ -f "$AUDIT" ] && [ "$(wc -c < "$AUDIT" 2>/dev/null || echo 0)" -gt 65536 ] && mv "$AUDIT" "$AUDIT.1" 2>/dev/null
  printf '%s %s\n' "$(now_str)" "$1" >> "$AUDIT"; chmod 600 "$AUDIT" 2>/dev/null; }
sha_short(){ if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" 2>/dev/null | cut -c1-12
  elif command -v openssl >/dev/null 2>&1; then openssl dgst -sha256 "$1" 2>/dev/null | awk '{print substr($NF,1,12)}'
  else echo unknown; fi; }
run_one(){ # run_one <名字> <来源 manual|tick> [参数...]
  name="$1"; src="$2"; shift 2
  line="$(reg_get "$name")"; [ -n "$line" ] || { echo "没这个脚本：$name（list 看已登记）" >&2; return 1; }
  kind="$(printf '%s' "$line"|cut -d'|' -f2)"; path="$(printf '%s' "$line"|cut -d'|' -f3)"
  [ -f "$path" ] || { echo "脚本文件不在了：$path" >&2; audit_log "run $name src=$src rc=missing"; return 1; }
  timeout_s="$(cfg_get timeout 60)"; case "$timeout_s" in ''|*[!0-9]*) timeout_s=60;; esac
  [ "$timeout_s" -gt 600 ] && timeout_s=600
  start="$(now_epoch)"
  if command -v timeout >/dev/null 2>&1; then
    if timeout -t 1 true 2>/dev/null; then TO="timeout -t $timeout_s"; else TO="timeout $timeout_s"; fi
  else TO=""; fi
  if [ "$kind" = "script" ]; then $TO sh "$path" "$@"; rc=$?
  else $TO "$path" "$@"; rc=$?; fi
  dur=$(( $(now_epoch)-start ))
  audit_log "run $name src=$src rc=$rc dur=${dur}s sha=$(sha_short "$path")"
  state_set last_check "$(now_str)"; state_set last_result "$name rc=$rc"
  echo "[$name] 退出码 $rc，用时 ${dur}s（审计已记）"
  [ "$rc" = "124" ] && echo "超时被杀（上限 ${timeout_s}s，set timeout 可改）。" >&2
  return "$rc"; }
case "${1:-status}" in
  status) base_status; reg_touch; echo "scripts=$(grep -c . "$REGISTRY" || true)"; echo "custom_dir=$CUSTOM_DIR"; echo "timeout=$(cfg_get timeout 60)";;
  enable) base_cmd enable; audit_log "enable"; echo "提醒：脚本以 root 跑，只放自己信得过的。";;
  disable) base_cmd disable; audit_log "disable";;
  list) reg_touch
    if [ ! -s "$REGISTRY" ]; then echo "还没登记脚本。SSH 里 add <名字> <文件> 添加。"; exit 0; fi
    while IFS='|' read -r n k p s b; do
      [ -n "$n" ] || continue
      sz="$(wc -c < "$p" 2>/dev/null || echo '?')"
      echo "$n kind=$k schedule=${s:-off} boot=${b:-off} size=$sz sha=$(sha_short "$p") path=$p"
    done < "$REGISTRY";;
  add) name="${2:-}"; src="${3:-}"
    valid_name "$name" || { echo "名字只许字母数字_-、不以 -_ 开头、最长 32" >&2; exit 2; }
    [ -f "$src" ] || { echo "文件不存在：$src" >&2; exit 1; }
    reg_touch; dest="$CUSTOM_DIR/$name.sh"
    cp "$src" "$dest" && chmod 700 "$dest" || { echo "收进来失败" >&2; exit 1; }
    old="$(reg_get "$name")"; sched="$(printf '%s' "$old"|cut -d'|' -f4)"; bootv="$(printf '%s' "$old"|cut -d'|' -f5)"
    reg_put "$name" script "$dest" "${sched:-off}" "${bootv:-off}"; audit_log "add $name sha=$(sha_short "$dest")"
    echo "已收进来 $name（700，默认不定时；schedule $name HH:MM 设定时，run 要 enable+--confirm）。";;
  add-binary) name="${2:-}"; path="${3:-}"
    valid_name "$name" || { echo "名字不合法" >&2; exit 2; }
    case "$path" in /*) ;; *) echo "二进制要绝对路径" >&2; exit 2;; esac
    [ -x "$path" ] || { echo "不存在或不可执行：$path" >&2; exit 1; }
    reg_touch; old="$(reg_get "$name")"; sched="$(printf '%s' "$old"|cut -d'|' -f4)"; bootv="$(printf '%s' "$old"|cut -d'|' -f5)"
    reg_put "$name" binary "$path" "${sched:-off}" "${bootv:-off}"; audit_log "add-binary $name path=$path sha=$(sha_short "$path")"
    echo "已登记二进制 $name（原地不动；run 要 enable+--confirm）。";;
  schedule) name="${2:-}"; when="${3:-}"
    line="$(reg_get "$name")"; [ -n "$line" ] || { echo "没这个脚本：$name" >&2; exit 1; }
    case "$when" in off) ;; [0-9][0-9]:[0-9][0-9])
      h="${when%:*}"; m="${when#*:}"; h="$(printf '%s' "$h"|sed 's/^0//')"; m="$(printf '%s' "$m"|sed 's/^0//')"
      [ "${h:-0}" -le 23 ] && [ "${m:-0}" -le 59 ] || { echo "时间要 HH:MM" >&2; exit 2; };;
      *) echo "schedule 要 HH:MM 或 off" >&2; exit 2;; esac
    reg_put "$name" "$(printf '%s' "$line"|cut -d'|' -f2)" "$(printf '%s' "$line"|cut -d'|' -f3)" "$when" "$(printf '%s' "$line"|cut -d'|' -f5)"
    audit_log "schedule $name $when"; echo "$name 定时已设 $when（工具 enable 后 tick 才跑）。";;
  set) [ "${2:-}" = timeout ] || { echo "set 只认 timeout" >&2; exit 2; }
    case "${3:-}" in ''|*[!0-9]*) echo "timeout 要秒数" >&2; exit 2;; esac
    cfg_set timeout "$3"; echo "已设 timeout=$3（上限 600）。";;
  run) name="${2:-}"; shift 2 2>/dev/null || true
    is_enabled || { echo "自定义脚本默认关，先 enable（主人专属，脚本以 root 跑）。" >&2; exit 1; }
    confirm=0; args=""
    for a in "$@"; do if [ "$a" = "--confirm" ]; then confirm=1; else args="$args $a"; fi; done
    [ "$confirm" = "1" ] || { echo "运行要二次确认：run $name --confirm" >&2; exit 1; }
    # 参数只来自 SSH 命令行主人自己，网页跑不带参数
    run_one "$name" manual $args;;
  remove) name="${2:-}"
    [ "${3:-}" = "--confirm" ] || { echo "删除要确认：remove $name --confirm" >&2; exit 1; }
    line="$(reg_get "$name")"; [ -n "$line" ] || { echo "没这个脚本：$name" >&2; exit 1; }
    kind="$(printf '%s' "$line"|cut -d'|' -f2)"; path="$(printf '%s' "$line"|cut -d'|' -f3)"
    reg_del "$name"
    if [ "$kind" = "script" ]; then rm -f "$path"; echo "已删 $name（脚本文件一并删）。"
    else echo "已删登记 $name（二进制文件原地保留）。"; fi
    audit_log "remove $name kind=$kind";;
  audit) n="${2:-20}"; case "$n" in ''|*[!0-9]*) n=20;; esac
    [ -f "$AUDIT" ] && tail -n "$n" "$AUDIT" || echo "还没有审计记录。";;
  boot-enable) name="${2:-}"; ord="${3:-90}"
    case "$ord" in ''|*[!0-9]*) echo "顺序要数字" >&2; exit 2;; esac
    line="$(reg_get "$name")"; [ -n "$line" ] || { echo "没这个脚本：$name" >&2; exit 1; }
    reg_put "$name" "$(printf '%s' "$line"|cut -d'|' -f2)" "$(printf '%s' "$line"|cut -d'|' -f3)" "$(printf '%s' "$line"|cut -d'|' -f4)" "$ord"
    audit_log "boot-enable $name order=$ord"; echo "$name 已登记开机自启（顺序 $ord，工具 enable 后生效）。";;
  boot-disable) name="${2:-}"
    line="$(reg_get "$name")"; [ -n "$line" ] || { echo "没这个脚本：$name" >&2; exit 1; }
    reg_put "$name" "$(printf '%s' "$line"|cut -d'|' -f2)" "$(printf '%s' "$line"|cut -d'|' -f3)" "$(printf '%s' "$line"|cut -d'|' -f4)" off
    audit_log "boot-disable $name"; echo "$name 开机自启已取消。";;
  boot) is_enabled || exit 0; reg_touch
    while IFS='|' read -r n k p s b; do
      case "${b:-off}" in ''|off|*[!0-9]*) continue;; esac
      echo "$b $n"
    done < "$REGISTRY" | sort -n | while read -r _ord n; do run_one "$n" boot || true; done;;
  tick) tick_gate || exit 1; reg_touch
    now_hm="$(date '+%H:%M')"; stamp="$(date '+%Y-%m-%d') $now_hm"
    while IFS='|' read -r n k p s b; do
      [ -n "$n" ] && [ "$s" = "$now_hm" ] || continue
      [ "$(state_get "last_run_$n" '')" = "$stamp" ] && continue
      state_set "last_run_$n" "$stamp"
      run_one "$n" tick || true
    done < "$REGISTRY";;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
