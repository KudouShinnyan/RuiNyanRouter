#!/bin/sh
# RuiNyanRouter log-viewer：日志查看（只读，白名单来源）
# 纯 shell，默认关：enable 后才能看。来源只认固定几处，不接受任意路径；
# 输出截断行数/长度，token/password 等敏感串打码。
set -u
TOOL="log-viewer"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
LOG_DIR="${RUINYAN_ROUTER_LOG:-/tmp/ruinyan-router}"
CONF="$CONFIG_DIR/$TOOL.conf"
STATE="$STATE_DIR/$TOOL.state"
kv_get() {
    if [ -f "$1" ]; then
        v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"
        [ -n "$v" ] && { printf '%s\n' "$v"; return; }
    fi
    printf '%s\n' "$3"
}
kv_set() {
    mkdir -p "$(dirname "$1")" || return 1
    tmp="$1.tmp.$$"
    if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi
    printf '%s=%s\n' "$2" "$3" >> "$tmp"
    chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"
}
cfg_get() { kv_get "$CONF" "$1" "$2"; }
cfg_set() { kv_set "$CONF" "$1" "$2"; }
is_enabled() { [ "$(cfg_get enabled 0)" = "1" ]; }

redact() {
    sed -E 's/((token|password|passwd|secret|authorization|cookie)[=: ]+)[^ ,;"]+/\1***/Ig' \
        | cut -c1-500
}
# 来源白名单：system=logread，kernel=dmesg，tools=各工具日志，relay=UDP中继日志
source_lines() { # source_lines <来源> <行数>
    case "$1" in
        system)
            if command -v logread >/dev/null 2>&1; then logread 2>/dev/null | tail -n "$2"
            else echo "（没 logread 命令）"; fi ;;
        kernel)
            if command -v dmesg >/dev/null 2>&1; then dmesg 2>/dev/null | tail -n "$2"
            else echo "（没 dmesg 命令）"; fi ;;
        tools)
            found=0
            for f in "$LOG_DIR"/*.log; do
                [ -f "$f" ] || continue
                found=1; echo "== $(basename "$f") =="; tail -n "$2" "$f"
            done
            [ "$found" = "1" ] || echo "（暂无工具日志）" ;;
        relay)
            for f in /data/voice-udp-relay/relay.log \
                     /data/ruinyan-router/udp-relay/relay.log; do
                [ -f "$f" ] && { tail -n "$2" "$f"; return; }
            done
            echo "（暂无中继日志）" ;;
        *) return 1 ;;
    esac
}
valid_lines() { case "$1" in ''|*[!0-9]*) echo 50 ;; *)
    [ "$1" -gt 200 ] && echo 200 || echo "$1" ;; esac; }
usage() {
    cat <<'EOF'
用法: log-viewer.sh <命令>
  status              状态
  enable|disable      开关日志查看（默认关）
  list                列来源（system/kernel/tools/relay）
  show <来源> [行数]  看最近 N 行（默认 50，上限 200，敏感串打码）
  search <来源> <词>  在来源最近 200 行里搜（固定字符串）
只读白名单来源，不接受任意文件路径。
EOF
}
case "${1:-status}" in
    status) echo "tool=$TOOL"; echo "enabled=$(cfg_get enabled 0)"; echo "sources=system kernel tools relay" ;;
    enable) cfg_set enabled 1; echo "日志查看已启用。" ;;
    disable) cfg_set enabled 0; echo "日志查看已关闭。" ;;
    list)
        is_enabled || { echo "日志查看默认关，先 enable。" >&2; exit 1; }
        echo "system 系统日志（logread）"
        echo "kernel 内核日志（dmesg）"
        echo "tools  RuiNyanRouter 各工具日志"
        echo "relay  UDP 中继日志" ;;
    show)
        is_enabled || { echo "日志查看默认关，先 enable。" >&2; exit 1; }
        src="${2:-system}"; lines="$(valid_lines "${3:-50}")"
        case "$src" in system|kernel|tools|relay) ;; *) echo "来源只认 system/kernel/tools/relay。" >&2; exit 2 ;; esac
        source_lines "$src" "$lines" | redact ;;
    search)
        is_enabled || { echo "日志查看默认关，先 enable。" >&2; exit 1; }
        src="${2:-}"; kw="${3:-}"
        [ -n "$kw" ] || { echo "用法: search <来源> <词>" >&2; exit 2; }
        case "$src" in system|kernel|tools|relay) ;; *) echo "来源只认 system/kernel/tools/relay。" >&2; exit 2 ;; esac
        out="$(source_lines "$src" 200 | grep -F -- "$kw" | redact)"
        [ -n "$out" ] && printf '%s\n' "$out" || echo "（没搜到：$kw）" ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
