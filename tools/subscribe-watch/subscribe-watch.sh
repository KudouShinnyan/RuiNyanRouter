#!/bin/sh
# RuiNyanRouter subscribe-watch：订阅巡检卡，共用 Extras 组件 subscribe-watch 二进制。
# 本脚本只是包装层：开关存 subscribe-watch.conf（默认关），其余全调二进制。
# 配置只存本机 config/extras/subscribe-watch（600）。
set -u
TOOL="subscribe-watch"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
DATA_DIR="${SUBSCRIBE_WATCH_DIR:-$CONFIG_DIR/extras/subscribe-watch}"
NOTIFY_CONF="${NOTIFY_CONF:-$CONFIG_DIR/notify.conf}"
# notify.sh 十一渠道统一入口：部署布局两种都找，找不到二进制读 notify.conf 兜底
NOTIFY_SH="${NOTIFY_SH:-}"
if [ -z "$NOTIFY_SH" ]; then
    for cand in "$(dirname "$0")/../../web-ui/notify.sh" \
        "/data/ruinyan-router/web-ui/notify.sh" \
        "/data/ruinyan-router/tools/web-ui/notify.sh"; do
        [ -f "$cand" ] && { NOTIFY_SH="$cand"; break; }
    done
fi
export NOTIFY_SH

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

find_bin() {
    if [ -n "${SUBSCRIBE_WATCH_BIN:-}" ] && [ -x "${SUBSCRIBE_WATCH_BIN}" ]; then
        printf '%s\n' "${SUBSCRIBE_WATCH_BIN}"; return 0
    fi
    d="$(kv_get "$CONFIG_DIR/extras.conf" dir_subscribe-watch '')"
    for cand in ${d:+"$d/subscribe-watch"} \
        "${EXTRAS_DIR:-/data/extras}/subscribe-watch/subscribe-watch" \
        "/tmp/extras/subscribe-watch/subscribe-watch"; do
        [ -x "$cand" ] && { printf '%s\n' "$cand"; return 0; }
    done
    return 1
}
run_bin() {
    bin="$(find_bin)" || {
        echo "subscribe-watch 二进制还没装：去「软件包」里装 subscribe-watch（Extras 按需拉取），装好再用这张卡。" >&2
        return 1
    }
    SUBSCRIBE_WATCH_DIR="$DATA_DIR" NOTIFY_CONF="$NOTIFY_CONF" "$bin" "$@"
}

usage() { cat <<EOF
用法: subscribe-watch.sh <命令>
  status                 状态（开关/二进制/订阅列表）
  enable|disable         开关定时巡查（默认关，cron 每10分钟 tick）
  tick                   定时巡查（间隔内跳过）
  poll                   当场巡查一次
  add <名字> <地址>      加订阅（GitHub/Gitee仓库/RSS/网页，试拉建基线）
  remove <名字>          删订阅
  set-interval <分钟>    巡查间隔（默认30）
  results                最近更新记录
订阅巡检；二进制在 Extras 组件 subscribe-watch，配置存 $DATA_DIR（600）。
EOF
}

case "${1:-status}" in
    status)
        echo "tool=$TOOL"
        echo "enabled=$(cfg_get enabled 0)"
        if bin="$(find_bin)"; then
            echo "bin=installed $bin"
            run_bin status
        else
            echo "bin=missing"
            echo "二进制还没装：去「软件包」装 subscribe-watch 后这张卡才能用。"
        fi
        ;;
    enable)
        cfg_set enabled 1
        run_bin enable || true
        echo "订阅巡检已启用（cron 每10分钟 tick，间隔内自动跳过）。"
        ;;
    disable)
        cfg_set enabled 0
        run_bin disable || true
        echo "订阅巡检已关闭。"
        ;;
    tick)
        is_enabled || { echo "$TOOL 默认关/未启用，跳过 tick。"; exit 0; }
        run_bin poll
        ;;
    poll) run_bin poll --force ;;
    add) shift; run_bin add --name "${1:-}" --url "${2:-}" ;;
    remove) shift; run_bin remove --name "${1:-}" ;;
    set-interval) shift; run_bin set-interval --min "${1:-}" ;;
    results) run_bin results ;;
    notify-test) run_bin notify-test ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
