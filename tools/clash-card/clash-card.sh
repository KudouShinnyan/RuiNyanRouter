#!/bin/sh
# RuiNyanRouter clash-card：Clash/mihomo 管理卡片（轻量包装，内核自备）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 device-watch.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"device-watch","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="clash-card"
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



usage(){ cat <<'EOF'
用法: clash-card.sh <命令>
  status                 状态（已装/运行/版本/模式/订阅掩码，默认关）
  enable|disable         开关本卡片（默认关；disable 同时停内核）
  set subscription <URL> 存订阅链接（本地配置 600，掩码回显，绝不入仓）
  set mode rule|global|direct  切换模式（API 可达即时生效，否则改配置重启生效）
  set bin <路径>         指定自备内核路径（mihomo/clash）
  set allow-lan on|off   代理口绑局域网（默认 off 只绑回环；on 明说风险）
  update-subscription    拉订阅生成配置（剥掉订阅里的控制器/端口设置）
  start --confirm        启动内核（须已 enable+已装+有配置）
  stop                   停止内核
  proxies                节点/策略组列表（external-controller API）
  switch <组> <节点>     切换策略组节点（API）
  logs [行数]            内核日志尾
  tick                   cron 用：已 enable 才每日更新订阅
内核二进制不打包入仓、不自动下载：自备 mihomo/clash 放 PATH 或
/data/ruinyan-router/clash/，来源与校验（官方 Release+sha256）自己核。
external-controller 只绑 127.0.0.1，secret 本地生成存配置 600。
订阅链接只存本地配置 600，不入仓、不回显全文，示例一律占位。
EOF
}
WORK="$STATE_DIR/clash-card"
CFG_YAML="$WORK/config.yaml"
LOG_FILE="$LOG_DIR/clash-card-core.log"
find_bin(){ b="${CLASH_BIN:-$(cfg_get bin '')}"
  if [ -n "$b" ] && [ -x "$b" ]; then echo "$b"; return; fi
  for c in mihomo clash-meta clash; do p="$(command -v "$c" 2>/dev/null)" && [ -n "$p" ] && { echo "$p"; return; }; done
  for p in /data/clash-bin/mihomo /data/clash-bin/clash \
           /data/ruinyan-router/clash/mihomo /data/ruinyan-router/clash/clash \
           /usr/bin/mihomo /usr/bin/clash /opt/clash/mihomo; do
    [ -x "$p" ] && { echo "$p"; return; }; done
  echo ""; }
bin_version(){ b="$1"; [ -n "$b" ] || { echo none; return; }
  "$b" -v 2>/dev/null | head -n 1 | cut -c1-80; }
core_pid(){ if [ -f "$WORK/core.pid" ]; then p="$(cat "$WORK/core.pid" 2>/dev/null)"
    case "$p" in ''|*[!0-9]*) ;; *) kill -0 "$p" 2>/dev/null && { echo "$p"; return; };; esac; fi
  for n in mihomo clash-meta clash; do p="$(pidof "$n" 2>/dev/null | awk '{print $1}')"
    [ -n "$p" ] && { echo "$p"; return; }; done; echo ""; }
mask_url(){ u="$1"; [ -n "$u" ] || { echo none; return; }
  scheme="${u%%://*}"; rest="${u#*://}"; [ "$rest" = "$u" ] && scheme="?"
  tail4="$(printf '%s' "$u" | tail -c 4)"
  printf '%s://***…%s（已存，掩码）\n' "$scheme" "$tail4"; }
ensure_ctl_key(){ s="$(cfg_get ctl_key '')"
  if [ -z "$s" ]; then
    s="$(head -c 18 /dev/urandom 2>/dev/null | od -An -tx1 | tr -d ' \n')"
    [ -n "$s" ] || s="rr$(date +%s)$$"
    cfg_set ctl_key "$s"; fi; echo "$s"; }
api(){ # api <方法> <路径> [body]；走回环控制器+secret
  method="$1"; path="$2"; body="${3:-}"
  if [ -n "${CLASH_API_CMD:-}" ]; then "$CLASH_API_CMD" "$method" "$path" "$body"; return $?; fi
  port="$(cfg_get controller_port 9090)"; ck="$(cfg_get ctl_key '')"
  url="http://127.0.0.1:$port$path"
  if command -v curl >/dev/null 2>&1; then
    if [ -n "$body" ]; then curl -fsS -m 5 -X "$method" -H "Authorization: Bearer $ck" \
      -H 'Content-Type: application/json' -d "$body" "$url"
    else curl -fsS -m 5 -X "$method" -H "Authorization: Bearer $ck" "$url"; fi
  elif command -v wget >/dev/null 2>&1; then
    wget -q -T 5 --header="Authorization: Bearer $ck" -O - "$url"
  else echo "没 curl/wget，调不了控制器 API。" >&2; return 1; fi; }
api_ok(){ api GET /version >/dev/null 2>&1; }
gen_header(){ # 生成我们管的配置头（控制器回环+secret+端口+模式）
  ck="$(ensure_ctl_key)"
  port="$(cfg_get controller_port 9090)"
  mode="$(cfg_get mode rule)"; allow="$(cfg_get allow_lan 0)"
  if [ "$allow" = 1 ]; then bind="*"; allowlan=true; else bind="127.0.0.1"; allowlan=false; fi
  cat <<EOF
# RuiNyanRouter clash-card 生成头：控制器只绑回环，勿改公网
mixed-port: 7890
allow-lan: $allowlan
bind-address: '$bind'
mode: $mode
log-level: warning
ipv6: false
unified-delay: false
tcp-concurrent: false
geodata-mode: false
geo-auto-update: false
sniffer:
  enable: false
tun:
  enable: false
profile:
  store-selected: true
  store-fake-ip: false
external-controller: 127.0.0.1:$port
EOF
  printf "secret: '%s'\n" "$ck"
}
do_update_sub(){ url="$(cfg_get subscription '')"
  [ -n "$url" ] || { echo "没存订阅：set subscription <URL>（本地 600，不入仓）" >&2; return 1; }
  mkdir -p "$WORK"; chmod 700 "$WORK" 2>/dev/null || true
  tmp="$WORK/sub.tmp.$$"
  if [ -n "${CLASH_FETCH_CMD:-}" ]; then "$CLASH_FETCH_CMD" "$url" > "$tmp" 2>/dev/null || { rm -f "$tmp"; echo "订阅拉取失败（链接不回显）。" >&2; return 1; }
  elif command -v curl >/dev/null 2>&1; then curl -fsS -m 30 -A 'clash.meta' "$url" > "$tmp" || { rm -f "$tmp"; echo "订阅拉取失败（链接不回显）。" >&2; return 1; }
  elif command -v wget >/dev/null 2>&1; then wget -q -T 30 -O "$tmp" "$url" || { rm -f "$tmp"; echo "订阅拉取失败（链接不回显）。" >&2; return 1; }
  else rm -f "$tmp"; echo "没 curl/wget，拉不了订阅。" >&2; return 1; fi
  if ! grep -qE '^(proxies|proxy-groups|proxy-providers):' "$tmp"; then
    rm -f "$tmp"; echo "订阅内容不像 Clash 配置（没 proxies/proxy-groups），没覆盖旧配置。" >&2; return 1; fi
  [ -f "$CFG_YAML" ] && cp "$CFG_YAML" "$CFG_YAML.bak" && chmod 600 "$CFG_YAML.bak"
  { gen_header
    # 剥掉订阅自带的端口/控制器/secret/bind，防止把代理口开到公网
    grep -vE '^(mixed-port|port|socks-port|redir-port|tproxy-port|allow-lan|bind-address|external-controller|external-ui|secret|mode|log-level|ipv6|unified-delay|tcp-concurrent|geodata-mode|geo-auto-update):' "$tmp"
  } > "$CFG_YAML.tmp.$$" && mv "$CFG_YAML.tmp.$$" "$CFG_YAML"
  chmod 600 "$CFG_YAML"; rm -f "$tmp"
  state_set last_update "$(now_str)"; state_set last_result ok
  echo "订阅已更新，配置已生成（控制器回环+secret，订阅里的端口设置已剥掉）。"
  if [ -n "$(core_pid)" ] && api_ok; then
    api PUT '/configs?force=true' "{\"path\":\"$CFG_YAML\"}" >/dev/null 2>&1 \
      && echo "运行中内核已热重载新配置。" || echo "热重载失败，重启内核生效（stop 后 start）。"
  fi; }
do_start(){ [ "${1:-}" = "--confirm" ] || { echo "start 要 --confirm（启动代理内核）。" >&2; return 2; }
  is_enabled || { echo "clash-card 默认关，先 enable。" >&2; return 1; }
  b="$(find_bin)"; [ -n "$b" ] || { echo "未安装内核：自备精简版 mihomo 放 /data/clash-bin/（官方小体积构建或 UPX 压缩、架构匹配、核 sha256，本卡不自动下载不明二进制）。" >&2; return 1; }
  [ -f "$CFG_YAML" ] || { echo "没配置：先 set subscription 后 update-subscription。" >&2; return 1; }
  [ -n "$(core_pid)" ] && { echo "内核已在运行 pid=$(core_pid)。"; return 0; }
  mkdir -p "$WORK" "$LOG_DIR"; chmod 700 "$WORK" 2>/dev/null || true
  # 日志轮转护闪存：超 256KB 滚一份
  [ -f "$LOG_FILE" ] && [ "$(wc -c < "$LOG_FILE" 2>/dev/null || echo 0)" -gt 262144 ] \
    && mv "$LOG_FILE" "$LOG_FILE.1" 2>/dev/null
  ensure_ctl_key >/dev/null
  nohup "$b" -d "$WORK" -f "$CFG_YAML" >> "$LOG_FILE" 2>&1 &
  echo $! > "$WORK/core.pid"; sleep 1
  if [ -n "$(core_pid)" ]; then echo "Clash 内核已启动 pid=$(core_pid)（代理口 $([ "$(cfg_get allow_lan 0)" = 1 ] && echo 局域网 || echo 回环)，控制器 127.0.0.1:$(cfg_get controller_port 9090)）。"
  else echo "内核启动失败，看 logs。" >&2; return 1; fi; }
do_stop(){ p="$(core_pid)"; [ -n "$p" ] || { echo "内核没在运行。"; return 0; }
  kill "$p" 2>/dev/null; rm -f "$WORK/core.pid"; echo "Clash 内核已停（pid=$p）。"; }
do_mode(){ m="$1"; case "$m" in rule|global|direct) ;; *) echo "mode 只认 rule/global/direct" >&2; return 2;; esac
  cfg_set mode "$m"
  if [ -n "$(core_pid)" ] && api_ok; then
    api PATCH /configs "{\"mode\":\"$m\"}" >/dev/null 2>&1 && { echo "模式已切换 $m（API 即时生效）。"; return 0; }
    echo "API 切换失败，已存配置，重启内核生效。" >&2; return 1; fi
  if [ -f "$CFG_YAML" ]; then
    sed "s/^mode:.*/mode: $m/" "$CFG_YAML" > "$CFG_YAML.tmp.$$" && mv "$CFG_YAML.tmp.$$" "$CFG_YAML"; chmod 600 "$CFG_YAML"; fi
  echo "模式已设 $m（内核没运行或 API 不可达，启动/重启后生效）。"; }
case "${1:-status}" in
  status) base_status; b="$(find_bin)"; p="$(core_pid)"
    echo "installed=$([ -n "$b" ] && echo 1 || echo 0)"
    echo "bin=${b:-none}"; echo "version=$(bin_version "$b")"
    if [ -n "$b" ]; then kb=$(( $(wc -c < "$b" 2>/dev/null || echo 0) / 1024 ))
      echo "size_kb=$kb"
      case "$b" in */clash-bin/*) echo "form=slim" ;;
        *) [ "$kb" -lt 10240 ] && echo "form=slim" || echo "form=full" ;; esac
    else echo "size_kb=0"; echo "form=none"; fi
    echo "running=$([ -n "$p" ] && echo 1 || echo 0)"; echo "pid=${p:-none}"
    echo "mode=$(cfg_get mode rule)"; echo "allow_lan=$(cfg_get allow_lan 0)"
    echo "subscription=$(mask_url "$(cfg_get subscription '')")"
    echo "controller=127.0.0.1:$(cfg_get controller_port 9090)"
    echo "api=$([ -n "$p" ] && api_ok && echo reachable || echo unreachable)"
    [ -n "$b" ] || echo "hint=未安装内核：自备精简版 mihomo 放 /data/clash-bin/（官方小体积构建/UPX 压缩，架构匹配+核 sha256），本卡不打包不自动下载。" ;;
  enable) base_cmd enable; echo "启用只是允许 start/定时更新订阅，内核还没启动（start --confirm）。" ;;
  disable) do_stop; base_cmd disable ;;
  set) case "${2:-}" in
      subscription) case "${3:-}" in http://*|https://*) cfg_set subscription "$3";
          echo "订阅已存本地配置 600：$(mask_url "$3")（全文不回显、不入仓）";;
        *) echo "订阅要是 http(s) 链接。" >&2; exit 2;; esac ;;
      mode) do_mode "${3:-}" ;;
      bin) cfg_set bin "${3:-}"; echo "内核路径已设（自备二进制，来源校验自己核）。" ;;
      allow-lan) case "${3:-}" in
          on) cfg_set allow_lan 1; echo "代理口将绑局域网（allow-lan，重启/更新订阅后生效）。注意只靠防火墙挡公网，别做端口转发暴露它。" ;;
          off) cfg_set allow_lan 0; echo "代理口只绑回环（重启/更新订阅后生效）。" ;;
          *) echo "allow-lan 只认 on/off" >&2; exit 2;; esac ;;
      *) echo "set 只认 subscription/mode/bin/allow-lan" >&2; exit 2;; esac ;;
  update-subscription) do_update_sub ;;
  start) shift; do_start "$@" ;;
  stop) do_stop ;;
  proxies) if api_ok; then api GET /proxies | head -c 8000; echo
    else echo "控制器 API 不可达（内核没运行或没装）：先 enable、update-subscription、start。" >&2; exit 1; fi ;;
  switch) [ -n "${2:-}" ] && [ -n "${3:-}" ] || { echo "用法 switch <策略组> <节点>" >&2; exit 2; }
    if api_ok; then
      grp="$(printf '%s' "$2" | sed 's/ /%20/g')"
      node_esc="$(printf '%s' "$3" | sed 's/\\/\\\\/g; s/"/\\"/g')"
      api PUT "/proxies/$grp" "{\"name\":\"$node_esc\"}" >/dev/null \
        && echo "策略组 $2 已切到 $3。" || { echo "切换失败（组名/节点名核对 proxies 列表）。" >&2; exit 1; }
    else echo "控制器 API 不可达，切换不了（内核没运行或没装）。" >&2; exit 1; fi ;;
  logs) n="${2:-50}"; case "$n" in ''|*[!0-9]*) n=50;; esac
    if [ -f "$LOG_FILE" ]; then tail -n "$n" "$LOG_FILE"
    else echo "还没有内核日志（没启动过）。"; fi ;;
  tick) tick_gate && do_update_sub ;;
  help|-h|--help) usage ;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
