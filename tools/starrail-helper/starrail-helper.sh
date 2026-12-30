#!/bin/sh
# RuiNyanRouter starrail-helper：星铁自动兑换卡。
# 与其他三款共用 Extras 组件 mihoyo-helper 一个二进制和包装脚本，
# 只是游戏参数不同（开关/登记/渠道分开管，扫信配置共用）。
set -u
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
for cand in "$SELF_DIR/../mihoyo-helper/mihoyo-helper.sh" \
            "/data/ruinyan-router/tools/mihoyo-helper/mihoyo-helper.sh"; do
    if [ -f "$cand" ]; then
        MIHOYO_GAME=starrail exec sh "$cand" "$@"
    fi
done
echo "找不到 mihoyo-helper 包装脚本（四张卡要一起部署）。" >&2
exit 1
