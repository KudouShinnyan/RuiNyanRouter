#!/bin/sh
# 连接查看：连接数/源目的/排行。读 conntrack 或 /proc/net。默认关只读。
set -u
TOOL="connections"
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="${RUINYAN_INSTALL_DIR:-$(cd "$SELF_DIR/../.." && pwd)}"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-$ROOT/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
kv_get() { if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"; [ -n "$v" ] && { printf '%s\n' "$v"; return; }; fi; printf '%s\n' "$3"; }
kv_set() { mkdir -p "$(dirname "$1")"; tmp="$1.tmp.$$"; if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi; printf '%s=%s\n' "$2" "$3" >> "$tmp"; chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"; }
is_enabled() { [ "$(kv_get "$CONF" enabled 0)" = "1" ]; }
need_on() { is_enabled || { echo "$TOOL 没启用，先 enable（默认关）。" >&2; exit 1; }; }

PROC="${PROC_DIR:-/proc}"
rows() {
  if [ -r "$PROC/net/nf_conntrack" ]; then
    head -n 500 "$PROC/net/nf_conntrack" | awk '{proto="";src="";dst="";sp="";dp="";st=""
      for(i=1;i<=NF;i++){if($i~/^(tcp|udp|icmp)$/)proto=$i
        if($i~/^src=/&&src=="")src=substr($i,5)
        if($i~/^dst=/&&dst=="")dst=substr($i,5)
        if($i~/^sport=/&&sp=="")sp=substr($i,7)
        if($i~/^dport=/&&dp=="")dp=substr($i,7)
        if($i~/^(ESTABLISHED|SYN_SENT|TIME_WAIT|CLOSE_WAIT|UNREPLIED|ASSURED)$/)st=$i}
      if(src!="")printf "%s\t%s:%s\t%s:%s\t%s\n",proto,src,sp,dst,dp,st}' 2>/dev/null
    return
  fi
  for f in tcp udp; do [ -r "$PROC/net/$f" ] || continue
    awk -v proto="$f" 'NR>1{split($2,a,":");split($3,b,":");
      printf "%s\t%d.%d.%d.%d:%d\t%d.%d.%d.%d:%d\t%s\n",proto,
      strtonum("0x"substr(a[1],7,2)),strtonum("0x"substr(a[1],5,2)),strtonum("0x"substr(a[1],3,2)),strtonum("0x"substr(a[1],1,2)),strtonum("0x"a[2]),
      strtonum("0x"substr(b[1],7,2)),strtonum("0x"substr(b[1],5,2)),strtonum("0x"substr(b[1],3,2)),strtonum("0x"substr(b[1],1,2)),strtonum("0x"b[2]),$4}' "$PROC/net/$f" 2>/dev/null
  done
}
cmd="${1:-status}"; shift 2>/dev/null || true
case "$cmd" in
 status) echo "tool=$TOOL"; echo "enabled=$(kv_get "$CONF" enabled 0)"
   is_enabled && echo "connections=$(rows | wc -l)" ;;
 enable) kv_set "$CONF" enabled 1; echo "连接查看已启用。" ;;
 disable) kv_set "$CONF" enabled 0; echo "连接查看已关闭。" ;;
 list) need_on; kw="${1:-}"; echo "协议\t源\t目的\t状态"
   if [ -n "$kw" ]; then rows | grep -F "$kw" | head -100; else rows | head -100; fi ;;
 summary) need_on; r="$(rows)"; echo "total=$(printf '%s\n' "$r" | grep -c .)"
   echo "-- 按协议"; printf '%s\n' "$r" | cut -f1 | sort | uniq -c | sort -rn
   echo "-- 源排行"; printf '%s\n' "$r" | cut -f2 | cut -d: -f1 | sort | uniq -c | sort -rn | head -10
   echo "-- 目的排行"; printf '%s\n' "$r" | cut -f3 | sort | uniq -c | sort -rn | head -10 ;;
 *) echo "用法: connections.sh status|enable|disable|list [关键词]|summary" >&2; exit 2 ;;
esac
