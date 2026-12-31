#!/bin/sh
# RuiNyanRouter store-accel：应用商店加速（复刻极路由同名插件思路）
# DNS 优选：对商店域名逐个 DNS 服务器实测解析耗时，选最快的
# 解析结果钉进 dnsmasq addn-hosts（与自有/米家 hosts 并列），
# tick 每日刷新防 IP 变更。收益说明：现在商店国内多有 CDN，
# 收益不如当年，主要是解析更快、少绕远路，不打包票十倍加速。
# 默认关；apply/disable 改 DNS 须确认（网页弹确认）。
set -u
TOOL="store-accel"
ROOT="${RUINYAN_INSTALL_DIR:-/data/ruinyan-router}"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-$ROOT/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-$ROOT/state}"
CONF="$CONFIG_DIR/$TOOL.conf"; STATE="$STATE_DIR/$TOOL.state"
HOSTS_FILE="$CONFIG_DIR/$TOOL.hosts"
UCI_BIN="${UCI_BIN:-uci}"
DEFAULT_DOMAINS="apps.apple.com iosapps.itunes.apple.com dl.google.com play.googleapis.com"
DEFAULT_DNS="223.5.5.5 119.29.29.29 114.114.114.114 8.8.8.8"
kv_get(){ if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1"|tail -n1)"; [ -n "$v" ]&&{ printf '%s\n' "$v";return;};fi; printf '%s\n' "$3"; }
kv_set(){ mkdir -p "$(dirname "$1")"; t="$1.tmp.$$"; if [ -f "$1" ]; then grep -v "^$2=" "$1">"$t"||true; else :>"$t";fi; printf '%s=%s\n' "$2" "$3">>"$t"; chmod 600 "$t"; mv "$t" "$1"; chmod 600 "$1"; }
cfg(){ kv_get "$CONF" "$1" "$2"; }; st(){ kv_get "$STATE" "$1" "$2"; }
is_enabled(){ [ "$(cfg enabled 0)" = 1 ]; }
need_confirm(){ for a in "$@"; do [ "$a" = --confirm ]&&return 0; done; echo "改 DNS 须 --confirm" >&2; return 1; }
resolve_via(){ # $1域名 $2DNS -> 首个IPv4（nslookup 优先，getent 兜底只对系统DNS）
  if command -v nslookup >/dev/null 2>&1; then
    nslookup "$1" "$2" 2>/dev/null|awk '/^Address: /{print $2}'|grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'|grep -v "^$2\$"|head -1
  fi; }
probe_one(){ # $1域名 -> "最快DNS IP 毫秒"
  best_dns=""; best_ip=""; best_ms=999999
  for dns in $(cfg dns_servers "$DEFAULT_DNS"); do
    s=$(date +%s%N 2>/dev/null||echo 0)
    ip="$(resolve_via "$1" "$dns")"
    e=$(date +%s%N 2>/dev/null||echo 0)
    [ -n "$ip" ]||continue
    ms=$(( (e-s)/1000000 )); [ "$ms" -lt 0 ]&&ms=0
    echo "  $1 via $dns -> $ip ${ms}ms" >&2
    if [ "$ms" -lt "$best_ms" ]; then best_ms=$ms; best_dns=$dns; best_ip=$ip; fi
  done
  [ -n "$best_ip" ]&&printf '%s %s %s\n' "$best_dns" "$best_ip" "$best_ms"; }
mounted(){ command -v "$UCI_BIN" >/dev/null 2>&1 && "$UCI_BIN" -q get 'dhcp.@dnsmasq[0].addnhosts' 2>/dev/null|grep -qw "$HOSTS_FILE"; }
mount_hosts(){ mounted && return 0
  command -v "$UCI_BIN" >/dev/null 2>&1||{ echo "本机没 uci，挂不了 dnsmasq" >&2;return 1; }
  "$UCI_BIN" add_list "dhcp.@dnsmasq[0].addnhosts=$HOSTS_FILE" && "$UCI_BIN" commit dhcp || return 1
  /etc/init.d/dnsmasq restart >/dev/null 2>&1 || killall -HUP dnsmasq 2>/dev/null || true; }
unmount_hosts(){ if mounted; then "$UCI_BIN" del_list "dhcp.@dnsmasq[0].addnhosts=$HOSTS_FILE" 2>/dev/null; "$UCI_BIN" commit dhcp 2>/dev/null
  /etc/init.d/dnsmasq restart >/dev/null 2>&1 || true; fi; }
do_apply(){ dry=0; [ "${1:-}" = --dry-run ]&&dry=1
  mkdir -p "$CONFIG_DIR" "$STATE_DIR"
  tmp="$HOSTS_FILE.tmp.$$"; :>"$tmp"; ok=0
  for d in $(cfg domains "$DEFAULT_DOMAINS"); do
    r="$(probe_one "$d")"
    if [ -n "$r" ]; then set -- $r; echo "$2 $d # via $1 ${3}ms" >>"$tmp"; ok=$((ok+1))
    else echo "  $d 解析失败，跳过" >&2; fi
  done
  if [ "$ok" = 0 ]; then rm -f "$tmp"; echo "全部域名解析失败，没改 DNS（检查外网/nslookup）" >&2; return 1; fi
  if [ "$dry" = 1 ]; then echo "[dry-run] 将钉入 hosts："; cat "$tmp"; rm -f "$tmp"; return 0; fi
  mv "$tmp" "$HOSTS_FILE"; chmod 644 "$HOSTS_FILE"
  mount_hosts||return 1
  kv_set "$STATE" last_check "$(date '+%Y-%m-%d %H:%M:%S')"; kv_set "$STATE" pinned "$ok"
  echo "商店加速已落：$ok 个域名钉最快解析（每日 tick 刷新）。收益看 CDN 距离，不打包票。"; }
usage(){ cat <<'EOF'
用法: store-accel.sh <命令>（默认关）
  status                 状态
  enable|disable         开关（disable 卸挂载恢复系统解析）
  probe                  只测各 DNS 解析耗时不改
  apply --dry-run        只看将钉入的 hosts
  apply --confirm        钉入并挂 dnsmasq
  set domains <空格分隔> 自定义商店域名
  tick                   cron 每日刷新解析
说明：商店国内多有 CDN，收益主要是解析快少绕路，不承诺倍数。
EOF
}
case "${1:-status}" in
  status) echo "tool=$TOOL"; echo "enabled=$(cfg enabled 0)"
    echo "mounted=$(mounted&&echo yes||echo no)"; echo "pinned=$(st pinned 0)"
    echo "last_check=$(st last_check never)"; echo "domains=$(cfg domains "$DEFAULT_DOMAINS")";;
  enable) kv_set "$CONF" enabled 1; echo "应用商店加速已启用（apply 须确认）。";;
  disable) kv_set "$CONF" enabled 0; unmount_hosts; echo "应用商店加速已关闭，恢复系统解析。";;
  probe) for d in $(cfg domains "$DEFAULT_DOMAINS"); do echo "$d:"; probe_one "$d"; done;;
  apply) shift; dry=0; for a in "$@"; do [ "$a" = --dry-run ]&&dry=1; done
    if [ "$dry" = 0 ]; then is_enabled||{ echo "默认关，先 enable" >&2;exit 1; }; need_confirm "$@"||exit 1; fi
    do_apply "$@" ;;
  set) case "${2:-}" in domains) shift 2; [ -n "${1:-}" ]||{ echo "域名不能为空" >&2;exit 2; }
      for d in "$@"; do case "$d" in *[!A-Za-z0-9.-]*) echo "域名不合法：$d" >&2;exit 2;;esac; done
      kv_set "$CONF" domains "$*"; echo "已设域名：$*";;
    *) echo "set 只认 domains" >&2;exit 2;;esac;;
  tick) is_enabled||exit 0; do_apply --confirm >/dev/null 2>&1 || true;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
