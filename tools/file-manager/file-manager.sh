#!/bin/sh
# 文件管理器：浏览/上传下载/改名删除确认/占用。只认白名单根目录，
# 敏感文件（凭证/密钥/cookie/token）拦下不读不删不改名。默认关。
set -u
TOOL="file-manager"
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="${RUINYAN_INSTALL_DIR:-$(cd "$SELF_DIR/../.." && pwd)}"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-$ROOT/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
kv_get() { if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"; [ -n "$v" ] && { printf '%s\n' "$v"; return; }; fi; printf '%s\n' "$3"; }
kv_set() { mkdir -p "$(dirname "$1")"; tmp="$1.tmp.$$"; if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi; printf '%s=%s\n' "$2" "$3" >> "$tmp"; chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"; }
is_enabled() { [ "$(kv_get "$CONF" enabled 0)" = "1" ]; }
need_on() { is_enabled || { echo "$TOOL 没启用，先 enable（默认关）。" >&2; exit 1; }; }

ROOTS="${FILE_MANAGER_ROOTS:-/data /tmp /mnt /media}"
canon() { # 词法规范化绝对路径（不跟随不存在的尾巴）
  case "$1" in /*) ;; *) echo "路径要绝对路径" >&2; return 1;; esac
  printf '%s' "$1" | awk -F/ '{n=0;for(i=1;i<=NF;i++){if($i==""||$i==".")continue;if($i==".."){if(n>0)n--;continue}a[++n]=$i}printf "/";for(i=1;i<=n;i++)printf "%s%s",a[i],(i<n?"/":"");print ""}'
}
check_path() { p="$(canon "$1")" || return 1
  for r in $ROOTS; do case "$p" in "$r"|"$r"/*) printf '%s\n' "$p"; return 0;; esac; done
  echo "路径不在白名单根目录（$ROOTS）内，拦下。" >&2; return 1; }
sensitive() { b="$(basename "$1" | tr 'A-Z' 'a-z')"
  case "$b" in notify.conf|web-ui.conf|authorized_keys|id_rsa*|id_ed25519*|*.key|*.pem|*.pass|*cookie*|*token*|*secret*|*password*|*.conf)
    # config 下的 .conf 一律当凭证配置拦；别处 .conf 也拦，宁严勿漏
    echo "敏感文件拦下：$1（凭证/密钥/配置不经文件管理器读删改名）" >&2; return 0;; esac
  case "$1" in */router-ssh/*|*/ssh-client-keys/*) echo "敏感目录拦下：$1" >&2; return 0;; esac
  return 1; }
cmd="${1:-status}"; shift 2>/dev/null || true
case "$cmd" in
 status) echo "tool=$TOOL"; echo "enabled=$(kv_get "$CONF" enabled 0)"; echo "roots=$ROOTS" ;;
 enable) kv_set "$CONF" enabled 1; echo "文件管理器已启用。" ;;
 disable) kv_set "$CONF" enabled 0; echo "文件管理器已关闭。" ;;
 list) need_on; p="$(check_path "${1:-/data}")" || exit 1; [ -d "$p" ] || { echo "不是目录：$p" >&2; exit 1; }
   echo "path=$p"; ls -la "$p" 2>/dev/null | head -100
   echo "usage=$(du -sh "$p" 2>/dev/null | cut -f1)" ;;
 usage) need_on; p="$(check_path "${1:-/data}")" || exit 1; du -sh "$p"/* 2>/dev/null | sort -rh | head -30; df -h "$p" 2>/dev/null | tail -1 ;;
 download) need_on; p="$(check_path "$1")" || exit 1; sensitive "$p" && exit 1
   [ -f "$p" ] || { echo "不是文件：$p" >&2; exit 1; }
   sz="$(wc -c < "$p")"; [ "$sz" -le 2097152 ] || { echo "文件 ${sz}B 超 2MB，网页下载上限；用 SSH/SCP 传。" >&2; exit 1; }
   echo "name=$(basename "$p")"; echo "size=$sz"; echo "base64:"; base64 "$p" 2>/dev/null || openssl base64 -in "$p" ;;
 upload) need_on; p="$(check_path "$1")" || exit 1; sensitive "$p" && exit 1
   [ "${2:-}" = "--confirm" ] || { echo "上传要确认：upload <路径> --confirm（base64 走 stdin）" >&2; exit 1; }
   mkdir -p "$(dirname "$p")"; tmp="$p.tmp.$$"
   if base64 -d > "$tmp" 2>/dev/null || openssl base64 -d -out "$tmp" 2>/dev/null; then mv "$tmp" "$p"; echo "已上传 $p（$(wc -c < "$p")B）"
   else rm -f "$tmp"; echo "base64 解码失败" >&2; exit 1; fi ;;
 upload-base64) need_on; p="$(check_path "$1")" || exit 1; sensitive "$p" && exit 1
   mkdir -p "$(dirname "$p")"; tmp="$p.tmp.$$"
   printf '%s' "$2" | { base64 -d > "$tmp" 2>/dev/null || openssl base64 -d -out "$tmp" 2>/dev/null; } \
     && mv "$tmp" "$p" && echo "已上传 $p（$(wc -c < "$p")B）" || { rm -f "$tmp"; echo "base64 解码失败" >&2; exit 1; } ;;
 rename) need_on; p="$(check_path "$1")" || exit 1; q="$(check_path "$2")" || exit 1
   sensitive "$p" && exit 1; sensitive "$q" && exit 1
   [ "${3:-}" = "--confirm" ] || { echo "改名要确认：rename <旧> <新> --confirm" >&2; exit 1; }
   [ -e "$q" ] && { echo "目标已存在：$q" >&2; exit 1; }
   mv "$p" "$q" && echo "已改名 $p -> $q" ;;
 delete) need_on; p="$(check_path "$1")" || exit 1; sensitive "$p" && exit 1
   for r in $ROOTS; do [ "$p" = "$r" ] && { echo "根目录不删" >&2; exit 1; }; done
   [ "${2:-}" = "--confirm" ] || { echo "删除要确认：delete <路径> --confirm" >&2; exit 1; }
   rm -rf "$p" && echo "已删除 $p" ;;
 mkdir) need_on; p="$(check_path "$1")" || exit 1; mkdir -p "$p" && echo "已建目录 $p" ;;
 *) echo "用法: file-manager.sh status|enable|disable|list [路径]|usage [路径]|download <文件>|upload <路径> --confirm|rename <旧> <新> --confirm|delete <路径> --confirm|mkdir <路径>" >&2; exit 2 ;;
esac
