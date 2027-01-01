# 全站统一存放位置优先级（单一数据源）：持久化分区 > 外接设备 >
# 咱们挂载的扩展分区 > RAM。软件包/opkg/文件管理/备份日志存放都读这里，
# 不要各写一份排序。输出 TSV: kind<TAB>name<TAB>path<TAB>avail_kb
# kind: flash|external-sd|external-usb|external-other|extra|ram；没挂的外接/扩展不列。
sp_avail_kb() { d="$1"; while [ ! -d "$d" ] && [ "$d" != "/" ]; do d="$(dirname "$d")"; done
    df -kP "$d" 2>/dev/null | awk 'NR==2{print $4}'; }
sp_install_dir() { printf '%s' "${RUINYAN_INSTALL_DIR:-/data/ruinyan-router}"; }
sp_external_kind() { # <dev> -> external-sd|external-usb|external-other，分不清不猜
    base="$(basename "$1")"
    case "$base" in mmcblk*) echo external-sd; return ;; esac
    # 分区名剥到整盘：sdb1->sdb、nvme0n1p2->nvme0n1
    disk="$(printf '%s' "$base" | sed -e 's/^\(sd[a-z]*\)[0-9]*$/\1/' -e 's/^\(nvme[0-9]*n[0-9]*\)p[0-9]*$/\1/')"
    base="$disk"
    # USB 存储：sysfs 设备路径里有 usb 总线才认；sd* 也可能是 SATA，不猜
    sys="${SYS_BLOCK_DIR:-/sys/class/block}/$base"
    real="$(readlink -f "$sys/device" 2>/dev/null || readlink -f "$sys" 2>/dev/null)"
    case "$real" in */usb*|*usb[0-9]*) echo external-usb; return ;; esac
    echo external-other
}
sp_external_mounts() { # kind<TAB>dev<TAB>mountpoint，按 SD>USB>其他排序
    [ -f "${MOUNTS_FILE:-/proc/mounts}" ] || return 0
    awk '$3=="tmpfs"||$3=="ramfs"||$3=="squashfs"||$3=="ubifs"||$3=="jffs2"||$3=="overlay"||$3=="proc"||$3=="sysfs"{next}
      $2=="/"||$2=="/data"||$2~/^\/data\/ruinyan-router\/extra\//{next}
      ($1~/^\/dev\/sd[a-z]/)||($1~/^\/dev\/mmcblk[0-9]/&&$2~/^\/(mnt|media|usb|run\/media)(\/|$)/)||($2~/^\/(mnt|media|usb|run\/media)\//&&$1~/^\/dev\//){
        if(!seen[$2]++)printf "%s\t%s\n",$1,$2}' "${MOUNTS_FILE:-/proc/mounts}" 2>/dev/null |
    while IFS="$(printf '\t')" read -r dev mp; do
        printf '%s\t%s\t%s\n' "$(sp_external_kind "$dev")" "$dev" "$mp"
    done | awk -F'\t' '{r=($1=="external-sd"?0:$1=="external-usb"?1:2); print r"\t"$0}' | sort -t"$(printf '\t')" -k1,1n | cut -f2-
}
sp_extra_mounts() { # name<TAB>mountpoint：咱们挂载的扩展分区（真挂载非 tmpfs）
    base="$(sp_install_dir)/extra"
    [ -d "$base" ] || return 0
    for d in "$base"/*/; do
        [ -d "$d" ] || continue
        mp="${d%/}"
        awk -v p="$mp" '$2==p && $3!="tmpfs" && $3!="ramfs" {f=1} END{exit !f}' \
            "${MOUNTS_FILE:-/proc/mounts}" 2>/dev/null || continue
        printf '%s\t%s\n' "$(basename "$mp")" "$mp"
    done
}
sp_targets() { # 按优先级列全部可存放位置
    printf 'flash\t/data\t/data\t%s\n' "$(sp_avail_kb /data)"
    sp_external_mounts | while IFS="$(printf '\t')" read -r kind dev mp; do
        [ -d "$mp" ] && printf '%s\t%s %s\t%s\t%s\n' "$kind" "$dev" "$mp" "$mp" "$(sp_avail_kb "$mp")"
    done
    sp_extra_mounts | while IFS="$(printf '\t')" read -r name mp; do
        printf 'extra\t%s\t%s\t%s\n' "$name" "$mp" "$(sp_avail_kb "$mp")"
    done
    mem="$(awk '/^MemAvailable:/{print $2}' "${PROC_MEMINFO:-/proc/meminfo}" 2>/dev/null)"
    printf 'ram\tRAM\t/tmp\t%s\n' "$mem"
}
