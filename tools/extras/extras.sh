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
COMPONENTS="clash-mihomo sing-box adguardhome xray hysteria mosdns smartdns frp cloudflared easytier zerotier aria2 qbittorrent-nox transmission openlist filebrowser syncthing webdav shadowsocks-rust iperf3 tcpdump ttyd socat gost udpxy minidlna wireguard-tools mihoyo-helper wos-redeem subscribe-watch stock-watch router-diag net-diag smartmontools hdparm opkg udp-relay"

# 组件编程语言（单一来源，UI 徽标读 status 的 lang_<组件>；与 Extras 仓
# components.json 的 language 字段保持一致。语言不是构建工具链：如
# syncthing 是 Go、filebrowser 后端 Go、minidlna 是 C、qbittorrent 是 C++）
comp_lang(){ case "$1" in
    clash-mihomo|sing-box|adguardhome|xray|hysteria|mosdns|frp|cloudflared|openlist|filebrowser|syncthing|gost|mihoyo-helper|wos-redeem|subscribe-watch|tailscale) echo Go ;;
    easytier|webdav|shadowsocks-rust) echo Rust ;;
    zerotier|aria2|qbittorrent-nox|transmission|smartmontools) echo C++ ;;
    smartdns|iperf3|tcpdump|ttyd|socat|udpxy|minidlna|wireguard-tools|stock-watch|router-diag|net-diag|hdparm|opkg|udp-relay) echo C ;;
    *) echo "" ;;
esac; }
# 组件二进制文件名（UI 名字下方小字显示；与 pkg_bin 的主二进制口径一致）
comp_bin_name(){ case "$1" in
    transmission) echo transmission-daemon ;;
    frp) echo frpc ;;
    shadowsocks-rust) echo sslocal ;;
    smartmontools) echo smartctl ;;
    wireguard-tools) echo wg ;;
    *) echo "$1" ;;
esac; }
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
  list                   组件清单（已装/未装/最新版/有无更新，读缓存）
  check-updates          查 Extras Releases 全部版本并缓存（列表显示更新/可选版本）
  versions <组件>        列可选版本（最新/已装/锁定/大小，读缓存）
  install <组件> --confirm [--mode flash|extra[:<分区>]|ram] [--version <版本>] [--to external:<目录>]
                         不带 --version 装最新版；手动选非最新版记锁定，
                         更新检查不再催更，换回最新版解除锁定
                         按需拉取（镜像优先+sha256）；flash 装 /data 重启还在，
                         extra 装已挂载的扩展分区（首页闪存区挂载，没挂明说），
                         ram 装 /tmp 每次开机重新下载校验（配置仍存闪存小文件）；
                         三档都保留，切换模式自动清理旧位置
  boot                   开机恢复：ram 模式组件重新下载校验，失败明说不假装运行
  uninstall <组件> --confirm [--purge-config --confirm-purge-config]
                         删除组件（闪存/RAM 都一样）；默认保留配置，
                         连配置一起删要再单独确认
  use-start|use-stop|use-status|use-run <组件>  通用启停/状态/一次性运行（专属卡组件不裸跑；通用组件带默认参数/配置目录启动，须自备配置的没配置明说）
组件：$COMPONENTS
成品在 RuiNyanRouter-Extras Releases；没发布的组件会明说还没出包。
装到 $EXTRAS_DIR/<组件>/，本卡不自动启动组件。
EOF
}
sha256_of(){ if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}';
  elif command -v openssl >/dev/null 2>&1; then openssl dgst -sha256 "$1" | awk '{print $NF}';
  else echo ""; fi; }
# 闪存够不够按这个包实际大小判断：包大小 + 1MB 余量，不一刀切预留。
# 下载先落 /tmp（RAM），校验后才写闪存，所以能拿到真实大小再判。
asset_kb() { # <文件> -> 占用 KB（tar 按解包后内容算）
    case "$1" in
        *.tar) b="$(tar -tvf "$1" 2>/dev/null | awk '{s+=$3} END{print s+0}')" ;;
        *) b="$(wc -c < "$1" 2>/dev/null)" ;;
    esac
    case "$b" in ''|*[!0-9]*) b=0 ;; esac
    [ "$b" -gt 0 ] || b="$(wc -c < "$1" 2>/dev/null || echo 0)"
    echo $(( (b + 1023) / 1024 ))
}
flash_fits() { # <目录> <包KB>；够返回0，不够打印原因返回1
    avail_kb="$(df -kP "$1" 2>/dev/null | awk 'NR==2{print $4}')"
    case "$avail_kb" in ''|*[!0-9]*) return 0 ;; esac
    need_kb=$(( $2 + 1024 ))
    if [ "$avail_kb" -lt "$need_kb" ]; then
        echo "闪存只剩 ${avail_kb}KB，这个包约 ${2}KB，加 1MB 余量要 ${need_kb}KB，不够装，没硬塞。可选 --mode ram 或 --to external:<已挂载目录>。" >&2
        return 1
    fi
    return 0
}
fetch_one() {
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 6 --max-time 180 --speed-limit 10240 --speed-time 20 -o "$2" "$1" 2>/dev/null
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 30 -O "$2" "$1" 2>/dev/null
    else echo "没 curl/wget，拉不了组件。" >&2; return 1; fi
}
fetch_mirrored() { # <github url> <输出>
    if [ -n "${EXTRAS_BASE_URL:-}" ]; then
        fetch_one "$EXTRAS_BASE_URL/$(basename "$1")" "$2"; return $?
    fi
    mirrors="${MIRRORS:-https://gh-proxy.com/ https://ghproxy.net/ https://mirror.ghproxy.com/ DIRECT}"
    for prefix in $mirrors; do
        if [ "$prefix" = "DIRECT" ]; then url="$1"; else url="${prefix}$1"; fi
        rm -f "$2"
        if fetch_one "$url" "$2" && [ -s "$2" ]; then return 0; fi
    done
    rm -f "$2"; return 1
}
# 语义化版本比较：$1 > $2 返回 0。去 v 前缀、按 . 分段逐段比，
# 纯数字段按数值比（v0.10.0 > v0.2.0），非数字段按字符串比，缺段当 0。
# 已装高于缓存最新版（如刚装 v0.2.0、缓存还是 v0.1.0）不算有更新，降级不提示。
ver_gt(){ awk -v a="$1" -v b="$2" 'BEGIN{
  sub(/^v/,"",a); sub(/^v/,"",b); na=split(a,A,"."); nb=split(b,B,".");
  n=(na>nb?na:nb);
  for(i=1;i<=n;i++){ x=(i<=na?A[i]:"0"); y=(i<=nb?B[i]:"0");
    if(x~/^[0-9]+$/ && y~/^[0-9]+$/){ if(x+0!=y+0) exit !(x+0>y+0) }
    else if(x!=y) exit !(x>y) }
  exit 1 }'; }
# 从 Releases JSON 里取某组件最高版本 tag（不按 API 顺序取第一个，防旧版排前面）
max_version_in(){ # <组件> <json文件>
  best=""
  for v in $(grep -o "\"tag_name\": *\"$1-slim-[^\"]*\"" "$2" | sed "s/.*$1-slim-//; s/\"$//"); do
    if [ -z "$best" ] || ver_gt "$v" "$best"; then best="$v"; fi
  done
  [ -n "$best" ] && echo "$best"
}
latest_version() { # <组件> -> 版本（查 Extras Releases 最新匹配 tag）
    if [ -n "${EXTRAS_VERSION:-}" ]; then echo "$EXTRAS_VERSION"; return 0; fi
    api="https://api.github.com/repos/KudouShinnyan/RuiNyanRouter-Extras/releases?per_page=100"
    tmp="$(mktemp 2>/dev/null || echo /tmp/extras-api.$$)"; 
    if fetch_one "$api" "$tmp"; then
        v="$(max_version_in "$1" "$tmp")"
        rm -f "$tmp"; [ -n "$v" ] && { echo "$v"; return 0; }
    fi
    rm -f "$tmp"; return 1
}

RELEASE_CACHE="$STATE_DIR/extras-releases.tsv"
# 一次查 Releases 全部 tag 并缓存，列表只读缓存不联网；没出包明说。
do_check_updates(){
  api="https://api.github.com/repos/KudouShinnyan/RuiNyanRouter-Extras/releases?per_page=100"
  tmp="$(mktemp 2>/dev/null || echo /tmp/extras-api.$$)"; out="$(mktemp 2>/dev/null || echo /tmp/extras-rel.$$)"; : > "$out"; : > "$tmp"
  if [ -n "${EXTRAS_RELEASES_FILE:-}" ]; then cp "$EXTRAS_RELEASES_FILE" "$tmp" 2>/dev/null || { echo "查更新失败：读不到样本" >&2; return 1; }
  else
    # Releases 超过 100 条时老组件的最新版会掉出第一页、误报未出包，
    # 分页拉到空页为止（最多 5 页）；直连不通走镜像兜底
    page=1; got=0
    while [ "$page" -le 5 ]; do
      pg="$(mktemp 2>/dev/null || echo /tmp/extras-page.$$)"; 
      if fetch_one "$api&page=$page" "$pg" || fetch_mirrored "$api&page=$page" "$pg"; then
        if grep -q '"tag_name"' "$pg"; then cat "$pg" >> "$tmp"; got=1; rm -f "$pg"; page=$((page+1)); continue; fi
      fi
      rm -f "$pg"; break
    done
    [ "$got" = 1 ] || { rm -f "$tmp" "$out"; echo "查更新失败：连不上 GitHub，列表保留旧缓存。" >&2; return 1; }
  fi
  # 缓存全部版本：每条 Release 一行 组件/版本/本机架构资产字节/发布时间/有无本机包。
  # Releases JSON 里 tag_name 在前、published_at 在 assets 前，awk 跟踪当前
  # tag，只认 <组件>-slim-<本机架构>[.tar] 记大小；没本机包的版本也记行
  # （has_arch=0），选版本时明说不可选。行按版本降序写，旧版代码读首行
  # 仍是最新版，缓存格式向后兼容。
  a="$(arch)"; rows="$(mktemp 2>/dev/null || echo /tmp/extras-rows.$$)"; : > "$rows"
  # 紧凑 JSON（一行多字段）先把关键键拆到行首，pretty/compact 都能解析
  sed 's/"tag_name":/\n"tag_name":/g; s/"published_at":/\n"published_at":/g; s/"name":/\n"name":/g; s/"size":/\n"size":/g' "$tmp" | awk -v arch="$a" '
    function flush() { if (comp!="") print comp"\t"ver"\t"size"\t"pub"\t"has }
    /"tag_name":/ { line=$0; sub(/.*"tag_name": *"/,"",line); sub(/".*/,"",line);
      flush(); comp=""; ver=""; size=""; pub=""; has=0; asset="";
      if (line ~ /-slim-/) { comp=line; sub(/-slim-.*/,"",comp);
        ver=line; sub(/^.*-slim-/,"",ver) } next }
    /"published_at":/ { if (comp!="") { line=$0; sub(/.*"published_at": *"/,"",line);
        sub(/".*/,"",line); pub=substr(line,1,10) } next }
    /"name":/ { line=$0; sub(/.*"name": *"/,"",line); sub(/".*/,"",line);
      asset=(comp!="" && arch!="" && (line==comp"-slim-"arch || line==comp"-slim-"arch".tar")) ? 1 : 0; next }
    /"size":/ { if (asset && size=="") { line=$0; sub(/.*"size": */,"",line);
        sub(/[^0-9].*/,"",line); if (line ~ /^[0-9]+$/) { size=line; has=1 } } asset=0; next }
    END { flush() }
  ' > "$rows"
  for c in $COMPONENTS; do
    # 该组件全部版本去重后按 ver_gt 降序（版本数少，插入排序够用）
    vers=""
    for v in $(awk -F'\t' -v c="$c" '$1==c && $2!=""{print $2}' "$rows" | sort -u); do
      placed=""; srt=""
      for e in $vers; do
        if [ -z "$placed" ] && ver_gt "$v" "$e"; then srt="$srt $v"; placed=1; fi
        srt="$srt $e"
      done
      [ -n "$placed" ] || srt="$srt $v"
      vers="${srt# }"
    done
    if [ -z "$vers" ]; then printf '%s\t\t\t\t0\n' "$c" >> "$out"; continue; fi
    for v in $vers; do
      awk -F'\t' -v c="$c" -v v="$v" '$1==c && $2==v{print; exit}' "$rows" >> "$out"
    done
  done
  rm -f "$rows"
  mkdir -p "$STATE_DIR"; mv "$out" "$RELEASE_CACHE"; rm -f "$tmp"
  # 锁定自洽修复：锁定版已是最新版/没装还留锁定，清掉不长矛盾状态
  for c in $COMPONENTS; do
    pin="$(cfg_get "pinned_$c" '')"; [ -n "$pin" ] || continue
    cur="$(cfg_get "installed_$c" '')"; lat="$(latest_cached "$c")"
    if [ -z "$cur" ] || { [ -n "$lat" ] && [ "$pin" = "$lat" ]; }; then cfg_set "pinned_$c" ""; fi
  done
  echo "已查 Extras Releases（缓存 $RELEASE_CACHE）："
  print_updates
}
# 缓存行：组件/版本/大小字节/发布时间/有无本机包；旧缓存只有前三列、
# 每组件一行最新版，同样能读（版本列表就一个）。最新版取最高版本，
# 不靠行序。
cache_versions(){ # <组件> -> 版本列表（降序，空格分隔）
  [ -f "$RELEASE_CACHE" ] || return 0
  vers=""
  for v in $(awk -F'\t' -v c="$1" '$1==c && $2!=""{print $2}' "$RELEASE_CACHE" | sort -u); do
    placed=""; srt=""
    for e in $vers; do
      if [ -z "$placed" ] && ver_gt "$v" "$e"; then srt="$srt $v"; placed=1; fi
      srt="$srt $e"
    done
    [ -n "$placed" ] || srt="$srt $v"
    vers="${srt# }"
  done
  [ -n "$vers" ] && echo "$vers"
}
latest_cached(){ v="$(cache_versions "$1")"; echo "${v%% *}"; }
cache_row(){ # <组件> <版本> -> 整行
  [ -f "$RELEASE_CACHE" ] && awk -F'\t' -v c="$1" -v v="$2" '$1==c && $2==v{print; exit}' "$RELEASE_CACHE"
}
# 缓存第 3 列=本机架构资产字节数（旧缓存没这列则空，检查更新后就有）
dl_size_kb_cached(){ lat="$(latest_cached "$1")"; [ -n "$lat" ] || return 0
  cache_row "$1" "$lat" | awk -F'\t' '$3 ~ /^[0-9]+$/{print int(($3+1023)/1024)}'; }
# 有效锁定：锁定版非空、不是最新版、且已装正是锁定版；不一致单独标
# pin_mismatch，显示出来靠换版本/更新到最新修复，不装作正常。
pin_state(){ # <组件> <已装> <最新> -> 空|锁定版|mismatch:锁定版
  pin="$(cfg_get "pinned_$1" '')"
  [ -n "$pin" ] || return 0
  [ -n "$3" ] && [ "$pin" = "$3" ] && return 0
  if [ -n "$2" ] && [ "$pin" = "$2" ]; then echo "$pin"; else echo "mismatch:$pin"; fi
}
print_updates(){
  for c in $COMPONENTS; do
    vers="$(cache_versions "$c")"; lat="${vers%% *}"; cur="$(cfg_get "installed_$c" '')"
    pin="$(pin_state "$c" "$cur" "$lat")"
    # 全部版本给 UI 下拉：版本|大小KB|发布时间|有无本机包，; 分隔，降序
    vlist=""; dlkb=""
    for v in $vers; do
      row="$(cache_row "$c" "$v")"
      sz="$(printf '%s' "$row" | awk -F'\t' '$3 ~ /^[0-9]+$/{print int(($3+1023)/1024)}')"
      pub="$(printf '%s' "$row" | awk -F'\t' '{print $4}')"
      has="$(printf '%s' "$row" | awk -F'\t' '{print ($5==""?1:$5)}')"
      vlist="${vlist:+$vlist;}$v|$sz|$pub|$has"
      [ "$v" = "$lat" ] && dlkb="$sz"
    done
    echo "lang_$c=$(comp_lang "$c")"; echo "bin_$c=$(comp_bin_name "$c")"
    echo "versions_$c=$vlist"
    case "$pin" in
      mismatch:*) echo "pinned_$c=${pin#mismatch:}"; echo "pin_mismatch_$c=1" ;;
      "") echo "pinned_$c="; echo "pin_mismatch_$c=0" ;;
      *) echo "pinned_$c=$pin"; echo "pin_mismatch_$c=0" ;;
    esac
    if [ -z "$lat" ]; then echo "latest_$c="; echo "published_$c=0"; echo "update_$c=0"; echo "$c 未出包"
    else echo "latest_$c=$lat"; echo "published_$c=1"
      [ -n "$dlkb" ] && echo "dl_size_kb_$c=$dlkb"
      if [ -n "$pin" ] && [ "${pin#mismatch:}" = "$pin" ]; then
        echo "update_$c=0"; echo "$c 已锁定 $pin，最新 $lat（不催更，换回最新版解除锁定）"
      elif [ -n "$cur" ] && ver_gt "$lat" "$cur"; then echo "update_$c=1"; echo "$c 有更新 $cur -> $lat"
      else echo "update_$c=0"; echo "$c 最新 $lat${cur:+（已装 $cur）}"; fi
      case "$pin" in mismatch:*) echo "$c 锁定 ${pin#mismatch:} 与已装 ${cur:-未装} 不一致，换版本或更新到最新修复" ;; esac
    fi
  done
}
do_versions(){ comp="${1:-}"
  known "$comp" || { echo "不认的组件：$comp（list 看清单）" >&2; return 2; }
  lat="$(latest_cached "$comp")"; cur="$(cfg_get "installed_$comp" '')"
  pin="$(pin_state "$comp" "$cur" "$lat")"
  [ -n "$lat" ] || { echo "$comp 还没出包或没查过更新：先 extras.sh check-updates。"; return 0; }
  for v in $(cache_versions "$comp"); do
    row="$(cache_row "$comp" "$v")"
    sz="$(printf '%s' "$row" | awk -F'\t' '$3 ~ /^[0-9]+$/{print int(($3+1023)/1024)"KB"}')"
    pub="$(printf '%s' "$row" | awk -F'\t' '{print $4}')"
    has="$(printf '%s' "$row" | awk -F'\t' '{print ($5==""?1:$5)}')"
    marks=""
    [ "$v" = "$lat" ] && marks="$marks 最新"
    [ "$v" = "$cur" ] && marks="$marks 已装"
    [ "$v" = "$pin" ] && marks="$marks 已锁定"
    [ "$has" = "0" ] && marks="$marks 无本机包不可选"
    echo "$comp $v${sz:+ $sz}${pub:+ $pub}$marks"
  done
}
do_install() { comp="${1:-}"; shift 2>/dev/null || true
    known "$comp" || { echo "不认的组件：$comp（list 看清单）" >&2; return 2; }
    confirm=0; to="flash"; want_ver=""; keep_pin=0
    while [ $# -gt 0 ]; do case "$1" in
        --confirm) confirm=1 ;;
        --keep-pin) keep_pin=1 ;;
        --version) shift; want_ver="${1:-}" ;;
        --version=*) want_ver="${1#--version=}" ;;
        --mode|--to) shift; case "${1:-}" in
            flash) to="flash" ;; ram|memory) to="ram" ;;
            extra|extra:*|external:*) to="$1" ;;
            *) echo "install 不认模式：${1:-}" >&2; return 2 ;; esac ;;
        flash) to="flash" ;; ram|memory) to="ram" ;; extra|extra:*) to="$1" ;; external:*) to="$1" ;;
        *) echo "install 不认参数：$1" >&2; return 2 ;;
    esac; shift; done
    [ "$confirm" = 1 ] || { echo "install 要 --confirm（下载并安装 $comp）。" >&2; return 2; }
    a="$(arch)"; [ -n "$a" ] || { echo "认不出架构 $(uname -m)，精简组件只有 arm64/armv7/amd64/i386/mips。" >&2; return 1; }
    # 版本选择：--version 指定优先，其次 EXTRAS_VERSION（boot 恢复已装版），
    # 都没有装最新版。指定版先对缓存校验：缓存里没有明说不存在，
    # 没本机架构包明说不可选，都不装；没缓存才联网查 Releases 校验。
    lat="$(latest_cached "$comp")"
    if [ -n "$want_ver" ]; then
        case "$want_ver" in *[!A-Za-z0-9._+-]*|'') echo "版本号格式不对：$want_ver" >&2; return 2 ;; esac
        ver="$want_ver"
        if [ -n "$lat" ]; then
            row="$(cache_row "$comp" "$ver")"
            [ -n "$row" ] || { echo "$comp 没有 $ver 这个版本（缓存里可选：$(cache_versions "$comp")），没装。先 check-updates 刷新。" >&2; return 1; }
            has="$(printf '%s' "$row" | awk -F'\t' '{print ($5==""?1:$5)}')"
            [ "$has" = "0" ] && { echo "$comp $ver 没有本机架构（$a）的包，不可选，没装。" >&2; return 1; }
        elif [ -z "${EXTRAS_BASE_URL:-}" ]; then
            lat="$(latest_version "$comp")" || { echo "$comp 还没出包或查不到 Extras Releases，没装。" >&2; return 1; }
        fi
    elif [ -n "${EXTRAS_VERSION:-}" ]; then
        ver="$EXTRAS_VERSION"
    else
        ver="$lat"
        [ -n "$ver" ] || ver="$(latest_version "$comp")" \
            || { echo "$comp 还没出包或查不到 Extras Releases（上游跟随构建中/未做，看 Extras 仓状态表），没装。" >&2; return 1; }
        lat="$ver"
    fi
    case "$to" in
        flash) base="$EXTRAS_DIR" ;;
        ram) base="/tmp/extras"; echo "RAM 模式装 /tmp/extras：每次开机重新下载校验，配置仍存闪存。" ;;
        extra|extra:*)
            # 扩展分区：找 extra-storage 已挂的分区（指定名或第一个），没挂明说去首页挂
            es="$(dirname "$0")/../extra-storage/extra-storage.sh"
            want="${to#extra}"; want="${want#:}"
            base=""
            if [ -f "$es" ]; then
                base="$(sh "$es" probe quick 2>/dev/null | awk -F'\t' -v w="$want" '$4=="mounted" && (w=="" || $1==w) {print $5"/extras"; exit}')"
            fi
            [ -n "$base" ] || { echo "扩展分区还没挂${want:+（$want）}：去首页闪存区点「扩展空间」挂载后再装，或改装 /data / RAM。" >&2; return 1; }
            echo "扩展分区模式装 $base：重启靠开机自动挂登记（首页可开），配置仍存 /data。" ;;
        external:*) base="${to#external:}"; [ -d "$base" ] || { echo "外存目录不存在：$base" >&2; return 1; } ;;
    esac
    mkdir -p "$base" 2>/dev/null || { echo "建不了目录 $base" >&2; return 1; }
    asset="$comp-slim-$a"
    urlbase="https://github.com/KudouShinnyan/RuiNyanRouter-Extras/releases/download/$comp-slim-$ver"
    tmpd="$(mktemp -d 2>/dev/null || echo /tmp/extras.$$ )"; mkdir -p "$tmpd"
    if ! fetch_mirrored "$urlbase/$asset.sha256" "$tmpd/$asset.sha256"; then
        asset="$comp-slim-$a.tar"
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
    if [ "$to" != "ram" ] && ! flash_fits "$base" "$(asset_kb "$tmpd/$asset")"; then
        rm -rf "$tmpd"; return 1; fi
    # 换版本/重装时服务在跑：通用启停的先停再换、装完拉起，不让旧进程
    # 继续跑装作已切换；专属卡组件不动它的进程，明说去专属卡重启。
    was_running=0; dedicated=0; prev_ver="$(cfg_get "installed_$comp" '')"
    case "$comp" in clash-mihomo|sing-box|xray|hysteria|shadowsocks-rust|gost|mihoyo-helper|wos-redeem|subscribe-watch|stock-watch|opkg|udp-relay|net-diag) dedicated=1 ;; esac
    pidfile="$STATE_DIR/extras/$comp.pid"
    if [ "$dedicated" = 0 ] && [ -f "$pidfile" ] && kill -0 "$(cat "$pidfile" 2>/dev/null)" 2>/dev/null; then
        was_running=1; do_use use-stop "$comp" >/dev/null 2>&1 || true
        echo "$comp 正在运行，先停下换版本，装完自动拉起。"
    fi
    dest="$base/$comp"; mkdir -p "$dest"
    case "$asset" in
        *.tar) tar -xf "$tmpd/$asset" -C "$dest" 2>/dev/null || { rm -rf "$tmpd"; echo "解包失败，没安装。" >&2; return 1; } ;;
        *) cp "$tmpd/$asset" "$dest/$comp" && chmod +x "$dest/$comp" \
             || { rm -rf "$tmpd"; echo "安装失败。" >&2; return 1; } ;;
    esac
    rm -rf "$tmpd"
    # 切换模式清理旧位置（旧目录在已知根下才删，不乱删）
    old_dir="$(cfg_get "dir_$comp" '')"
    if [ -n "$old_dir" ] && [ "$old_dir" != "$dest" ]; then
        case "$old_dir" in "$EXTRAS_DIR"/*|/tmp/extras/*|*/extra/*/extras/*|*/ruinyan-router/extras/*) rm -rf "$old_dir" ;; esac
    fi
    cfg_set "installed_$comp" "$ver"
    cfg_set "mode_$comp" "$to"
    cfg_set "dir_$comp" "$dest"
    # 锁定口径：手动选非最新版记锁定（更新不催更）；装最新版解除锁定；
    # boot 恢复（--keep-pin）不动锁定状态。最新版未知时按锁定记，
    # 下次 check-updates 若发现锁定版就是最新版会自动清。
    if [ "$keep_pin" = 0 ]; then
        if [ -n "$lat" ] && [ "$ver" = "$lat" ]; then cfg_set "pinned_$comp" ""
        elif [ -n "$want_ver" ]; then cfg_set "pinned_$comp" "$ver"; fi
    fi
    kb="$(du -sk "$dest" 2>/dev/null | awk '{print $1}')"
    echo "$comp 精简版已装：$ver $a ${kb}KB 模式=$to -> $dest（sha256 已校验，本卡不自动启动）。"
    if [ "$keep_pin" = 0 ] && [ -n "$(cfg_get "pinned_$comp" '')" ]; then
        echo "$comp 已锁定 $ver${lat:+，最新 $lat}：更新检查不再催更，换回最新版解除锁定。"
    fi
    if [ "$was_running" = 1 ]; then
        if do_use use-start "$comp"; then echo "$comp 已用新版本 $ver 重启。"
        else echo "$comp 新版本 $ver 已装但重启失败，看上面日志；旧进程已停，不装作在跑。" >&2; return 1; fi
    elif [ "$dedicated" = 1 ] && [ -n "$prev_ver" ]; then
        echo "$comp 是专属卡组件：若服务正在运行，去对应页重启后新版本 $ver 才生效。"
    fi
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
    for d in "$EXTRAS_DIR/$comp" "/tmp/extras/$comp" "$(cfg_get "dir_$comp" '')"; do
        [ -n "$d" ] || continue
        [ -d "$d" ] && { rm -rf "$d"; removed=1; echo "已删 $d"; }
    done
    cfg_set "installed_$comp" ""; cfg_set "mode_$comp" ""; cfg_set "dir_$comp" ""; cfg_set "pinned_$comp" ""
    if [ "$purge" = 1 ]; then
        rm -rf "$CONFIG_DIR/extras/$comp" "$STATE_DIR/extras/$comp"
        echo "配置已删（$CONFIG_DIR/extras/$comp）。"
    else
        echo "配置保留（重装还在）。"
    fi
    [ "$removed" = 1 ] || echo "$comp 本来就没装。"
}
# 使用入口：已装组件通用启停（pidfile+日志），没装明说；需要配置的组件
# 启动失败把日志尾巴带出来，不假装跑起来了。
pkg_bin() { # <comp> -> 可执行路径
    d="$(cfg_get "dir_$1" '')"
    [ -n "$d" ] || return 1
    # tar 多文件包认准主二进制，别抓到辅助工具（transmission-remote/frps 等）
    case "$1" in
        transmission) pref="transmission-daemon" ;;
        frp) pref="frpc" ;;
        shadowsocks-rust) pref="sslocal" ;;
        smartmontools) pref="smartctl" ;;
        wireguard-tools) pref="wg" ;;
        *) pref="$1" ;;
    esac
    for cand in "$d/$pref" "$d/bin/$pref" "$d/$1" "$d/bin/$1"; do
        [ -x "$cand" ] && { printf '%s\n' "$cand"; return 0; }
    done
    # tar 包里找第一个可执行文件
    for cand in "$d"/*; do
        [ -f "$cand" ] && [ -x "$cand" ] && { printf '%s\n' "$cand"; return 0; }
    done
    return 1
}
do_use() { action="$1"; comp="${2:-}"
    known "$comp" || { echo "不认的组件：$comp" >&2; return 2; }
    case "$comp" in clash-mihomo|sing-box|xray|hysteria|shadowsocks-rust|gost|mihoyo-helper|wos-redeem|subscribe-watch|stock-watch|opkg|udp-relay|net-diag)
        [ "$action" = "use-status" ] || { echo "$comp 有专属卡（代理/工具/网络页），不在这里裸跑二进制，去专属卡操作。" >&2; return 1; } ;; esac
    [ -n "$(cfg_get "installed_$comp" '')" ] || { echo "$comp 还没装，先在软件包里装。" >&2; return 1; }
    mkdir -p "$STATE_DIR/extras" 2>/dev/null || true
    pidfile="$STATE_DIR/extras/$comp.pid"; logfile="$STATE_DIR/extras/$comp.log"
    pid=""; [ -f "$pidfile" ] && pid="$(cat "$pidfile" 2>/dev/null)"
    running=0; [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && running=1
    case "$action" in
        use-status)
            if [ "$running" = 1 ]; then echo "$comp 运行中 pid=$pid 日志 $logfile";
            else echo "$comp 没在跑（已装 $(cfg_get "installed_$comp" '') 模式=$(cfg_get "mode_$comp" flash)）"; fi
            [ -f "$logfile" ] && { echo "--- 日志尾巴 ---"; tail -n 10 "$logfile"; } ;;
        use-start)
            [ "$running" = 1 ] && { echo "$comp 已在跑 pid=$pid"; return 0; }
            bin="$(pkg_bin "$comp")" || { echo "$comp 找不到可执行文件（目录 $(cfg_get "dir_$comp" '?')），没启动。" >&2; return 1; }
            # 通用启停带默认参数+持久配置目录，不裸跑等它自己退出；
            # 须自备配置的（frp/cloudflared/mosdns 等）没配置明说放哪，不假装启动
            ucfg="$CONFIG_DIR/extras/$comp"; mkdir -p "$ucfg" 2>/dev/null || true
            need_cfg=""
            case "$comp" in
                adguardhome) set -- --no-check-update -w "$ucfg" -c "$ucfg/AdGuardHome.yaml" ;;
                aria2) mkdir -p "$ucfg/download"; set -- --enable-rpc --rpc-listen-all=false --rpc-listen-port=6800 --dir="$ucfg/download" --continue=true ;;
                transmission) set -- -f -g "$ucfg" --port 9091 --bind-address-ipv4 127.0.0.1 ;;
                openlist) set -- server --data "$ucfg" ;;
                filebrowser) mkdir -p "$ucfg/files"; set -- -d "$ucfg/filebrowser.db" -a 127.0.0.1 -p 8080 -r "$ucfg/files" ;;
                syncthing) set -- serve --home="$ucfg" --gui-address=127.0.0.1:8384 --no-browser --no-upgrade ;;
                qbittorrent-nox) set -- --webui-port=8080 --profile="$ucfg" ;;
                ttyd) set -- -i 127.0.0.1 -p 7681 -W sh ;;
                iperf3) set -- -s ;;
                udpxy) set -- -p 4022 -a 0.0.0.0 ;;
                zerotier) set -- "$ucfg" ;;
                mosdns) need_cfg="$ucfg/config.yaml"; set -- start -c "$need_cfg" ;;
                smartdns) need_cfg="$ucfg/smartdns.conf"; set -- -f "$need_cfg" -x ;;
                frp) need_cfg="$ucfg/frpc.toml"; set -- -c "$need_cfg" ;;
                cloudflared) need_cfg="$ucfg/config.yml"; set -- tunnel --config "$need_cfg" run ;;
                easytier) need_cfg="$ucfg/config.toml"; set -- -c "$need_cfg" ;;
                webdav) need_cfg="$ucfg/config.yaml"; set -- -c "$need_cfg" ;;
                minidlna) need_cfg="$ucfg/minidlna.conf"; set -- -f "$need_cfg" -d ;;
                socat) echo "socat 没有通用默认转发（要写源/目标地址），不在这里裸跑：SSH 里 socat <源> <目标>，或用自定义脚本卡。" >&2; return 1 ;;
                *) set -- ;;
            esac
            if [ -n "$need_cfg" ] && [ ! -f "$need_cfg" ]; then
                echo "$comp 还没配置：把配置文件放到 $need_cfg 再启动（配置目录已建好），没裸跑。" >&2; return 1
            fi
            ( trap '' HUP; exec "$bin" "$@" ) >>"$logfile" 2>&1 < /dev/null &
            echo $! > "$pidfile"
            sleep 1
            if kill -0 "$(cat "$pidfile")" 2>/dev/null; then
                echo "$comp 已启动 pid=$(cat "$pidfile") 日志 $logfile"
            else
                echo "$comp 启动后退出了（多半缺配置/参数，配置目录 $CONFIG_DIR/extras/$comp），看日志尾巴：" >&2; tail -n 10 "$logfile" >&2; return 1
            fi ;;
        use-run)
            bin="$(pkg_bin "$comp")" || { echo "$comp 找不到可执行文件，没运行。" >&2; return 1; }
            case "$comp" in
                router-diag) "$bin" diagnose 2>&1 | head -n 60 ;;
                smartmontools) "$bin" --scan 2>&1 | head -n 30; [ -x "$(dirname "$bin")/smartctl" ] && "$(dirname "$bin")/smartctl" --scan 2>&1 | head -n 30 ;;
                hdparm) "$bin" --help 2>&1 | head -n 20 ;;
                wireguard-tools) "$bin" --help 2>&1 | head -n 20 ;;
                tcpdump) "$bin" --version 2>&1 | head -n 5 ;;
                *) "$bin" --help 2>&1 | head -n 30 ;;
            esac ;;
        use-stop)
            if [ "$running" = 1 ]; then kill "$pid" 2>/dev/null; rm -f "$pidfile"; echo "$comp 已停";
            else echo "$comp 本来就没在跑"; fi ;;
    esac
}

# 可安装位置清单（UI 装到下拉）：排序/探测走全站共用
# tools/lib/storage-priority.sh（持久化>外接>挂载扩展>RAM），这里只映射 mode。
print_install_targets() {
    lib="$(dirname "$0")/../lib/storage-priority.sh"
    [ -f "$lib" ] || { printf 'target_0=flash|flash|/data|\ntarget_1=ram|ram|RAM|\n'; return; }
    . "$lib"
    sp_targets | awk -F'\t' '{
        if($1=="flash")mode="flash";
        else if($1~/^external/)mode="external:"$3"/ruinyan-router/extras";
        else if($1=="extra")mode="extra:"$2;
        else mode="ram";
        printf "target_%d=%s|%s|%s|%s\n", NR-1, mode, $1, $2, $4 }'
}

case "${1:-status}" in
    status) echo "tool=$TOOL"; echo "enabled=$(cfg_get enabled 0)"; echo "lang_tailscale=$(comp_lang tailscale)"; echo "bin_tailscale=tailscale"
        echo "extras_dir=$EXTRAS_DIR"; echo "arch=$(arch)"; print_install_targets
        for c in $COMPONENTS; do
            v="$(cfg_get "installed_$c" '')"
            if [ -n "$v" ]; then
                echo "installed_$c=$v"
                echo "mode_$c=$(cfg_get "mode_$c" flash)"
                d="$(cfg_get "dir_$c" '')"
                [ -n "$d" ] && [ -d "$d" ] && echo "size_kb_$c=$(du -sk "$d" 2>/dev/null | awk '{print $1}')"
            fi
        done; print_updates ;;
    enable) cfg_set enabled 1; echo "extras 已启用（可按需拉取组件，组件不会自动启动）。" ;;
    disable) cfg_set enabled 0; echo "extras 已关闭。" ;;
    list) for c in $COMPONENTS; do
            v="$(cfg_get "installed_$c" '')"
            if [ -n "$v" ]; then
                d="$(cfg_get "dir_$c" '')"; kb=0
                [ -n "$d" ] && [ -d "$d" ] && kb="$(du -sk "$d" 2>/dev/null | awk '{print $1}')"
                echo "$c 已装 $v 模式=$(cfg_get "mode_$c" flash) ${kb}KB"
            else lat="$(latest_cached "$c")"; if [ -f "$RELEASE_CACHE" ] && [ -z "$lat" ]; then echo "$c 未出包"; elif [ -n "$lat" ]; then dlkb="$(dl_size_kb_cached "$c")"; echo "$c 未装 最新 $lat${dlkb:+ ${dlkb}KB}"; else echo "$c 未装"; fi; fi
        done
        print_updates
        echo "最新版读 check-updates 缓存；没出包不给安装。" ;;
    check-updates) do_check_updates ;;
    versions) shift; do_versions "${1:-}" ;;
    install) shift; do_install "$@" ;;
    use-start|use-stop|use-status|use-run) do_use "$1" "${2:-}" ;;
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
                EXTRAS_VERSION="$(cfg_get "installed_$c" '')" do_install "$c" --confirm --mode ram --keep-pin \
                    || { echo "$c 开机下载失败：组件未就绪，不假装运行，网络恢复后 extras.sh boot 重试。" >&2; rc=1; }
            fi
        done
        exit $rc ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
