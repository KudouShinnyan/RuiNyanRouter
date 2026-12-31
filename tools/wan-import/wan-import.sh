#!/bin/sh
# RuiNyanRouter wan-import：旧路由宽带账号迁移引导（复刻极路由密码找回思路）
# 现实边界：旧路由器的 PPPoE 密码一般读不出来（厂商加密/不开放），
# 本工具不打包票自动读。能自动读的：本机当前 WAN 配置（UCI）、
# 网关/邻居探测；读不了的引导手动填，填好确认后写入 UCI 并拨号。
# 账号密码只存本机 config 600，状态只回掩码，不入仓不回显密码。
# 默认关；apply 改网络须 --confirm。
set -u
TOOL="wan-import"
ROOT="${RUINYAN_INSTALL_DIR:-/data/ruinyan-router}"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-$ROOT/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
UCI_BIN="${UCI_BIN:-uci}"
kv_get(){ if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1"|tail -n1)"; [ -n "$v" ]&&{ printf '%s\n' "$v";return;};fi; printf '%s\n' "$3"; }
kv_set(){ mkdir -p "$(dirname "$1")"; t="$1.tmp.$$"; if [ -f "$1" ]; then grep -v "^$2=" "$1">"$t"||true; else :>"$t";fi; printf '%s=%s\n' "$2" "$3">>"$t"; chmod 600 "$t"; mv "$t" "$1"; chmod 600 "$1"; }
cfg(){ kv_get "$CONF" "$1" "$2"; }
is_enabled(){ [ "$(cfg enabled 0)" = 1 ]; }
mask(){ v="$1"; [ -n "$v" ]||{ echo "";return; }; printf '%s***' "$(printf '%s' "$v"|cut -c1-3)"; }
uci_get(){ command -v "$UCI_BIN" >/dev/null 2>&1 && "$UCI_BIN" -q get "$1" 2>/dev/null; }
need_confirm(){ for a in "$@"; do [ "$a" = --confirm ]&&return 0; done; echo "改网络须 --confirm" >&2; return 1; }
usage(){ cat <<'EOF'
用法: wan-import.sh <命令>（默认关）
  status                 状态（账号掩码，密码不回显）
  enable|disable         开关
  guide                  接法与迁移步骤
  probe                  探测本机 WAN 配置与网关邻居（能读的自动读）
  set username <账号>    手动填宽带账号
  set password <密码>    手动填宽带密码（只存本机600）
  apply --dry-run        只看将写入的 UCI
  apply --confirm        写入 PPPoE 并重拨 WAN
说明：旧路由器密码通常读不出来，不承诺自动找回；运营商账号
忘了可打客服重置。apply 前先记下现有上网方式，错了去官方页改回。
EOF
}
case "${1:-status}" in
  status) echo "tool=$TOOL"; echo "enabled=$(cfg enabled 0)"
    echo "username=$(cfg username '')"
    echo "password_set=$([ -n "$(cfg password '')" ]&&echo yes||echo no)"; echo "password=$(cfg password '')"
    echo "wan_proto=$(uci_get network.wan.proto)";;
  enable) kv_set "$CONF" enabled 1; echo "旧路由迁移已启用。";;
  disable) kv_set "$CONF" enabled 0; echo "旧路由迁移已关闭（已填账号保留在本机）。";;
  guide) cat <<'EOF'
旧路由迁移步骤：
1. 旧路由器先别重置：网线一头插旧路由 LAN 口，一头插本机 LAN 口，
   两台都通电；或旧路由还连着宽带时，先在旧路由管理页看上网方式。
2. 点「探测」：本机当前 WAN 方式、网关、邻居设备能自动读的会列出来。
3. PPPoE 账号旧路由页面通常能看到（密码多半是星号读不出来），
   看到账号填进来，密码想不起打运营商客服重置，或找装机单。
4. 填好点「应用」确认：写入本机 PPPoE 并重拨；拨不上先把网线
   换回原样，去官方管理页改回原上网方式，不会变砖。
DHCP/静态 IP 的宽带不用账号，官方页选自动获取即可，本工具只管 PPPoE。
EOF
    ;;
  probe) is_enabled||{ echo "默认关，先 enable" >&2;exit 1; }
    echo "wan_proto=$(uci_get network.wan.proto)"
    echo "wan_username=$(mask "$(uci_get network.wan.username)")"
    echo "gateway=$(ip route 2>/dev/null|awk '/^default/{print $3;exit}')"
    echo "neighbors:"; ip neigh show 2>/dev/null|head -20
    echo "提示：邻居里旧路由的 IP 可打开它的管理页看账号；密码读不出来属正常。";;
  set) is_enabled||{ echo "默认关，先 enable" >&2;exit 1; }
    case "${2:-}" in username|password)
      case "${3:-}" in *[!A-Za-z0-9@._-]*) echo "只收字母数字和 @._-（特殊字符请去官方页填）" >&2;exit 2;;esac
      kv_set "$CONF" "$2" "${3:-}"; [ -n "${3:-}" ] && echo "已保存 $2（本机600）。" || echo "已清空 $2。";;
    *) echo "set 只认 username/password" >&2;exit 2;;esac;;
  apply) is_enabled||{ echo "默认关，先 enable" >&2;exit 1; }
    user="$(cfg username '')"; pass="$(cfg password '')"
    [ -n "$user" ]&&[ -n "$pass" ]||{ echo "账号密码没填全，先 set username/password" >&2;exit 1; }
    dry=0; for a in "$@"; do [ "$a" = --dry-run ]&&dry=1; done
    if [ "$dry" = 1 ]; then
      echo "[dry-run] uci set network.wan.proto=pppoe"
      echo "[dry-run] uci set network.wan.username=$(mask "$user")"
      echo "[dry-run] uci set network.wan.password=***; uci commit network; ifup wan"
      exit 0; fi
    need_confirm "$@"||exit 1
    command -v "$UCI_BIN" >/dev/null 2>&1||{ echo "本机没 uci，写不了（去官方管理页手动填）" >&2;exit 1; }
    "$UCI_BIN" set network.wan.proto=pppoe && "$UCI_BIN" set network.wan.username="$user" \
      && "$UCI_BIN" set network.wan.password="$pass" && "$UCI_BIN" commit network \
      || { echo "写入失败，没拨号" >&2;exit 1; }
    ifup wan >/dev/null 2>&1 || /etc/init.d/network restart >/dev/null 2>&1 || true
    echo "PPPoE 已写入并重拨 WAN，等一分钟看状态；拨不上去官方页改回。";;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
