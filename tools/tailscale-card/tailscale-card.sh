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

# 外部节点线索：PEERS_FILE 每行一个节点名（由上层从 tailnet 状态填入）。
# 形态分不清，一律称疑似外部节点；标注/不用管后按标注显示。
external_peers() {
    [ -n "$PEERS_FILE" ] && [ -f "$PEERS_FILE" ] || return 0
    while IFS= read -r peer; do
        [ -n "$peer" ] || continue
        ann="$(annotation_of "$peer")"
        case "$ann" in
            ignore) ;;
            docker|direct|official) printf '%s\t%s\n' "$peer" "$ann" ;;
            *) printf '%s\tsuspected\n' "$peer" ;;
        esac
    done < "$PEERS_FILE"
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
        printf '{"form":%s,"native_script":%s,"docker_owned":%s,"docker_foreign_report_only":%s,"native_install_blocked":%s,"external_peers":[' \
            "$(json_str "$form")" "$(json_bool "$native")" \
            "$(json_str "$owned")" "$(json_str "$foreign")" \
            "$(json_bool "$([ -n "$owned" ] && echo 1 || echo 0)")"
        first=1
        printf '%s\n' "$peers" | while IFS="$(printf '\t')" read -r p a; do
            [ -n "$p" ] || continue
            [ "$first" = "1" ] || printf ','
            first=0
            printf '{"node":%s,"annotation":%s}' "$(json_str "$p")" "$(json_str "$a")"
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
        printf '%s\n' "$peers" | while IFS="$(printf '\t')" read -r p a; do
            [ -n "$p" ] || continue
            case "$a" in
                suspected) echo "  $p：疑似外部节点（可 annotate 标注形态，或 dismiss 不用管）" ;;
                *) echo "  $p：已标注 $a" ;;
            esac
        done
    fi
}

bootstrap_script() {
    # 卡片唯一保留的安装逻辑：脚本不在时下载它，之后全转发。
    echo "首次引导：下载 tailscale-start.sh 到 $SCRIPT"
    mkdir -p "$(dirname "$SCRIPT")" || return 1
    tmp="$SCRIPT.tmp.$$"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL -o "$tmp" "$SCRIPT_URL" || { rm -f "$tmp"; return 1; }
    elif command -v wget >/dev/null 2>&1; then
        wget -q -O "$tmp" "$SCRIPT_URL" || { rm -f "$tmp"; return 1; }
    else
        echo "没有 curl/wget，无法下载脚本。" >&2; return 1
    fi
    sh -n "$tmp" || { rm -f "$tmp"; echo "下载的脚本语法校验不过，不安装。" >&2; return 1; }
    chmod +x "$tmp" && mv "$tmp" "$SCRIPT"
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
        echo "Docker 版更新：拉新镜像并重建容器，登录状态卷保留。"
        "$DOCKER_BIN" pull "$IMAGE" || return 1
        if [ -n "$COMPOSE_FILE" ] && [ -f "$COMPOSE_FILE" ]; then
            "$DOCKER_BIN" compose -f "$COMPOSE_FILE" up -d || return 1
            echo "已用 compose 重建：$name（卷保留，免重新授权）"
        else
            echo "新镜像已拉好。未配置 compose 文件（RUINYAN_ROUTER_COMPOSE），" >&2
            echo "请用原 compose 执行 up -d 重建，数据卷不要删。" >&2
            return 1
        fi
        return 0
    fi
    native_present || { echo "未安装，先 install。" >&2; return 1; }
    sh "$SCRIPT" update "$@"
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
            echo "容器与登录状态卷已删。"
        else
            echo "容器已删，登录状态卷保留（重装免重新授权）。"
        fi
        return 0
    fi
    native_present || { echo "未安装。" >&2; return 1; }
    sh "$SCRIPT" stop || true
    sh "$SCRIPT" persist remove || true
    if [ "$with_state" = "1" ]; then
        echo "原生版登录状态在脚本状态目录，请按 status --json 的 state_dir 手动删除：" >&2
        sh "$SCRIPT" status --json || true
    else
        echo "已停并撤销开机自启，登录状态保留。"
    fi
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

usage() {
    cat <<'EOF'
用法: tailscale-card.sh <命令> [参数]
  status [--json]            三形态检测与状态（原生/Docker/疑似外部节点）
  install [版本]             首次引导下载脚本并安装；同机 Docker 版时拒绝另装
                             （明确要第二节点加 --allow-second-node）
  update [版本] [--yes]      原生转发脚本 update；Docker 拉镜像重建保留卷
  uninstall [--with-state --confirm-delete-state]
                             默认保留登录状态；连状态删须二次确认
  annotate <节点> docker|direct|official|ignore   手动标注外部节点形态
  dismiss <节点>             疑似提示「知道了，不用管」（按节点记住）
  copy-commands [docker|direct|official]          异机一键复制命令
  versions|check-update|rename|persist|stop|restart ...  原样转发 tailscale-start.sh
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
    versions|check-update|rename|persist|stop|restart)
        native_present || { echo "脚本不在，先 install 首次引导。" >&2; exit 1; }
        sh "$SCRIPT" "$@"
        ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
