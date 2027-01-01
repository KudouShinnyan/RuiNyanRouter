#!/bin/sh
# 文件管理器（全能版）：浏览/编辑文本/预览图片视频音乐/新建删除重命名上传下载。
# 权限：/data（及 /tmp /mnt /media）自由操作；扩展分区 extra/<分区> 默认只动
# ruinyan-router 目录，其他区域只读，手动 unlock --confirm 后当前目录可操作
# （不限时；切到其他只读目录前端自动 lock 重置，解锁状态存 /tmp 重启失效）。
# 路径穿越防护：词法规范化 + 符号链接解析后按真实路径分类，白名单外拦下。
# 敏感文件（凭证/密钥/cookie/token）拦下不读不写不删。手动工具直接用，
# 危险操作靠 --confirm，只读账号在 api.sh 层拦写操作。
set -u
TOOL="file-manager"
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="${RUINYAN_INSTALL_DIR:-$(cd "$SELF_DIR/../.." && pwd)}"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-$ROOT/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
kv_get() { if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"; [ -n "$v" ] && { printf '%s\n' "$v"; return; }; fi; printf '%s\n' "$3"; }
kv_set() { mkdir -p "$(dirname "$1")"; tmp="$1.tmp.$$"; if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi; printf '%s=%s\n' "$2" "$3" >> "$tmp"; chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"; }

DATA_ROOT="${FILE_MANAGER_DATA_ROOT:-/data}"
EXTRA_BASE="${FILE_MANAGER_EXTRA_BASE:-$ROOT/extra}"
UNLOCK_DIR="${FILE_MANAGER_UNLOCK_DIR:-/tmp/ruinyan-fm-unlock}"
# 旧测试/自定义白名单：FILE_MANAGER_ROOTS 设了就只认它（全部自由）
LEGACY_ROOTS="${FILE_MANAGER_ROOTS:-}"

canon() { # 词法规范化绝对路径
  case "$1" in /*) ;; *) echo "路径要绝对路径" >&2; return 1;; esac
  printf '%s' "$1" | awk -F/ '{n=0;for(i=1;i<=NF;i++){if($i==""||$i==".")continue;if($i==".."){if(n>0)n--;continue}a[++n]=$i}printf "/";for(i=1;i<=n;i++)printf "%s%s",a[i],(i<n?"/":"");print ""}'
}
resolve() { # 解析符号链接：存在就 readlink -f，不存在解析父目录再拼回
  p="$(canon "$1")" || return 1
  if [ -e "$p" ] || [ -L "$p" ]; then
    r="$(readlink -f "$p" 2>/dev/null)"; [ -n "$r" ] && { printf '%s\n' "$r"; return 0; }
    printf '%s\n' "$p"; return 0
  fi
  parent="$(dirname "$p")"; base="$(basename "$p")"
  while [ ! -d "$parent" ] && [ "$parent" != "/" ]; do
    base="$(basename "$parent")/$base"; parent="$(dirname "$parent")"
  done
  r="$(readlink -f "$parent" 2>/dev/null)"; [ -n "$r" ] || r="$parent"
  case "$r" in /) printf '/%s\n' "$base" ;; *) printf '%s/%s\n' "$r" "$base" ;; esac
}
under() { case "$1" in "$2"|"$2"/*) return 0 ;; *) return 1 ;; esac; }
unlocked() { # <分区名> [路径] 解锁不限时；文件里存解锁的目录，只覆盖该目录子树
  f="$UNLOCK_DIR/$1"; [ -f "$f" ] || return 1
  d="$(cat "$f" 2>/dev/null)"
  [ -z "${2:-}" ] && return 0
  [ "$d" = "*" ] && return 0
  case "$d" in /*) under "$2" "$d" ;; *) return 1 ;; esac
}
# classify <真实路径> -> "kind partition writable"；白名单外返回 1
classify() {
  p="$1"
  if [ -n "$LEGACY_ROOTS" ]; then
    for r in $LEGACY_ROOTS; do under "$p" "$(canon "$r")" && { echo "data - 1"; return 0; }; done
    return 1
  fi
  eb="$(canon "$EXTRA_BASE")"
  if under "$p" "$eb" && [ "$p" != "$eb" ]; then
    rest="${p#$eb/}"; part="${rest%%/*}"
    case "$part" in ''|*[!A-Za-z0-9_.-]*) return 1 ;; esac
    if [ "$p" = "$eb/$part/ruinyan-router" ] || under "$p" "$eb/$part/ruinyan-router"; then
      echo "extra-own $part 1"; return 0
    fi
    if unlocked "$part" "$p"; then echo "extra-other $part 1"; else echo "extra-other $part 0"; fi
    return 0
  fi
  for r in "$DATA_ROOT" /tmp /mnt /media /usb /run/media; do
    under "$p" "$(canon "$r")" && { echo "data - 1"; return 0; }
  done
  return 1
}
# check_path <路径> [write] -> 真实路径；write 时只读区拦下
check_path() {
  p="$(resolve "$1")" || return 1
  c="$(classify "$p")" || { echo "路径不在允许范围（/data、扩展分区、/tmp、/mnt、/media）内，拦下：$p" >&2; return 1; }
  if [ "${2:-}" = "write" ]; then
    w="$(printf '%s' "$c" | cut -d' ' -f3)"
    if [ "$w" != "1" ]; then
      part="$(printf '%s' "$c" | cut -d' ' -f2)"
      echo "扩展分区 $part 的这个区域默认只读（只能动 ruinyan-router 目录）；要操作先在文件管理里解锁该分区。" >&2
      return 1
    fi
  fi
  printf '%s\n' "$p"
}
sensitive() { b="$(basename "$1" | tr 'A-Z' 'a-z')"
  case "$b" in notify.conf|web-ui.conf|authorized_keys|id_rsa*|id_ed25519*|*.key|*.pem|*.pass|*cookie*|*token*|*secret*|*password*)
    echo "敏感文件拦下：$1（凭证/密钥不经文件管理器读写删改名）" >&2; return 0;; esac
  case "$1" in */router-ssh/*|*/ssh-client-keys/*) echo "敏感目录拦下：$1" >&2; return 0;; esac
  # 自家 config 目录的 .conf 是凭证配置，拦；别处 .conf 可编辑
  case "$1" in "$CONFIG_DIR"/*.conf) echo "敏感文件拦下：$1" >&2; return 0;; esac
  return 1; }
fsize() { stat -c %s "$1" 2>/dev/null || wc -c < "$1" 2>/dev/null | tr -d ' '; }
fmtime() { stat -c %Y "$1" 2>/dev/null || echo 0; }
b64enc() { base64 "$1" 2>/dev/null || openssl base64 -in "$1"; }
b64dec_to() { base64 -d > "$1" 2>/dev/null || openssl base64 -d -out "$1" 2>/dev/null; }

cmd="${1:-status}"; shift 2>/dev/null || true
case "$cmd" in
 status)
   echo "tool=$TOOL"; echo "enabled=$(kv_get "$CONF" enabled 0)"
   echo "data_root=$DATA_ROOT"; echo "extra_base=$EXTRA_BASE" ;;
 enable) kv_set "$CONF" enabled 1; echo "文件管理器已启用。" ;;
 disable) kv_set "$CONF" enabled 0; echo "文件管理器已关闭。" ;;
 roots) # TSV: label path kind writable unlocked avail_kb；顺序全站优先级
   if [ -n "$LEGACY_ROOTS" ]; then
     for r in $LEGACY_ROOTS; do printf '%s\t%s\tdata\t1\t0\t\n' "$r" "$(canon "$r")"; done
   else
     lib="$SELF_DIR/../lib/storage-priority.sh"
     if [ -f "$lib" ]; then . "$lib"; fi
     printf '/data\t%s\tdata\t1\t0\t%s\n' "$(canon "$DATA_ROOT")" "$(command -v sp_avail_kb >/dev/null && sp_avail_kb "$DATA_ROOT")"
     # 外接设备（已挂载 SD/USB）
     if command -v sp_external_mounts >/dev/null; then
       sp_external_mounts | while IFS="$(printf '\t')" read -r ekind dev mp; do
         [ -d "$mp" ] && printf '外接 %s %s\t%s\tdata\t1\t0\t%s\n' "$dev" "$mp" "$mp" "$(sp_avail_kb "$mp")"
       done
     fi
     # 咱们挂载的扩展分区
     eb="$(canon "$EXTRA_BASE")"
     if [ -d "$eb" ]; then
       for d in "$eb"/*; do
         [ -d "$d" ] || continue
         part="$(basename "$d")"
         if [ "${FILE_MANAGER_EXTRA_ANY:-}" != "1" ]; then
           awk -v p="$d" '$2==p && $3!="tmpfs" && $3!="ramfs" {f=1} END{exit !f}' "${MOUNTS_FILE:-/proc/mounts}" 2>/dev/null || continue
         fi
         u=0; unlocked "$part" && u=1
         printf '扩展分区 %s\t%s\textra\t%s\t%s\t%s\n' "$part" "$d" "$u" "$u" "$(command -v sp_avail_kb >/dev/null && sp_avail_kb "$d")"
       done
     fi
     for r in /mnt /media /usb /run/media; do [ -d "$r" ] && printf '%s\t%s\tdata\t1\t0\t\n' "$r" "$r"; done
     printf '/tmp (RAM)\t/tmp\tdata\t1\t0\t%s\n' "$(command -v sp_avail_kb >/dev/null && sp_avail_kb /tmp)"
   fi ;;
 list) p="$(check_path "${1:-$DATA_ROOT}")" || exit 1; [ -d "$p" ] || { echo "不是目录：$p" >&2; exit 1; }
   c="$(classify "$p")"
   echo "path=$p"
   echo "kind=$(printf '%s' "$c" | cut -d' ' -f1)"
   echo "partition=$(printf '%s' "$c" | cut -d' ' -f2)"
   echo "writable=$(printf '%s' "$c" | cut -d' ' -f3)"
   # TSV: name type(d/f/l/o) size mtime；目录在前、名字排序
   for e in "$p"/* "$p"/.[!.]*; do
     [ -e "$e" ] || [ -L "$e" ] || continue
     n="$(basename "$e" | tr '\t\n' '  ')"; n="${n% }"
     if [ -L "$e" ]; then t=l; elif [ -d "$e" ]; then t=d; elif [ -f "$e" ]; then t=f; else t=o; fi
     s=0; [ "$t" = "f" ] && s="$(fsize "$e")"
     printf '%s\t%s\t%s\t%s\n' "$n" "$t" "${s:-0}" "$(fmtime "$e")"
   done | sort -t "$(printf '\t')" -k2,2 -k1,1
   echo "usage=$(du -sh "$p" 2>/dev/null | cut -f1)" ;;
 stat-path) p="$(check_path "$1")" || exit 1; sensitive "$p" && exit 1
   [ -f "$p" ] || { echo "不是文件：$p" >&2; exit 1; }
   printf 'path=%s\nsize=%s\nname=%s\n' "$p" "$(fsize "$p")" "$(basename "$p")" ;;
 read) p="$(check_path "$1")" || exit 1; sensitive "$p" && exit 1
   [ -f "$p" ] || { echo "不是文件：$p" >&2; exit 1; }
   sz="$(fsize "$p")"; [ "$sz" -le 524288 ] || { echo "文件 ${sz}B 超 512KB，网页编辑上限；下载或走 SSH 看。" >&2; exit 1; }
   echo "name=$(basename "$p")"; echo "size=$sz"; echo "base64:"; b64enc "$p" ;;
 download) p="$(check_path "$1")" || exit 1; sensitive "$p" && exit 1
   [ -f "$p" ] || { echo "不是文件：$p" >&2; exit 1; }
   sz="$(fsize "$p")"; [ "$sz" -le 2097152 ] || { echo "文件 ${sz}B 超 2MB，base64 下载上限；网页下载按钮走流式不限这个。" >&2; exit 1; }
   echo "name=$(basename "$p")"; echo "size=$sz"; echo "base64:"; b64enc "$p" ;;
 write-base64|upload-base64) p="$(check_path "$1" write)" || exit 1; sensitive "$p" && exit 1
   mkdir -p "$(dirname "$p")" || exit 1; tmp="$p.tmp.$$"
   printf '%s' "$2" | b64dec_to "$tmp" && mv "$tmp" "$p" \
     && echo "已保存 $p（$(fsize "$p")B）" || { rm -f "$tmp"; echo "base64 解码失败" >&2; exit 1; } ;;
 upload) p="$(check_path "$1" write)" || exit 1; sensitive "$p" && exit 1
   [ "${2:-}" = "--confirm" ] || { echo "上传要确认：upload <路径> --confirm（base64 走 stdin）" >&2; exit 1; }
   mkdir -p "$(dirname "$p")"; tmp="$p.tmp.$$"
   if b64dec_to "$tmp"; then mv "$tmp" "$p"; echo "已上传 $p（$(fsize "$p")B）"
   else rm -f "$tmp"; echo "base64 解码失败" >&2; exit 1; fi ;;
 upload-raw) p="$(check_path "$1" write)" || exit 1; sensitive "$p" && exit 1
   [ "${2:-}" = "--confirm" ] || { echo "上传要确认" >&2; exit 1; }
   mkdir -p "$(dirname "$p")" || exit 1; tmp="$p.tmp.$$"
   # 上限 128MB 防把闪存写爆；超了删临时文件明说
   head -c 134217729 > "$tmp" 2>/dev/null
   sz="$(fsize "$tmp")"
   if [ "$sz" -gt 134217728 ]; then rm -f "$tmp"; echo "文件超 128MB，网页上传上限；走 SSH/SCP 传。" >&2; exit 1; fi
   mv "$tmp" "$p" && echo "已上传 $p（${sz}B）" ;;
 create) p="$(check_path "$1" write)" || exit 1; sensitive "$p" && exit 1
   [ -e "$p" ] && { echo "已存在：$p" >&2; exit 1; }
   mkdir -p "$(dirname "$p")" && : > "$p" && echo "已新建 $p" ;;
 mkdir) p="$(check_path "$1" write)" || exit 1; mkdir -p "$p" && echo "已建目录 $p" ;;
 rename) p="$(check_path "$1" write)" || exit 1; q="$(check_path "$2" write)" || exit 1
   sensitive "$p" && exit 1; sensitive "$q" && exit 1
   [ "${3:-}" = "--confirm" ] || { echo "改名要确认：rename <旧> <新> --confirm" >&2; exit 1; }
   [ -e "$q" ] && { echo "目标已存在：$q" >&2; exit 1; }
   mv "$p" "$q" && echo "已改名 $p -> $q" ;;
 delete) p="$(check_path "$1" write)" || exit 1; sensitive "$p" && exit 1
   # 根与关键目录不删：/data、扩展分区根、扩展分区 ruinyan-router 本体目录
   eb="$(canon "$EXTRA_BASE")"
   case "$p" in "$(canon "$DATA_ROOT")"|/tmp|/mnt|/media|/usb|/run/media|"$eb"/*)
     case "$p" in "$eb"/*/ruinyan-router) echo "扩展分区的 ruinyan-router 目录不整删（软件包在里面），逐个删里面的。" >&2; exit 1;; esac
     rest="${p#$eb/}"; case "$rest" in */*) ;; *) echo "扩展分区根目录不删，要卸分区去首页扩展空间。" >&2; exit 1;; esac
     [ "$p" = "$(canon "$DATA_ROOT")" ] && { echo "根目录不删" >&2; exit 1; }
     case "$p" in /tmp|/mnt|/media|/usb|/run/media) echo "根目录不删" >&2; exit 1;; esac ;;
   esac
   [ "${2:-}" = "--confirm" ] || { echo "删除要确认：delete <路径> --confirm" >&2; exit 1; }
   rm -rf "$p" && echo "已删除 $p" ;;
 unlock) part="${1:-}"; dir="${2:-}"
   case "$part" in ''|*[!A-Za-z0-9_.-]*) echo "分区名不合法：$part" >&2; exit 2;; esac
   # unlock <分区> [目录] --confirm；带目录只解锁该目录子树（切目录前端自动上锁重置）
   if [ "$dir" = "--confirm" ]; then dir=""; ok=1; elif [ "${3:-}" = "--confirm" ]; then ok=1; else ok=0; fi
   [ "$ok" = "1" ] || { echo "解锁要确认：unlock <分区> [目录] --confirm（解锁后当前目录可写、不限时，切到其他只读目录自动上锁；删错原厂/旧文件不可恢复）" >&2; exit 1; }
   if [ -n "$dir" ]; then
     dir="$(resolve "$dir")" || exit 1
     c="$(classify "$dir")" || { echo "目录不在允许范围：$dir" >&2; exit 1; }
     [ "$(printf '%s' "$c" | cut -d' ' -f2)" = "$part" ] || { echo "目录不属于扩展分区 $part：$dir" >&2; exit 1; }
   else dir="*"; fi
   mkdir -p "$UNLOCK_DIR" && chmod 700 "$UNLOCK_DIR" 2>/dev/null
   printf '%s\n' "$dir" > "$UNLOCK_DIR/$part"
   echo "扩展分区 $part 已解锁（不限时，切到其他只读目录自动上锁，重启失效）。" ;;
 lock) part="${1:-}"
   case "$part" in ''|*[!A-Za-z0-9_.-]*) echo "分区名不合法：$part" >&2; exit 2;; esac
   rm -f "$UNLOCK_DIR/$part"; echo "扩展分区 $part 已上锁（只动 ruinyan-router 目录）。" ;;
 copy|move) # copy|move <源> <目标目录> --confirm（剪切/复制后粘贴）
   src="$1"; dst="$2"
   [ "${3:-}" = "--confirm" ] || { echo "粘贴要确认：$cmd <源> <目标目录> --confirm" >&2; exit 1; }
   if [ "$cmd" = "move" ]; then p="$(check_path "$src" write)" || exit 1; else p="$(check_path "$src")" || exit 1; fi
   q="$(check_path "$dst" write)" || exit 1
   [ -d "$q" ] || { echo "目标不是目录：$q" >&2; exit 1; }
   sensitive "$p" && exit 1
   t="$q/$(basename "$p")"; sensitive "$t" && exit 1
   [ "$t" = "$p" ] && { echo "源和目标是同一个，不用粘贴。" >&2; exit 1; }
   case "$t" in "$p"/*) echo "不能把目录粘贴到它自己里面。" >&2; exit 1;; esac
   [ -e "$t" ] || [ -L "$t" ] && { echo "目标已存在：$t，先改名或删掉再粘贴。" >&2; exit 1; }
   if [ "$cmd" = "move" ]; then mv "$p" "$t" && echo "已移动 $p -> $t"
   else cp -a "$p" "$t" && echo "已复制 $p -> $t"; fi ;;
 usage) p="$(check_path "${1:-$DATA_ROOT}")" || exit 1; du -sh "$p"/* 2>/dev/null | sort -rh | head -30; df -h "$p" 2>/dev/null | tail -1 ;;
 *) echo "用法: file-manager.sh status|roots|list [路径]|read <文件>|write-base64 <路径> <base64>|create <路径>|mkdir <路径>|rename <旧> <新> --confirm|delete <路径> --confirm|upload-raw <路径> --confirm|download <文件>|copy|move <源> <目标目录> --confirm|unlock <分区> [目录] --confirm|lock <分区>|usage [路径]" >&2; exit 2 ;;
esac
