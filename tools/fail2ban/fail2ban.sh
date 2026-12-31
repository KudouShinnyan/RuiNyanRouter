#!/bin/sh
# fail2ban 防爆破：实现共用 ../router-plus/router-plus.sh，默认关。
exec sh "$(dirname "$0")/../router-plus/router-plus.sh" fail2ban "$@"
