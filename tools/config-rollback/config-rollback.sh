#!/bin/sh
# 配置确认/回滚：实现共用 ../router-plus/router-plus.sh，默认关。
exec sh "$(dirname "$0")/../router-plus/router-plus.sh" config-rollback "$@"
