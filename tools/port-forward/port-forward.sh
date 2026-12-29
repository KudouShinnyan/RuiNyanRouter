#!/bin/sh
# RuiNyanRouter port-forward：端口转发管理（UCI firewall redirect）
# 纯 shell，默认关：规则先存本地表，enable/apply 才写 UCI 并重载防火墙；
# disable 撤掉我们写的 redirect 段（规则表保留）。只动名字带 ruinyan_
# 前缀的段，官方后台/UPnP 的转发不动。家里没公网 IP（上级 NAT/CGNAT）
# 时外网连不进来，转发只在上级也放行时有用，status 会明说。
set -u
TOOL="port-forward"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
LOG_DIR="${RUINYAN_ROUTER_LOG:-/tmp/ruinyan-router}"
CONF="$CONFIG_DIR/$TOOL.conf"
STATE="$STATE_DIR/$TOOL.state"
RULES="$CONFIG_DIR/$TOOL.rules"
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
state_get() { kv_get "$STATE" "$1" "$2"; }
state_set() { kv_set "$STATE" "$1" "$2"; }
is_enabled() { [ "$(cfg_get enabled 0)" = "1" ]; }
now_str() { date '+%Y-%m-%d %H:%M:%S'; }
log_msg() {
    mkdir -p "$LOG_DIR" 2>/dev/null || return 0
    f="$LOG_DIR/$TOOL.log"
    [ -f "$f" ] && [ "$(wc -c < "$f" 2>/dev/null || echo 0)" -gt 65536 ] && mv "$f" "$f.1" 2>/dev/null
    printf '%s %s\n' "$(now_str)" "$1" >> "$f" 2>/dev/null || true
}

UCI_BIN="${UCI_BIN:-uci}"
FIREWALL_INIT="${FIREWALL_INIT:-/etc/init.d/firewall}"
valid_name() { case "$1" in ''|*[!A-Za-z0-9_-]*) return 1 ;; *) [ "${#1}" -le 24 ] ;; esac; }
valid_port() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; [ "$1" -ge 1 ] && [ "$1" -le 65535 ]; }
valid_ip() {
    case "$1" in *[!0-9.]*) return 1 ;; esac
    oldifs="$IFS"; IFS='.'; set -- $1; IFS="$oldifs"
    [ $# -eq 4 ] || return 1
    for o in "$@"; do case "$o" in ''|*[!0-9]*) return 1 ;; esac; [ "$o" -le 255 ] || return 1; done
}
sensitive_port() { case "$1" in 21|22|23|445|3389|5900|6379|3306|5432|27017) return 0 ;; *) return 1 ;; esac; }
rule_count() { [ -f "$RULES" ] && grep -c . "$RULES" 2>/dev/null || echo 0; }

# 把规则表写进 UCI（先删旧 ruinyan_ 段再重写，幂等）；--dry-run 只打印
apply_rules() {
    dry="${1:-}"
    if [ "$dry" = "--dry-run" ]; then
        echo "[dry-run] 将写入 UCI firewall redirect（只动 ruinyan_ 前缀段）："
        if [ -f "$RULES" ]; then
            while read -r name ext dip dport proto; do
                [ -n "${name:-}" ] || continue
                echo "  ruinyan_$name: wan $ext/$proto -> $dip:$dport"
            done < "$RULES"
        fi
        echo "[dry-run] 没改任何东西。"
        return 0
    fi
    command -v "$UCI_BIN" >/dev/null 2>&1 || { echo "没找到 uci，写不了转发。" >&2; return 1; }
    # 删旧段
    for sec in $("$UCI_BIN" show firewall 2>/dev/null | sed -n "s/^firewall\.\(ruinyan_[A-Za-z0-9_-]*\)=redirect.*/\1/p"); do
        "$UCI_BIN" delete "firewall.$sec" 2>/dev/null || true
    done
    n=0
    if [ -f "$RULES" ]; then
        while read -r name ext dip dport proto; do
            [ -n "${name:-}" ] || continue
            sec="ruinyan_$name"
            "$UCI_BIN" set "firewall.$sec=redirect"
            "$UCI_BIN" set "firewall.$sec.name=ruinyan-$name"
            "$UCI_BIN" set "firewall.$sec.src=wan"
            "$UCI_BIN" set "firewall.$sec.src_dport=$ext"
            "$UCI_BIN" set "firewall.$sec.dest=lan"
            "$UCI_BIN" set "firewall.$sec.dest_ip=$dip"
            "$UCI_BIN" set "firewall.$sec.dest_port=$dport"
            case "$proto" in
                tcp) "$UCI_BIN" set "firewall.$sec.proto=tcp" ;;
                udp) "$UCI_BIN" set "firewall.$sec.proto=udp" ;;
                *) "$UCI_BIN" add_list "firewall.$sec.proto=tcp"; "$UCI_BIN" add_list "firewall.$sec.proto=udp" ;;
            esac
            "$UCI_BIN" set "firewall.$sec.enabled=1"
            n=$((n+1))
        done < "$RULES"
    fi
    "$UCI_BIN" commit firewall
    [ -x "$FIREWALL_INIT" ] && "$FIREWALL_INIT" reload >/dev/null 2>&1
    state_set last_check "$(now_str)"; state_set last_result "applied-$n"
    log_msg "applied $n rules"
    echo "端口转发已生效（$n 条，防火墙已重载）。"
}
remove_applied() {
    command -v "$UCI_BIN" >/dev/null 2>&1 || return 0
    for sec in $("$UCI_BIN" show firewall 2>/dev/null | sed -n "s/^firewall\.\(ruinyan_[A-Za-z0-9_-]*\)=redirect.*/\1/p"); do
        "$UCI_BIN" delete "firewall.$sec" 2>/dev/null || true
    done
    "$UCI_BIN" commit firewall
    [ -x "$FIREWALL_INIT" ] && "$FIREWALL_INIT" reload >/dev/null 2>&1
}
usage() {
    cat <<'EOF'
用法: port-forward.sh <命令>
  status              状态与规则数
  enable|disable      开关（默认关；enable 写 UCI 生效，disable 撤段保留规则表）
  list                列规则（名字 外部端口 -> 内网IP:端口 协议）
  add <名字> <外部端口> <内网IP> <内网端口> [tcp|udp|tcpudp] [--confirm]
                      加规则（敏感端口须 --confirm；已 enable 自动生效）
  remove <名字>       删规则（已 enable 自动同步）
  apply [--dry-run]   把规则表写进 UCI 并重载防火墙
没公网 IP（上级 NAT/CGNAT）时外网连不进来，先确认上级放行再开。
EOF
}
case "${1:-status}" in
    status)
        echo "tool=$TOOL"
        echo "enabled=$(cfg_get enabled 0)"
        echo "rules=$(rule_count)"
        echo "last_result=$(state_get last_result unknown)"
        echo "note=没公网IP时外网连不进来，上级NAT/CGNAT需上级也放行"
        ;;
    enable) cfg_set enabled 1; echo "port-forward 已启用。"; apply_rules ;;
    disable) cfg_set enabled 0; remove_applied; state_set last_result disabled
        echo "port-forward 已关闭（UCI 转发段已撤，规则表保留）。" ;;
    list)
        if [ -f "$RULES" ] && [ -s "$RULES" ]; then
            while read -r name ext dip dport proto; do
                [ -n "${name:-}" ] && echo "$name $ext -> $dip:$dport $proto"
            done < "$RULES"
        else echo "（暂无规则）"; fi ;;
    add)
        name="${2:-}"; ext="${3:-}"; dip="${4:-}"; dport="${5:-}"; proto="${6:-tcp}"; confirm=""
        [ "${6:-}" = "--confirm" ] && { proto=tcp; confirm=1; }
        [ "${7:-}" = "--confirm" ] && confirm=1
        valid_name "$name" || { echo "名字只许字母数字_-，最长24。" >&2; exit 2; }
        valid_port "$ext" && valid_port "$dport" || { echo "端口须 1-65535。" >&2; exit 2; }
        valid_ip "$dip" || { echo "内网 IP 不合法：$dip" >&2; exit 2; }
        case "$proto" in tcp|udp|tcpudp) ;; *) echo "协议只认 tcp/udp/tcpudp。" >&2; exit 2 ;; esac
        if sensitive_port "$ext" && [ "$confirm" != "1" ]; then
            echo "外部端口 $ext 是敏感服务端口，暴露到外网风险高，确认要开加 --confirm。" >&2; exit 2
        fi
        mkdir -p "$CONFIG_DIR"
        tmp="$RULES.tmp.$$"
        if [ -f "$RULES" ]; then grep -v "^$name " "$RULES" > "$tmp" || true; else : > "$tmp"; fi
        # 同外部端口+协议冲突拒绝（同名覆盖除外）
        if awk -v e="$ext" -v p="$proto" '$2==e && ($5==p || $5=="tcpudp" || p=="tcpudp") {found=1} END{exit !found}' "$tmp" 2>/dev/null; then
            rm -f "$tmp"; echo "外部端口 $ext/$proto 已被别的规则占用。" >&2; exit 2
        fi
        printf '%s %s %s %s %s\n' "$name" "$ext" "$dip" "$dport" "$proto" >> "$tmp"
        chmod 600 "$tmp"; mv "$tmp" "$RULES"; chmod 600 "$RULES"
        echo "规则已存：$name $ext -> $dip:$dport $proto"
        is_enabled && apply_rules || echo "工具默认关，enable 后才生效。" ;;
    remove)
        name="${2:-}"; valid_name "$name" || { echo "名字不合法。" >&2; exit 2; }
        [ -f "$RULES" ] || { echo "暂无规则。"; exit 0; }
        tmp="$RULES.tmp.$$"; grep -v "^$name " "$RULES" > "$tmp" || true
        chmod 600 "$tmp"; mv "$tmp" "$RULES"; chmod 600 "$RULES"
        echo "规则 $name 已删。"
        is_enabled && apply_rules ;;
    apply)
        if [ "${2:-}" = "--dry-run" ]; then apply_rules --dry-run
        elif is_enabled; then apply_rules
        else echo "工具默认关，先 enable（或 apply --dry-run 先看）。" >&2; exit 1; fi ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
