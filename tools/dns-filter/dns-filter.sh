#!/bin/sh
# RuiNyanRouter dns-filter：DNS 广告过滤
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 device-watch.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"device-watch","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="dns-filter"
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


UCI_BIN="${UCI_BIN:-uci}"
FILTER_FILE="$CONFIG_DIR/dns-filter.hosts"
usage(){ cat <<'EOF'
用法: dns-filter.sh <命令>
  status                 状态（默认关，条数/挂载）
  enable|disable         开关（默认关；disable 卸挂载）
  set urls <URL...>      规则源（hosts 格式或纯域名列表，空格分隔）
  allow <域名>           白名单（误杀放行，优先于规则）
  update                 拉规则生成过滤 hosts（不挂载）
  apply [--dry-run]      挂到 dnsmasq addn-hosts（需 enable）
  tick                   cron 用：已 enable 才 update+apply
谨慎：规则源质量决定误杀，白名单兜底；条数上限防小内存爆。
EOF
}
gen(){ # gen <输入文件...> 输出 0.0.0.0 域名（去重/白名单/上限）
  allow="$(cfg_get allow '')"; max="$(cfg_get max_entries 30000)"
  awk -v allow="$allow" -v max="$max" '
    BEGIN{ n=split(allow,a," "); for(i=1;i<=n;i++) white[a[i]]=1 }
    { sub(/#.*/,""); gsub(/\r/,"");
      d=""; if($1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/){ d=$2 } else if(NF==1){ d=$1 }
      if(d=="" || d=="localhost" || d ~ /[^a-zA-Z0-9._-]/ || d !~ /\./) next
      d=tolower(d); if(d in white || d in seen) next; seen[d]=1
      print "0.0.0.0 " d; c++; if(c>=max) exit }
  ' "$@"; }
do_update(){ urls="$(cfg_get urls '')"
  [ -n "$urls" ] || { echo "没配规则源：set urls <URL...>" >&2; return 1; }
  mkdir -p "$CONFIG_DIR" "$STATE_DIR"; tmpd="$(mktemp -d)"; ok=0
  for u in $urls; do
    f="$tmpd/$(echo "$u"|md5sum 2>/dev/null|cut -c1-8 || echo $ok).txt"
    if [ -n "${DNS_FILTER_FETCH_CMD:-}" ]; then "$DNS_FILTER_FETCH_CMD" "$u" > "$f" 2>/dev/null && ok=$((ok+1))
    elif command -v curl >/dev/null 2>&1; then curl -fsSL -m 30 "$u" -o "$f" 2>/dev/null && ok=$((ok+1))
    else wget -q -T 30 -O "$f" "$u" 2>/dev/null && ok=$((ok+1)); fi
  done
  [ "$ok" -gt 0 ] || { rm -rf "$tmpd"; echo "规则源全拉失败，旧文件保留不动。" >&2; state_set last_result fetch-fail; return 1; }
  gen "$tmpd"/*.txt > "$FILTER_FILE.tmp"
  cnt="$(grep -c . "$FILTER_FILE.tmp" || true)"
  [ "$cnt" -gt 0 ] || { rm -rf "$tmpd"; rm -f "$FILTER_FILE.tmp"; echo "生成 0 条，不覆盖旧文件。" >&2; return 1; }
  mv "$FILTER_FILE.tmp" "$FILTER_FILE"; chmod 644 "$FILTER_FILE"; rm -rf "$tmpd"
  state_set last_check "$(now_str)"; state_set last_result "entries=$cnt"
  echo "过滤规则已生成 $cnt 条（$ok 个源），apply 挂载生效。"; }
mounted(){ "$UCI_BIN" -q get 'dhcp.@dnsmasq[0].addnhosts' 2>/dev/null | grep -qw "$FILTER_FILE"; }
do_apply(){ dry=0; [ "${1:-}" = "--dry-run" ] && dry=1
  [ -f "$FILTER_FILE" ] || { echo "还没规则文件，先 update。" >&2; return 1; }
  if [ "$dry" = 1 ]; then echo "[dry-run] uci add_list dhcp.@dnsmasq[0].addnhosts=$FILTER_FILE; uci commit dhcp; /etc/init.d/dnsmasq restart"; return 0; fi
  is_enabled || { echo "默认关，先 enable。" >&2; return 1; }
  mounted || { "$UCI_BIN" add_list "dhcp.@dnsmasq[0].addnhosts=$FILTER_FILE" && "$UCI_BIN" commit dhcp; }
  /etc/init.d/dnsmasq restart >/dev/null 2>&1 || killall -HUP dnsmasq 2>/dev/null || true
  echo "已挂载 dnsmasq（与米家/自有 hosts 并列，互不覆盖）。"; }
do_unmount(){ if mounted; then "$UCI_BIN" del_list "dhcp.@dnsmasq[0].addnhosts=$FILTER_FILE" 2>/dev/null; "$UCI_BIN" commit dhcp 2>/dev/null
  /etc/init.d/dnsmasq restart >/dev/null 2>&1 || true; fi; echo "已卸挂载（规则文件保留）。"; }
case "${1:-status}" in
  status) base_status; echo "urls=$(cfg_get urls '')"; echo "entries=$([ -f "$FILTER_FILE" ] && grep -c . "$FILTER_FILE" || echo 0)"; echo "mounted=$(mounted && echo 1 || echo 0)";;
  enable) base_cmd enable;;
  disable) base_cmd disable; do_unmount;;
  set) case "${2:-}" in urls) shift 2; cfg_set urls "$*"; echo "规则源已设。";; max_entries) cfg_set max_entries "${3:-30000}"; echo ok;; *) echo "set 只认 urls/max_entries" >&2; exit 2;; esac;;
  allow) d="$(printf '%s' "${2:-}"|tr 'A-Z' 'a-z')"; [ -n "$d" ] || exit 2
    cur="$(cfg_get allow '')"; case " $cur " in *" $d "*) echo "已在白名单";; *) cfg_set allow "${cur:+$cur }$d"; echo "已加白名单 $d（下次 update 生效）";; esac;;
  update) do_update;;
  apply) shift; do_apply "$@";;
  tick) tick_gate && do_update && do_apply;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
