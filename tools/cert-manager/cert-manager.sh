#!/bin/sh
# 证书管家：实现共用 ../router-plus/router-plus.sh，默认关。
exec sh "$(dirname "$0")/../router-plus/router-plus.sh" cert-manager "$@"
