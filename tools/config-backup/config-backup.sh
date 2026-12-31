#!/bin/sh
# RuiNyanRouter config-backup：配置自动备份（tar.gz + 轮转 + 校验）
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 config-backup.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"config-backup","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="config-backup"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
LOG_DIR="${RUINYAN_ROUTER_LOG:-/tmp/ruinyan-router}"
CONF="$CONFIG_DIR/$TOOL.conf"
STATE="$STATE_DIR/$TOOL.state"

kv_get() { # kv_get <文件> <键> <默认>
    if [ -f "$1" ]; then
        v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"
        [ -n "$v" ] && { printf '%s\n' "$v"; return; }
    fi
    printf '%s\n' "$3"
}
kv_set() { # kv_set <文件> <键> <值>
    mkdir -p "$(dirname "$1")" || return 1
    tmp="$1.tmp.$$"
    if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi
    printf '%s=%s\n' "$2" "$3" >> "$tmp"
    chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"
}
cfg_get() { kv_get "$CONF" "$1" "$2"; }
cfg_set() { kv_set "$CONF" "$1" "$2"; }
state_get() { kv_get "$STATE" "$1" "$2"; }
state_set() { kv_set "$STATE" "$1" "$2"; }
is_enabled() { [ "$(cfg_get enabled 0)" = "1" ]; }
now_epoch() { date +%s; }
now_str() { date '+%Y-%m-%d %H:%M:%S'; }
log_msg() {
    mkdir -p "$LOG_DIR" 2>/dev/null || return 0
    f="$LOG_DIR/$TOOL.log"
    [ -f "$f" ] && [ "$(wc -c < "$f" 2>/dev/null || echo 0)" -gt 65536 ] && mv "$f" "$f.1" 2>/dev/null
    printf '%s %s\n' "$(now_str)" "$1" >> "$f" 2>/dev/null || true
}
notify() { # notify <文本>；只在已 enable 时由调用方触发
    log_msg "notify: $1"
    if [ -n "${RUINYAN_NOTIFY_CMD:-}" ] && [ -x "$RUINYAN_NOTIFY_CMD" ]; then
        "$RUINYAN_NOTIFY_CMD" "$TOOL" "$1" >/dev/null 2>&1 || true
        return 0
    fi
    url="$(cfg_get webhook_url '')"
    [ -n "$url" ] || return 0
    esc="$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\n' ' ')"
    body="{\"tool\":\"$TOOL\",\"text\":\"$esc\"}"
    if command -v curl >/dev/null 2>&1; then
        curl -fsS -m 5 -H 'Content-Type: application/json' -d "$body" "$url" >/dev/null 2>&1 || true
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 5 --header='Content-Type: application/json' --post-data="$body" -O /dev/null "$url" 2>/dev/null || true
    fi
}
# 状态变化才提醒（边沿触发防刷屏）；未 enable 只记状态不发
edge_alert() { # edge_alert <键> <新状态> <提醒文本>
    old="$(state_get "$1" '')"
    state_set "$1" "$2"
    # 首次就异常要报；首次正常不报"恢复"（没坏过）
    if [ "$old" != "$2" ] && is_enabled; then
        if [ -n "$old" ]; then notify "$3"
        else case "$2" in ok|clean) ;; *) notify "$3" ;; esac; fi
    fi
}
tick_gate() {
    if ! is_enabled; then
        echo "$TOOL 默认关，tick 不执行。先 enable 再挂 cron。"
        return 1
    fi
    return 0
}
base_status() {
    echo "tool=$TOOL"
    echo "enabled=$(cfg_get enabled 0)"
    echo "last_check=$(state_get last_check never)"
    echo "last_result=$(state_get last_result unknown)"
}
base_cmd() { # 处理 enable/disable，命中返回 0
    case "$1" in
        enable) cfg_set enabled 1; echo "$TOOL 已启用（tick/通知生效）。" ;;
        disable) cfg_set enabled 0; echo "$TOOL 已关闭（手动命令仍可当场跑）。" ;;
        *) return 1 ;;
    esac
    return 0
}

BACKUP_DIR="${RUINYAN_BACKUP_DIR:-/data/ruinyan-router/backup}"

usage() {
    cat <<'EOF'
用法: config-backup.sh <命令>
  status            状态（备份目录/份数/上次）
  enable|disable    开关定时备份（默认关）
  backup [名字]     当场备一份（命名可选，不填用时间戳）
  tick              cron 用：已 enable 且距上次超过间隔才备
  list              列备份
  restore <文件> [--dry-run|--confirm]
                    默认 dry-run 只列内容；--confirm 才解开覆盖
                    （解到 /，RUINYAN_RESTORE_ROOT 可改，测试用）
  set interval_hours <小时>   定时备份间隔（默认 24）
  set keep <份数>             保留份数（默认 7）
备份含私有配置（webhook 等），文件 600，只存本机别外传。
默认备份源：/data/ruinyan-router/config、/etc/config（有才备）、
uci export 全量导出（有 uci 才导）。RUINYAN_BACKUP_SOURCES 冒号分隔可改。
EOF
}

do_backup() { # do_backup [名字]：手动备份可命名（只留字母数字._-），不填用时间戳
    mkdir -p "$BACKUP_DIR" || return 1
    stamp="$(date '+%Y%m%d-%H%M%S')"
    if [ -n "${1:-}" ]; then
        case "$1" in *[!A-Za-z0-9._-]*|.*) echo "备份名字只许字母数字 . _ -，且不能以 . 开头" >&2; return 2;; esac
        stamp="$1-$stamp"
    fi
    out="$BACKUP_DIR/ruinyan-backup-$stamp.tar.gz"
    stage="${TMPDIR:-/tmp}/ruinyan-backup-stage.$$"
    mkdir -p "$stage" || return 1
    sources="${RUINYAN_BACKUP_SOURCES:-/data/ruinyan-router/config:/etc/config}"
    copied=0
    old_ifs="$IFS"; IFS=:
    for src in $sources; do
        IFS="$old_ifs"
        [ -e "$src" ] || continue
        dest="$stage$(printf '%s' "$src" | sed 's#^/*#/ #;s# ##g')"
        mkdir -p "$(dirname "$dest")"
        cp -a "$src" "$dest" 2>/dev/null && copied=$((copied+1))
        IFS=:
    done
    IFS="$old_ifs"
    if command -v uci >/dev/null 2>&1; then
        mkdir -p "$stage/uci"
        uci export > "$stage/uci/uci-export.txt" 2>/dev/null && copied=$((copied+1))
    fi
    if [ "$copied" = "0" ]; then
        rm -rf "$stage"; echo "没有可备份的源（检查 RUINYAN_BACKUP_SOURCES）" >&2; return 1
    fi
    if ! tar -czf "$out" -C "$stage" . 2>/dev/null; then
        rm -rf "$stage"; echo "打包失败（tar 不支持 -z？）" >&2; return 1
    fi
    rm -rf "$stage"
    chmod 600 "$out"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$out" | awk '{print $1}' > "$out.sha256"; chmod 600 "$out.sha256"
    fi
    # 轮转：只留最近 keep 份
    keep="$(cfg_get keep 7)"
    ls -t "$BACKUP_DIR"/ruinyan-backup-*.tar.gz 2>/dev/null | tail -n "+$((keep+1))" |
    while read -r old; do rm -f "$old" "$old.sha256"; done
    state_set last_check "$(now_str)"
    state_set last_result "$out"
    state_set last_epoch "$(now_epoch)"
    log_msg "backup $out"
    echo "已备份：$out（$(wc -c < "$out") 字节，保留最近 $keep 份）"
}

do_restore() {
    file="${1:-}"; mode="${2:---dry-run}"
    [ -n "$file" ] && [ -f "$file" ] || { echo "用法: restore <备份文件> [--dry-run|--confirm]" >&2; exit 2; }
    if [ -f "$file.sha256" ] && command -v sha256sum >/dev/null 2>&1; then
        want="$(cat "$file.sha256")"
        got="$(sha256sum "$file" | awk '{print $1}')"
        [ "$want" = "$got" ] || { echo "校验不过：sha256 对不上，不恢复" >&2; exit 1; }
        echo "sha256 校验通过。"
    fi
    # 防路径穿越：条目不许有 ../ 或绝对路径
    if tar -tzf "$file" 2>/dev/null | grep -Eq '(^|/)\.\.(/|$)|^/'; then
        echo "备份里有可疑路径（../ 或绝对路径），拒绝恢复" >&2; exit 1
    fi
    case "$mode" in
        --dry-run)
            echo "[dry-run] 将恢复以下内容（没动任何文件）："
            tar -tzf "$file" | head -n 50 ;;
        --confirm)
            root="${RUINYAN_RESTORE_ROOT:-/}"
            mkdir -p "$root"
            tar -xzf "$file" -C "$root" || { echo "解开失败" >&2; exit 1; }
            log_msg "restore $file -> $root"
            echo "已恢复到 $root（uci 导出在 uci/uci-export.txt，需手动 uci import）" ;;
        *) echo "restore 只认 --dry-run / --confirm" >&2; exit 2 ;;
    esac
}

case "${1:-status}" in
    status)
        base_status
        echo "interval=$(cfg_get interval_hours 24)"; echo "keep=$(cfg_get keep 7)"; echo "backup_dir=$BACKUP_DIR"
        n=0; [ -d "$BACKUP_DIR" ] && n="$(ls "$BACKUP_DIR"/ruinyan-backup-*.tar.gz 2>/dev/null | wc -l)"
        echo "backups=$n" ;;
    enable|disable) base_cmd "$1" ;;
    backup) shift; do_backup "${1:-}" ;;
    tick)
        tick_gate || exit 0
        interval_h="$(cfg_get interval_hours 24)"
        last="$(state_get last_epoch 0)"
        if [ $(( $(now_epoch) - last )) -ge $((interval_h * 3600)) ]; then do_backup
        else echo "距上次备份未满 ${interval_h} 小时，跳过。"; fi ;;
    list) ls -lt "$BACKUP_DIR"/ruinyan-backup-*.tar.gz 2>/dev/null || echo "还没有备份。" ;;
    restore) shift; do_restore "$@" ;;
    set)
        case "${2:-}" in
            interval_hours|keep)
                case "${3:-}" in ''|*[!0-9]*|0) echo "要正整数" >&2; exit 2 ;; esac
                cfg_set "$2" "$3"; echo "$2=$3" ;;
            *) usage >&2; exit 2 ;;
        esac ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
