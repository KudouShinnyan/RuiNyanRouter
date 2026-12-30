#!/bin/sh
# RuiNyanRouter wjdr-redeem：无尽冬日自动兑换卡。
# 与寒霜卡共用 Extras 组件 wos-redeem 一个二进制和包装脚本，
# 只是游戏参数不同（开关/登记/渠道分开管，扫信配置共用）。
set -u
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
for cand in "$SELF_DIR/../wos-redeem/wos-redeem.sh" \
            "/data/ruinyan-router/tools/wos-redeem/wos-redeem.sh"; do
    if [ -f "$cand" ]; then
        WOS_REDEEM_GAME=wjdr exec sh "$cand" "$@"
    fi
done
echo "找不到 wos-redeem 包装脚本（两张卡要一起部署）。" >&2
exit 1
