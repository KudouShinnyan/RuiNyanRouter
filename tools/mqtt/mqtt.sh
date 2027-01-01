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


# 二进制优先自装的（软件包/opkg 装的 mosquitto-nossl 放 extras 或 bin 目录），
# 系统自带只兜底：小米等固件自带 mosquitto 被改过，只认自家 auth，
# 通用客户端连它另起的实例会被拒（真机实测 CONNACK 拒绝）。
mosquitto_bin(){
  if [ -n "${MOSQUITTO_BIN:-}" ]; then echo "$MOSQUITTO_BIN"; return; fi
  for c in "${EXTRAS_DIR:-/data/extras}/mosquitto/mosquitto" \
           /data/ruinyan-router/bin/mosquitto \
           /data/ruinyan-router/extra/data/ruinyan-router/bin/mosquitto; do
    [ -x "$c" ] && { echo "$c"; return; }
  done
  command -v mosquitto 2>/dev/null || echo mosquitto
}
MOSQUITTO_BIN="$(mosquitto_bin)"
CONF_FILE="$CONFIG_DIR/mqtt-mosquitto.conf"
PID_FILE="$LOG_DIR/mqtt.pid"
usage(){ cat <<'EOF'
用法: mqtt.sh <命令>
  status                 状态（默认关，含 mosquitto 在不在）
  enable|disable         开关（默认关；disable 只停自己拉起的实例）
  set port <端口>        默认 1883
  set user <用户名>      设自设连接账号（不是小米账号；密码走 set pass）
  set pass <密码>        设密码（不回显，存 mosquitto 密码文件）
  start|stop             启停（需 enable，只绑局域网+回环）
  pub <主题> <消息>      测试发布（mosquitto_pub）
  sub <主题>             测试订阅一条（mosquitto_sub -C 1）
纯 shell 做不了正经 broker：本工具是 mosquitto 管理层，
没装 mosquitto 时明说不装假。匿名默认关，必须设账号。
优先用自装 mosquitto（软件包/opkg 装 mosquitto-nossl 到 extras 目录）；
固件自带本体可能只认自家 auth、通用客户端被拒，只作兜底，
且不碰固件自己的实例。
EOF
}
lan_ip(){ ip -4 addr show dev br-lan 2>/dev/null | awk '/inet /{sub(/\/.*/,"",$2);print $2;exit}'; }
# 只认自己拉起的实例：命令行带咱们的配置文件路径。
# 固件自带实例（米家等）配置路径不同，绝不误认误停。
own_pid(){
  if [ -f "$PID_FILE" ]; then
    p="$(cat "$PID_FILE" 2>/dev/null)"
    case "$p" in ''|*[!0-9]*) p="";; esac
    if [ -n "$p" ] && [ -r "/proc/$p/cmdline" ] \
      && tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -qF "$CONF_FILE"; then
      echo "$p"; return 0
    fi
  fi
  for d in /proc/[0-9]*; do
    [ -r "$d/cmdline" ] || continue
    if tr '\0' ' ' < "$d/cmdline" 2>/dev/null | grep -qF "$CONF_FILE"; then
      echo "${d#/proc/}"; return 0
    fi
  done
  return 1
}
gen_conf(){ mkdir -p "$CONFIG_DIR"; ip="$(lan_ip)"; [ -n "$ip" ] || ip="${MQTT_BIND_IP:-127.0.0.1}"
  port="$(cfg_get port 1883)"
  { echo "persistence false"
    # 配置/密码文件 600 root，mosquitto 默认降权 nobody 会读不了直接死；
    # 路由器上本就 root 跑（固件实例同口径 user root）
    echo "user root"
    echo "per_listener_settings true"
    echo "listener $port $ip"
    echo "allow_anonymous false"
    [ -f "$CONFIG_DIR/mqtt.passwd" ] && echo "password_file $CONFIG_DIR/mqtt.passwd"
    # 回环 listener：Tailscale userspace 转发落回环，异地桥靠它连进来
    if [ "$ip" != "127.0.0.1" ]; then
      echo "listener $port 127.0.0.1"
      echo "allow_anonymous false"
      [ -f "$CONFIG_DIR/mqtt.passwd" ] && echo "password_file $CONFIG_DIR/mqtt.passwd"
    fi
  } > "$CONF_FILE"; chmod 600 "$CONF_FILE"; }
do_start(){ is_enabled || { echo "默认关，先 enable。" >&2; return 1; }
  [ -x "$MOSQUITTO_BIN" ] || command -v "$MOSQUITTO_BIN" >/dev/null 2>&1 || { echo "本机没 mosquitto，去软件包 opkg 装 mosquitto-nossl 再开，不装假。" >&2; return 1; }
  [ -f "$CONFIG_DIR/mqtt.passwd" ] || { echo "先 set user/pass，匿名不开。" >&2; return 1; }
  if p="$(own_pid)"; then
    mkdir -p "$LOG_DIR" 2>/dev/null; echo "$p" > "$PID_FILE" 2>/dev/null
    state_set last_result running; echo "MQTT 已在跑（pid $p），不重复拉起。"; return 0
  fi
  gen_conf
  "$MOSQUITTO_BIN" -c "$CONF_FILE" -d || { echo "MQTT 启动失败。" >&2; return 1; }
  p=""; i=0
  while [ $i -lt 20 ]; do p="$(own_pid)" && break; i=$((i+1)); sleep 0.2 2>/dev/null || sleep 1; done
  [ -n "$p" ] || { echo "MQTT 启动后没找到自己实例，可能端口被占。" >&2; return 1; }
  mkdir -p "$LOG_DIR" 2>/dev/null; echo "$p" > "$PID_FILE" 2>/dev/null
  state_set last_result running; echo "MQTT 已开（局域网+回环，自设账号登录）。"; }
do_stop(){
  if p="$(own_pid)"; then
    kill "$p" 2>/dev/null
    i=0; while [ $i -lt 20 ] && [ -d "/proc/$p" ]; do i=$((i+1)); sleep 0.2 2>/dev/null || sleep 1; done
    [ -d "/proc/$p" ] && kill -9 "$p" 2>/dev/null
    echo "MQTT 已停（只停自己实例 pid $p）。"
  else
    echo "MQTT 本来没跑（自己实例不在）。"
  fi
  rm -f "$PID_FILE"; state_set last_result stopped; }
case "${1:-status}" in
  status) base_status; echo "running=$(own_pid >/dev/null 2>&1 && echo 1 || echo 0)"; echo "mosquitto=$([ -x "$MOSQUITTO_BIN" ] || command -v "$MOSQUITTO_BIN" >/dev/null 2>&1 && echo present || echo missing)"; echo "bin=$MOSQUITTO_BIN"; echo "port=$(cfg_get port 1883)"; echo "user=$(cfg_get user '')"; echo "pass_set=$([ -f "$CONFIG_DIR/mqtt.passwd" ] && echo 1 || echo 0)";;
  enable) base_cmd enable;;
  disable) base_cmd disable; do_stop;;
  set) case "${2:-}" in
    port) cfg_set port "${3:-1883}"; echo ok;;
    user) cfg_set user "${3:-}"; echo "用户名已设，再 set pass。";;
    pass) if [ -z "${3:-}" ]; then rm -f "$CONFIG_DIR/mqtt.passwd"; echo "密码已清空（哈希文件已删，启动前须重设）。"; exit 0; fi
      user="$(cfg_get user '')"; [ -n "$user" ] || { echo "先 set user" >&2; exit 1; }
      mkdir -p "$CONFIG_DIR"
      # 密码文件明文条目 600：nossl 精简 broker 不支持哈希密码文件
      # （真机实测哈希条目一律拒绝），明文只存本机 600 不回显不入仓。
      # 改账号/密码后要 stop 再 start 才生效。
      printf '%s:%s\n' "$user" "${3:-}" > "$CONFIG_DIR/mqtt.passwd.tmp.$$" \
        && chmod 600 "$CONFIG_DIR/mqtt.passwd.tmp.$$" \
        && mv "$CONFIG_DIR/mqtt.passwd.tmp.$$" "$CONFIG_DIR/mqtt.passwd" \
        && chmod 600 "$CONFIG_DIR/mqtt.passwd" && echo "密码已设（不回显，重启 MQTT 生效）。";;
    *) echo "set 只认 port/user/pass" >&2; exit 2;; esac;;
  start) do_start;; stop) do_stop;;
  pub) command -v mosquitto_pub >/dev/null 2>&1 || { echo "没 mosquitto_pub" >&2; exit 1; }
    echo "带账号测试：mosquitto_pub -h <局域网IP> -u $(cfg_get user '<用户>') -P <密码> -t ${2:-test} -m ${3:-hello}";;
  sub) command -v mosquitto_sub >/dev/null 2>&1 || { echo "没 mosquitto_sub" >&2; exit 1; }
    mosquitto_sub -h 127.0.0.1 -p "$(cfg_get port 1883)" -t "${2:-test}" -C 1 -W 10;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
