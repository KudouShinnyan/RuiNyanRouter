#!/bin/sh
# Tailscale 卡片：轻量包装层。
# 下载/校验/回滚/锁定/改名/持久化逻辑只有 tailscale-start.sh 一份，
# 本卡片只做四件事：状态展示、动作转发、脚本不在时首次引导下载、
# 异机疑似提示/手动标注/复制命令。同机 Docker 走 docker CLI 薄包装。
set -u

SCRIPT="${TAILSCALE_START_SCRIPT:-/data/tailscale-start.sh}"
SCRIPT_URL="${TAILSCALE_START_URL:-https://raw.githubusercontent.com/KudouShinnyan/router-tailscale/main/tailscale-start.sh}"
DOCKER_BIN="${DOCKER_BIN:-docker}"
IMAGE="${ROUTER_TAILSCALE_IMAGE:-ghcr.io/kudoushinnyan/router-tailscale:latest}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
ANNOT_FILE="$STATE_DIR/tailscale-peers.tsv"
PEERS_FILE="${TAILSCALE_PEERS_FILE:-}"
TAILSCALE_BIN="${TAILSCALE_BIN:-}"
# 精简版不在 PATH 里：二进制在 /data/tailscale-bin/tailscale（MODE=data）
# 或 /tmp/tailscale-bin/tailscale（MODE=tmp），守护 socket 在
# /tmp/tailscaled.sock。自动探测要自己找，不能只指望 PATH 里的 tailscale。
TAILSCALE_SEARCH_DIRS="${TAILSCALE_SEARCH_DIRS:-/data/tailscale-bin:/tmp/tailscale-bin}"
TAILSCALE_SOCKET="${TAILSCALE_SOCKET:-}"
TAILSCALE_SOCKET_CANDIDATES="${TAILSCALE_SOCKET_CANDIDATES:-/tmp/tailscaled.sock:/var/run/tailscale/tailscaled.sock}"
STATUS_JSON_FILE="${TAILSCALE_STATUS_JSON_FILE:-}"
SOCKS_PROBE="${TAILSCALE_SOCKS_PROBE:-0}"
NC_BIN="${NC_BIN:-nc}"
COMPOSE_FILE="${RUINYAN_ROUTER_COMPOSE:-}"

json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
json_str() { if [ -n "${1:-}" ]; then printf '"%s"' "$(json_escape "$1")"; else printf 'null'; fi; }
json_bool() { [ "$1" = "1" ] && printf 'true' || printf 'false'; }

# --- 检测：认自有标签，不认名字 ---
docker_owned() {
    command -v "$DOCKER_BIN" >/dev/null 2>&1 || return 1
    "$DOCKER_BIN" ps -a --filter "label=ruinyan.managed=true" \
        --format '{{.Names}} {{.Image}} {{.Status}}' 2>/dev/null | head -n 1
}
docker_foreign() {
    command -v "$DOCKER_BIN" >/dev/null 2>&1 || return 1
    # 同镜像但无自有标签：只报告，不接管
    "$DOCKER_BIN" ps -a --filter "ancestor=$IMAGE" \
        --format '{{.Names}} {{.Image}} {{.Status}}' 2>/dev/null | head -n 1
}
native_present() { [ -f "$SCRIPT" ]; }

annotation_of() {
    [ -f "$ANNOT_FILE" ] || return 0
    awk -F '\t' -v n="$1" '$1==n{print $2}' "$ANNOT_FILE" | tail -n 1
}
set_annotation() {
    mkdir -p "$STATE_DIR" || return 1
    tmp="$ANNOT_FILE.tmp.$$"
    if [ -f "$ANNOT_FILE" ]; then
        awk -F '\t' -v n="$1" '$1!=n' "$ANNOT_FILE" > "$tmp" || true
    else
        : > "$tmp"
    fi
    printf '%s\t%s\n' "$1" "$2" >> "$tmp"
    mv "$tmp" "$ANNOT_FILE"
}

# 外部节点线索：优先自动探测——读 `tailscale status --json` 的 Peer 表
# （主机名/系统/版本字段/出口广播/子网路由/tailnet IP），
# TAILSCALE_STATUS_JSON_FILE 可喂离线样本；没有 tailscale 命令时退回
# PEERS_FILE 名单（每行一个节点名）。形态分不清，一律称疑似外部节点；
# 标注/不用管后按标注显示。SOCKS5 线索默认不探（不乱发流量），
# TAILSCALE_SOCKS_PROBE=1 时对 peer 的 tailnet IP:1055 做 1 秒 TCP 探测。
# 输出 TSV：节点名 \t 标注(suspected|docker|direct|official) \t 线索串
parse_status_peers() {
    # stdin: status --json；stdout: name \t clues（跳过离线节点与本机）
    sed 's/,/,\
/g' | awk '
        function val(line, field,   pat) { pat="\"" field "\": *\""; sub(".*" pat, "", line); sub(/".*$/, "", line); return line }
        function flush() {
            # OS/Version 字段可能缺失或是空串（如某些客户端不报 OS），
            # 空着显示像坏了，统一兜底 unknown，不猜具体系统。
            if (os == "") os="unknown"
            if (ver == "") ver="unknown"
            if (exitn == "") exitn="unknown"
            if (name != "" && online != "false" && name != self)
                printf "%s\tos=%s;version=%s;exit_node=%s;routes=%s;ip=%s\n", name, os, ver, exitn, routes, ip
            name=""; os="unknown"; ver="unknown"; exitn="unknown"; routes="no"; ip=""; online=""
        }
        BEGIN { name=""; os="unknown"; ver="unknown"; exitn="unknown"; routes="no"; ip=""; self=""; inpeer=0; inslf=0 }
        /"Self":/ { inslf=1 }
        /"Peer":/ { inslf=0; inpeer=1 }
        inslf && /"HostName":/ { self=val($0, "HostName") }
        inpeer && /"HostName":/ { flush(); name=val($0, "HostName") }
        inpeer && /"OS":/ { os=val($0, "OS") }
        inpeer && /"Version":/ { ver=val($0, "Version") }
        inpeer && /"ExitNodeOption": *true/ { exitn="yes" }
        inpeer && /"ExitNodeOption": *false/ { exitn="no" }
        inpeer && /"PrimaryRoutes":/ && /\// { routes="yes" }
        inpeer && /"Online": *false/ { online="false" }
        inpeer && /"Online": *true/ { online="true" }
        inpeer && ip=="" && match($0, /100\.[0-9]+\.[0-9]+\.[0-9]+/) { ip=substr($0, RSTART, RLENGTH) }
        END { flush() }
    '
}

# 找 tailscale CLI：显式 TAILSCALE_BIN > tailscale-start.sh status --json
# 报的 bin_dir > 精简版常见目录 > PATH。找到打印路径，找不到返回 1。
find_tailscale_bin() {
    if [ -n "$TAILSCALE_BIN" ]; then
        if [ -x "$TAILSCALE_BIN" ] || command -v "$TAILSCALE_BIN" >/dev/null 2>&1; then
            printf '%s\n' "$TAILSCALE_BIN"; return 0
        fi
        return 1
    fi
    if [ -f "$SCRIPT" ]; then
        bin_dir="$(sh "$SCRIPT" status --json 2>/dev/null \
            | sed -n 's/.*"bin_dir"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
        if [ -n "$bin_dir" ] && [ -x "$bin_dir/tailscale" ]; then
            printf '%s\n' "$bin_dir/tailscale"; return 0
        fi
    fi
    old_ifs="$IFS"; IFS=:
    for d in $TAILSCALE_SEARCH_DIRS; do
        IFS="$old_ifs"
        if [ -n "$d" ] && [ -x "$d/tailscale" ]; then
            printf '%s\n' "$d/tailscale"; return 0
        fi
        IFS=:
    done
    IFS="$old_ifs"
    if command -v tailscale >/dev/null 2>&1; then
        printf '%s\n' "tailscale"; return 0
    fi
    return 1
}

# 找守护 socket：显式 TAILSCALE_SOCKET > 常见候选（精简版 /tmp/tailscaled.sock
# 在前，官方 /var/run/tailscale/tailscaled.sock 在后）。没有就不带 --socket，
# 让 CLI 自己找默认位置。
find_tailscale_socket() {
    if [ -n "$TAILSCALE_SOCKET" ]; then
        printf '%s\n' "$TAILSCALE_SOCKET"; return 0
    fi
    old_ifs="$IFS"; IFS=:
    for s in $TAILSCALE_SOCKET_CANDIDATES; do
        IFS="$old_ifs"
        if [ -n "$s" ] && [ -S "$s" ]; then
            printf '%s\n' "$s"; return 0
        fi
        IFS=:
    done
    IFS="$old_ifs"
    return 1
}

detected_peers() {
    if [ -n "$STATUS_JSON_FILE" ] && [ -f "$STATUS_JSON_FILE" ]; then
        parse_status_peers < "$STATUS_JSON_FILE"
    elif [ -n "$PEERS_FILE" ] && [ -f "$PEERS_FILE" ]; then
        # 显式给名单时以名单为准（离线/上层已探测好的场景）
        while IFS= read -r peer; do
            [ -n "$peer" ] && printf '%s\tos=unknown;version=unknown;exit_node=unknown;routes=no;ip=\n' "$peer"
        done < "$PEERS_FILE"
    else
        ts_bin="$(find_tailscale_bin)" || return 0
        ts_sock="$(find_tailscale_socket || true)"
        if [ -n "$ts_sock" ]; then
            "$ts_bin" --socket="$ts_sock" status --json 2>/dev/null | parse_status_peers
        else
            "$ts_bin" status --json 2>/dev/null | parse_status_peers
        fi
    fi
}

external_peers() {
    detected_peers | while IFS="$(printf '\t')" read -r peer clues; do
        [ -n "$peer" ] || continue
        ann="$(annotation_of "$peer")"
        case "$ann" in
            ignore) continue ;;
            docker|direct|official) ;;
            *) ann="suspected" ;;
        esac
        socks="unknown"
        ip="$(printf '%s' "$clues" | sed -n 's/.*ip=\([0-9.]*\).*/\1/p')"
        if [ "$SOCKS_PROBE" = "1" ] && [ -n "$ip" ] && command -v "$NC_BIN" >/dev/null 2>&1; then
            if "$NC_BIN" -z -w 1 "$ip" 1055 >/dev/null 2>&1; then socks="open"; else socks="closed"; fi
        fi
        printf '%s\t%s\t%s;socks5=%s\n' "$peer" "$ann" "$clues" "$socks"
    done
}

cmd_status() {
    json=0; [ "${1:-}" = "--json" ] && json=1
    owned="$(docker_owned || true)"
    foreign=""
    [ -z "$owned" ] && foreign="$(docker_foreign || true)"
    native=0; native_present && native=1
    form="none"
    [ "$native" = "1" ] && form="native"
    [ -n "$owned" ] && form="docker"
    peers="$(external_peers)"
    if [ "$form" = "none" ] && [ -n "$peers" ]; then form="external"; fi
    if [ "$json" = "1" ]; then
        installed=0; case "$form" in native|docker) installed=1 ;; esac
        printf '{"form":%s,"installed":%s,"native_script":%s,"docker_owned":%s,"docker_foreign_report_only":%s,"native_install_blocked":%s,"external_peers":[' \
            "$(json_str "$form")" "$(json_bool "$installed")" "$(json_bool "$native")" \
            "$(json_str "$owned")" "$(json_str "$foreign")" \
            "$(json_bool "$([ -n "$owned" ] && echo 1 || echo 0)")"
        first=1
        printf '%s\n' "$peers" | while IFS="$(printf '\t')" read -r p a c; do
            [ -n "$p" ] || continue
            [ "$first" = "1" ] || printf ','
            first=0
            printf '{"node":%s,"annotation":%s,"clues":%s}' "$(json_str "$p")" "$(json_str "$a")" "$(json_str "$c")"
        done
        printf ']}\n'
        return 0
    fi
    case "$form" in
        docker) echo "Docker 版已安装：$owned（同机不另装原生版）" ;;
        native)
            echo "本机原生版：$SCRIPT"
            sh "$SCRIPT" status || true
            ;;
        external) echo "本机未装；tailnet 里有疑似外部节点（形态未确认）" ;;
        none) echo "未安装。运行 install 首次引导下载 tailscale-start.sh 并安装。" ;;
    esac
    [ -n "$foreign" ] && echo "发现同镜像但无自有标签的容器（只报告，不接管）：$foreign"
    if [ -n "$peers" ]; then
        echo "外部节点："
        printf '%s\n' "$peers" | while IFS="$(printf '\t')" read -r p a c; do
            [ -n "$p" ] || continue
            case "$a" in
                suspected) echo "  $p：疑似外部节点 [$c]（可 annotate 标注形态，或 dismiss 不用管）" ;;
                *) echo "  $p：已标注 $a [$c]" ;;
            esac
        done
    fi
}

bootstrap_script() {
    # 卡片唯一保留的安装逻辑：脚本不在时下载它，之后全转发。
    # 跟 tailscale-start.sh 一致：直连不通逐个换镜像站，短超时，
    # 校验语法与版本行，不过换下一个源；全失败明说连不上/超时。
    echo "首次引导：下载 tailscale-start.sh 到 $SCRIPT"
    mkdir -p "$(dirname "$SCRIPT")" || return 1
    tmp="$SCRIPT.tmp.$$"
    mirrors="${MIRRORS:-DIRECT https://mirror.ghproxy.com/ https://gh-proxy.com/ https://ghfast.top/ https://ghproxy.net/}"
    for prefix in $mirrors; do
        if [ "$prefix" = "DIRECT" ]; then url="$SCRIPT_URL"; else url="${prefix}${SCRIPT_URL}"; fi
        rm -f "$tmp"
        if command -v curl >/dev/null 2>&1; then
            curl -fsSL --connect-timeout 4 --max-time 20 -o "$tmp" "$url" 2>/dev/null || continue
        elif command -v wget >/dev/null 2>&1; then
            wget -q -T 4 -O "$tmp" "$url" 2>/dev/null || continue
        else
            echo "没有 curl/wget，无法下载脚本。" >&2; return 1
        fi
        [ -s "$tmp" ] || continue
        sh -n "$tmp" 2>/dev/null || continue
        grep -q '^SCRIPT_VERSION="' "$tmp" || continue
        chmod +x "$tmp" && mv "$tmp" "$SCRIPT" && return 0
    done
    rm -f "$tmp"
    echo "下载 tailscale-start.sh 失败：直连和镜像站都试过了，连不上或超时，稍后再试。" >&2
    return 1
}

cmd_install() {
    allow_second=0
    for a in "$@"; do [ "$a" = "--allow-second-node" ] && allow_second=1; done
    owned="$(docker_owned || true)"
    if [ -n "$owned" ] && [ "$allow_second" != "1" ]; then
        echo "同机已有 Docker 版（$owned），不另装原生版，避免两个节点打架。" >&2
        echo "明确要第二节点才加 --allow-second-node。" >&2
        return 1
    fi
    native_present || bootstrap_script || return 1
    # 无参=装最新版并启动；带版本转发 install [版本]
    if [ $# -eq 0 ] || { [ $# -eq 1 ] && [ "$1" = "--allow-second-node" ]; }; then
        sh "$SCRIPT"
    else
        sh "$SCRIPT" install "$@"
    fi
}

cmd_update() {
    owned="$(docker_owned || true)"
    if [ -n "$owned" ]; then
        name="$(printf '%s' "$owned" | awk '{print $1}')"
        json_out=0; for a in "$@"; do [ "$a" = "--json" ] && json_out=1; done
        [ "$json_out" = "1" ] || echo "Docker 版更新：拉新镜像并重建容器，登录状态卷保留。"
        if ! "$DOCKER_BIN" pull "$IMAGE" >/dev/null 2>&1; then
            [ "$json_out" = "1" ] && echo '{"ok":false,"bin":"failed","script":"docker"}'
            return 1
        fi
        if [ -n "$COMPOSE_FILE" ] && [ -f "$COMPOSE_FILE" ]; then
            if ! "$DOCKER_BIN" compose -f "$COMPOSE_FILE" up -d >/dev/null 2>&1; then
                [ "$json_out" = "1" ] && echo '{"ok":false,"bin":"failed","script":"docker"}'
                return 1
            fi
            if [ "$json_out" = "1" ]; then echo '{"ok":true,"bin":"updated","script":"docker"}'
            else echo "已用 compose 重建：$name（卷保留，免重新授权）"; fi
        else
            if [ "$json_out" = "1" ]; then echo '{"ok":false,"bin":"pulled_no_compose","script":"docker"}'
            else
                echo "新镜像已拉好。未配置 compose 文件（RUINYAN_ROUTER_COMPOSE），" >&2
                echo "请用原 compose 执行 up -d 重建，数据卷不要删。" >&2
            fi
            return 1
        fi
        return 0
    fi
    native_present || { echo "未安装，先 install。" >&2; return 1; }
    # 更新兼顾本体与脚本：先检查两者，哪个有新版更新哪个、都有一起
    # 更新（先脚本后本体，新脚本逻辑管本体更新），结果分别明说。
    # 带版本=显式选版/降级，只动本体；--yes=上层已确认，仍检查
    # 判断各自动不动。检查/更新逻辑仍只有 tailscale-start.sh 一份。
    explicit_ver=""; json_out=0; checked=0
    chk_st=""; chk_cur=""; chk_lat=""; chk_scur=""; chk_slat=""; chk_savail=""
    for a in "$@"; do case "$a" in
        v[0-9]*|[0-9]*.[0-9]*) explicit_ver="$a" ;;
        --json) json_out=1 ;;
        # 确认阶段已查到的结果透传进来，执行时不再重复查版本，
        # 少一次被网络抖动误判的机会。值只作判断与展示，更新本身
        # 仍走脚本下载校验；格式不对的直接忽略当没传。
        --checked-bin-status=*) checked=1; chk_st="${a#*=}" ;;
        --checked-cur=*) chk_cur="${a#*=}" ;;
        --checked-lat=*) chk_lat="${a#*=}" ;;
        --checked-scur=*) chk_scur="${a#*=}" ;;
        --checked-slat=*) chk_slat="${a#*=}" ;;
        --checked-script-avail=*) chk_savail="${a#*=}" ;;
    esac; done
    case "$chk_st" in update_available|up_to_date|ahead|unknown) ;; *) chk_st="unknown" ;; esac
    case "$chk_savail" in true|false|null) ;; *) chk_savail="null" ;; esac
    for v in "$chk_cur" "$chk_lat" "$chk_scur" "$chk_slat"; do
        case "$v" in *[!0-9A-Za-z._-]*) checked=0 ;; esac
    done
    say() { [ "$json_out" = "1" ] || echo "$*"; }
    say_err() { [ "$json_out" = "1" ] || echo "$*" >&2; }
    if [ -n "$explicit_ver" ]; then
        say "本体：按指定版本 $explicit_ver 更新（脚本不动）。"
        if [ "$json_out" = "1" ]; then
            if sh "$SCRIPT" update "$explicit_ver" >/dev/null 2>&1; then
                printf '{"ok":true,"bin":"updated","script":"skipped","cur":"%s"}\n' "$explicit_ver"; return 0
            fi
            printf '{"ok":false,"bin":"failed","script":"skipped","cur":"%s"}\n' "$explicit_ver"; return 1
        fi
        sh "$SCRIPT" update "$@"
        return $?
    fi
    if [ "$checked" = "1" ]; then
        st="$chk_st"; cur="$chk_cur"; lat="$chk_lat"
        scur="$chk_scur"; slat="$chk_slat"; savail="$chk_savail"
    else
        chk="$(sh "$SCRIPT" check-update --json 2>/dev/null || true)"
        jget() { printf '%s' "$chk" | sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p"; }
        st="$(jget status)"; cur="$(jget current)"; lat="$(jget latest)"
        scur="$(jget script_current)"; slat="$(jget script_latest)"
        savail="$(printf '%s' "$chk" | sed -n 's/.*"script_update_available"[[:space:]]*:[[:space:]]*\(true\|false\|null\).*/\1/p')"
    fi
    bin_todo=0; script_todo=0; bin_result="unknown"; script_result="unknown"
    case "$st" in
        update_available) bin_todo=1 ;;
        up_to_date|ahead) ;;
        *) say_err "本体：版本没查到（直连和镜像站都试过了，连不上或超时），当前版本没变。" >&2 ;;
    esac
    [ "$savail" = "true" ] && script_todo=1
    if [ "$script_todo" = "1" ]; then
        say "脚本：发现新版 v${scur:-?} -> v${slat:-?}，更新中…"
        if sh "$SCRIPT" self-update >/dev/null 2>&1; then
            script_result="updated"; say "脚本：已更新到 v${slat:-?}。"
        else
            script_result="failed"; say_err "脚本：更新失败，旧脚本保留。"
        fi
    elif [ "$savail" = "false" ]; then
        script_result="latest"
        say "脚本：已是最新版（v${scur:-?}），不重复更新。"
    else
        say_err "脚本：没查到最新版（直连和镜像站都试过了），不更新，稍后再查。" >&2
    fi
    if [ "$bin_todo" = "1" ]; then
        say "本体：发现新版 ${cur:-?} -> ${lat:-?}，更新中…"
        if sh "$SCRIPT" update >/dev/null 2>&1; then
            bin_result="updated"; say "本体：已更新到 ${lat:-?}。"
        else
            bin_result="failed"; say_err "本体：更新失败，当前版本没变或已回滚。"
        fi
    elif [ "$st" = "up_to_date" ]; then
        bin_result="latest"
        say "本体：已是最新版（${cur:-?}），不重复更新。"
    elif [ "$st" = "ahead" ]; then
        bin_result="ahead"
        say "本体：当前 ${cur:-?} 比最新版 ${lat:-?} 还新，不自动降级、不更新。"
    fi
    # 部分成功不报失败：任一侧更新成功或已是最新，整体就算成功，
    # 没查到/失败的那侧在结果里分别明说；什么都没成功才报失败。
    rc=1
    case "$script_result" in updated|latest) rc=0 ;; esac
    case "$bin_result" in updated|latest|ahead) rc=0 ;; esac
    if [ "$json_out" = "1" ]; then
        printf '{"ok":%s,"bin":"%s","script":"%s","cur":%s,"lat":%s,"scur":%s,"slat":%s}\n' \
            "$([ $rc = 0 ] && echo true || echo false)" "$bin_result" "$script_result" \
            "$(json_str "$cur")" "$(json_str "$lat")" "$(json_str "$scur")" "$(json_str "$slat")"
    fi
    return $rc
}

cmd_uninstall() {
    with_state=0; confirm=0
    for a in "$@"; do
        [ "$a" = "--with-state" ] && with_state=1
        [ "$a" = "--confirm-delete-state" ] && confirm=1
    done
    if [ "$with_state" = "1" ] && [ "$confirm" != "1" ]; then
        echo "连登录状态一起删须二次确认：再加 --confirm-delete-state。" >&2
        return 1
    fi
    owned="$(docker_owned || true)"
    if [ -n "$owned" ]; then
        name="$(printf '%s' "$owned" | awk '{print $1}')"
        "$DOCKER_BIN" stop "$name" >/dev/null 2>&1 || true
        "$DOCKER_BIN" rm "$name" || return 1
        if [ "$with_state" = "1" ]; then
            "$DOCKER_BIN" volume rm router-tailscale-data || true
            "$DOCKER_BIN" rmi "$IMAGE" >/dev/null 2>&1 || true
            echo "已卸干净：容器、登录状态卷与镜像都删了。"
        else
            echo "容器已删，登录状态卷保留（重装免重新授权）。"
        fi
        return 0
    fi
    if native_present; then
        # 卸载逻辑只有 tailscale-start.sh 一份：停服务、撤销自启、
        # 删二进制与脚本；默认保留登录状态/配置，卸干净连状态删。
        if [ "$with_state" = "1" ]; then
            sh "$SCRIPT" uninstall --with-state --confirm-delete-state --yes
        else
            sh "$SCRIPT" uninstall --keep-config --yes
        fi
        return $?
    fi
    # 脚本已不在但二进制/状态可能残留：按已知目录兜底清理
    cleaned=0
    old_ifs="$IFS"; IFS=:
    for d in $TAILSCALE_SEARCH_DIRS; do
        IFS="$old_ifs"
        case "$d" in *tailscale*) [ -d "$d" ] && { rm -rf "$d"; cleaned=1; } ;; esac
        IFS=:
    done
    IFS="$old_ifs"
    if [ "$with_state" = "1" ]; then
        state_dir="${TAILSCALE_STATE_DIR:-/data/tailscale}"
        case "$state_dir" in *tailscale*) [ -d "$state_dir" ] && { rm -rf "$state_dir"; cleaned=1; } ;; esac
    fi
    if [ "$cleaned" = "1" ]; then
        echo "脚本已不在，残留二进制$([ "$with_state" = "1" ] && echo '与登录状态/配置')已清理。"
        return 0
    fi
    echo "未安装。"
    return 1
}

cmd_copy_commands() {
    form="${1:-generic}"
    case "$form" in
        docker)
            echo "# 贴到异机（NAS/服务器）执行，更新 Docker 版（卷保留）："
            echo "docker compose pull && docker compose up -d"
            echo "# 卸载（默认保留登录卷）："
            echo "docker compose down"
            echo "# 连状态一起删（二次确认后再执行）："
            echo "docker compose down -v"
            ;;
        direct)
            echo "# 贴到异机执行，直接跑的 tailscale-start.sh："
            echo "/data/tailscale-start.sh check-update"
            echo "/data/tailscale-start.sh update"
            echo "/data/tailscale-start.sh stop"
            ;;
        official)
            echo "# 官方客户端：在该设备上用官方方式更新/卸载，卡片不接管。"
            ;;
        *)
            echo "# 形态未确认，通用指引：先确认异机是 Docker 版、直接跑脚本还是官方客户端，"
            echo "# 再用 copy-commands docker|direct|official 拿对应命令。卡片不远程接管异机。"
            ;;
    esac
}

# --- 使用面：节点/登录状态/ping/子网路由/exit node（装卸在软件包页）---
ts_cli() {
    bin="$(find_tailscale_bin)" || { echo "没找到 tailscale 命令（先在软件包里装）" >&2; return 1; }
    sock="$(find_tailscale_socket || true)"
    if [ -n "$sock" ]; then "$bin" --socket="$sock" "$@"; else "$bin" "$@"; fi
}
status_json_raw() {
    if [ -n "$STATUS_JSON_FILE" ] && [ -f "$STATUS_JSON_FILE" ]; then cat "$STATUS_JSON_FILE";
    else ts_cli status --json 2>/dev/null; fi
}
cmd_usage() {
    raw="$(status_json_raw || true)"
    if [ -z "$raw" ]; then
        echo '{"backend_state":null,"self_name":null,"self_ip":null,"advertised_routes":null,"exit_node":null,"peers":[]}'
        return 0
    fi
    printf '%s' "$raw" | sed 's/,/,\n/g' | awk '
        function val(line, field,   pat) { pat="\"" field "\": *\""; sub(".*" pat, "", line); sub(/".*$/, "", line); return line }
        function esc(x) { gsub(/\\/,"\\\\",x); gsub(/"/,"\\\"",x); return x }
        function flush() {
            if (name != "") {
                if (!first) printf ","
                first=0
                printf "{\"name\":\"%s\",\"ip\":\"%s\",\"online\":%s,\"exit_option\":%s}", esc(name), esc(ip), (online=="false"?"false":"true"), (exitopt=="true"?"true":"false")
            }
            name=""; ip=""; online=""; exitopt=""
        }
        BEGIN { first=1; inslf=0; inpeer=0; state=""; self=""; selfip=""; routes=""; exitnode="" }
        /"BackendState":/ { state=val($0,"BackendState") }
        /"Self":/ { inslf=1 }
        /"Peer":/ { inslf=0; inpeer=1; printf "{\"backend_state\":\"%s\",\"self_name\":\"%s\",\"self_ip\":\"%s\",\"advertised_routes\":\"%s\",\"exit_node\":\"%s\",\"peers\":[", esc(state), esc(self), esc(selfip), esc(routes), esc(exitnode) }
        inslf && /"HostName":/ { self=val($0,"HostName") }
        inslf && selfip=="" && match($0, /100\.[0-9]+\.[0-9]+\.[0-9]+/) { selfip=substr($0,RSTART,RLENGTH) }
        inslf && /"PrimaryRoutes":/ { if (match($0, /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/[0-9]+/)) routes=substr($0,RSTART,RLENGTH) }
        /"ExitNodeStatus":/ { if (match($0, /100\.[0-9]+\.[0-9]+\.[0-9]+/)) exitnode=substr($0,RSTART,RLENGTH) }
        inpeer && /"HostName":/ { flush(); name=val($0,"HostName") }
        inpeer && /"Online": *false/ { online="false" }
        inpeer && /"Online": *true/ { online="true" }
        inpeer && /"ExitNodeOption": *true/ { exitopt="true" }
        inpeer && ip=="" && match($0, /100\.[0-9]+\.[0-9]+\.[0-9]+/) { ip=substr($0,RSTART,RLENGTH) }
        END {
            if (!inpeer) printf "{\"backend_state\":\"%s\",\"self_name\":\"%s\",\"self_ip\":\"%s\",\"advertised_routes\":\"%s\",\"exit_node\":\"%s\",\"peers\":[", esc(state), esc(self), esc(selfip), esc(routes), esc(exitnode)
            flush(); printf "]}\n"
        }'
}
cmd_ping() {
    peer="${1:-}"
    case "$peer" in ''|*[!A-Za-z0-9._-]*) echo "ping 目标不对" >&2; return 2 ;; esac
    ts_cli ping --c 3 "$peer"
}
cmd_set_routes() {
    v="${1:-}"
    case "$v" in
        off|"") ts_cli set --advertise-routes= && echo "子网路由已关（控制台里已批准的也要在官网控制台撤）" ;;
        *[!0-9.,/]*) echo "子网路由要 CIDR，如 192.168.31.0/24，多个逗号分隔，off 关" >&2; return 2 ;;
        */*) ts_cli set --advertise-routes="$v" && echo "子网路由已广播 $v（还要在官网控制台批准）" ;;
        *) echo "子网路由要 CIDR，如 192.168.31.0/24" >&2; return 2 ;;
    esac
}
cmd_set_exit_node() {
    v="${1:-}"
    case "$v" in
        off|"") ts_cli set --exit-node= && echo "exit node 已关" ;;
        advertise) ts_cli set --advertise-exit-node && echo "本机已广播为 exit node。还要批准：打开官网控制台 https://login.tailscale.com/admin/machines ，点本机 ⋯ → Edit route settings → 勾 Use as exit node → Save；批准前其他设备选不到它。" ;;
        advertise-off) ts_cli set --advertise-exit-node=false && echo "本机 exit node 广播已关（控制台里已批准的也要在官网控制台撤）" ;;
        *[!0-9.]*) echo "exit node 要节点 IP，off 关，advertise 广播本机" >&2; return 2 ;;
        *) ts_cli set --exit-node="$v" && echo "exit node 已设 $v（对方须已在官网控制台批准 Use as exit node，没批准选了也不通）" ;;
    esac
}
cmd_exit_guide() {
  echo "exit node 批准引导："
  echo "1) 广播端：set-exit-node advertise（或网页点广播本机）"
  echo "2) 批准：https://login.tailscale.com/admin/machines 点该机 ⋯ → Edit route settings → 勾 Use as exit node → Save"
  echo "3) 使用端：网页 Exit node 下拉选它；没批准的节点不会出现在可选列表"
  echo "子网路由同理：set-routes 广播后，控制台 Edit route settings 里逐条批准。"
}

usage() {
    cat <<'EOF'
用法: tailscale-card.sh <命令> [参数]
  status [--json]            三形态检测与状态（原生/Docker/疑似外部节点）
  install [版本]             首次引导下载脚本并安装；同机 Docker 版时拒绝另装
                             （明确要第二节点加 --allow-second-node）
  update [版本] [--yes]      兼顾本体与脚本：先检查两者，哪个有新版更新哪个、都有一起更新，结果分别明说；带版本只动本体；Docker 拉镜像重建保留卷
  uninstall [--keep-config]  卸载：停服务、撤销自启、删二进制与脚本，默认保留登录状态/配置
  uninstall --with-state --confirm-delete-state
                             卸干净：连登录状态/配置（Docker 连卷与镜像）一起删，须二次确认
  annotate <节点> docker|direct|official|ignore   手动标注外部节点形态
  dismiss <节点>             疑似提示「知道了，不用管」（按节点记住）
  copy-commands [docker|direct|official]          异机一键复制命令
  usage --json               节点/登录状态/子网路由/exit node（使用面）
  ping <节点IP或名>          ping 节点
  set-routes <CIDR|off>      广播子网路由（控制台批准后生效）
  set-exit-node <IP|off|advertise|advertise-off> 设/关/广播 exit node
  exit-guide                 exit node 与子网路由控制台批准引导
  versions|check-update|rename|persist|stop|restart|self-update ...  原样转发 tailscale-start.sh
EOF
}

case "${1:-help}" in
    status) shift; cmd_status "$@" ;;
    install) shift; cmd_install "$@" ;;
    update) shift; cmd_update "$@" ;;
    uninstall) shift; cmd_uninstall "$@" ;;
    annotate)
        [ $# -eq 3 ] || { echo "用法: annotate <节点> docker|direct|official|ignore" >&2; exit 2; }
        case "$3" in docker|direct|official|ignore) set_annotation "$2" "$3" && echo "已标注 $2 = $3" ;;
            *) echo "形态只能是 docker|direct|official|ignore" >&2; exit 2 ;; esac
        ;;
    dismiss)
        [ $# -eq 2 ] || { echo "用法: dismiss <节点>" >&2; exit 2; }
        set_annotation "$2" ignore && echo "已记住：$2 不用管（节点消失或换新才再提示）"
        ;;
    copy-commands) shift; cmd_copy_commands "$@" ;;
    usage) cmd_usage ;;
    ping) shift; cmd_ping "$@" ;;
    set-routes) shift; cmd_set_routes "$@" ;;
    set-exit-node) shift; cmd_set_exit_node "$@" ;;
    exit-guide) cmd_exit_guide ;;
    versions|check-update|rename|persist|stop|restart|self-update)
        native_present || { echo "脚本不在，先 install 首次引导。" >&2; exit 1; }
        sh "$SCRIPT" "$@"
        ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
