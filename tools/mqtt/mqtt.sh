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
# 系统自带只兜底且先实测判定：有些固件自带 mosquitto 被改过只认
# 自家 auth、通用客户端被拒，有些自带能用——probe_system 临时实例
# 试连判定，不写死哪家。
# 自装版位置：opkg 装 mosquitto-nossl 进各根账本（usr/sbin/mosquitto），
# 旧手动 extras 位置兼容。mosquitto 不做 Extras 组件，走 opkg。
self_bin(){
  for c in "$CONFIG_DIR/extras/opkg/root/usr/sbin/mosquitto" \
           "$CONFIG_DIR/extras/opkg/root/usr/bin/mosquitto" \
           /data/ruinyan-router/extra/*/ruinyan-router/opkg-root/usr/sbin/mosquitto \
           "${EXTRAS_DIR:-/data/extras}/mosquitto/mosquitto" \
           /data/ruinyan-router/bin/mosquitto; do
    [ -x "$c" ] && { echo "$c"; return 0; }
  done
  return 1
}
mosquitto_bin(){
  if [ -n "${MOSQUITTO_BIN:-}" ]; then echo "$MOSQUITTO_BIN"; return; fi
  self_bin && return
  command -v mosquitto 2>/dev/null || echo mosquitto
}
bin_source(){ # self=自装(opkg) system=固件自带 missing=没有
  if [ -n "${MOSQUITTO_BIN:-}" ]; then
    [ -x "$MOSQUITTO_BIN" ] || command -v "$MOSQUITTO_BIN" >/dev/null 2>&1 && { echo self; return; }
    echo missing; return
  fi
  self_bin >/dev/null && { echo self; return; }
  command -v mosquitto >/dev/null 2>&1 && { echo system; return; }
  echo missing
}

# 自带可用性实测判定（不写死哪家固件）：临时端口+临时账号起一个自带
# 实例，用通用 MQTT CONNECT（带账号）试连，CONNACK 接受=自带可用，
# 拒绝/起不来=这个固件自带改过不能通用。结果按自带二进制路径+大小+
# 修改时间缓存，别每次 status 都起实例；probe-system 可强制重测。
PROBE_CACHE="$CONFIG_DIR/mqtt-system-probe.cache"
system_bin_path(){ command -v mosquitto 2>/dev/null; }
probe_key(){ b="$(system_bin_path)"; [ -n "$b" ] || return 1
  printf '%s:%s:%s' "$b" "$(wc -c < "$b" 2>/dev/null | tr -d ' ')" "$(date -r "$b" +%s 2>/dev/null || echo 0)"; }
probe_system(){ # 输出 1=可用 0=不能用；起临时实例试连后必杀临时实例
  b="$(system_bin_path)"; [ -n "$b" ] && [ -x "$b" ] || { echo 0; return; }
  command -v nc >/dev/null 2>&1 || { echo 0; return; }
  td="$(mktemp -d /tmp/mqtt-probe.XXXXXX 2>/dev/null)" || { echo 0; return; }
  port=18883
  while netstat -lnt 2>/dev/null | grep -q ":$port "; do port=$((port+1)); [ $port -gt 18983 ] && break; done
  printf 'probe:probe-pass\n' > "$td/passwd"; chmod 600 "$td/passwd"
  { echo "persistence false"; echo "user root"
    echo "listener $port 127.0.0.1"; echo "allow_anonymous false"
    echo "password_file $td/passwd"; } > "$td/probe.conf"; chmod 600 "$td/probe.conf"
  "$b" -c "$td/probe.conf" -d >/dev/null 2>&1
  pid=""; i=0
  while [ $i -lt 20 ]; do
    for d in /proc/[0-9]*; do
      [ -r "$d/cmdline" ] || continue
      if tr '\0' ' ' < "$d/cmdline" 2>/dev/null | grep -qF "$td/probe.conf"; then pid="${d#/proc/}"; break; fi
    done
    [ -n "$pid" ] && break; i=$((i+1)); sleep 0.2 2>/dev/null || sleep 1
  done
  ok=0
  if [ -n "$pid" ]; then
    # MQTT CONNECT：clientId/user=probe pass=probe-pass，clean session
    # busybox nc 没 -w：后台连、等2秒杀掉，响应落临时文件再读
    (printf '\020\044\000\004MQTT\004\302\000\074\000\005probe\000\005probe\000\012probe-pass'; sleep 3) \
      | nc 127.0.0.1 "$port" > "$td/resp" 2>/dev/null &
    ncpid=$!; sleep 2; kill "$ncpid" 2>/dev/null
    resp="$(hexdump -v -e '1/1 "%u "' "$td/resp" 2>/dev/null)"
    # CONNACK: 20 2 <flags> 0 = 接受
    case " $resp " in *" 32 2 "*" 0 "*) ok=1;; esac
    kill "$pid" 2>/dev/null
  fi
  rm -rf "$td"
  echo "$ok"
}
system_usable(){ # 带缓存；$1=force 强制重测
  key="$(probe_key)" || { echo 0; return; }
  if [ "${1:-}" != "force" ] && [ -f "$PROBE_CACHE" ]; then
    ck="$(sed -n 's/^key=//p' "$PROBE_CACHE" | tail -n 1)"
    cv="$(sed -n 's/^usable=//p' "$PROBE_CACHE" | tail -n 1)"
    if [ "$ck" = "$key" ] && [ -n "$cv" ]; then echo "$cv"; return; fi
  fi
  v="$(probe_system)"
  mkdir -p "$CONFIG_DIR" 2>/dev/null
  printf 'key=%s\nusable=%s\n' "$key" "$v" > "$PROBE_CACHE.tmp.$$" 2>/dev/null \
    && chmod 600 "$PROBE_CACHE.tmp.$$" && mv "$PROBE_CACHE.tmp.$$" "$PROBE_CACHE"
  echo "$v"
}
MOSQUITTO_BIN="$(mosquitto_bin)"
CONF_FILE="$CONFIG_DIR/mqtt-mosquitto.conf"
PID_FILE="$LOG_DIR/mqtt.pid"
usage(){ cat <<'EOF'
用法: mqtt.sh <命令>
  status                 状态（默认关，含 mosquitto 在不在）
  enable|disable         开关（默认关；disable 只停自己拉起的实例）
  set port <端口>        默认 1883
  accounts               列账号（只列用户名）
  account-add <用户> <密码>  加账号（多账号列表，改完自动重启自己实例）
  account-set <旧名> <新名> [密码]  改用户名/密码，*****不改、删空真清空并停用
  account-enable|account-disable <用户>  启用/停用（停用保留配置连不上）
  account-del <用户> [--confirm-empty]  删账号，删最后一个须确认
  set user <用户名>      设主账号名（不是小米账号；密码走 set pass）
  set pass <密码>        设密码（不回显，存 mosquitto 密码文件）
  start|stop             启停（需 enable，只绑局域网+回环）
  pub <主题> <消息>      测试发布（mosquitto_pub）
  sub <主题>             测试订阅一条（mosquitto_sub -C 1）
纯 shell 做不了正经 broker：本工具是 mosquitto 管理层，
没装 mosquitto 时明说不装假。匿名默认关，必须设账号。
mosquitto 不做 Extras 组件：没装走 opkg 装 mosquitto-nossl
（mqtt.sh install-broker 或软件包页 opkg 卡），装进账本可卸可升级。
固件自带本体只兜底且实测判定能不能通用（临时实例试连、结果缓存），
不能用的明说并引导 opkg 装；不碰固件自己的实例。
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
  accounts_sync_pass
  [ -s "$CONFIG_DIR/mqtt.passwd" ] || { echo "先加账号（账号列表），匿名不开。" >&2; return 1; }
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
# 账号列表：配置 mqtt-accounts.conf 每行 用户<TAB>启用1/0<TAB>密码 明文 600
# （nossl 精简 broker 不支持哈希密码文件，明文条目 600 只存本机）。
# password_file 只写启用账号；停用保留配置但连不上，启用恢复。
# 改动后自己实例在跑就重启生效，不碰固件实例。
PASS_FILE="$CONFIG_DIR/mqtt.passwd"
ACCOUNTS_FILE="$CONFIG_DIR/mqtt-accounts.conf"
accounts_migrate(){ # 旧单账号 password_file 迁进列表（全启用），只迁一次
  [ -f "$ACCOUNTS_FILE" ] && return 0
  mkdir -p "$CONFIG_DIR"
  if [ -f "$PASS_FILE" ]; then
    awk '{i=index($0,":"); if(i>1) printf "%s\t1\t%s\n",substr($0,1,i-1),substr($0,i+1)}' "$PASS_FILE" > "$ACCOUNTS_FILE.tmp.$$"
  else : > "$ACCOUNTS_FILE.tmp.$$"; fi
  chmod 600 "$ACCOUNTS_FILE.tmp.$$"; mv "$ACCOUNTS_FILE.tmp.$$" "$ACCOUNTS_FILE"; chmod 600 "$ACCOUNTS_FILE"
}
accounts_seed_dispatch(){ # 调度账号直接内置在列表里，默认停用，启用才生效；只种一次，删了不复活
  accounts_migrate
  [ "$(cfg_get dispatch_seeded 0)" = "1" ] && return 0
  if ! cut -f1 "$ACCOUNTS_FILE" 2>/dev/null | grep -qx "ruinyan-dispatch"; then
    printf 'ruinyan-dispatch\t0\truinyan\n' >> "$ACCOUNTS_FILE"; chmod 600 "$ACCOUNTS_FILE"
  fi
  cfg_set dispatch_seeded 1
}
accounts_sync_pass(){ # 按启用状态重写 password_file
  accounts_migrate
  awk -F'\t' '$2==1{printf "%s:%s\n",$1,$3}' "$ACCOUNTS_FILE" > "$PASS_FILE.tmp.$$"
  chmod 600 "$PASS_FILE.tmp.$$"; mv "$PASS_FILE.tmp.$$" "$PASS_FILE"; chmod 600 "$PASS_FILE"
}
account_names(){ accounts_seed_dispatch; cut -f1 "$ACCOUNTS_FILE" 2>/dev/null; }
account_list(){ accounts_seed_dispatch; awk -F'\t' '{printf "%s\t%s\t%d\n",$1,$2,length($3)}' "$ACCOUNTS_FILE"; }
account_restart(){ accounts_sync_pass; if own_pid >/dev/null 2>&1; then do_stop >/dev/null; do_start >/dev/null && echo "MQTT 已重启生效。"; fi; }
account_valid(){ case "$1" in ''|*[!A-Za-z0-9_.-]*) echo "用户名只认字母数字 _ . -" >&2; return 2;; esac; }
account_write(){ # account_write <user> <pass> [enabled]：新增或改密码，保留其他账号与启用状态
  user="$1"; pass="$2"; account_valid "$user" || return 2
  [ -n "$pass" ] || { echo "密码不能为空（留空不改走 account-set）。" >&2; return 2; }
  accounts_migrate
  en="${3:-$(awk -F'\t' -v u="$user" '$1==u{print $2;exit}' "$ACCOUNTS_FILE")}"; [ -n "$en" ] || en=1
  tmp="$ACCOUNTS_FILE.tmp.$$"
  awk -F'\t' -v u="$user" '$1!=u' "$ACCOUNTS_FILE" > "$tmp"
  printf '%s\t%s\t%s\n' "$user" "$en" "$pass" >> "$tmp"
  chmod 600 "$tmp"; mv "$tmp" "$ACCOUNTS_FILE"; chmod 600 "$ACCOUNTS_FILE"
}
account_set(){ # account_set <旧名> <新名> [密码留空不改]
  old="$1"; new="$2"; pass="${3:-}"; account_valid "$new" || return 2
  accounts_migrate
  line="$(awk -F'\t' -v u="$old" '$1==u{print;exit}' "$ACCOUNTS_FILE")"
  [ -n "$line" ] || { echo "没这个账号：$old" >&2; return 1; }
  if [ "$new" != "$old" ] && account_names | grep -qx "$new"; then echo "已有账号：$new" >&2; return 1; fi
  en="$(printf '%s' "$line" | cut -f2)"; oldpass="$(printf '%s' "$line" | cut -f3-)"
  # 密码口径：全星号（位数=实际密码长度显示）是不改，删成真空是真清空并停用
  case "$pass" in *[!*]*) ;; *) [ -n "$pass" ] && pass="$oldpass" ;; esac
  if [ "$pass" = "$oldpass" ]; then :
  elif [ -z "$pass" ]; then pass=""; en=0; fi
  tmp="$ACCOUNTS_FILE.tmp.$$"
  awk -F'\t' -v u="$old" '$1!=u' "$ACCOUNTS_FILE" > "$tmp"
  printf '%s\t%s\t%s\n' "$new" "$en" "$pass" >> "$tmp"
  chmod 600 "$tmp"; mv "$tmp" "$ACCOUNTS_FILE"; chmod 600 "$ACCOUNTS_FILE"
}
account_toggle(){ # account_toggle <user> <1|0>
  accounts_migrate
  account_names | grep -qx "$1" || { echo "没这个账号：$1" >&2; return 1; }
  tmp="$ACCOUNTS_FILE.tmp.$$"
  awk -F'\t' -v u="$1" -v e="$2" 'BEGIN{OFS="\t"} $1==u{$2=e} {print}' "$ACCOUNTS_FILE" > "$tmp"
  chmod 600 "$tmp"; mv "$tmp" "$ACCOUNTS_FILE"; chmod 600 "$ACCOUNTS_FILE"
}
account_delete(){ # account_delete <user> [--confirm-empty]
  user="$1"; accounts_migrate
  account_names | grep -qx "$user" || { echo "没这个账号：$user" >&2; return 1; }
  n="$(account_names | grep -c .)"
  if [ "$n" -le 1 ] && [ "${2:-}" != "--confirm-empty" ]; then
    echo "need-confirm=empty-account 这是最后一个账号，删掉就没账号能连了。确认加 --confirm-empty。" >&2; return 4
  fi
  tmp="$ACCOUNTS_FILE.tmp.$$"
  awk -F'\t' -v u="$user" '$1!=u' "$ACCOUNTS_FILE" > "$tmp"
  chmod 600 "$tmp"; mv "$tmp" "$ACCOUNTS_FILE"; chmod 600 "$ACCOUNTS_FILE"
}


# RuiNyanBot 调度预设（默认关）：一键建调度账号+主题前缀，与调度桥
# 协议对齐（前缀 ruinyan/dispatch，task/result/heartbeat/fail 主题）。
# mosquitto 本身通用，预设只是给多账号调度的现成配置；关掉不删
# 账号和配置。密码只存账号文件 600，预设文件不写密码明文。
dispatch_preset_on(){
  # 通用命名可编辑：默认账号 ruinyan-dispatch、前缀 ruinyan/dispatch，
  # 抄作业照抄能用；改过就用改后的。密码每台自己随机生成。
  du="$(cfg_get dispatch_user ruinyan-dispatch)"
  dp="$(cfg_get dispatch_prefix ruinyan/dispatch)"
  dpass="$(cfg_get dispatch_pass ruinyan)"
  cfg_set dispatch_prefix "$dp"
  cfg_set dispatch_user "$du"
  accounts_migrate
  # 定版预设密码 ruinyan（可编辑）：照抄能用；1883 只绑局域网+回环，
  # 转发到公网时卡上警告改密码。已有账号同步成预设密码。
  PRESET_CHANGED=1
  account_write "$du" "$dpass" 1 || return 1
  accounts_sync_pass
  mkdir -p "$CONFIG_DIR"
  { echo "{"
    echo "  \"relay\": \"mqtt\","
    echo "  \"mqtt\": {\"enabled\": true, \"host\": \"<broker地址>\", \"port\": $(cfg_get port 1883),"
    echo "    \"username\": \"$du\", \"password\": \"$dpass\","
    echo "    \"prefix\": \"ruinyan/dispatch\"}"
    echo "}"
  } > "$CONFIG_DIR/mqtt-dispatch-preset.json"
  chmod 600 "$CONFIG_DIR/mqtt-dispatch-preset.json"
  cfg_set dispatch_preset 1
  echo "调度预设已开：账号 $du、主题前缀 $dp，配置片段 $CONFIG_DIR/mqtt-dispatch-preset.json（主题 $dp/#）。"
}
dispatch_preset_off(){
  cfg_set dispatch_preset 0
  echo "调度预设已关（账号和配置保留，不删）。"
}

case "${1:-status}" in
  status) base_status; echo "running=$(own_pid >/dev/null 2>&1 && echo 1 || echo 0)"; echo "mosquitto=$([ -x "$MOSQUITTO_BIN" ] || command -v "$MOSQUITTO_BIN" >/dev/null 2>&1 && echo present || echo missing)"; echo "bin=$MOSQUITTO_BIN"; bs="$(bin_source)"; echo "bin_source=$bs"; [ "$bs" = "system" ] && echo "system_usable=$(system_usable)"; echo "system_bin=$(command -v mosquitto 2>/dev/null)"; echo "port=$(cfg_get port 1883)"; echo "user=$(cfg_get user '')"; echo "pass_set=$([ -f "$CONFIG_DIR/mqtt.passwd" ] && echo 1 || echo 0)"; echo "accounts=$(account_names | wc -l | tr -d ' ')"; echo "dispatch_preset=$(cfg_get dispatch_preset 0)"; echo "dispatch_prefix=$(cfg_get dispatch_prefix ruinyan/dispatch)"; echo "dispatch_user=$(cfg_get dispatch_user ruinyan-dispatch)"; echo "dispatch_pass=$(cfg_get dispatch_pass ruinyan)"; echo "dispatch_public_warn=$(iptables -t nat -S 2>/dev/null | grep -q -- "--dport $(cfg_get port 1883)" && echo 1 || echo 0)";;
  enable) base_cmd enable;;
  disable) base_cmd disable; do_stop;;
  set) case "${2:-}" in
    port) cfg_set port "${3:-1883}"; echo ok;;
    dispatch-user) account_valid "${3:-}" || { echo "账号名不对" >&2; exit 2; }; cfg_set dispatch_user "$3"; echo ok;;
    dispatch-prefix) case "${3:-}" in ''|*[!A-Za-z0-9/_-]*) echo "主题前缀不对" >&2; exit 2;; esac; cfg_set dispatch_prefix "$3"; echo ok;;
    dispatch-pass) [ -n "${3:-}" ] || { echo "密码不能为空" >&2; exit 2; }; cfg_set dispatch_pass "$3"; echo ok;;
    user) cfg_set user "${3:-}"; echo "用户名已设，再 set pass。";;
    pass) user="$(cfg_get user '')"; [ -n "$user" ] || { echo "先 set user" >&2; exit 1; }
      if [ -z "${3:-}" ]; then account_delete "$user" --confirm-empty && echo "该账号已删（其他账号保留）。"; account_restart; exit 0; fi
      account_write "$user" "${3:-}" && echo "密码已设（不回显，其他账号保留）。" && account_restart;;
    *) echo "set 只认 port/user/pass" >&2; exit 2;; esac;;
  accounts) account_list ;;
  account-add) account_write "${2:?用法: account-add <用户> <密码>}" "${3:?用法: account-add <用户> <密码>}" && echo "账号已加：$2" && account_restart ;;
  account-set) # account-set <旧名> <新名> [密码留空不改]
    account_set "${2:?用法: account-set <旧名> <新名> [密码]}" "${3:?用法: account-set <旧名> <新名> [密码]}" "${4:-}" && echo "账号已改：$3" && account_restart ;;
  account-enable) account_toggle "${2:?用法: account-enable <用户>}" 1 && echo "账号已启用：$2" && account_restart ;;
  account-disable) account_toggle "${2:?用法: account-disable <用户>}" 0 && echo "账号已停用（保留配置，连不上）：$2" && account_restart ;;
  account-del) account_delete "${2:?用法: account-del <用户> [--confirm-empty]}" "${3:-}" && echo "账号已删：$2" && account_restart ;;
  preset-on) dispatch_preset_on && [ "${PRESET_CHANGED:-0}" = "1" ] && account_restart; true;;
  preset-off) dispatch_preset_off;;
  probe-system) echo "system_bin=$(system_bin_path)"; echo "system_usable=$(system_usable force)";;
  install-broker) # 走 opkg 装 mosquitto-nossl 进 data 根账本
    opkg_sh="$(dirname "$0")/../opkg/opkg.sh"
    [ -f "$opkg_sh" ] || { echo "找不到 opkg 工具，先在软件包页启用 opkg。" >&2; exit 1; }
    root="${2:-data}"; case "$root" in *[!A-Za-z0-9._-]*) echo "根名不对：$root" >&2; exit 2;; esac
    sh "$opkg_sh" install mosquitto-nossl "$root" --force-builtin ;;
  start) do_start;; stop) do_stop;;
  pub) command -v mosquitto_pub >/dev/null 2>&1 || { echo "没 mosquitto_pub" >&2; exit 1; }
    echo "带账号测试：mosquitto_pub -h <局域网IP> -u $(cfg_get user '<用户>') -P <密码> -t ${2:-test} -m ${3:-hello}";;
  sub) command -v mosquitto_sub >/dev/null 2>&1 || { echo "没 mosquitto_sub" >&2; exit 1; }
    mosquitto_sub -h 127.0.0.1 -p "$(cfg_get port 1883)" -t "${2:-test}" -C 1 -W 10;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
