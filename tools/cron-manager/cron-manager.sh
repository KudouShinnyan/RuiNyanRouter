#!/bin/sh
# 定时任务管理：cron 查看增删，工具条目（带标记）与用户条目分开，
# 工具条目只看不删（去对应卡开关）。默认关，增删确认。
set -u
TOOL="cron-manager"
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="${RUINYAN_INSTALL_DIR:-$(cd "$SELF_DIR/../.." && pwd)}"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-$ROOT/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
kv_get() { if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"; [ -n "$v" ] && { printf '%s\n' "$v"; return; }; fi; printf '%s\n' "$3"; }
kv_set() { mkdir -p "$(dirname "$1")"; tmp="$1.tmp.$$"; if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi; printf '%s=%s\n' "$2" "$3" >> "$tmp"; chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"; }
is_enabled() { [ "$(kv_get "$CONF" enabled 0)" = "1" ]; }
need_on() { is_enabled || { echo "$TOOL 没启用，先 enable（默认关）。" >&2; exit 1; }; }

CRON_FILE="${RUINYAN_CRONTAB_FILE:-/etc/crontabs/root}"
MARK="# ruinyan-router:"
cmd="${1:-status}"; shift 2>/dev/null || true
case "$cmd" in
 status) echo "tool=$TOOL"; echo "enabled=$(kv_get "$CONF" enabled 0)"; echo "crontab=$CRON_FILE"
   [ -f "$CRON_FILE" ] && echo "entries=$(grep -cv '^\s*\(#\|$\)' "$CRON_FILE" 2>/dev/null)" ;;
 enable) kv_set "$CONF" enabled 1; echo "定时任务管理已启用。" ;;
 disable) kv_set "$CONF" enabled 0; echo "定时任务管理已关闭。" ;;
 list) need_on; [ -f "$CRON_FILE" ] || { echo "（无 crontab）"; exit 0; }
   awk -v mark="$MARK" '{kind=(index($0,mark)?"工具":"用户"); if($0~/^[[:space:]]*(#|$)/)kind="注释"
     printf "%d\t%s\t%s\n",NR,kind,$0}' "$CRON_FILE" ;;
 add) need_on; expr="$1"; command="$2"
   [ "${3:-}" = "--confirm" ] || { echo "加定时要确认：add '<分 时 日 月 周>' '<命令>' --confirm" >&2; exit 1; }
   nf="$(printf '%s' "$expr" | awk '{print NF}')"; [ "$nf" = "5" ] || { echo "时间表达式要 5 段（分 时 日 月 周）" >&2; exit 1; }
   case "$expr" in *[!0-9*/,-\ ]*) echo "时间表达式含非法字符" >&2; exit 1;; esac
   case "$command" in ''|*"$MARK"*) echo "命令为空或冒充工具标记，拦下" >&2; exit 1;; esac
   mkdir -p "$(dirname "$CRON_FILE")"; printf '%s %s\n' "$expr" "$command" >> "$CRON_FILE"
   echo "已加用户定时：$expr $command" ;;
 remove) need_on; n="$1"; case "$n" in ''|*[!0-9]*) echo "行号要数字" >&2; exit 2;; esac
   [ "${2:-}" = "--confirm" ] || { echo "删定时要确认：remove <行号> --confirm" >&2; exit 1; }
   line="$(sed -n "${n}p" "$CRON_FILE")"; [ -n "$line" ] || { echo "第 $n 行不存在" >&2; exit 1; }
   case "$line" in *"$MARK"*) echo "工具条目只看不删，去对应工具卡关开关：$line" >&2; exit 1;; esac
   tmp="$CRON_FILE.tmp.$$"; sed "${n}d" "$CRON_FILE" > "$tmp" && mv "$tmp" "$CRON_FILE"
   echo "已删第 $n 行：$line" ;;
 *) echo "用法: cron-manager.sh status|enable|disable|list|add '<表达式>' '<命令>' --confirm|remove <行号> --confirm" >&2; exit 2 ;;
esac
