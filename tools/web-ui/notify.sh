#!/bin/sh
# RuiNyanRouter 统一提醒发送入口：给各工具调用。
#   sh notify.sh <标题> <内容>          发到全部已开启且配好的通道
#   sh notify.sh --channel <通道> <标题> <内容>   只发指定通道（不看开关）
# 通道与配置见 config-lib.sh 的提醒通道段（notify.conf，600，默认全关）。
# 没通道开启时安静成功（rc=0），有通道发送失败 rc=1。
set -u
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
LIB="$SELF_DIR/config-lib.sh"
[ -f "$LIB" ] || LIB="/data/ruinyan-router/web-ui/config-lib.sh"
[ -f "$LIB" ] || { echo "config-lib.sh 缺失，重新部署 web-ui 目录" >&2; exit 1; }
# shellcheck disable=SC1090
. "$LIB"
case "${1:-}" in
    --channel)
        [ $# -ge 4 ] || { echo "用法: notify.sh --channel <通道> <标题> <内容>" >&2; exit 2; }
        notify_send "$2" "$3" "$4"
        ;;
    -h|--help|"")
        echo "用法: notify.sh <标题> <内容>  # 发到全部已开启通道"
        echo "      notify.sh --channel <通道> <标题> <内容>"
        echo "通道: $NOTIFY_CHANNELS"
        [ -n "${1:-}" ] || exit 2
        ;;
    *)
        [ $# -ge 2 ] || { echo "用法: notify.sh <标题> <内容>" >&2; exit 2; }
        notify_send_enabled "$1" "$2"
        ;;
esac
