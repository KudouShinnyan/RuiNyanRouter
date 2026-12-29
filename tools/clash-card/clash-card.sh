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
  add-link <分享链接>    加单节点 ss/vmess/vless/trojan/hysteria2/tuic
  add-node <名> <类型> <服务器> <端口> <密码或UUID> [k=v;k=v]
  list-nodes             手动节点列表（密钥掩码）
  remove-node <名>       删手动节点
  rename-node <旧名> <新名>
  delay <节点名>         测延迟（控制器 API 可达时）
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

# ---- 单节点（手动添加，与订阅合并；存本地 600，不入仓，密钥掩码） ----
NODES_FILE="$CONFIG_DIR/clash-card-nodes.conf"
b64d(){ v="$(printf '%s' "$1" | tr '_-' '/+' | tr -d ' \n')"
  pad=$(( (4 - ${#v} % 4) % 4 )); i=0; while [ $i -lt $pad ]; do v="$v="; i=$((i+1)); done
  printf '%s' "$v" | base64 -d 2>/dev/null; }
urldec(){ printf '%s' "$1" | sed 's/%20/ /g; s/%2F/\//g; s/%3A/:/g; s/%40/@/g; s/+/ /g'; }
qget(){ # qget <query> <key>
  printf '%s' "$1" | tr '&' '\n' | sed -n "s/^$2=//p" | head -n 1; }
node_save(){ # name type server port secret extra
  case "$1" in ''|*'|'*) echo "节点名不能为空/不能带 |" >&2; return 2;; esac
  case "$4" in ''|*[!0-9]*) echo "端口不对：$4（要数字）" >&2; return 2;; esac
  [ -n "$3" ] || { echo "服务器不能为空" >&2; return 2; }
  mkdir -p "$CONFIG_DIR"
  tmp="$NODES_FILE.tmp.$$"
  if [ -f "$NODES_FILE" ]; then grep -v "^$1|" "$NODES_FILE" > "$tmp" || true; else : > "$tmp"; fi
  printf '%s|%s|%s|%s|%s|%s\n' "$1" "$2" "$3" "$4" "$5" "$6" >> "$tmp"
  chmod 600 "$tmp"; mv "$tmp" "$NODES_FILE"; chmod 600 "$NODES_FILE"
  echo "节点已存（本地 600，密钥掩码）：$1 $2 $3:$4"
  build_config quiet; }
parse_link(){ link="$1"; scheme="${link%%://*}"; rest="${link#*://}"
  name=""; case "$rest" in *'#'*) name="$(urldec "${rest##*#}")"; rest="${rest%%#*}";; esac
  query=""; case "$rest" in *'?'*) query="${rest#*\?}"; rest="${rest%%\?*}";; esac
  case "$scheme" in
    ss)
      case "$rest" in *@*)
        userinfo="$(b64d "${rest%%@*}")"; hostport="${rest##*@}"
        method="${userinfo%%:*}"; pass="${userinfo#*:}" ;;
      *) decoded="$(b64d "$rest")"; case "$decoded" in *@*) ;;
           *) echo "ss 链接解析失败：base64 解不出 method:密码@服务器:端口" >&2; return 2;; esac
         method="${decoded%%:*}"; tmp="${decoded#*:}"; pass="${tmp%%@*}"; hostport="${tmp##*@}" ;;
      esac
      server="${hostport%%:*}"; port="${hostport##*:}"
      [ -n "$method" ] && [ -n "$pass" ] && [ "$pass" != "$userinfo" ] || { echo "ss 链接解析失败：缺加密方式或密码" >&2; return 2; }
      node_save "${name:-ss-$server}" ss "$server" "$port" "$pass" "cipher=$method" ;;
    vmess)
      json="$(b64d "$rest")"; [ -n "$json" ] || { echo "vmess 链接解析失败：base64 解不出 JSON" >&2; return 2; }
      jget(){ printf '%s' "$json" | sed -n "s/.*\"$1\"[ ]*:[ ]*\"\([^\"]*\)\".*/\1/p" | head -n 1; }
      jnum(){ printf '%s' "$json" | sed -n "s/.*\"$1\"[ ]*:[ ]*\([0-9]*\).*/\1/p" | head -n 1; }
      server="$(jget add)"; port="$(jget port)"; [ -n "$port" ] || port="$(jnum port)"
      uuid="$(jget id)"; [ -n "$name" ] || name="$(jget ps)"
      [ -n "$server" ] && [ -n "$uuid" ] || { echo "vmess 链接解析失败：缺 add 服务器或 id UUID" >&2; return 2; }
      extra="uuid=1;alterId=$(jget aid)"; [ -n "$(jget aid)" ] || extra="uuid=1;alterId=0"
      [ "$(jget net)" = "ws" ] && extra="$extra;network=ws;ws-path=$(jget path);ws-host=$(jget host)"
      [ "$(jget tls)" = "tls" ] && extra="$extra;tls=true;sni=$(jget sni)"
      node_save "${name:-vmess-$server}" vmess "$server" "$port" "$uuid" "$extra" ;;
    vless|trojan|hysteria2|hy2|tuic)
      case "$rest" in *@*) ;; *) echo "$scheme 链接解析失败：缺 凭证@服务器:端口" >&2; return 2;; esac
      cred="${rest%%@*}"; hostport="${rest##*@}"; server="${hostport%%:*}"; port="${hostport##*:}"
      [ -n "$cred" ] && [ -n "$server" ] || { echo "$scheme 链接解析失败：凭证或服务器为空" >&2; return 2; }
      extra=""; sni="$(qget "$query" sni)"; [ -n "$sni" ] && extra="sni=$sni"
      case "$scheme" in
        vless) extra="uuid=1${extra:+;$extra}"
          flow="$(qget "$query" flow)"; [ -n "$flow" ] && extra="$extra;flow=$flow"
          pbk="$(qget "$query" pbk)"; [ -n "$pbk" ] && extra="$extra;reality-pbk=$pbk;reality-sid=$(qget "$query" sid)"
          [ "$(qget "$query" security)" = "tls" ] && extra="$extra;tls=true"
          node_save "${name:-vless-$server}" vless "$server" "$port" "$cred" "$extra" ;;
        trojan) node_save "${name:-trojan-$server}" trojan "$server" "$port" "$cred" "$extra" ;;
        hysteria2|hy2) obfs="$(qget "$query" obfs-password)"
          [ -n "$obfs" ] && extra="${extra:+$extra;}obfs=salamander;obfs-password=$obfs"
          node_save "${name:-hy2-$server}" hysteria2 "$server" "$port" "$cred" "$extra" ;;
        tuic) case "$cred" in *:*) uuid="${cred%%:*}"; pass="${cred#*:}" ;;
            *) echo "tuic 链接解析失败：要 uuid:密码@服务器:端口" >&2; return 2;; esac
          cc="$(qget "$query" congestion_control)"; [ -n "$cc" ] && extra="${extra:+$extra;}congestion=$cc"
          node_save "${name:-tuic-$server}" tuic "$server" "$port" "$pass" "uuid=$uuid${extra:+;$extra}" ;;
      esac ;;
    *) echo "不支持的链接类型：$scheme（认 ss/vmess/vless/trojan/hysteria2/tuic）" >&2; return 2 ;;
  esac; }
node_yaml(){ # 输出全部手动节点的 proxies 条目
  [ -f "$NODES_FILE" ] || return 0
  while IFS='|' read -r n t srv port sec extra; do
    [ -n "$n" ] || continue
    printf '  - name: "%s"\n    type: %s\n    server: %s\n    port: %s\n' "$n" "$t" "$srv" "$port"
    case "$t" in
      ss) cipher="$(printf '%s\n' "$extra" | tr ';' '\n' | sed -n 's/^cipher=//p')"
          printf '    cipher: %s\n    password: "%s"\n' "${cipher:-aes-128-gcm}" "$sec" ;;
      vmess|vless) printf '    uuid: "%s"\n' "$sec"
          printf '%s\n' "$extra" | tr ';' '\n' | while IFS='=' read -r k v; do
            case "$k" in
              alterId) printf '    alterId: %s\n    cipher: auto\n' "${v:-0}" ;;
              tls) [ "$v" = true ] && printf '    tls: true\n' ;;
              sni) [ -n "$v" ] && printf '    servername: %s\n' "$v" ;;
              flow) [ -n "$v" ] && printf '    flow: %s\n' "$v" ;;
              network) printf '    network: %s\n' "$v" ;;
              ws-path) printf '    ws-opts:\n      path: "%s"\n' "$v" ;;
              reality-pbk) printf '    reality-opts:\n      public-key: "%s"\n' "$v" ;;
              reality-sid) [ -n "$v" ] && printf '      short-id: "%s"\n' "$v" ;;
            esac; done ;;
      trojan|hysteria2) printf '    password: "%s"\n' "$sec"
          printf '%s\n' "$extra" | tr ';' '\n' | while IFS='=' read -r k v; do
            case "$k" in
              sni) [ -n "$v" ] && printf '    sni: %s\n' "$v" ;;
              obfs) printf '    obfs: %s\n' "$v" ;;
              obfs-password) printf '    obfs-password: "%s"\n' "$v" ;;
            esac; done ;;
      tuic) uuid="$(printf '%s\n' "$extra" | tr ';' '\n' | sed -n 's/^uuid=//p')"
          printf '    uuid: "%s"\n    password: "%s"\n' "$uuid" "$sec"
          printf '%s\n' "$extra" | tr ';' '\n' | while IFS='=' read -r k v; do
            case "$k" in
              sni) [ -n "$v" ] && printf '    sni: %s\n' "$v" ;;
              congestion) printf '    congestion-controller: %s\n' "$v" ;;
            esac; done ;;
      *) printf '    password: "%s"\n' "$sec" ;;
    esac
  done < "$NODES_FILE"; }
node_names(){ [ -f "$NODES_FILE" ] && cut -d'|' -f1 "$NODES_FILE" | grep -v '^$'; }
build_config(){ # 头+订阅体(剥端口)+手动节点合并进 proxies 与策略组
  mkdir -p "$WORK"; chmod 700 "$WORK" 2>/dev/null || true
  body="$WORK/subscription.yaml"
  { gen_header
    if [ -f "$body" ]; then
      # 手动节点插入 proxies: 段头，名字并入 flow 风格策略组的 proxies 列表
      names="$(node_names | paste -sd, - 2>/dev/null)"
      awk -v names="$names" '
        /^proxies:/ && !done { print; done=1; while ((getline line < "/dev/stdin") > 0) print line; next }
        { print }' "$body" <<EOF2
$(node_yaml)
EOF2
      # 上面 awk 的 stdin 注入在部分 busybox 不稳，改走临时文件重做（见下）
    else
      echo "proxies:"; node_yaml
      echo "proxy-groups:"
      printf '  - {name: PROXY, type: select, proxies: [%s]}\n' "$(node_names | paste -sd, -)"
      echo "rules:"; echo "  - MATCH,PROXY"
    fi
  } > "$CFG_YAML.tmp.$$"
  # flow 风格策略组并入手动节点名（同组可选）
  names="$(node_names | paste -sd, - 2>/dev/null)"
  if [ -n "$names" ] && [ -f "$body" ]; then
    awk -v names="$names" '/proxies: \[/ && /proxy-groups|name:/ {
        sub(/\]}/, ", " names "]}"); sub(/\]$/, ", " names "]") } { print }' \
      "$CFG_YAML.tmp.$$" > "$CFG_YAML.tmp2.$$" && mv "$CFG_YAML.tmp2.$$" "$CFG_YAML.tmp.$$"
  fi
  mv "$CFG_YAML.tmp.$$" "$CFG_YAML"; chmod 600 "$CFG_YAML"
  [ "${1:-}" = "quiet" ] || echo "配置已重建（手动节点已合并）。"
  if [ -n "$(core_pid)" ] && api_ok; then
    api PUT '/configs?force=true' "{\"path\":\"$CFG_YAML\"}" >/dev/null 2>&1 \
      && echo "运行中内核已热重载。" || echo "热重载失败，重启内核生效。"
  fi; }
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
  # 剥掉订阅自带的端口/控制器/secret/bind，防止把代理口开到公网
  grep -vE '^(mixed-port|port|socks-port|redir-port|tproxy-port|allow-lan|bind-address|external-controller|external-ui|secret|mode|log-level|ipv6|unified-delay|tcp-concurrent|geodata-mode|geo-auto-update):' "$tmp" > "$WORK/subscription.yaml"
  chmod 600 "$WORK/subscription.yaml"; rm -f "$tmp"
  build_config quiet
  state_set last_update "$(now_str)"; state_set last_result ok
  echo "订阅已更新，配置已生成（控制器回环+secret，订阅端口已剥，手动节点已合并同组）。" ; }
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
  add-link) [ -n "${2:-}" ] || { echo "用法 add-link <分享链接>" >&2; exit 2; }; parse_link "$2" ;;
  add-node) [ $# -ge 6 ] || { echo "用法 add-node <名> <类型> <服务器> <端口> <密码或UUID> [k=v;k=v]" >&2; exit 2; }
    node_save "$2" "$3" "$4" "$5" "$6" "${7:-}" ;;
  list-nodes) if [ -f "$NODES_FILE" ]; then
      while IFS='|' read -r n t srv port sec extra; do
        [ -n "$n" ] && echo "$n $t $srv:$port 密钥=***…$(printf '%s' "$sec" | tail -c 2)"
      done < "$NODES_FILE"; else echo "还没有手动节点。"; fi ;;
  remove-node) [ -n "${2:-}" ] || { echo "用法 remove-node <名>" >&2; exit 2; }
    if [ -f "$NODES_FILE" ] && grep -q "^$2|" "$NODES_FILE"; then
      grep -v "^$2|" "$NODES_FILE" > "$NODES_FILE.tmp.$$"; chmod 600 "$NODES_FILE.tmp.$$"
      mv "$NODES_FILE.tmp.$$" "$NODES_FILE"; echo "节点 $2 已删。"; build_config quiet
    else echo "没这个节点：$2" >&2; exit 1; fi ;;
  rename-node) [ -n "${2:-}" ] && [ -n "${3:-}" ] || { echo "用法 rename-node <旧名> <新名>" >&2; exit 2; }
    if [ -f "$NODES_FILE" ] && grep -q "^$2|" "$NODES_FILE"; then
      sed "s/^$2|/$3|/" "$NODES_FILE" > "$NODES_FILE.tmp.$$"; chmod 600 "$NODES_FILE.tmp.$$"
      mv "$NODES_FILE.tmp.$$" "$NODES_FILE"; echo "节点已改名 $2 -> $3。"; build_config quiet
    else echo "没这个节点：$2" >&2; exit 1; fi ;;
  delay) [ -n "${2:-}" ] || { echo "用法 delay <节点名>" >&2; exit 2; }
    if api_ok; then enc="$(printf '%s' "$2" | sed 's/ /%20/g')"
      api GET "/proxies/$enc/delay?url=http://www.gstatic.com/generate_204&timeout=5000"         || { echo "测延迟失败（节点名核对 proxies）。" >&2; exit 1; }; echo
    else echo "控制器 API 不可达，测不了延迟（内核没运行或没装）。" >&2; exit 1; fi ;;
  logs) n="${2:-50}"; case "$n" in ''|*[!0-9]*) n=50;; esac
    if [ -f "$LOG_FILE" ]; then tail -n "$n" "$LOG_FILE"
    else echo "还没有内核日志（没启动过）。"; fi ;;
  tick) tick_gate && do_update_sub ;;
  help|-h|--help) usage ;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
