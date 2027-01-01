#!/bin/sh
# 日志中心：各工具日志汇总/筛选/导出，敏感串打码。默认关只读。
set -u
TOOL="log-center"
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="${RUINYAN_INSTALL_DIR:-$(cd "$SELF_DIR/../.." && pwd)}"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-$ROOT/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
kv_get() { if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"; [ -n "$v" ] && { printf '%s\n' "$v"; return; }; fi; printf '%s\n' "$3"; }
kv_set() { mkdir -p "$(dirname "$1")"; tmp="$1.tmp.$$"; if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi; printf '%s=%s\n' "$2" "$3" >> "$tmp"; chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"; }
is_enabled() { [ "$(kv_get "$CONF" enabled 0)" = "1" ]; }
# 手动工具无启用门卫：点按钮当场执行，危险操作靠 --confirm

LOG_DIRS="${LOG_CENTER_DIRS:-/tmp/ruinyan-router $ROOT/state $CONFIG_DIR}"
redact() { sed -E 's/((token|password|passwd|secret|authorization|cookie|key)[=: ]+)[^ ,;"]+/\1***/Ig' | cut -c1-500; }
collect() { # 汇总全部来源最近行，带来源前缀
  if command -v logread >/dev/null 2>&1; then logread 2>/dev/null | tail -n 100 | sed 's/^/[system] /'; fi
  for d in $LOG_DIRS; do for f in "$d"/*.log; do [ -f "$f" ] || continue
    tail -n 100 "$f" 2>/dev/null | sed "s|^|[$(basename "$f")] |"; done; done
}
cmd="${1:-status}"; shift 2>/dev/null || true
case "$cmd" in
 status) echo "tool=$TOOL"; echo "enabled=$(kv_get "$CONF" enabled 0)"; echo "dirs=$LOG_DIRS" ;;
 enable) kv_set "$CONF" enabled 1; echo "日志中心已启用。" ;;
 disable) kv_set "$CONF" enabled 0; echo "日志中心已关闭。" ;;
 list) echo "system 系统日志"
   for d in $LOG_DIRS; do for f in "$d"/*.log; do [ -f "$f" ] && echo "$(basename "$f") $(wc -c < "$f")B $f"; done; done ;;
 show) kw="${1:-}"; n="${2:-100}"; case "$n" in ''|*[!0-9]*) n=100;; esac; [ "$n" -gt 500 ] && n=500
   if [ -n "$kw" ]; then collect | grep -i -F "$kw" | tail -n "$n" | redact
   else collect | tail -n "$n" | redact; fi ;;
 level) lv="${1:-error}"; collect | grep -i -E "$lv" | tail -n 200 | redact ;;
 export) echo "# RuiNyanRouter 日志导出 $(date '+%Y-%m-%d %H:%M:%S')（已打码）"; collect | redact ;;
 tick) # 持久日志小量轮转：每5分钟落一份状态+系统日志尾巴到闪存，重启后可查重启前最后动作
   is_enabled || exit 0
   _ld=""; es="$SELF_DIR/../extra-storage/extra-storage.sh"
   [ -f "$es" ] && _ld="$(RUINYAN_INSTALL_DIR="$ROOT" sh "$es" target-dir log 2>/dev/null)"
   _pf="${_ld:-$ROOT/state}/persist.log"; mkdir -p "$(dirname "$_pf")"
   { echo "== $(date '+%Y-%m-%d %H:%M:%S') uptime:$(cut -d. -f1 /proc/uptime)s load:$(cut -d' ' -f1-3 /proc/loadavg) memavail:$(sed -n 's/^MemAvailable:[[:space:]]*\([0-9]*\).*/\1/p' /proc/meminfo)kB"
     if command -v logread >/dev/null 2>&1; then logread 2>/dev/null | tail -n 30
     elif [ -f /tmp/messages ]; then tail -n 30 /tmp/messages 2>/dev/null; fi
     dmesg 2>/dev/null | tail -n 10
   } >> "$_pf" 2>/dev/null
   _sz=$(wc -c < "$_pf" 2>/dev/null || echo 0)
   if [ "$_sz" -gt 131072 ]; then mv "$_pf" "$_pf.1"; : > "$_pf"; fi
   ;;
 *) echo "用法: log-center.sh status|enable|disable|list|show [关键词] [行数]|level <error|warn|info>|export|tick" >&2; exit 2 ;;
esac
