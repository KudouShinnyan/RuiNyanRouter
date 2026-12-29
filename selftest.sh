#!/bin/sh
# 离线自测：假 docker + 假 tailscale-start.sh + 临时目录，
# 不碰真机、不联网。README 示例命令原样跑一遍。
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); echo "ok - $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL - $1"; }
check() { # check <说明> <命令...>
    desc="$1"; shift
    if "$@" >/dev/null 2>&1; then ok "$desc"; else bad "$desc"; fi
}

export RUINYAN_ROUTER_STATE="$TMP/state"
export TAILSCALE_START_SCRIPT="$TMP/tailscale-start.sh"

# --- README 示例原样（无脚本、无 docker 时）---
export DOCKER_BIN="$TMP/no-docker"
check "示例 status" sh "$ROOT/tools/tailscale-card/tailscale-card.sh" status
check "示例 status --json" sh "$ROOT/tools/tailscale-card/tailscale-card.sh" status --json
check "示例 copy-commands docker" sh "$ROOT/tools/tailscale-card/tailscale-card.sh" copy-commands docker
check "示例 help" sh "$ROOT/tools/tailscale-card/tailscale-card.sh" help
check "管理器 help" sh "$ROOT/ruinyan-router.sh" help
check "管理器 tools" sh "$ROOT/ruinyan-router.sh" tools

# --- 假 tailscale-start.sh：记录转发参数 ---
cat > "$TAILSCALE_START_SCRIPT" <<'EOS'
#!/bin/sh
echo "forwarded: $*"
[ "$1" = "status" ] && [ "${2:-}" = "--json" ] && echo '{"running":true}'
exit 0
EOS
chmod +x "$TAILSCALE_START_SCRIPT"
out="$(sh "$ROOT/tools/tailscale-card/tailscale-card.sh" status)"
case "$out" in *"本机原生版"*) ok "原生形态识别" ;; *) bad "原生形态识别" ;; esac
out="$(sh "$ROOT/tools/tailscale-card/tailscale-card.sh" versions --json)"
case "$out" in *"forwarded: versions --json"*) ok "versions 转发" ;; *) bad "versions 转发" ;; esac

# --- 假 docker：自有标签容器 ---
mkdir -p "$TMP/bin"
cat > "$TMP/bin/docker" <<'EOS'
#!/bin/sh
case "$*" in
  *"label=ruinyan.managed=true"*) echo "router-tailscale ghcr.io/kudoushinnyan/router-tailscale:latest Up 2 hours" ;;
  *ancestor=*) echo "" ;;
  pull*) echo "pulled" ;;
  "compose "*"up -d") echo "recreated" ;;
  stop*|rm*) echo "removed" ;;
  "volume rm"*) echo "volume removed" ;;
esac
exit 0
EOS
chmod +x "$TMP/bin/docker"
export DOCKER_BIN="$TMP/bin/docker"
out="$(sh "$ROOT/tools/tailscale-card/tailscale-card.sh" status)"
case "$out" in *"Docker 版已安装"*) ok "Docker 形态识别" ;; *) bad "Docker 形态识别" ;; esac
if sh "$ROOT/tools/tailscale-card/tailscale-card.sh" install >/dev/null 2>&1; then
    bad "同机 Docker 拒绝另装原生"
else
    ok "同机 Docker 拒绝另装原生"
fi
# Docker 更新：无 compose 时拉镜像后报错提示，不删卷
if sh "$ROOT/tools/tailscale-card/tailscale-card.sh" update >/dev/null 2>&1; then
    bad "Docker 更新无 compose 应提示"
else
    ok "Docker 更新无 compose 应提示"
fi
echo "services: {}" > "$TMP/compose.yml"
check "Docker 更新 compose 重建" env RUINYAN_ROUTER_COMPOSE="$TMP/compose.yml" \
    sh "$ROOT/tools/tailscale-card/tailscale-card.sh" update
# 卸载默认保留卷；连状态删无二次确认应拒绝
check "Docker 卸载保留卷" sh "$ROOT/tools/tailscale-card/tailscale-card.sh" uninstall
if sh "$ROOT/tools/tailscale-card/tailscale-card.sh" uninstall --with-state >/dev/null 2>&1; then
    bad "连状态删须二次确认"
else
    ok "连状态删须二次确认"
fi
check "连状态删二次确认后执行" sh "$ROOT/tools/tailscale-card/tailscale-card.sh" \
    uninstall --with-state --confirm-delete-state

# --- 非自有容器只报告 ---
cat > "$TMP/bin/docker" <<'EOS'
#!/bin/sh
case "$*" in
  *"label=ruinyan.managed=true"*) echo "" ;;
  *ancestor=*) echo "someone-else ghcr.io/kudoushinnyan/router-tailscale:latest Up" ;;
esac
exit 0
EOS
chmod +x "$TMP/bin/docker"
out="$(sh "$ROOT/tools/tailscale-card/tailscale-card.sh" status)"
case "$out" in *"只报告，不接管"*) ok "非自有容器只报告" ;; *) bad "非自有容器只报告" ;; esac

# --- 外部节点疑似/标注/不用管 ---
export DOCKER_BIN="$TMP/no-docker"
rm -f "$TAILSCALE_START_SCRIPT"
printf 'nas-node\nphone-node\n' > "$TMP/peers.txt"
export TAILSCALE_PEERS_FILE="$TMP/peers.txt"
out="$(sh "$ROOT/tools/tailscale-card/tailscale-card.sh" status)"
case "$out" in *"疑似外部节点"*) ok "疑似外部节点提示" ;; *) bad "疑似外部节点提示" ;; esac
check "annotate 标注" sh "$ROOT/tools/tailscale-card/tailscale-card.sh" annotate nas-node docker
check "dismiss 不用管" sh "$ROOT/tools/tailscale-card/tailscale-card.sh" dismiss phone-node
out="$(sh "$ROOT/tools/tailscale-card/tailscale-card.sh" status)"
case "$out" in *"已标注 docker"*) ok "标注后按标注显示" ;; *) bad "标注后按标注显示" ;; esac
case "$out" in *phone-node*) bad "dismiss 后不再提示" ;; *) ok "dismiss 后不再提示" ;; esac
out="$(sh "$ROOT/tools/tailscale-card/tailscale-card.sh" status --json)"
case "$out" in *'"form":"external"'*) ok "status --json 外部形态" ;; *) bad "status --json 外部形态" ;; esac

# --- 异机自动探测：离线 status --json 样本 ---
cat > "$TMP/status.json" <<'EOS'
{
  "Self": {"HostName": "router-self", "OS": "linux", "TailscaleIPs": ["100.64.0.1"]},
  "Peer": {
    "nodekey:aaa": {"HostName": "nas-node", "OS": "linux", "Version": "1.106.7",
      "TailscaleIPs": ["100.64.0.2"], "ExitNodeOption": true,
      "PrimaryRoutes": ["192.168.1.0/24"], "Online": true},
    "nodekey:bbb": {"HostName": "phone-node", "OS": "android",
      "TailscaleIPs": ["100.64.0.3"], "ExitNodeOption": false, "Online": true},
    "nodekey:ccc": {"HostName": "offline-node", "OS": "linux",
      "TailscaleIPs": ["100.64.0.4"], "ExitNodeOption": true, "Online": false}
  }
}
EOS
out="$(env RUINYAN_ROUTER_STATE="$TMP/state2" TAILSCALE_PEERS_FILE= \
    TAILSCALE_STATUS_JSON_FILE="$TMP/status.json" \
    sh "$ROOT/tools/tailscale-card/tailscale-card.sh" status)"
case "$out" in *"nas-node：疑似外部节点"*"os=linux"*"exit_node=yes"*"routes=yes"*) ok "自动探测线索(系统/出口/路由)" ;; *) bad "自动探测线索(系统/出口/路由)" ;; esac
case "$out" in *phone-node*"os=android"*) ok "自动探测手机节点" ;; *) bad "自动探测手机节点" ;; esac
case "$out" in *offline-node*) bad "离线节点不提示" ;; *) ok "离线节点不提示" ;; esac
case "$out" in *router-self*) bad "本机不算外部节点" ;; *) ok "本机不算外部节点" ;; esac
out="$(env RUINYAN_ROUTER_STATE="$TMP/state2" TAILSCALE_PEERS_FILE= \
    TAILSCALE_STATUS_JSON_FILE="$TMP/status.json" \
    sh "$ROOT/tools/tailscale-card/tailscale-card.sh" status --json)"
case "$out" in *'"clues":"os=linux;version=1.106.7'*) ok "status --json 带线索" ;; *) bad "status --json 带线索" ;; esac
# 自动探测下 annotate/dismiss 仍按节点记住
env RUINYAN_ROUTER_STATE="$TMP/state2" sh "$ROOT/tools/tailscale-card/tailscale-card.sh" annotate nas-node docker >/dev/null
env RUINYAN_ROUTER_STATE="$TMP/state2" sh "$ROOT/tools/tailscale-card/tailscale-card.sh" dismiss phone-node >/dev/null
out="$(env RUINYAN_ROUTER_STATE="$TMP/state2" TAILSCALE_PEERS_FILE= \
    TAILSCALE_STATUS_JSON_FILE="$TMP/status.json" \
    sh "$ROOT/tools/tailscale-card/tailscale-card.sh" status)"
case "$out" in *"已标注 docker"*) ok "自动探测后标注生效" ;; *) bad "自动探测后标注生效" ;; esac
case "$out" in *phone-node*) bad "自动探测后 dismiss 生效" ;; *) ok "自动探测后 dismiss 生效" ;; esac
# SOCKS5 线索探测（假 nc）
printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/nc"; chmod +x "$TMP/bin/nc"
out="$(env RUINYAN_ROUTER_STATE="$TMP/state3" TAILSCALE_PEERS_FILE= \
    TAILSCALE_STATUS_JSON_FILE="$TMP/status.json" TAILSCALE_SOCKS_PROBE=1 NC_BIN="$TMP/bin/nc" \
    sh "$ROOT/tools/tailscale-card/tailscale-card.sh" status)"
case "$out" in *"socks5=open"*) ok "SOCKS5 线索探测" ;; *) bad "SOCKS5 线索探测" ;; esac

# --- 异机自动探测：CLI 不在 PATH，自动找精简版目录与 socket ---
# 假精简版 CLI 放搜索目录，socket 用真 unix socket 文件占位；
# OS 为空串的节点兜底 os=unknown，不显示空。
mkdir -p "$TMP/tsbin"
cat > "$TMP/tsbin/tailscale" <<EOS
#!/bin/sh
case "\$*" in
  *"--socket=$TMP/tailscaled.sock"*"status --json"*)
    cat <<'JSON'
{"Self":{"HostName":"router-self","OS":"linux"},
 "Peer":{"nodekey:x":{"HostName":"mystery-node","OS":"","Version":"",
   "TailscaleIPs":["100.64.0.9"],"ExitNodeOption":false,"Online":true}}}
JSON
    ;;
  *) echo "unexpected args: \$*" >&2; exit 1 ;;
esac
EOS
chmod +x "$TMP/tsbin/tailscale"
python3 -c "import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])" "$TMP/tailscaled.sock" 2>/dev/null \
    || mkfifo "$TMP/tailscaled.sock"
# mkfifo 不是 socket，-S 判断会落空；没有 python3 时跳过 socket 断言只测找 CLI
if [ -S "$TMP/tailscaled.sock" ]; then
    out="$(env RUINYAN_ROUTER_STATE="$TMP/state4" TAILSCALE_PEERS_FILE= TAILSCALE_STATUS_JSON_FILE= \
        TAILSCALE_BIN= TAILSCALE_SEARCH_DIRS="$TMP/tsbin" \
        TAILSCALE_SOCKET_CANDIDATES="$TMP/tailscaled.sock" \
        sh "$ROOT/tools/tailscale-card/tailscale-card.sh" status)"
    case "$out" in *"mystery-node：疑似外部节点"*"os=unknown"*) ok "自动找精简版CLI+socket探测，os空兜底" ;; *) bad "自动找精简版CLI+socket探测，os空兜底" ;; esac
else
    ok "自动找精简版CLI+socket探测，os空兜底 (skip: 无 python3 建 socket)"
fi
# 问 tailscale-start.sh 要 bin_dir：脚本报的目录优先于搜索目录
mkdir -p "$TMP/scriptbin"
cat > "$TMP/scriptbin/tailscale" <<'EOS'
#!/bin/sh
echo '{"Self":{"HostName":"router-self"},"Peer":{"nodekey:y":{"HostName":"script-node","OS":"linux","Online":true,"TailscaleIPs":["100.64.0.10"]}}}'
EOS
chmod +x "$TMP/scriptbin/tailscale"
cat > "$TMP/start-with-bindir.sh" <<EOS
#!/bin/sh
[ "\$1" = "status" ] && [ "\${2:-}" = "--json" ] && echo '{"running":true,"bin_dir":"$TMP/scriptbin"}'
[ "\$1" = "status" ] && [ -z "\${2:-}" ] && echo "running"
exit 0
EOS
out="$(env RUINYAN_ROUTER_STATE="$TMP/state4" TAILSCALE_PEERS_FILE= TAILSCALE_STATUS_JSON_FILE= \
    TAILSCALE_BIN= TAILSCALE_START_SCRIPT="$TMP/start-with-bindir.sh" \
    TAILSCALE_SEARCH_DIRS="$TMP/nonexistent" TAILSCALE_SOCKET_CANDIDATES="$TMP/nonexistent.sock" \
    sh "$ROOT/tools/tailscale-card/tailscale-card.sh" status)"
case "$out" in *"script-node：疑似外部节点"*) ok "从 tailscale-start.sh bin_dir 找 CLI" ;; *) bad "从 tailscale-start.sh bin_dir 找 CLI" ;; esac

# --- SSH 自动恢复：临时目录全流程 ---
mkdir -p "$TMP/etc/dropbear" "$TMP/data/router-ssh"
echo "ssh-rsa AAAATESTKEY test@example" > "$TMP/etc/dropbear/authorized_keys"
echo "fake-host-key" > "$TMP/etc/dropbear/dropbear_rsa_host_key"
check "router-ssh dry-run" env ROUTER_SSH_DIR="$TMP/data/router-ssh" \
    SSH_AUTHORIZED_KEYS_TARGET="$TMP/etc/dropbear/authorized_keys" \
    SSH_HOSTKEY_TARGET_DIR="$TMP/etc/dropbear" \
    sh "$ROOT/tools/router-ssh/install-router-ssh.sh" --dry-run
check "router-ssh 安装" env ROUTER_SSH_DIR="$TMP/data/router-ssh" \
    SSH_AUTHORIZED_KEYS_TARGET="$TMP/etc/dropbear/authorized_keys" \
    SSH_HOSTKEY_TARGET_DIR="$TMP/etc/dropbear" \
    sh "$ROOT/tools/router-ssh/install-router-ssh.sh"
[ -f "$TMP/data/router-ssh/authorized_keys" ] && ok "公钥已备份" || bad "公钥已备份"
# restore --dry-run 只打印不执行：目标内容与存在性都不变
echo "ORIGINAL-CONTENT" > "$TMP/etc/dropbear/authorized_keys"
rm -f "$TMP/etc/dropbear/dropbear_rsa_host_key"
out="$(env ROUTER_SSH_DIR="$TMP/data/router-ssh" \
    SSH_AUTHORIZED_KEYS_TARGET="$TMP/etc/dropbear/authorized_keys" \
    SSH_HOSTKEY_TARGET_DIR="$TMP/etc/dropbear" \
    sh "$ROOT/tools/router-ssh/restore-ssh.sh" --dry-run)"
case "$out" in *"[dry-run] would restore authorized_keys"*) ok "restore dry-run 打印将恢复公钥" ;; *) bad "restore dry-run 打印将恢复公钥" ;; esac
case "$out" in *"[dry-run] would restore host key"*) ok "restore dry-run 打印将恢复主机密钥" ;; *) bad "restore dry-run 打印将恢复主机密钥" ;; esac
[ "$(cat "$TMP/etc/dropbear/authorized_keys")" = "ORIGINAL-CONTENT" ] \
    && ok "restore dry-run 不改已有文件" || bad "restore dry-run 不改已有文件"
[ ! -e "$TMP/etc/dropbear/dropbear_rsa_host_key" ] \
    && ok "restore dry-run 不新建文件" || bad "restore dry-run 不新建文件"
# 模拟重启冲掉 /etc 后恢复
rm -f "$TMP/etc/dropbear/authorized_keys" "$TMP/etc/dropbear/dropbear_rsa_host_key"
check "restore-ssh 恢复" env ROUTER_SSH_DIR="$TMP/data/router-ssh" \
    SSH_AUTHORIZED_KEYS_TARGET="$TMP/etc/dropbear/authorized_keys" \
    SSH_HOSTKEY_TARGET_DIR="$TMP/etc/dropbear" \
    sh "$ROOT/tools/router-ssh/restore-ssh.sh"
[ -f "$TMP/etc/dropbear/authorized_keys" ] && ok "公钥已恢复" || bad "公钥已恢复"
[ -f "$TMP/etc/dropbear/dropbear_rsa_host_key" ] && ok "主机密钥已恢复" || bad "主机密钥已恢复"

# --- 网页管理界面：默认关/登录/接口（离线 CGI 直跑）---
export RUINYAN_ROUTER_CONFIG="$TMP/webconfig"
export RUINYAN_ROUTER_WEB_STATE="$TMP/webstate"
check "web 示例 status" sh "$ROOT/tools/web-ui/web-ui.sh" status
check "管理器 web status" sh "$ROOT/ruinyan-router.sh" web status
if sh "$ROOT/tools/web-ui/web-ui.sh" start >/dev/null 2>&1; then
    bad "web 默认关拒绝启动"
else
    ok "web 默认关拒绝启动"
fi
check "web enable" sh "$ROOT/tools/web-ui/web-ui.sh" enable
# 没设密码 start 时落默认密码 ruinyan（绑公网被拒也已落盘）
env WEB_UI_LAN_IP=8.8.8.8 WEB_UI_TAILNET_IP= sh "$ROOT/tools/web-ui/web-ui.sh" start >/dev/null 2>&1 || true
grep -q "^password_sha256=$(printf 'ruinyan' | sha256sum | awk '{print $1}')$" "$RUINYAN_ROUTER_CONFIG/web-ui.conf" \
    && ok "web 默认密码 ruinyan" || bad "web 默认密码 ruinyan"
check "web set-password" env WEB_UI_PASSWORD=testpass sh "$ROOT/tools/web-ui/web-ui.sh" set-password
# 公网地址拒绝绑定
if env WEB_UI_LAN_IP=8.8.8.8 WEB_UI_TAILNET_IP= sh "$ROOT/tools/web-ui/web-ui.sh" start >/dev/null 2>&1; then
    bad "web 拒绝绑公网地址"
else
    ok "web 拒绝绑公网地址"
fi
API="$ROOT/tools/web-ui/www/cgi-bin/api.sh"
printf 'MemTotal: 262144 kB\nMemAvailable: 131072 kB\n' > "$TMP/meminfo"
printf '1700000000 aa:bb:cc:dd:ee:ff 192.168.1.50 phone-1 01:aa\n' > "$TMP/dhcp.leases"
cgi() { env REQUEST_METHOD="${1:-GET}" QUERY_STRING="${2:-}" CONTENT_LENGTH="${3:-0}" \
    HTTP_COOKIE="${4:-}" PROC_MEMINFO="$TMP/meminfo" DHCP_LEASES="$TMP/dhcp.leases" \
    RUINYAN_DATA_DIR="$TMP" sh "$API"; }
out="$(cgi GET 'action=status')"
case "$out" in *"401"*) ok "web 未登录 401" ;; *) bad "web 未登录 401" ;; esac
out="$(printf 'password=wrong' | cgi POST 'action=login' 14)"
case "$out" in *"401"*) ok "web 错密码 401" ;; *) bad "web 错密码 401" ;; esac
out="$(printf 'password=testpass' | cgi POST 'action=login' 17)"
case "$out" in *"ruinyan_session="*'"ok":true'*) ok "web 登录成功发 cookie" ;; *) bad "web 登录成功发 cookie" ;; esac
token="$(cat "$TMP/webstate/web-session")"
out="$(cgi GET 'action=status' 0 "ruinyan_session=$token")"
case "$out" in *'"mem_total_kb":262144'*'phone-1'*) ok "web 状态含内存与在线设备" ;; *) bad "web 状态含内存与在线设备" ;; esac
out="$(cgi GET 'action=tools' 0 "ruinyan_session=$token")"
case "$out" in *'"router_ssh"'*) ok "web 工具页接口" ;; *) bad "web 工具页接口" ;; esac
out="$(cgi GET 'action=config' 0 "ruinyan_session=$token")"
case "$out" in *'"placeholder":true'*) ok "web 配置页占位" ;; *) bad "web 配置页占位" ;; esac
out="$(printf 'cmd=update' | cgi POST 'action=tailscale' 10 "ruinyan_session=$token")"
case "$out" in *"400"*) ok "web 更新须确认" ;; *) bad "web 更新须确认" ;; esac
out="$(printf 'cmd=rm%%20-rf' | cgi POST 'action=tailscale' 12 "ruinyan_session=$token")"
case "$out" in *"400"*) ok "web 拒绝自由命令" ;; *) bad "web 拒绝自由命令" ;; esac
grep -q 'data-i18n="login"' "$ROOT/tools/web-ui/www/index.html" && ok "web 静态页中文兜底骨架" || bad "web 静态页中文兜底骨架"
if grep -q 'JSON.stringify(s' "$ROOT/tools/web-ui/www/index.html"; then
    bad "web 状态卡片排版不露 JSON"
else
    ok "web 状态卡片排版不露 JSON"
fi
python3 -c "import json,sys; json.load(open(sys.argv[1])); json.load(open(sys.argv[2]))" \
    "$ROOT/tools/web-ui/www/lang/en.json" "$ROOT/tools/web-ui/www/lang/ja.json" \
    && ok "web 语言包 JSON 合法" || bad "web 语言包 JSON 合法"


echo "selftest: $PASS passed, $FAIL failed"
[ "$FAIL" = "0" ]
