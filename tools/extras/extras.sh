#!/bin/sh
# RuiNyanRouter extras：Extras 可选附加组件按需拉取/删除（默认关）
# 组件成品在 RuiNyanRouter-Extras 仓 Releases，极限精简但够用；
# 拉取镜像站优先、直连兜底，sha256 校验通过才装，不用可删。
# 本卡只管装卸，不自动启动任何组件、不改网络设置。
set -u
TOOL="extras"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
CONF="$CONFIG_DIR/$TOOL.conf"
EXTRAS_DIR="${EXTRAS_DIR:-/data/extras}"
COMPONENTS="clash-mihomo sing-box adguardhome xray hysteria mosdns smartdns frp cloudflared easytier zerotier aria2 qbittorrent-nox transmission openlist filebrowser syncthing webdav shadowsocks-rust iperf3 tcpdump ttyd socat gost udpxy minidlna wireguard-tools"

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
known() { case " $COMPONENTS " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
arch() { case "$(uname -m)" in
    aarch64|arm64) echo arm64 ;; armv7*|armhf) echo armv7 ;;
    x86_64|amd64) echo amd64 ;; i386|i686) echo i386 ;; mips|mipsel) echo mips ;; *) echo "" ;; esac; }
usage() { cat <<EOF
用法: extras.sh <命令>
  status                 状态（默认关、已装组件与体积）
  enable|disable         开关本卡（默认关）
  list                   组件清单（已装/未装，状态以 Extras 仓为准）
  install <组件> --confirm [--mode flash|ram] [--to external:<目录>]
                         按需拉取（镜像优先+sha256）；flash 装 /data 重启还在，
                         ram 装 /tmp 每次开机重新下载校验（配置仍存闪存小文件），
                         闪存不够时用 ram；切换模式自动清理旧位置
  boot                   开机恢复：ram 模式组件重新下载校验，失败明说不假装运行
  uninstall <组件> --confirm [--purge-config --confirm-purge-config]
                         删除组件（闪存/RAM 都一样）；默认保留配置，
                         连配置一起删要再单独确认
组件：$COMPONENTS
成品在 RuiNyanRouter-Extras Releases；没发布的组件会明说还没出包。
装到 $EXTRAS_DIR/<组件>/，本卡不自动启动组件。
EOF
}
sha256_of(){ if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}';
  elif command -v openssl >/dev/null 2>&1; then openssl dgst -sha256 "$1" | awk '{print $NF}';
  else echo ""; fi; }
fetch_one() {
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 6 --max-time 180 -o "$2" "$1" 2>/dev/null
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 30 -O "$2" "$1" 2>/dev/null
    else echo "没 curl/wget，拉不了组件。" >&2; return 1; fi
}
fetch_mirrored() { # <github url> <输出>
    if [ -n "${EXTRAS_BASE_URL:-}" ]; then
        fetch_one "$EXTRAS_BASE_URL/$(basename "$1")" "$2"; return $?
    fi
    mirrors="${MIRRORS:-https://mirror.ghproxy.com/ https://gh-proxy.com/ https://ghfast.top/ https://ghproxy.net/ DIRECT}"
    for prefix in $mirrors; do
        if [ "$prefix" = "DIRECT" ]; then url="$1"; else url="${prefix}$1"; fi
        rm -f "$2"
        if fetch_one "$url" "$2" && [ -s "$2" ]; then return 0; fi
    done
    rm -f "$2"; return 1
}
latest_version() { # <组件> -> 版本（查 Extras Releases 最新匹配 tag）
    if [ -n "${EXTRAS_VERSION:-}" ]; then echo "$EXTRAS_VERSION"; return 0; fi
    api="https://api.github.com/repos/KudouShinnyan/RuiNyanRouter-Extras/releases?per_page=100"
    tmp="$(mktemp 2>/dev/null || echo /tmp/extras-api.$$)"; 
    if fetch_one "$api" "$tmp"; then
        v="$(grep -o "\"tag_name\": *\"$1-slim-[^\"]*\"" "$tmp" | head -n 1 | sed "s/.*$1-slim-//; s/\"$//")"
        rm -f "$tmp"; [ -n "$v" ] && { echo "$v"; return 0; }
    fi
    rm -f "$tmp"; return 1
}
do_install() { comp="${1:-}"; shift 2>/dev/null || true
    known "$comp" || { echo "不认的组件：$comp（list 看清单）" >&2; return 2; }
    confirm=0; to="flash"
    for a in "$@"; do case "$a" in
        --confirm) confirm=1 ;; --to|--mode) ;;
        flash) to="flash" ;; ram|memory) to="ram" ;; external:*) to="$a" ;;
        *) echo "install 不认参数：$a" >&2; return 2 ;;
    esac; done
    [ "$confirm" = 1 ] || { echo "install 要 --confirm（下载并安装 $comp）。" >&2; return 2; }
    a="$(arch)"; [ -n "$a" ] || { echo "认不出架构 $(uname -m)，精简组件只有 arm64/armv7/amd64/i386/mips。" >&2; return 1; }
    ver="$(latest_version "$comp")" || { echo "$comp 还没出包或查不到 Extras Releases（上游跟随构建中/未做，看 Extras 仓状态表），没装。" >&2; return 1; }
    case "$to" in
        flash) base="$EXTRAS_DIR" ;;
        ram) base="/tmp/extras"; echo "RAM 模式装 /tmp/extras：每次开机重新下载校验，配置仍存闪存。" ;;
        external:*) base="${to#external:}"; [ -d "$base" ] || { echo "外存目录不存在：$base" >&2; return 1; } ;;
    esac
    mkdir -p "$base" 2>/dev/null || { echo "建不了目录 $base" >&2; return 1; }
    avail_kb="$(df -kP "$base" 2>/dev/null | awk 'NR==2{print $4}')"
    case "$avail_kb" in ''|*[!0-9]*) avail_kb=999999 ;; esac
    if [ "$to" = "flash" ] && [ "$avail_kb" -lt 10240 ]; then
        echo "闪存只剩 ${avail_kb}KB，不够装（预留 10MB），没硬塞。可选 --mode ram 或 --to external:<已挂载目录>。" >&2
        return 1; fi
    asset="$comp-slim-$a-$ver.gz"
    urlbase="https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/$comp-slim-$ver"
    tmpd="$(mktemp -d 2>/dev/null || echo /tmp/extras.$$ )"; mkdir -p "$tmpd"
    if ! fetch_mirrored "$urlbase/$asset.sha256" "$tmpd/$asset.sha256"; then
        asset="$comp-slim-$a-$ver.tar.gz"
        if ! fetch_mirrored "$urlbase/$asset.sha256" "$tmpd/$asset.sha256"; then
            rm -rf "$tmpd"; echo "$comp $ver 资产还没发布或拉不到（镜像+直连都试过），没装。" >&2; return 1
        fi
    fi
    if ! fetch_mirrored "$urlbase/$asset" "$tmpd/$asset"; then
        rm -rf "$tmpd"; echo "拉取失败（镜像+直连都试过），没装。" >&2; return 1; fi
    want="$(awk '{print $1}' "$tmpd/$asset.sha256" | head -n 1)"
    got="$(sha256_of "$tmpd/$asset")"
    if [ -z "$want" ] || [ "$want" != "$got" ]; then
        rm -rf "$tmpd"; echo "sha256 校验不过，没安装。" >&2; return 1; fi
    dest="$base/$comp"; mkdir -p "$dest"
    case "$asset" in
        *.tar.gz) tar -xzf "$tmpd/$asset" -C "$dest" 2>/dev/null || { rm -rf "$tmpd"; echo "解压失败，没安装。" >&2; return 1; } ;;
        *) gzip -dc "$tmpd/$asset" > "$dest/$comp" 2>/dev/null && chmod +x "$dest/$comp" \
             || { rm -rf "$tmpd"; echo "解压失败，没安装。" >&2; return 1; } ;;
    esac
    rm -rf "$tmpd"
    # 切换模式清理旧位置
    case "$to" in
        flash) rm -rf "/tmp/extras/$comp" ;;
        ram) rm -rf "$EXTRAS_DIR/$comp" ;;
    esac
    cfg_set "installed_$comp" "$ver"
    cfg_set "mode_$comp" "$to"
    cfg_set "dir_$comp" "$dest"
    kb="$(du -sk "$dest" 2>/dev/null | awk '{print $1}')"
    echo "$comp 精简版已装：$ver $a ${kb}KB 模式=$to -> $dest（sha256 已校验，本卡不自动启动）。"
}
do_uninstall() { comp="${1:-}"; shift 2>/dev/null || true
    known "$comp" || { echo "不认的组件：$comp" >&2; return 2; }
    confirm=0; purge=0; purge_confirm=0
    for a in "$@"; do case "$a" in
        --confirm) confirm=1 ;; --purge-config) purge=1 ;;
        --confirm-purge-config) purge_confirm=1 ;;
        *) echo "uninstall 不认参数：$a" >&2; return 2 ;;
    esac; done
    [ "$confirm" = 1 ] || { echo "uninstall 要 --confirm（删除 $comp）。" >&2; return 2; }
    if [ "$purge" = 1 ] && [ "$purge_confirm" != 1 ]; then
        echo "连配置一起删要再单独确认：加 --confirm-purge-config。" >&2; return 2; fi
    removed=0
    for d in "$EXTRAS_DIR/$comp" "/tmp/extras/$comp"; do
        [ -d "$d" ] && { rm -rf "$d"; removed=1; echo "已删 $d"; }
    done
    cfg_set "installed_$comp" ""; cfg_set "mode_$comp" ""; cfg_set "dir_$comp" ""
    if [ "$purge" = 1 ]; then
        rm -rf "$CONFIG_DIR/extras/$comp" "$STATE_DIR/extras/$comp"
        echo "配置已删（$CONFIG_DIR/extras/$comp）。"
    else
        echo "配置保留（重装还在）。"
    fi
    [ "$removed" = 1 ] || echo "$comp 本来就没装。"
}
case "${1:-status}" in
    status) echo "tool=$TOOL"; echo "enabled=$(cfg_get enabled 0)"
        echo "extras_dir=$EXTRAS_DIR"; echo "arch=$(arch)"
        for c in $COMPONENTS; do
            v="$(cfg_get "installed_$c" '')"
            if [ -n "$v" ]; then
                echo "installed_$c=$v"
                echo "mode_$c=$(cfg_get "mode_$c" flash)"
                d="$(cfg_get "dir_$c" '')"
                [ -n "$d" ] && [ -d "$d" ] && echo "size_kb_$c=$(du -sk "$d" 2>/dev/null | awk '{print $1}')"
            fi
        done ;;
    enable) cfg_set enabled 1; echo "extras 已启用（可按需拉取组件，组件不会自动启动）。" ;;
    disable) cfg_set enabled 0; echo "extras 已关闭。" ;;
    list) for c in $COMPONENTS; do
            v="$(cfg_get "installed_$c" '')"
            if [ -n "$v" ]; then
                d="$(cfg_get "dir_$c" '')"; kb=0
                [ -n "$d" ] && [ -d "$d" ] && kb="$(du -sk "$d" 2>/dev/null | awk '{print $1}')"
                echo "$c 已装 $v 模式=$(cfg_get "mode_$c" flash) ${kb}KB"
            else echo "$c 未装"; fi
        done
        echo "状态/体积/砍留见 RuiNyanRouter-Extras 仓状态表；没出包的 install 会明说。" ;;
    install) shift; do_install "$@" ;;
    uninstall) shift; do_uninstall "$@" ;;
    boot|tick)
        # 开机恢复 ram 模式：文件不在了就重新下载校验；失败明说，不假装运行
        is_enabled || { echo "extras 默认关，跳过开机恢复。"; exit 0; }
        rc=0
        for c in $COMPONENTS; do
            [ "$(cfg_get "mode_$c" '')" = "ram" ] || continue
            d="$(cfg_get "dir_$c" "/tmp/extras/$c")"
            if [ -d "$d" ] && [ -n "$(ls "$d" 2>/dev/null)" ]; then
                echo "$c RAM 模式文件还在（$d）。"
            else
                echo "$c RAM 模式开机重新下载校验…"
                EXTRAS_VERSION="$(cfg_get "installed_$c" '')" do_install "$c" --confirm --mode ram \
                    || { echo "$c 开机下载失败：组件未就绪，不假装运行，网络恢复后 extras.sh boot 重试。" >&2; rc=1; }
            fi
        done
        exit $rc ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
