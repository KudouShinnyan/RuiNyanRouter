#!/bin/sh
# RuiNyanRouter firmware-update：固件版本检查（不自动升级）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 firmware-update.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"firmware-update","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="firmware-update"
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

OPENWRT_RELEASE="${OPENWRT_RELEASE_FILE:-/etc/openwrt_release}"
DEVICE_TREE_MODEL="${DEVICE_TREE_MODEL:-/proc/device-tree/model}"
usage(){ cat <<'EOF'
用法: firmware-update.sh <命令>（默认关）
  status                 型号/当前固件版本/检查源
  enable|disable         开关定时检查（默认关，tick 每周查一次提醒）
  set url <https地址>    自备版本检查源（返回纯文本版本号，如 1.2.3）
  check                  当场查：与检查源版本比对，有新版提醒
  upgrade                不自动升级（说明原因与手动路子）
  tick                   cron 用：已 enable 才 check
说明：不接厂商云、不自动刷固件。原厂固件升级走官方后台/App，
刷机有变砖与 SSH 固化失效风险（firmware-ssh-check 会提醒复查）。
检查源自己备（自己的服务器/GitHub raw 等），没配就只报当前版本。
EOF
}

valid_ip(){ echo "$1" | awk -F. 'NF==4{for(i=1;i<=4;i++){if($i!~/^[0-9]+$/||$i<0||$i>255)exit 1}exit 0}{exit 1}'; }
valid_mac(){ case "$(printf '%s' "$1"|tr 'A-Z' 'a-z')" in [0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]:[0-9a-f][0-9a-f]) return 0;; *) return 1;; esac; }
need_confirm(){ for a in "$@"; do [ "$a" = "--confirm" ] && return 0; done
  echo "这是改网络的危险操作，须加 --confirm（网页里会弹确认）。" >&2; return 1; }
need_enabled(){ is_enabled || { echo "$TOOL 默认关，先 enable（启用本身也要确认）。" >&2; return 1; }; }

model(){ m="$(tr -d '\0' < "$DEVICE_TREE_MODEL" 2>/dev/null)"
  [ -n "$m" ] || m="$(sed -n "s/^DISTRIB_TARGET=['\"]\?\([^'\"]*\).*/\1/p" "$OPENWRT_RELEASE" 2>/dev/null | head -n 1)"
  printf '%s' "${m:-unknown}"; }
version(){ v="$(sed -n "s/^DISTRIB_RELEASE=['\"]\?\([^'\"]*\).*/\1/p" "$OPENWRT_RELEASE" 2>/dev/null | head -n 1)"
  [ -n "$v" ] || v="$(sed -n "s/^DISTRIB_DESCRIPTION=['\"]\?\([^'\"]*\).*/\1/p" "$OPENWRT_RELEASE" 2>/dev/null | head -n 1)"
  printf '%s' "${v:-unknown}"; }
do_check(){ cur="$(version)"; url="$(cfg_get url '')"
  echo "model=$(model)"; echo "current=$cur"
  if [ -z "$url" ]; then
    echo "没配检查源（set url <https地址>），只报当前版本。官方升级去后台/App 查。"
    state_set last_check "$(now_str)"; state_set last_result "current-$cur"; return 0; fi
  latest=""
  if command -v curl >/dev/null 2>&1; then latest="$(curl -fsS -m 10 "$url" 2>/dev/null | head -n 1 | tr -d ' \r')"
  elif command -v wget >/dev/null 2>&1; then latest="$(wget -q -T 10 -O - "$url" 2>/dev/null | head -n 1 | tr -d ' \r')"; fi
  case "$latest" in ''|*[!A-Za-z0-9._-]*) echo "检查源没拿到版本号（连不上或格式不对），当前 $cur 不变。" >&2
      state_set last_result check-failed; return 1;; esac
  echo "latest=$latest"
  state_set last_check "$(now_str)"
  if [ "$latest" = "$cur" ]; then echo "已是检查源的版本。"; state_set last_result up-to-date
  else echo "检查源有不同版本 $latest（当前 $cur）。升级走官方后台，升完复查 SSH 固化。"
    state_set last_result "update-$latest"
    is_enabled && notify "固件有新版 $latest（当前 $cur），升级走官方后台，升完复查 SSH 固化。"; fi; }
case "${1:-status}" in
  status) base_status; echo "model=$(model)"; echo "current=$(version)"
    echo "check_url=$(cfg_get url '')";;
  enable|disable) base_cmd "$1";;
  set) case "${2:-}" in
      url) case "${3:-}" in https://*) cfg_set url "$3"; echo "检查源已设。";;
          *) echo "检查源要 https 地址" >&2; exit 2;; esac;;
      *) echo "set 只认 url" >&2; exit 2;; esac;;
  check) do_check;;
  upgrade) echo "不自动升级：原厂固件走官方后台/App 升级，刷机有变砖与 SSH 固化失效风险。"
    echo "升完用 firmware-ssh-check 复查 SSH 与公钥恢复件还在不在。"; exit 1;;
  tick) tick_gate || exit 1; do_check;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
