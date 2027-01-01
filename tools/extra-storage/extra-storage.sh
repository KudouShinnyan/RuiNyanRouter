#!/bin/sh
# 扩展空间：探测未挂载的真闪存分区（/proc/mtd），按需挂载到持久目录
# extra/<分区名> 给软件包/备份/日志/大文件用。默认不自动挂、不自动格式化；
# 有数据的分区明说，确认后才挂载，格式化要单独确认。不动固件/系统分区，
# RAM 的 tmpfs/ramfs 不在 mtd 表里，天然排除。
set -u
TOOL="extra-storage"
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="${RUINYAN_INSTALL_DIR:-$(cd "$SELF_DIR/../.." && pwd)}"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-$ROOT/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
MTD_FILE="${MTD_FILE:-/proc/mtd}"
MOUNTS_FILE="${MOUNTS_FILE:-/proc/mounts}"
DEV_DIR="${EXTRA_STORAGE_DEV_DIR:-/dev}"
EXTRA_BASE="${EXTRA_STORAGE_BASE:-$ROOT/extra}"
UCI_BIN="${UCI_BIN:-uci}"
UBI_SYS_DIR="${UBI_SYS_DIR:-/sys/class/ubi}"
kv_get() { if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"; [ -n "$v" ] && { printf '%s\n' "$v"; return; }; fi; printf '%s\n' "$3"; }
kv_set() { mkdir -p "$(dirname "$1")"; tmp="$1.tmp.$$"; if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi; printf '%s=%s\n' "$2" "$3" >> "$tmp"; chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"; }
cfg_get() { kv_get "$CONF" "$1" "$2"; }
cfg_set() { kv_set "$CONF" "$1" "$2"; }

# 系统分区名单（小写比对）：引导/校准/固件/内核/根文件系统/已用 UBI 等一律不碰。
# 不写死某台机器的分区表：名字命中系统名单、太小、已挂载的都排除，
# 剩下的才是候选。spi0.0 这类整片闪存别名也排除。
is_system_name() {
  n="$(printf '%s' "$1" | tr 'A-Z' 'a-z')"
  case "$n" in
    bl1|bl2|bl31|bl33|nvram|bdata|factory|fip|crash|crash_log|kf|kernel|rootfs|rootfs_data|ubi|ubi1|firmware|firmware2|boot|bootloader|u-boot|uboot|env|env2|config|art|caldata|eeprom|tz|tee|atf|preloader|lk|logo|dtb|dts|spi*|nand*|mmcblk*|all|whole*|flash) return 0 ;;
  esac
  return 1
}
valid_name() { case "$1" in ''|*[!A-Za-z0-9_.-]*|.*) return 1 ;; esac; [ "${#1}" -le 32 ]; }

# 解析 /proc/mtd（shell 解析，不依赖 awk 扩展，busybox 也能跑）：
mtd_rows() {
  [ -f "$MTD_FILE" ] || return 0
  while read -r dev sizehex erase name _rest; do
    case "$dev" in mtd[0-9]*:) ;; *) continue ;; esac
    dev="${dev%:}"
    name="$(printf '%s' "$name" | tr -d '"')"
    [ -n "$name" ] || continue
    kb=$(( 0x$sizehex / 1024 )) 2>/dev/null || kb=0
    printf '%s\t%s\t%s\n' "$dev" "$kb" "$name"
  done < "$MTD_FILE"
}
mountpoint_of() { # <dev> -> 已挂载点（mtdblock/mtd/ubi 卷名比对）
  awk -v d="$DEV_DIR/$1" -v b="$DEV_DIR/mtdblock${1#mtd}" \
    '$1==d || $1==b {print $2; exit}' "$MOUNTS_FILE" 2>/dev/null
}
our_mountpoint() { printf '%s/%s\n' "$EXTRA_BASE" "$1"; }
is_our_mounted() { # <name> 我们挂的路径在 mounts 里且不是 tmpfs/ramfs
  awk -v p="$(our_mountpoint "$1")" '$2==p && $3!="tmpfs" && $3!="ramfs" {found=1} END{exit !found}' "$MOUNTS_FILE" 2>/dev/null
}
content_of() { # <dev> [quick] -> empty|ubi|data|unknown（只读）
  f="$DEV_DIR/mtdblock${1#mtd}"
  [ -e "$f" ] || { echo unknown; return; }
  magic="$(dd if="$f" bs=4 count=1 2>/dev/null)"
  case "$magic" in 'UBI#') echo ubi; return ;; esac
  if [ "${2:-}" = "quick" ]; then
    # 首块全 FF 先报 maybe-empty，完整判定在挂载前全扫
    n="$(dd if="$f" bs=131072 count=1 2>/dev/null | tr -d '\377' | wc -c)"
    n="$(printf '%s' "$n" | tr -d ' ')"
    [ "$n" = "0" ] && { echo maybe-empty; return; }
    echo data; return
  fi
  n="$(dd if="$f" bs=131072 2>/dev/null | tr -d '\377' | wc -c)"
  n="$(printf '%s' "$n" | tr -d ' ')"
  [ "$n" = "0" ] && echo empty || echo data
}
avail_kb_of() { df -kP "$1" 2>/dev/null | awk 'NR==2{print $4}'; }
total_kb_of() { df -kP "$1" 2>/dev/null | awk 'NR==2{print $2}'; }

probe() { # [quick] TSV: name dev size_kb state mountpoint content autostart avail_kb
  quick="${1:-}"
  mtd_rows | while IFS="$(printf '\t')" read -r dev kb name; do
    mp="$(mountpoint_of "$dev")"
    if is_system_name "$name" || [ "$kb" -lt 2048 ]; then
      printf '%s\t%s\t%s\tsystem\t%s\t-\t0\t\n' "$name" "$dev" "$kb" "$mp"; continue
    fi
    if is_our_mounted "$name"; then
      printf '%s\t%s\t%s\tmounted\t%s\tmounted\t%s\t%s\t%s\n' "$name" "$dev" "$kb" \
        "$(our_mountpoint "$name")" "$(cfg_get "autostart_$name" 0)" "$(avail_kb_of "$(our_mountpoint "$name")")" "$(total_kb_of "$(our_mountpoint "$name")")"
      continue
    fi
    if [ -n "$mp" ]; then
      printf '%s\t%s\t%s\tmounted\t%s\tmounted\t0\t%s\t%s\n' "$name" "$dev" "$kb" "$mp" "$(avail_kb_of "$mp")" "$(total_kb_of "$mp")"
      continue
    fi
    # 已 attach 且有卷正挂在别处（如 overlay 卷 cfg 实际挂着当 /data）：
    # 名字再像空闲分区也不能挂/格式化，标 inuse 只展示。
    _u="$(ubi_dev_for "$dev" 2>/dev/null)" || _u=""
    if [ -n "$_u" ]; then
      _imp="$(ubi_mounted_mp "$_u")"
      if [ -n "$_imp" ]; then
        printf '%s\t%s\t%s\tinuse\t%s\tubi\t0\t%s\t%s\n' "$name" "$dev" "$kb" "$_imp" "$(avail_kb_of "$_imp")" "$(total_kb_of "$_imp")"
        continue
      fi
    fi
    printf '%s\t%s\t%s\tcandidate\t\t%s\t%s\t\n' "$name" "$dev" "$kb" \
      "$(content_of "$dev" "$quick")" "$(cfg_get "autostart_$name" 0)"
  done
}
find_row() { # <name> -> dev kb（候选或我们挂的才认）
  probe quick | awk -F'\t' -v n="$1" '$1==n && ($4=="candidate" || $4=="mounted") {print $2"\t"$3; exit}'
}
ubi_dev_for() { # <mtd dev> -> 已 attach 的 ubi 号（sysfs）
  for d in "$UBI_SYS_DIR"/ubi[0-9]*; do
    [ -f "$d/mtd_num" ] || continue
    [ "$(cat "$d/mtd_num" 2>/dev/null)" = "${1#mtd}" ] && { basename "$d"; return 0; }
  done
  return 1
}
ubi_mounted_mp() { # <ubiX> -> 任一卷已挂载点（没有输出空）
  for v in $(ubi_volumes "$1"); do
    mp="$(awk -v a="$1:$v" -v b="$DEV_DIR/ubiblock${1#ubi}_" \
      '$1==a || index($1,b)==1 {print $2; exit}' "$MOUNTS_FILE" 2>/dev/null)"
    [ -n "$mp" ] && { printf '%s\n' "$mp"; return 0; }
  done
  return 0
}
ubi_attach() { # <dev> [name] -> ubiX
  u="$(ubi_dev_for "$1")" && { echo "$u"; return 0; }
  command -v ubiattach >/dev/null 2>&1 || return 1
  # 我们自己格式化的分区坏块预留调小（默认按整片闪存预留约 20 块，
  # 小分区被吃掉近一半）；原厂 UBI 分区保持默认不改。
  if [ -n "${2:-}" ] && [ "$(cfg_get "formatted_$2" 0)" = "1" ]; then
    ubiattach -b 4 -p "$DEV_DIR/$1" >/dev/null 2>&1 || ubiattach -p "$DEV_DIR/$1" >/dev/null 2>&1 || return 1
  else
    ubiattach -p "$DEV_DIR/$1" >/dev/null 2>&1 || return 1
  fi
  ubi_dev_for "$1"
}
ubi_volumes() { # <ubiX> -> 卷名列表（每行一个，sysfs 读；ubinfo -d 不带 -a 不列卷名）
  for d in "$UBI_SYS_DIR/$1"_*; do
    [ -f "$d/name" ] && cat "$d/name" 2>/dev/null
  done | sort -u
  # sysfs 没有时退 ubinfo -a
  if [ ! -d "$UBI_SYS_DIR/$1" ] && command -v ubinfo >/dev/null 2>&1; then
    ubinfo -d "${1#ubi}" -a 2>/dev/null | sed -n 's/^Name:[[:space:]]*//p'
  fi
}
do_mount() { # mount <name> --confirm [--confirm-data|--confirm-format]
  name="${1:-}"; shift 2>/dev/null || true
  valid_name "$name" || { echo "分区名不合法：$name" >&2; return 2; }
  confirm=0; confirm_data=0; confirm_format=0
  for a in "$@"; do case "$a" in
    --confirm) confirm=1 ;; --confirm-data) confirm_data=1 ;;
    --confirm-format) confirm_format=1 ;;
    *) echo "mount 不认参数：$a" >&2; return 2 ;;
  esac; done
  [ "$confirm" = 1 ] || { echo "挂载要 --confirm。" >&2; return 2; }
  row="$(find_row "$name")"
  if [ -z "$row" ]; then
    _inuse="$(probe quick | awk -F'\t' -v n="$name" '$1==n && $4=="inuse" {print $5; exit}')"
    if [ -n "$_inuse" ]; then echo "$name 里面的卷正挂在 $_inuse 上用着（分区名和实际用途对不上），不能再挂、更不能格式化，格式化会清掉正在用的数据。" >&2; return 1; fi
    echo "没探测到可挂的分区 $name（系统分区/已挂载/太小的都不挂，probe 看清单）。" >&2; return 1
  fi
  dev="$(printf '%s' "$row" | cut -f1)"
  mp="$(our_mountpoint "$name")"
  if is_our_mounted "$name"; then echo "$name 已挂在 $mp，可用 $(avail_kb_of "$mp")KB。"; return 0; fi
  content="$(content_of "$dev")"
  mkdir -p "$mp" || { echo "建不了挂载目录 $mp" >&2; return 1; }
  case "$content" in
    empty)
      [ "$confirm_format" = 1 ] || { echo "$name 是空分区（全擦除态），挂载前要格式化，确认加 --confirm-format。" >&2; return 1; }
      format_and_mount "$name" "$dev" "$mp" ;;
    ubi)
      [ "$confirm_data" = 1 ] || [ "$confirm_format" = 1 ] || { echo "$name 里有 UBI 数据（可能有原厂/旧文件），确认挂载看内容加 --confirm-data；要清空重来加 --confirm-format。" >&2; return 1; }
      if [ "$confirm_format" = 1 ]; then format_and_mount "$name" "$dev" "$mp"
      else mount_ubi "$name" "$dev" "$mp"; fi ;;
    data)
      [ "$confirm_data" = 1 ] || [ "$confirm_format" = 1 ] || { echo "$name 里有数据（不是空分区），确认挂载加 --confirm-data；要清空重来加 --confirm-format。" >&2; return 1; }
      if [ "$confirm_format" = 1 ]; then format_and_mount "$name" "$dev" "$mp"
      else
        ok=0
        for fs in jffs2 ext4 ext2 vfat; do
          mount -t "$fs" "$DEV_DIR/mtdblock${dev#mtd}" "$mp" 2>/dev/null && { ok=1; break; }
        done
        [ "$ok" = 1 ] || { echo "$name 挂不上（试过 jffs2/ext4/ext2/vfat），里面可能不是常见文件系统；要清空重来用 --confirm-format。" >&2; return 1; }
        mkdir -p "$mp/ruinyan-router" 2>/dev/null; echo "$name 已挂到 $mp，可用 $(avail_kb_of "$mp")KB（原有数据保留）。"
      fi ;;
    *) echo "$name 内容探测不了（设备读不到），没挂。" >&2; return 1 ;;
  esac
}
mount_ubi() { # <name> <dev> <mp> 保留数据：attach 已有 UBI、挂已有卷，不新建盖掉
  err="$(ubi_attach "$2" "$1" 2>&1 >/dev/null)"; u="$(ubi_dev_for "$2")" || { echo "ubiattach 失败，没挂。原因：${err:-没 ubi 工具或分区不是 UBI}。要清空重来用 --confirm-format。" >&2; return 1; }
  cfg_set "ubi_$1" "$u"
  vols="$(ubi_volumes "$u")"
  vol=""
  case "
$vols
" in *"
ruinyan-extra
"*) vol="ruinyan-extra" ;; esac
  if [ -z "$vol" ]; then
    # 只挑没挂在别处的卷；已挂的卷（如 cfg 挂 /data）绝不重复挂
    free=""
    for v in $vols; do
      mp2="$(awk -v a="$u:$v" '$1==a {print $2; exit}' "$MOUNTS_FILE" 2>/dev/null)"
      if [ -n "$mp2" ]; then echo "卷 $v 正挂在 $mp2 上用着，不重复挂。" >&2
      else free="$free $v"; fi
    done
    set -- $free; n=$#
    if [ "$n" = "1" ]; then vol="$1"
    elif [ "$n" = "0" ] && [ -z "$vols" ]; then
      out="$(ubimkvol "$DEV_DIR/$u" -m -N ruinyan-extra 2>&1)" || { echo "建 UBI 卷失败，没挂。原因：$out（可用块不够时格式化重来：--confirm-format）。" >&2; return 1; }
      vol="ruinyan-extra"
    elif [ "$n" = "0" ]; then
      echo "$1 里的卷都已挂在别处用着，没挂、也不能格式化（会清掉正在用的数据）。" >&2; return 1
    else
      echo "$1 里有多个未挂的 UBI 卷（$free），不确定挂哪个，没挂；要清空重来用 --confirm-format。" >&2; return 1
    fi
  fi
  out="$(mount -t ubifs "$u:$vol" "$3" 2>&1)" || { echo "UBIFS 挂载失败（卷 $vol），没挂。原因：$out。要清空重来用 --confirm-format。" >&2; return 1; }
  mkdir -p "$3/ruinyan-router" 2>/dev/null
  echo "$1 已挂到 $3（UBI 卷 $vol，原有数据保留），可用 $(avail_kb_of "$3")KB。"
}
format_and_mount() { # <name> <dev> <mp> 调用前必须已确认格式化
  echo "格式化 $1（$2）…原有数据会清掉。"
  # 先 detach 旧 attach，避免 ubiformat 冲突
  u="$(ubi_dev_for "$2")" && ubidetach -p "$DEV_DIR/$2" >/dev/null 2>&1
  if command -v ubiformat >/dev/null 2>&1 && command -v ubiattach >/dev/null 2>&1; then
    ubiformat "$DEV_DIR/$2" -y >/dev/null 2>&1 || { echo "ubiformat 失败，没挂。" >&2; return 1; }
    cfg_set "formatted_$1" 1
    u="$(ubi_attach "$2" "$1")" || { echo "格式化后 ubiattach 失败，没挂。" >&2; return 1; }
    cfg_set "ubi_$1" "$u"
    out="$(ubimkvol "$DEV_DIR/$u" -m -N ruinyan-extra 2>&1)" || { echo "建 UBI 卷失败，没挂。原因：$out" >&2; return 1; }
    out="$(mount -t ubifs "$u:ruinyan-extra" "$3" 2>&1)" || { echo "UBIFS 挂载失败，没挂。原因：$out" >&2; return 1; }
    mkdir -p "$3/ruinyan-router" 2>/dev/null
  else
    # 没 UBI 工具退 jffs2：擦除后挂载自动建文件系统
    command -v flash_erase >/dev/null 2>&1 && flash_erase "$DEV_DIR/$2" 0 0 >/dev/null 2>&1
    mount -t jffs2 "$DEV_DIR/mtdblock${2#mtd}" "$3" 2>/dev/null || { echo "jffs2 挂载失败（没 UBI 工具），没挂。" >&2; return 1; }
  fi
  echo "$1 已格式化并挂到 $3，可用 $(avail_kb_of "$3")KB。"
}
do_unmount() { # unmount <name> --confirm
  name="${1:-}"; valid_name "$name" || { echo "分区名不合法：$name" >&2; return 2; }
  [ "${2:-}" = "--confirm" ] || { echo "卸载要 --confirm。" >&2; return 2; }
  mp="$(our_mountpoint "$name")"
  is_our_mounted "$name" || { echo "$name 本来就没挂在 $mp。" >&2; return 1; }
  umount "$mp" 2>/dev/null || { echo "卸载失败（可能有程序在用 $mp 里的文件），先停掉再卸。" >&2; return 1; }
  u="$(cfg_get "ubi_$name" '')"
  if [ -n "$u" ]; then
    row="$(find_row "$name")"; dev="$(printf '%s' "$row" | cut -f1)"
    [ -n "$dev" ] && ubidetach -p "$DEV_DIR/$dev" >/dev/null 2>&1
    cfg_set "ubi_$name" ""
  fi
  echo "$name 已卸载（数据还在分区里，下次挂载还在）。"
}
BOOT_LOG="$CONFIG_DIR/extra-storage-boot.log"
boot_log() { # 持久日志（开机失败事后可查，截断保最近200行）
  mkdir -p "$CONFIG_DIR" 2>/dev/null
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$1" >> "$BOOT_LOG" 2>/dev/null
  tail -n 200 "$BOOT_LOG" > "$BOOT_LOG.tmp.$$" 2>/dev/null && mv "$BOOT_LOG.tmp.$$" "$BOOT_LOG" 2>/dev/null
  echo "$1"
}
register_boot() { # 有 autostart 分区才登记 UCI include，默认不登记
  # UCI include 的 path 必须是脚本文件本身，不能带参数：写成
  # "extra-storage.sh boot" 防火墙会当文件名找、找不到就不执行
  # （2027-01-01 真机实锤自动挂没生效）。与 web-ui/autostart 同口径
  # 用 wrapper 脚本转调 boot。
  any=0
  for k in $(grep -o '^autostart_[^=]*=1' "$CONF" 2>/dev/null); do any=1; done
  wrapper="$CONFIG_DIR/boot-extra-storage.sh"
  if [ "$any" = 1 ]; then
    mkdir -p "$CONFIG_DIR" || { echo "开机自动挂登记失败（建不了配置目录），重启后需手动挂。" >&2; return 1; }
    printf '#!/bin/sh\nexec sh %s/extra-storage.sh boot\n' "$SELF_DIR" > "$wrapper.tmp.$$" \
        && chmod 700 "$wrapper.tmp.$$" && mv "$wrapper.tmp.$$" "$wrapper" \
        || { echo "开机自动挂登记失败（写不了 wrapper），重启后需手动挂。" >&2; return 1; }
    if command -v "$UCI_BIN" >/dev/null 2>&1; then
      "$UCI_BIN" set firewall.ruinyan_extra_storage=include >/dev/null 2>&1 \
        && "$UCI_BIN" set firewall.ruinyan_extra_storage.path="$wrapper" >/dev/null 2>&1 \
        && { "$UCI_BIN" -q delete firewall.ruinyan_extra_storage.type >/dev/null 2>&1 || true; } \
        && "$UCI_BIN" set firewall.ruinyan_extra_storage.enabled=1 >/dev/null 2>&1 \
        && "$UCI_BIN" commit firewall >/dev/null 2>&1 \
        && echo "开机自动挂已登记（UCI include firewall.ruinyan_extra_storage）。" \
        || echo "开机自动挂登记失败（UCI 写不了），重启后需手动挂。" >&2
    else
      echo "没 UCI，开机自动挂登记不了，重启后手动 extra-storage.sh boot。" >&2
    fi
  else
    command -v "$UCI_BIN" >/dev/null 2>&1 && { "$UCI_BIN" -q delete firewall.ruinyan_extra_storage >/dev/null 2>&1; "$UCI_BIN" commit firewall >/dev/null 2>&1; }
    rm -f "$wrapper"
    echo "开机自动挂已关（默认不自动挂）。"
  fi
}
do_boot() { # 开机挂已登记 autostart 的分区：有限重试等设备就绪，失败写持久日志
  tries="${EXTRA_BOOT_TRIES:-5}"; delay="${EXTRA_BOOT_DELAY:-3}"
  attempt=1
  while [ "$attempt" -le "$tries" ]; do
    rc=0; pending=0
    list="$(probe quick | awk -F'\t' '$7=="1" {print $1"\t"$6}')"
    if [ -z "$list" ]; then boot_log "boot：无 autostart 登记，什么都不做。"; return 0; fi
    printf '%s\n' "$list" > "$CONFIG_DIR/.extra-boot-list.$$" 2>/dev/null || printf '%s\n' "$list" > "/tmp/.extra-boot-list.$$"
    listfile="$CONFIG_DIR/.extra-boot-list.$$"; [ -f "$listfile" ] || listfile="/tmp/.extra-boot-list.$$"
    while IFS="$(printf '\t')" read -r name content; do
      [ -n "$name" ] || continue
      case "$content" in
        mounted) boot_log "boot：$name 已挂。" ;;
        empty|maybe-empty) boot_log "boot：$name 空分区，开机不自动格式化，跳过。" ;;
        *) if out="$(do_mount "$name" --confirm --confirm-data 2>&1)"; then boot_log "boot：$out"
           else boot_log "boot：第 $attempt 次挂 $name 失败：$out"; rc=1; pending=1; fi ;;
      esac
    done < "$listfile"
    rm -f "$listfile"
    [ "$pending" = 0 ] && return 0
    attempt=$((attempt+1))
    [ "$attempt" -le "$tries" ] && sleep "$delay"
  done
  boot_log "boot：重试 $tries 次仍有分区没挂上，放弃（不无限循环），手动 extra-storage.sh boot 可再试。"
  return 1
}
cmd="${1:-status}"; shift 2>/dev/null || true
case "$cmd" in
  status)
    echo "tool=$TOOL"; echo "extra_base=$EXTRA_BASE"
    probe quick | awk -F'\t' '$4=="candidate" || $4=="mounted" || $4=="inuse" {print "partition_"$1"="$4" size_kb="$3" content="$6" autostart="$7" avail_kb="$8}'
    echo "target_backup=$(cfg_get target_backup data)"
    echo "target_log=$(cfg_get target_log data)"
    echo "target_files=$(cfg_get target_files data)" ;;
  probe) probe "${1:-}" ;;
  mount) do_mount "$@" ;;
  unmount) do_unmount "$@" ;;
  autostart) # autostart <name> on|off
    name="${1:-}"; valid_name "$name" || { echo "分区名不合法：$name" >&2; exit 2; }
    case "${2:-}" in
      on) cfg_set "autostart_$name" 1; echo "$name 开机自动挂：开（有数据仍按确认口径，boot 只挂已确认过的）"; register_boot ;;
      off) cfg_set "autostart_$name" 0; echo "$name 开机自动挂：关"; register_boot ;;
      *) echo "用法: autostart <分区> on|off" >&2; exit 2 ;;
    esac ;;
  boot) do_boot; exit $? ;;
  set-target) # set-target backup|log|files <data|external:<挂载点>|分区名>（优先级 data>外接>扩展）
    case "${1:-}" in backup|log|files) ;; *) echo "用法: set-target backup|log|files <data|external:<挂载点>|分区名>" >&2; exit 2 ;; esac
    if [ "${2:-}" = "data" ]; then cfg_set "target_$1" data; echo "$1 存 /data（默认）。"
    elif case "${2:-}" in external:/mnt/*|external:/media/*|external:/usb/*|external:/run/media/*) true;; *) false;; esac; then
      case "$2" in *..*) echo "外接路径不合法：$2" >&2; exit 2 ;; esac
      cfg_set "target_$1" "$2"
      mp="${2#external:}"
      if [ -d "$mp" ]; then echo "$1 存外接 $mp/ruinyan-router/$1。"
      else echo "$1 已设为外接 $mp，但它还没挂：没挂时先存 /data 不丢。" >&2; fi
    else
      valid_name "${2:-}" || { echo "分区名不合法：${2:-}" >&2; exit 2; }
      cfg_set "target_$1" "$2"
      if is_our_mounted "$2"; then echo "$1 存扩展分区 $2（$(our_mountpoint "$2")/$1）。"
      else echo "$1 已设为扩展分区 $2，但它还没挂：去首页闪存区挂载，没挂时先存 /data 不丢。" >&2; fi
    fi ;;
  target-dir) # target-dir backup|log|files -> 实际目录（没挂回退空，调用方用默认）
    t="$(cfg_get "target_${1:-}" data)"
    case "$t" in external:*)
      mp="${t#external:}"; if [ -d "$mp" ]; then d="$mp/ruinyan-router/${1:-}"; mkdir -p "$d" 2>/dev/null; printf '%s\n' "$d"; fi ;;
    esac
    if [ "$t" != "data" ] && case "$t" in external:*) false;; *) true;; esac && is_our_mounted "$t"; then
      d="$(our_mountpoint "$t")/${1:-}"; mkdir -p "$d" 2>/dev/null; printf '%s\n' "$d"
    fi ;;
  help|-h|--help)
    echo "用法: extra-storage.sh status|probe [quick]|mount <分区> --confirm [--confirm-data|--confirm-format]|unmount <分区> --confirm|autostart <分区> on|off|boot|set-target backup|log|files <data|分区>|target-dir backup|log|files" ;;
  *) echo "未知命令：$cmd" >&2; exit 2 ;;
esac
