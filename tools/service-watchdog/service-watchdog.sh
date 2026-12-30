#!/bin/sh
# 服务看门狗：实现共用 ../router-plus/router-plus.sh，默认关。
exec sh "$(dirname "$0")/../router-plus/router-plus.sh" service-watchdog "$@"
