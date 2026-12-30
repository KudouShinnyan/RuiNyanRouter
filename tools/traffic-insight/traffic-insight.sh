#!/bin/sh
# 流量洞察：实现共用 ../router-plus/router-plus.sh，默认关。
exec sh "$(dirname "$0")/../router-plus/router-plus.sh" traffic-insight "$@"
