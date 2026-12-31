#!/bin/sh
# 存储清理：闪存占用排行，清旧备份/缓存确认。只清白名单候选，
# 配置/状态/Tailscale/SSH 恢复永不碰。默认关。
set -u
TOOL="storage-clean"
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="${RUINYAN_INSTALL_DIR:-$(cd "$SELF_DIR/../.." && pwd)}"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-$ROOT/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
kv_get() { if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"; [ -n "$v" ] && { printf '%s\n' "$v"; return; }; fi; printf '%s\n' "$3"; }
kv_set() { mkdir -p "$(dirname "$1")"; tmp="$1.tmp.$$"; if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi; printf '%s=%s\n' "$2" "$3" >> "$tmp"; chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"; }
is_enabled() { [ "$(kv_get "$CONF" enabled 0)" = "1" ]; }
need_on() { is_enabled || { echo "$TOOL 没启用，先 enable（默认关）。" >&2; exit 1; }; }

DATA_ROOT="${STORAGE_DATA_ROOT:-/data/ruinyan-router}"
candidates() { # 旧备份目录（保留最新一份）+ 缓存/旧日志
  ls -dt "$DATA_ROOT"/backup-pre-* "$DATA_ROOT"/backup/* 2>/dev/null | tail -n +2
  for d in "$DATA_ROOT/cache" /tmp/ruinyan-router-cache; do [ -d "$d" ] && echo "$d"; done
  find /tmp -maxdepth 1 -name '*.log' -mtime +7 2>/dev/null
}
cmd="${1:-status}"; shift 2>/dev/null || true
case "$cmd" in
 status) echo "tool=$TOOL"; echo "enabled=$(kv_get "$CONF" enabled 0)"; df -h "$DATA_ROOT" 2>/dev/null | tail -1 ;;
 enable) kv_set "$CONF" enabled 1; echo "存储清理已启用。" ;;
 disable) kv_set "$CONF" enabled 0; echo "存储清理已关闭。" ;;
 ranking) need_on; echo "-- $DATA_ROOT 占用排行"; du -sh "$DATA_ROOT"/* 2>/dev/null | sort -rh | head -20
   echo "-- 闪存"; df -h /data 2>/dev/null | tail -1 ;;
 list) need_on; echo "可清理候选（最新一份备份保留，配置/状态/Tailscale/SSH 不碰）："
   c="$(candidates)"; if [ -n "$c" ]; then printf '%s\n' "$c" | while read -r p; do du -sh "$p" 2>/dev/null; done
   else echo "（无候选）"; fi ;;
 clean) need_on; [ "${1:-}" = "--confirm" ] || { echo "清理要确认：clean --confirm（先 list 看候选）" >&2; exit 1; }
   freed=0; candidates | while read -r p; do
     case "$p" in "$DATA_ROOT"/backup-pre-*|"$DATA_ROOT"/backup/*|"$DATA_ROOT"/cache|/tmp/*)
       sz="$(du -sk "$p" 2>/dev/null | cut -f1)"; rm -rf "$p" && echo "已清 $p（${sz:-0}KB）" ;;
       *) echo "跳过非白名单：$p" ;; esac; done
   echo "清理完成。"; df -h /data 2>/dev/null | tail -1 ;;
 *) echo "用法: storage-clean.sh status|enable|disable|ranking|list|clean --confirm" >&2; exit 2 ;;
esac
