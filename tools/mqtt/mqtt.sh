#!/bin/sh
# RuiNyanRouter mqtt：MQTT 小服务器（mosquitto 管理层）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 device-watch.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"device-watch","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="mqtt"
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


MOSQUITTO_BIN="${MOSQUITTO_BIN:-mosquitto}"
CONF_FILE="$CONFIG_DIR/mqtt-mosquitto.conf"
usage(){ cat <<'EOF'
用法: mqtt.sh <命令>
  status                 状态（默认关，含 mosquitto 在不在）
  enable|disable         开关（默认关；disable 停服务）
  set port <端口>        默认 1883
  set user <用户名>      设账号（密码走 set pass，存 mosquitto 密码文件）
  set pass <密码>        设密码（不回显）
  start|stop             启停（需 enable，只绑局域网）
  pub <主题> <消息>      测试发布（mosquitto_pub）
  sub <主题>             测试订阅一条（mosquitto_sub -C 1）
纯 shell 做不了正经 broker：本工具是 mosquitto 管理层，
没装 mosquitto 时明说不装假。匿名默认关，必须设账号。
EOF
}
lan_ip(){ ip -4 addr show dev br-lan 2>/dev/null | awk '/inet /{sub(/\/.*/,"",$2);print $2;exit}'; }
gen_conf(){ mkdir -p "$CONFIG_DIR"; ip="$(lan_ip)"; [ -n "$ip" ] || ip="${MQTT_BIND_IP:-127.0.0.1}"
  { echo "listener $(cfg_get port 1883) $ip"
    echo "allow_anonymous false"
    [ -f "$CONFIG_DIR/mqtt.passwd" ] && echo "password_file $CONFIG_DIR/mqtt.passwd"
    echo "persistence false"
  } > "$CONF_FILE"; chmod 600 "$CONF_FILE"; }
do_start(){ is_enabled || { echo "默认关，先 enable。" >&2; return 1; }
  command -v "$MOSQUITTO_BIN" >/dev/null 2>&1 || { echo "本机没 mosquitto，装了再开（opkg/apk 按固件来），不装假。" >&2; return 1; }
  [ -f "$CONFIG_DIR/mqtt.passwd" ] || { echo "先 set user/pass，匿名不开。" >&2; return 1; }
  gen_conf; "$MOSQUITTO_BIN" -c "$CONF_FILE" -d && { state_set last_result running; echo "MQTT 已开（只绑局域网，账号登录）。"; }; }
do_stop(){ killall mosquitto 2>/dev/null; state_set last_result stopped; echo "MQTT 已停。"; }
case "${1:-status}" in
  status) base_status; echo "running=$([ -n "$(pidof mosquitto 2>/dev/null)" ] && echo 1 || echo 0)"; echo "mosquitto=$(command -v "$MOSQUITTO_BIN" >/dev/null 2>&1 && echo present || echo missing)"; echo "port=$(cfg_get port 1883)"; echo "user=$(cfg_get user '')"; echo "pass_set=$([ -f "$CONFIG_DIR/mqtt.passwd" ] && echo 1 || echo 0)";;
  enable) base_cmd enable;;
  disable) base_cmd disable; do_stop;;
  set) case "${2:-}" in
    port) cfg_set port "${3:-1883}"; echo ok;;
    user) cfg_set user "${3:-}"; echo "用户名已设，再 set pass。";;
    pass) if [ -z "${3:-}" ]; then rm -f "$CONFIG_DIR/mqtt.passwd"; echo "密码已清空（哈希文件已删，启动前须重设）。"; exit 0; fi
      user="$(cfg_get user '')"; [ -n "$user" ] || { echo "先 set user" >&2; exit 1; }
      command -v mosquitto_passwd >/dev/null 2>&1 || { echo "没 mosquitto_passwd，装 mosquitto 全家桶。" >&2; exit 1; }
      mkdir -p "$CONFIG_DIR"; mosquitto_passwd -b "$CONFIG_DIR/mqtt.passwd" "$user" "${3:-}" && chmod 600 "$CONFIG_DIR/mqtt.passwd" && echo "密码已设（不回显）。";;
    *) echo "set 只认 port/user/pass" >&2; exit 2;; esac;;
  start) do_start;; stop) do_stop;;
  pub) command -v mosquitto_pub >/dev/null 2>&1 || { echo "没 mosquitto_pub" >&2; exit 1; }
    echo "带账号测试：mosquitto_pub -h <局域网IP> -u $(cfg_get user '<用户>') -P <密码> -t ${2:-test} -m ${3:-hello}";;
  sub) command -v mosquitto_sub >/dev/null 2>&1 || { echo "没 mosquitto_sub" >&2; exit 1; }
    mosquitto_sub -h 127.0.0.1 -p "$(cfg_get port 1883)" -t "${2:-test}" -C 1 -W 10;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
