#!/bin/sh
# 在家/离家：实现共用 ../router-plus/router-plus.sh，默认关。
exec sh "$(dirname "$0")/../router-plus/router-plus.sh" presence "$@"
