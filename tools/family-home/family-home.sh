#!/bin/sh
# 家庭首页：实现共用 ../router-plus/router-plus.sh，默认关。
exec sh "$(dirname "$0")/../router-plus/router-plus.sh" family-home "$@"
