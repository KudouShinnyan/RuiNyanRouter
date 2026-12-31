#!/bin/sh
# RuiNyanRouter 统一自启管理：工具/opkg包服务/自定义脚本一处看，
# 逐项启用停用与开机顺序。网页/Tailscale/SSH恢复只看不动标特殊。
# 默认关；本卡 enable 后登记统一开机钩子（opkg+自定义按顺序拉起，
# 工具走各自机制）。危险动作（停用工具/服务）须 --confirm。
set -u
TOOL="autostart"
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="${RUINYAN_INSTALL_DIR:-$(cd "$SELF_DIR/../.." && pwd)}"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-$ROOT/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
ORDER_FILE="$CONFIG_DIR/autostart.order"
UCI_BIN="${UCI_BIN:-uci}"
kv_get() { if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"; [ -n "$v" ] && { printf '%s\n' "$v"; return; }; fi; printf '%s\n' "$3"; }
kv_set() { mkdir -p "$(dirname "$1")"; tmp="$1.tmp.$$"; if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi; printf '%s=%s\n' "$2" "$3" >> "$tmp"; chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"; }
cfg_get() { kv_get "$CONF" "$1" "$2"; }
is_enabled() { [ "$(cfg_get enabled 0)" = "1" ]; }
order_get() { kv_get "$ORDER_FILE" "$1" "$2"; }  # key=kind:name
tool_script() { echo "$ROOT/tools/$1/$1.sh"; }
tool_enabled() { [ "$(kv_get "$CONFIG_DIR/$1.conf" enabled 0)" = "1" ]; }
special_list() {
    echo "[特殊·只看不动]"
    # 网页界面
    if [ "$(kv_get "$CONFIG_DIR/web-ui.conf" enabled 0)" = "1" ]; then echo "special:web-ui 网页界面 boot=on（默认开，只看不动）"
    else echo "special:web-ui 网页界面 boot=off（只看不动）"; fi
    if [ -f "${TAILSCALE_START:-/data/tailscale-start.sh}" ]; then echo "special:tailscale Tailscale boot=on（特殊，不在此停用）"
    else echo "special:tailscale Tailscale boot=unknown（没找到 tailscale-start.sh，特殊只看）"; fi
    if [ -d "${ROUTER_SSH_DIR:-/data/router-ssh}" ]; then echo "special:router-ssh SSH自动恢复 boot=on（特殊，防锁门外只看不动）"
    else echo "special:router-ssh SSH自动恢复 boot=off（特殊只看不动）"; fi
}
do_list() {
    echo "tool=$TOOL enabled=$(cfg_get enabled 0)"
    special_list
    echo "[RuiNyanRouter 工具]"
    for d in "$ROOT"/tools/*/; do
        name="$(basename "$d")"; [ -f "$d$name.sh" ] || continue
        case "$name" in web-ui|tailscale-card|router-ssh|autostart) continue;; esac
        en=off; tool_enabled "$name" && en=on
        echo "tool:$name order=$(order_get "tool:$name" 50) boot=$en"
    done
    echo "[opkg 包服务]"
    if [ -f "$ROOT/tools/opkg/opkg.sh" ]; then
        RUINYAN_ROUTER_CONFIG="$CONFIG_DIR" sh "$ROOT/tools/opkg/opkg.sh" service list 2>/dev/null \
            | while read -r line; do
                n="${line%% *}"
                case "$line" in *start=*) echo "opkg:$n order=$(order_get "opkg:$n" "$(printf '%s' "$line" | sed -n 's/.*start=\([0-9]*\).*/\1/p')") $line" ;;
                *) echo "$line" ;; esac
              done
    fi
    echo "[自定义脚本]"
    if [ -f "$ROOT/tools/custom-scripts/custom-scripts.sh" ]; then
        RUINYAN_ROUTER_CONFIG="$CONFIG_DIR" sh "$ROOT/tools/custom-scripts/custom-scripts.sh" list 2>/dev/null \
            | while read -r line; do
                n="${line%% *}"
                case "$line" in *boot=*) echo "custom:$n order=$(order_get "custom:$n" 90) $line" ;;
                *) echo "$line" ;; esac
              done
    fi
    echo "用法: autostart.sh enable|disable|list|item-enable <tool:|opkg:|custom:名字>|item-disable <...> --confirm|set-order <...> <数字>|boot"
}
register_boot() {
    mkdir -p "$CONFIG_DIR"; wrapper="$CONFIG_DIR/boot-autostart.sh"
    printf '#!/bin/sh\n# RuiNyanRouter autostart\nexec sh %s boot\n' "$SELF_DIR/autostart.sh" > "$wrapper.tmp.$$" \
        && chmod 700 "$wrapper.tmp.$$" && mv "$wrapper.tmp.$$" "$wrapper" || return 1
    if command -v "$UCI_BIN" >/dev/null 2>&1; then
        "$UCI_BIN" set firewall.ruinyan_autostart=include >/dev/null 2>&1 \
            && "$UCI_BIN" set firewall.ruinyan_autostart.path="$wrapper" >/dev/null 2>&1 \
            && "$UCI_BIN" set firewall.ruinyan_autostart.enabled=1 >/dev/null 2>&1 \
            && "$UCI_BIN" commit firewall >/dev/null 2>&1 \
            && echo "统一开机钩子已登记（UCI include firewall.ruinyan_autostart）。" \
            || echo "开机钩子登记失败（uci 写不进），重启后手动 autostart.sh boot。" >&2
    else echo "本机没有 uci，开机钩子没登记。" >&2; fi
}
unregister_boot() {
    command -v "$UCI_BIN" >/dev/null 2>&1 && { "$UCI_BIN" -q delete firewall.ruinyan_autostart >/dev/null 2>&1; "$UCI_BIN" commit firewall >/dev/null 2>&1; }
    rm -f "$CONFIG_DIR/boot-autostart.sh"
}
parse_item() { kind="${1%%:*}"; name="${1#*:}"; }
item_enable() {
    parse_item "$1"
    case "$kind" in
        special) echo "$name 是特殊项（网页/Tailscale/SSH恢复），只看不动，不在此启用停用。" >&2; return 1 ;;
        tool) s="$(tool_script "$name")"; [ -f "$s" ] || { echo "没这个工具：$name" >&2; return 1; }
              RUINYAN_ROUTER_CONFIG="$CONFIG_DIR" sh "$s" enable ;;
        opkg) RUINYAN_ROUTER_CONFIG="$CONFIG_DIR" sh "$ROOT/tools/opkg/opkg.sh" service enable "$name" ;;
        custom) RUINYAN_ROUTER_CONFIG="$CONFIG_DIR" sh "$ROOT/tools/custom-scripts/custom-scripts.sh" boot-enable "$name" "$(order_get "custom:$name" 90)" ;;
        *) echo "项目要 tool:名字 / opkg:名字 / custom:名字" >&2; return 2 ;;
    esac
}
item_disable() {
    parse_item "$1"
    case "$kind" in
        special) echo "$name 是特殊项，只看不动，拒绝停用（防断联锁门外）。" >&2; return 1 ;;
        tool) s="$(tool_script "$name")"; [ -f "$s" ] || { echo "没这个工具：$name" >&2; return 1; }
              RUINYAN_ROUTER_CONFIG="$CONFIG_DIR" sh "$s" disable ;;
        opkg) RUINYAN_ROUTER_CONFIG="$CONFIG_DIR" sh "$ROOT/tools/opkg/opkg.sh" service disable "$name" ;;
        custom) RUINYAN_ROUTER_CONFIG="$CONFIG_DIR" sh "$ROOT/tools/custom-scripts/custom-scripts.sh" boot-disable "$name" ;;
        *) echo "项目要 tool:名字 / opkg:名字 / custom:名字" >&2; return 2 ;;
    esac
}
do_boot() {
    is_enabled || exit 0
    # opkg 服务与自定义脚本按统一顺序交错拉起（工具走各自机制）
    {
        [ -f "$CONFIG_DIR/extras/opkg/services.enabled" ] && while read -r n; do
            [ -n "$n" ] && echo "$(order_get "opkg:$n" 50) opkg $n"
        done < "$CONFIG_DIR/extras/opkg/services.enabled"
        reg="$CONFIG_DIR/custom-scripts.registry"
        [ -f "$reg" ] && while IFS='|' read -r n k p s b; do
            case "${b:-off}" in ''|off|*[!0-9]*) continue;; esac
            echo "$(order_get "custom:$n" "$b") custom $n"
        done < "$reg"
    } | sort -n | while read -r _ord kind name; do
        case "$kind" in
            opkg) RUINYAN_ROUTER_CONFIG="$CONFIG_DIR" sh "$ROOT/tools/opkg/opkg.sh" service start "$name" || true ;;
            custom) RUINYAN_ROUTER_CONFIG="$CONFIG_DIR" sh "$ROOT/tools/custom-scripts/custom-scripts.sh" run "$name" --confirm || true ;;
        esac
    done
}
case "${1:-status}" in
    status) echo "tool=$TOOL"; echo "enabled=$(cfg_get enabled 0)"; special_list ;;
    list) do_list ;;
    enable) kv_set "$CONF" enabled 1; register_boot; echo "enabled=1" ;;
    disable) [ "${2:-}" = "--confirm" ] || { echo "停用统一自启要确认：disable --confirm（各工具/服务自身登记保留）" >&2; exit 1; }
             kv_set "$CONF" enabled 0; unregister_boot; echo "enabled=0（统一钩子已摘，各项自身登记保留）" ;;
    item-enable) is_enabled || { echo "自启管理默认关，先 enable。" >&2; exit 1; }; item_enable "${2:?用法: item-enable tool:|opkg:|custom:名字}" ;;
    item-disable) is_enabled || { echo "自启管理默认关，先 enable。" >&2; exit 1; }
             [ "${3:-}" = "--confirm" ] || { echo "停用要二次确认：item-disable $2 --confirm" >&2; exit 1; }
             item_disable "$2" ;;
    set-order) parse_item "${2:?}"; case "${3:-}" in ''|*[!0-9]*) echo "顺序要数字" >&2; exit 2;; esac
             kv_set "$ORDER_FILE" "$2" "$3"; echo "$2 order=$3"
             [ "$kind" = "custom" ] && RUINYAN_ROUTER_CONFIG="$CONFIG_DIR" sh "$ROOT/tools/custom-scripts/custom-scripts.sh" boot-enable "$name" "$3" >/dev/null 2>&1 || true ;;
    boot) do_boot ;;
    *) echo "用法: autostart.sh status|list|enable|disable --confirm|item-enable <项>|item-disable <项> --confirm|set-order <项> <数字>|boot" >&2; exit 2 ;;
esac
