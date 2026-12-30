#!/bin/sh
# RuiNyanRouter stock-watch：股票盯盘卡，共用 Extras 组件 stock-watch 二进制。
# 本脚本只是包装层：开关存 stock-watch.conf（默认关），其余全调二进制。
# 配置只存本机 config/extras/stock-watch（600）。
set -u
TOOL="stock-watch"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
DATA_DIR="${STOCK_WATCH_DIR:-$CONFIG_DIR/extras/stock-watch}"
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
    if [ -n "${STOCK_WATCH_BIN:-}" ] && [ -x "${STOCK_WATCH_BIN}" ]; then
        printf '%s\n' "${STOCK_WATCH_BIN}"; return 0
    fi
    d="$(kv_get "$CONFIG_DIR/extras.conf" dir_stock-watch '')"
    for cand in ${d:+"$d/stock-watch"} \
        "${EXTRAS_DIR:-/data/extras}/stock-watch/stock-watch" \
        "/tmp/extras/stock-watch/stock-watch"; do
        [ -x "$cand" ] && { printf '%s\n' "$cand"; return 0; }
    done
    return 1
}
run_bin() {
    bin="$(find_bin)" || {
        echo "stock-watch 二进制还没装：去「软件包」里装 stock-watch（Extras 按需拉取），装好再用这张卡。" >&2
        return 1
    }
    STOCK_WATCH_DIR="$DATA_DIR" NOTIFY_CONF="$NOTIFY_CONF" "$bin" "$@"
}

usage() { cat <<EOF
用法: stock-watch.sh <命令>
  status                 状态（开关/二进制/登记列表）
  enable|disable         开关盯盘（默认关，cron 每分钟 tick）
  tick                   定时查价（非交易时段跳过）
  poll                   当场查价一次
  add <代码> <名字> <买入价> <卖出价> <接近%>
                         登记（价位留空填0，只提醒不下单）
  remove <代码>          删登记
  results                最近提醒记录
股票盯盘；二进制在 Extras 组件 stock-watch，配置存 $DATA_DIR（600）。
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
            echo "二进制还没装：去「软件包」装 stock-watch 后这张卡才能用。"
        fi
        ;;
    enable)
        cfg_set enabled 1
        run_bin enable || true
        echo "股票盯盘已启用（cron 每分钟 tick，非交易时段自动跳过）。"
        ;;
    disable)
        cfg_set enabled 0
        run_bin disable || true
        echo "股票盯盘已关闭。"
        ;;
    tick)
        is_enabled || { echo "$TOOL 默认关/未启用，跳过 tick。"; exit 0; }
        run_bin poll
        ;;
    poll) run_bin poll --force ;;
    add) shift; run_bin add --code "${1:-}" --name "${2:-}" \
        --buy "${3:-0}" --sell "${4:-0}" --near "${5:-0}" ;;
    remove) shift; run_bin remove --code "${1:-}" ;;
    results) run_bin results ;;
    notify-test) run_bin notify-test ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
