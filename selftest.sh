#!/bin/sh
# 离线自测：假 docker + 假 tailscale-start.sh + 临时目录，
# 不碰真机、不联网。README 示例命令原样跑一遍。
set -u
ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT" || exit 1  # 后面大量相对路径检查，cwd 不在仓根会假 FAIL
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
# 原生卸载转发脚本（保留配置默认 / 卸干净二次确认），逻辑在脚本一份
export DOCKER_BIN="$TMP/no-docker"
out="$(sh "$ROOT/tools/tailscale-card/tailscale-card.sh" uninstall)"
case "$out" in *"forwarded: uninstall --keep-config --yes"*) ok "原生卸载默认保留配置转发" ;; *) bad "原生卸载默认保留配置转发" ;; esac
out="$(sh "$ROOT/tools/tailscale-card/tailscale-card.sh" uninstall --with-state --confirm-delete-state)"
case "$out" in *"forwarded: uninstall --with-state --confirm-delete-state --yes"*) ok "原生卸干净转发" ;; *) bad "原生卸干净转发" ;; esac

# --- 更新部分成功不误报失败 + 确认结果透传不再重查 ---
cat > "$TAILSCALE_START_SCRIPT" <<'EOS'
#!/bin/sh
echo "$1" >> "$TS_CALLS"
case "$1" in
  check-update) cat "$TS_CHK" ;;
  self-update) [ "$(cat "$TS_MODE")" = "script-fail" ] && exit 1; exit 0 ;;
  update) [ "$(cat "$TS_MODE")" = "bin-fail" ] && exit 1; exit 0 ;;
esac
exit 0
EOS
chmod +x "$TAILSCALE_START_SCRIPT"
export TS_CALLS="$TMP/ts-calls" TS_CHK="$TMP/ts-chk" TS_MODE="$TMP/ts-mode"
CARD="$ROOT/tools/tailscale-card/tailscale-card.sh"
# 部分成功：脚本有新版更新成功、本体没查到 -> ok true
echo ok > "$TS_MODE"; : > "$TS_CALLS"
printf '%s\n' '{"status":"unknown","current":"1.0","latest":"","script_current":"1.3.3","script_latest":"1.6.2","script_update_available":true}' > "$TS_CHK"
out="$(sh "$CARD" update --yes --json)"; rc=$?
case "$out" in *'"ok":true'*'"bin":"unknown"'*'"script":"updated"'*) [ $rc = 0 ] && ok "部分成功不报失败" || bad "部分成功不报失败" ;; *) bad "部分成功不报失败: $out" ;; esac
# 全失败：脚本更新失败、本体没查到 -> ok false
echo script-fail > "$TS_MODE"
out="$(sh "$CARD" update --yes --json)"; rc=$?
case "$out" in *'"ok":false'*'"script":"failed"'*) [ $rc != 0 ] && ok "全失败报失败" || bad "全失败报失败" ;; *) bad "全失败报失败: $out" ;; esac
# 全成功：两者都最新 -> ok true
echo ok > "$TS_MODE"
printf '%s\n' '{"status":"up_to_date","current":"1.0","latest":"1.0","script_current":"1.6.2","script_latest":"1.6.2","script_update_available":false}' > "$TS_CHK"
out="$(sh "$CARD" update --yes --json)"; rc=$?
case "$out" in *'"ok":true'*'"bin":"latest"'*'"script":"latest"'*) [ $rc = 0 ] && ok "全最新报成功" || bad "全最新报成功" ;; *) bad "全最新报成功: $out" ;; esac
# 确认透传：带 checked 参数执行不再查版本，本体已知最新显示 latest
: > "$TS_CALLS"
out="$(sh "$CARD" update --yes --json --checked-bin-status=up_to_date --checked-cur=1.0 --checked-lat=1.0 --checked-scur=1.3.3 --checked-slat=1.6.2 --checked-script-avail=true)"; rc=$?
case "$out" in *'"ok":true'*'"bin":"latest"'*'"script":"updated"'*) ok "确认透传本体最新" ;; *) bad "确认透传本体最新: $out" ;; esac
if grep -q check-update "$TS_CALLS"; then bad "确认透传不再重查"; else ok "确认透传不再重查"; fi
# 前端/api 透传与文案口径：带回 checked、本体没查到不派稍后再查的活
grep -q 'checked_bin_status' "$ROOT/tools/web-ui/www/index.html" && grep -q 'checked_bin_status' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && ok "前端与接口透传确认结果" || bad "前端与接口透传确认结果"
grep -q 'binUnknown:"本体：版本没查到。"' "$ROOT/tools/web-ui/www/index.html" \
  && ok "本体没查到文案不派活" || bad "本体没查到文案不派活"
# 还原假脚本供后面用例
cat > "$TAILSCALE_START_SCRIPT" <<'EOS'
#!/bin/sh
echo "forwarded: $*"
[ "$1" = "status" ] && [ "${2:-}" = "--json" ] && echo '{"running":true}'
exit 0
EOS
chmod +x "$TAILSCALE_START_SCRIPT"
export DOCKER_BIN="$TMP/bin/docker"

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
export RUINYAN_CRONTAB_FILE="$TMP/crontab-web"
check "web 示例 status" sh "$ROOT/tools/web-ui/web-ui.sh" status
check "管理器 web status" sh "$ROOT/ruinyan-router.sh" web status
if sh "$ROOT/tools/web-ui/web-ui.sh" start >/dev/null 2>&1; then
    bad "web 默认关拒绝启动"
else
    ok "web 默认关拒绝启动"
fi
out="$(env WEB_UI_LAN_IP=192.168.1.1 sh "$ROOT/tools/web-ui/web-ui.sh" enable)"
case "$out" in *"http://ruinyan.home:18080/"*"http://192.168.1.1:18080/"*) ok "web enable 写入 ruinyan.home 并显示完整地址" ;; *) bad "web enable 写入 ruinyan.home 并显示完整地址" ;; esac
grep -q '^192.168.1.1 ruinyan.home # RuiNyanRouter$' "$RUINYAN_ROUTER_CONFIG/hosts" \
    && ok "web enable 映射进我们自己的 hosts" || bad "web enable 映射进我们自己的 hosts"
# 没设密码 start 时落默认密码 ruinyan（绑公网被拒也已落盘）
env WEB_UI_LAN_IP=8.8.8.8 WEB_UI_TAILNET_IP= sh "$ROOT/tools/web-ui/web-ui.sh" start >/dev/null 2>&1 || true
grep -q "^password_sha256=$(printf 'ruinyan' | sha256sum | awk '{print $1}')$" "$RUINYAN_ROUTER_CONFIG/web-ui.conf" \
    && ok "web 默认密码 ruinyan" || bad "web 默认密码 ruinyan"
# api.sh 执行位自愈：手动覆盖丢成 644 后 tick 补回 755，父目录同理
mkdir -p "$TMP/webheal/www/cgi-bin"
cp "$ROOT/tools/web-ui/web-ui.sh" "$TMP/webheal/web-ui.sh"
cp "$ROOT/tools/web-ui/www/cgi-bin/api.sh" "$TMP/webheal/www/cgi-bin/api.sh"
chmod 644 "$TMP/webheal/www/cgi-bin/api.sh"; chmod 700 "$TMP/webheal/www"
sh "$TMP/webheal/web-ui.sh" tick
[ -x "$TMP/webheal/www/cgi-bin/api.sh" ] && ok "web tick 自愈 api.sh 执行位" || bad "web tick 自愈 api.sh 执行位"
case "$(stat -c %a "$TMP/webheal/www" 2>/dev/null)" in *1|*3|*5|*7) ok "web tick 自愈 www 目录穿越位" ;; *) bad "web tick 自愈 www 目录穿越位" ;; esac
grep -q 'RuiNyanRouter tool:web-ui' "$RUINYAN_CRONTAB_FILE" && ok "web enable 挂自愈 tick cron" || bad "web enable 挂自愈 tick cron"
check "web set-password" env WEB_UI_PASSWORD=testpass sh "$ROOT/tools/web-ui/web-ui.sh" set-password
# 公网地址拒绝绑定
if env WEB_UI_LAN_IP=8.8.8.8 WEB_UI_TAILNET_IP= sh "$ROOT/tools/web-ui/web-ui.sh" start >/dev/null 2>&1; then
    bad "web 拒绝绑公网地址"
else
    ok "web 拒绝绑公网地址"
fi
API="$ROOT/tools/web-ui/www/cgi-bin/api.sh"
printf 'MemTotal: 262144 kB\nMemAvailable: 131072 kB\n' > "$TMP/meminfo"
printf '1700000000 3c:07:54:11:22:33 192.168.1.50 phone-1 01:aa\n1700000000 02:2e:cb:44:55:66 192.168.1.51 * 01:bb\n1700000000 64:09:80:77:88:99 192.168.1.52 * 01:cc\n1700000000 00:11:22:33:44:55 192.168.1.53 * 01:dd\n' > "$TMP/dhcp.leases"
printf 'IP address       HW type     Flags       HW address            Mask     Device\n192.168.1.60     0x1         0x2         b8:27:eb:aa:bb:cc     *        br-lan\n192.168.1.50     0x1         0x2         3c:07:54:11:22:33     *        br-lan\n192.168.1.61     0x1         0x0         00:00:00:00:00:00     *        br-lan\n' > "$TMP/arp"
printf '*/5 * * * * system-job\n' > "$TMP/crontab"
# 假 busybox timeout：只认 -t 秒（真机语法，防接口写死 GNU 形式）
cat > "$TMP/bin/timeout" <<'EOS'
#!/bin/sh
[ "$1" = "-t" ] || { echo "timeout: can't execute '$1'" >&2; exit 1; }
shift 2; exec "$@"
EOS
chmod +x "$TMP/bin/timeout"
cgi() { env REQUEST_METHOD="${1:-GET}" QUERY_STRING="${2:-}" CONTENT_LENGTH="${3:-0}" \
    HTTP_COOKIE="${4:-}" PROC_MEMINFO="$TMP/meminfo" DHCP_LEASES="$TMP/dhcp.leases" ARP_FILE="$TMP/arp" \
    RUINYAN_DATA_DIR="$TMP" RUINYAN_CRONTAB_FILE="$TMP/crontab" \
    RUINYAN_ROUTER_STATE="$TMP/toolstate" PATH="$TMP/bin:$PATH" sh "$API"; }
out="$(cgi GET 'action=status')"
case "$out" in *"401"*) ok "web 未登录 401" ;; *) bad "web 未登录 401" ;; esac
out="$(printf 'password=wrong' | cgi POST 'action=login' 14)"
case "$out" in *"401"*) ok "web 错密码 401" ;; *) bad "web 错密码 401" ;; esac
out="$(printf 'password=testpass' | cgi POST 'action=login' 17)"
case "$out" in *"ruinyan_session="*'"ok":true'*) ok "web 登录成功发 cookie" ;; *) bad "web 登录成功发 cookie" ;; esac
token="$(printf '%s' "$out" | sed -n 's/.*ruinyan_session=\([^;]*\).*/\1/p')"
out="$(cgi GET 'action=status' 0 "ruinyan_session=$token")"
case "$out" in *'"mem_total_kb":262144'*'phone-1'*) ok "web 状态含内存与在线设备" ;; *) bad "web 状态含内存与在线设备" ;; esac
case "$out" in *'"name":"未知设备（随机MAC）","name_kind":"random"'*) ok "web 设备名随机MAC兜底" ;; *) bad "web 设备名随机MAC兜底" ;; esac
case "$out" in *'"name":"Xiaomi 设备","name_kind":"vendor","vendor":"Xiaomi"'*) ok "web 设备名厂商兜底" ;; *) bad "web 设备名厂商兜底" ;; esac
case "$out" in *'"name":"未知设备","name_kind":"unknown"'*) ok "web 设备名未知兜底不留空" ;; *) bad "web 设备名未知兜底不留空" ;; esac
case "$out" in *'"name":"Raspberry Pi 设备"'*'"source":"arp"'*) ok "web ARP 设备并入" ;; *) bad "web ARP 设备并入" ;; esac
case "$out" in *'"name":"*"'*) bad "web 设备名不出现星号" ;; *) ok "web 设备名不出现星号" ;; esac
out="$(cgi GET 'action=tools' 0 "ruinyan_session=$token")"
case "$out" in *'"router_ssh"'*) ok "web 工具页接口" ;; *) bad "web 工具页接口" ;; esac
# 工具三类：manual 纯手动直给操作、hybrid 手动直达+定时开关、switch 真常驻未启用只给启用
for _tid in net-monitor device-watch wol config-backup power-notify temp-alert \
    exposure-audit firmware-ssh-check wifi-qr channel-scan traffic-stats \
    device-control ddns dns-filter speedtest topology file-share guest-portal \
    mqtt pxe guest-ssid custom-scripts udp-relay port-forward scheduled-reboot log-viewer firmware-api router-ssh; do
    case "$out" in *"\"id\":\"$_tid\""*) ;; *) bad "web 工具页含 $_tid" ;; esac
done
ok "web 工具页全部 30 个工具露面（含 Tailscale 卡）"
case "$out" in *'"id":"net-monitor","kind":"hybrid","present":true,"enabled":false'*)
    ok "web 混合工具定时关 enabled=false" ;; *) bad "web 混合工具定时关 enabled=false" ;; esac
case "$out" in *'"id":"task-manager","kind":"manual"'*) _k1=1;; *) _k1=0;; esac
case "$out" in *'"id":"clash-card","kind":"switch"'*) _k2=1;; *) _k2=0;; esac
[ "$_k1$_k2" = 11 ] && ok "web 三类分类 task-manager手动 clash常驻" || bad "web 三类分类 task-manager手动 clash常驻"
case "$out" in *'"id":"wol","kind":"manual","present":true,"enabled":true'*)
    ok "web 手动工具无需启用" ;; *) bad "web 手动工具无需启用" ;; esac
grep -q 'hasAll=it.id==="mihoyo-helper-group"' tools/web-ui/www/index.html \
    && grep -q 'data-all-op' tools/web-ui/www/index.html \
    && grep -q 'op+"-all"' tools/web-ui/www/index.html \
    && ok "web 米哈游全部tab共同操作寒霜无全部" || bad "web 米哈游全部tab共同操作寒霜无全部"
grep -q 'extras:\["extras","opkg"\]' tools/web-ui/www/index.html \
    && ! grep -q '"speedtest","opkg","cron-manager"' tools/web-ui/www/index.html \
    && grep -q 'data-objects' tools/web-ui/www/index.html && ! grep -q 'data-act-exec' tools/web-ui/www/index.html \
    && ok "web opkg在软件包页/对象列表对话框/无下拉执行" || bad "web opkg软件包页直觉化"
grep -q 'argKey' tools/web-ui/www/index.html \
    && grep -q 'startsWith("@")' tools/web-ui/www/index.html \
    && ! grep -q '(x\[3\]||\[\]).join' tools/web-ui/www/index.html \
    && ok "web @toggle+@act卡不抛错整页（led/backup）" || bad "web @toggle+@act卡不抛错整页"
grep -q 'ouiLookup' tools/web-ui/www/index.html \
    && grep -q 'wireshark.org/download/automated/data/manuf.gz' tools/web-ui/www/index.html \
    && grep -q 'rr-oui' tools/web-ui/www/index.html \
    && ok "web MAC厂商OUI浏览器本地库" || bad "web MAC厂商OUI浏览器本地库"
grep -q 'shortName' tools/web-ui/www/index.html && grep -q '\[36,28,24\]' tools/web-ui/www/index.html \
    && ok "tab短名+OUI掩码最长匹配" || bad "tab短名+OUI掩码最长匹配"
grep -q 'data-group-tab' tools/web-ui/www/index.html \
    && grep -q '__groupTab' tools/web-ui/www/index.html \
    && ok "web 合并卡选项卡一次只显一分区" || bad "web 合并卡选项卡一次只显一分区"
grep -q 'it.kind==="hybrid"' tools/web-ui/www/index.html \
    && grep -q 'enableTimer' tools/web-ui/www/index.html \
    && ok "web 前端混合类直达+定时开关" || bad "web 前端混合类直达+定时开关"
out="$(printf 'tool=net-monitor&op=check' | cgi POST 'action=tool' 25 "ruinyan_session=$token")"
case "$out" in *'先启用'*) bad "web 混合工具未开定时手动可跑" ;; *) ok "web 混合工具未开定时手动可跑" ;; esac
out="$(printf 'tool=mqtt&op=start' | cgi POST 'action=tool' 25 "ruinyan_session=$token")"
case "$out" in *'400'*'先启用'*) ok "web 真常驻未启用拒绝操作" ;; *) bad "web 真常驻未启用拒绝操作" ;; esac
out="$(printf 'tool=guest-portal&op=enable' | cgi POST 'action=tool' 27 "ruinyan_session=$token")"
case "$out" in *'400'*'要确认'*) ok "web 实验工具启用须确认" ;; *) bad "web 实验工具启用须确认" ;; esac
out="$(printf 'tool=net-monitor&op=enable' | cgi POST 'action=tool' 26 "ruinyan_session=$token")"
case "$out" in *'"ok":true'*'定时已挂 cron'*) ok "web 启用工具并挂 cron" ;; *) bad "web 启用工具并挂 cron" ;; esac
grep -q 'RuiNyanRouter tool:net-monitor' "$TMP/crontab" \
    && grep -q '^*/5 \* \* \* \* system-job$' "$TMP/crontab" \
    && ok "web cron 只加标记行保留系统行" || bad "web cron 只加标记行保留系统行"
out="$(cgi GET 'action=tools' 0 "ruinyan_session=$token")"
case "$out" in *'"id":"net-monitor","kind":"hybrid","present":true,"enabled":true,"cron":true'*)
    ok "web 混合工具开定时显示状态与cron" ;; *) bad "web 混合工具开定时显示状态与cron" ;; esac
out="$(printf 'tool=device-watch&op=enable' | cgi POST 'action=tool' 27 "ruinyan_session=$token")"
out="$(printf 'tool=device-watch&op=list' | cgi POST 'action=tool' 25 "ruinyan_session=$token")"
case "$out" in *'"ok":true'*) ok "web 已启用工具可操作" ;; *) bad "web 已启用工具可操作" ;; esac
out="$(printf 'tool=net-monitor&op=disable' | cgi POST 'action=tool' 27 "ruinyan_session=$token")"
case "$out" in *'"ok":true'*'cron 行已摘'*) ok "web 关闭工具摘 cron" ;; *) bad "web 关闭工具摘 cron" ;; esac
if grep -q 'RuiNyanRouter tool:net-monitor' "$TMP/crontab"; then
    bad "web 关闭后 cron 行没了"
else
    ok "web 关闭后 cron 行没了"
fi
grep -q '^*/5 \* \* \* \* system-job$' "$TMP/crontab" \
    && ok "web 摘 cron 不动系统行" || bad "web 摘 cron 不动系统行"
out="$(printf 'tool=topology&op=view' | cgi POST 'action=tool' 21 "ruinyan_session=$token")"
case "$out" in *'"ok":true'*) ok "web 手动工具直接操作" ;; *) bad "web 手动工具直接操作" ;; esac
# WiFi 二维码网页：生成给令牌链接不回路径，卡片出码图+打开+复制
export WIFI_SSID=ExampleWiFi WIFI_PASSWORD=example-password
out="$(printf 'tool=wifi-qr&op=generate' | cgi POST 'action=tool' 24 "ruinyan_session=$token")"
case "$out" in *'"ok":true'*'"share_path":"cgi-bin/api.sh?action=wifi-qr&token='*)
    ok "web wifi-qr 生成给分享链接" ;; *) bad "web wifi-qr 生成给分享链接" ;; esac
case "$out" in *wifi-qr.html*) bad "web wifi-qr 生成不回文件路径";; *) ok "web wifi-qr 生成不回文件路径";; esac
wifi_tok="$(printf '%s' "$out" | sed -n 's/.*token=\([0-9a-f]*\).*/\1/p')"
out="$(cgi GET 'action=tools' 0 "ruinyan_session=$token")"
case "$out" in *"share_path=cgi-bin/api.sh?action=wifi-qr&token=$wifi_tok"*)
    ok "web wifi-qr 卡片带分享链接" ;; *) bad "web wifi-qr 卡片带分享链接" ;; esac
out="$(cgi GET "action=wifi-qr&token=$wifi_tok")"
case "$out" in *'text/html'*ExampleWiFi*'<svg'*) ok "web wifi-qr 令牌链接打开分享页";; *) bad "web wifi-qr 令牌链接打开分享页";; esac
out="$(cgi GET 'action=wifi-qr&token=deadbeefdeadbeefdeadbeef')"
case "$out" in *401*) ok "web wifi-qr 坏令牌拒绝";; *) bad "web wifi-qr 坏令牌拒绝";; esac
out="$(cgi GET 'action=wifi-qr-svg' 0 "ruinyan_session=$token")"
case "$out" in *'image/svg+xml'*'<svg'*) ok "web wifi-qr 登录后码图 SVG";; *) bad "web wifi-qr 登录后码图 SVG";; esac
out="$(cgi GET 'action=wifi-qr-svg')"
case "$out" in *401*) ok "web wifi-qr 码图未登录拒绝";; *) bad "web wifi-qr 码图未登录拒绝";; esac
grep -q 'wifi-qr-img' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'wifi-share-url' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'data-copy-target' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"wifiShareLink"' "$ROOT/tools/web-ui/www/lang/en.json" \
    && ok "web wifi-qr 卡片图+打开+复制四语" || bad "web wifi-qr 卡片图+打开+复制四语"
unset WIFI_SSID WIFI_PASSWORD
out="$(printf 'tool=nope&op=enable' | cgi POST 'action=tool' 19 "ruinyan_session=$token")"
case "$out" in *'400'*) ok "web 未知工具拒绝" ;; *) bad "web 未知工具拒绝" ;; esac
out="$(printf 'tool=wol&op=rm%%20-rf' | cgi POST 'action=tool' 20 "ruinyan_session=$token")"
case "$out" in *'400'*) ok "web 工具操作白名单拒绝自由命令" ;; *) bad "web 工具操作白名单拒绝自由命令" ;; esac
# 官方设置不复刻：无 WiFi 顶层页、WiFi 工具并入网络、官方跳转按 hostname 去端口、写接口白名单已撤
grep -q 'id="official-ui-link"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"http://"+location.hostname+"/"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'network:\["wifi-qr","connections","traffic-stats","net-monitor"' "$ROOT/tools/web-ui/www/index.html" \
    && ! grep -q 'page-wifi' "$ROOT/tools/web-ui/www/index.html" \
    && ! grep -q '"wifi-settings"' "$ROOT/tools/web-ui/www/index.html" \
    && ! grep -q '"network-settings"' "$ROOT/tools/web-ui/www/index.html" \
    && ! grep -q 'wifi-settings:' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
    && ! grep -q 'network-settings:' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
    && grep -q '"officialUi"' "$ROOT/tools/web-ui/www/lang/en.json" \
    && grep -q '"officialUi"' "$ROOT/tools/web-ui/www/lang/ja.json" \
    && grep -q '"officialUi"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && ok "web 官方设置不复刻 WiFi并入网络 官方跳转四语" || bad "web 官方设置不复刻 WiFi并入网络 官方跳转四语"
grep -q 'TOOL_META' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'data-op="enable"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"tool-device-control"' "$ROOT/tools/web-ui/www/lang/en.json" \
    && grep -q '"desc-pxe"' "$ROOT/tools/web-ui/www/lang/ja.json" \
    && grep -q '"enableTool"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && ok "web 工具卡片与四语词条齐" || bad "web 工具卡片与四语词条齐"
grep -q 'data-tool-card' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'showToolOut(tid' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'placeToolOut()' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'positionToolOut(anchor||findToolAnchor())' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '#tool-out-card{position:absolute' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'Math.min(760' "$ROOT/tools/web-ui/www/index.html" \
    && ! grep -q 'tool-cell' "$ROOT/tools/web-ui/www/index.html" \
    && ! grep -q '#tool-out-card{grid-column:1/-1' "$ROOT/tools/web-ui/www/index.html" \
    && ! grep -q 'margin:12px;align-items:start' "$ROOT/tools/web-ui/www/index.html" \
    && ! grep -q 'tool-out-card.*scrollIntoView\|outCard.scrollIntoView' "$ROOT/tools/web-ui/www/index.html" \
    && ok "web 工具日志框悬浮锚卡片不进网格不变小网格等高" || bad "web 工具日志框悬浮锚卡片不进网格不变小网格等高"
grep -q 'head.addEventListener("pointerdown"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'head.setPointerCapture(e.pointerId)' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'toolOutState.pos={left:' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'if(toolOutState.pos){' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'visible:true,pos:null' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'head.addEventListener("dblclick"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'touch-action:none' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"dragLogHint"' "$ROOT/tools/web-ui/www/lang/en.json" \
    && grep -q '"dragLogHint"' "$ROOT/tools/web-ui/www/lang/ja.json" \
    && grep -q '"dragLogHint"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && ok "web 工具日志框可拖动保留跟随双击回锚四语" || bad "web 工具日志框可拖动保留跟随双击回锚四语"
# 日志框终端：默认关拒绝跑、开启无确认拒绝、确认开启后能跑、关掉再拒绝
out="$(cgi GET 'action=terminal-state' 0 "ruinyan_session=$token")"
case "$out" in *'"enabled":false'*) ok "web 终端默认关" ;; *) bad "web 终端默认关" ;; esac
_body='cmd=echo%20hi'
out="$(printf '%s' "$_body" | cgi POST 'action=terminal-run' "${#_body}" "ruinyan_session=$token")"
case "$out" in *'403'*'终端未开启'*) ok "web 终端关时拒绝跑命令" ;; *) bad "web 终端关时拒绝跑命令" ;; esac
_body='enabled=1'
out="$(printf '%s' "$_body" | cgi POST 'action=terminal-set' "${#_body}" "ruinyan_session=$token")"
case "$out" in *'400'*'要先确认'*) ok "web 终端开启无确认拒绝" ;; *) bad "web 终端开启无确认拒绝" ;; esac
_body='enabled=1&confirm=1'
out="$(printf '%s' "$_body" | cgi POST 'action=terminal-set' "${#_body}" "ruinyan_session=$token")"
case "$out" in *'"enabled":true'*) ok "web 终端确认后开启" ;; *) bad "web 终端确认后开启" ;; esac
_body='cmd=echo%20term-ok'
out="$(printf '%s' "$_body" | cgi POST 'action=terminal-run' "${#_body}" "ruinyan_session=$token")"
case "$out" in *'"rc":0'*'term-ok'*) ok "web 终端开启后跑命令回输出" ;; *) bad "web 终端开启后跑命令回输出" ;; esac
_body='enabled=0'
out="$(printf '%s' "$_body" | cgi POST 'action=terminal-set' "${#_body}" "ruinyan_session=$token")"
case "$out" in *'"enabled":false'*) ok "web 终端可关掉" ;; *) bad "web 终端可关掉" ;; esac
grep -q 'id="term-input"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'confirm(dict.terminalConfirm)' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"terminalConfirm"' "$ROOT/tools/web-ui/www/lang/en.json" \
    && grep -q '"terminalConfirm"' "$ROOT/tools/web-ui/www/lang/ja.json" \
    && grep -q '"terminalConfirm"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && ok "web 终端输入行确认开启四语" || bad "web 终端输入行确认开启四语"
# API标注：未启用也给 routes detail、相关卡片只标API不标兼容、未启用可 check/切模式
out="$(cgi GET 'action=tools' 0 "ruinyan_session=$token")"
case "$out" in *'"id":"firmware-api"'*'routes: devices='*)
    ok "web firmware-api 未启用也给routes" ;; *) bad "web firmware-api 未启用也给routes" ;; esac
_body='tool=firmware-api&op=check'
out="$(printf '%s' "$_body" | cgi POST 'action=tool' "${#_body}" "ruinyan_session=$token")"
case "$out" in *'"ok":true'*'route='*) ok "web firmware-api 未启用可check看标注" ;; *) bad "web firmware-api 未启用可check看标注" ;; esac
grep -q 'parseFwRoutes(t.items' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'FW_ROUTE_TOOLS' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'route-chips' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"featDevices"' "$ROOT/tools/web-ui/www/lang/en.json" \
    && ! grep -q 'route-compat\|routeNone' "$ROOT/tools/web-ui/www/index.html" \
    && ok "web 相关工具卡片只挂API徽标不标兼容" || bad "web 相关工具卡片只挂API徽标不标兼容"
# 设备名补齐：别名改名/UCI静态名/ethers/WiFi连接与信号（假 iwinfo/uci）
cat > "$TMP/bin/iwinfo" <<'EOS'
#!/bin/sh
if [ $# -eq 0 ]; then echo "wl0 ESSID: x"; echo "wl1 ESSID: y"; exit 0; fi
if [ "$1" = "wl0" ]; then
  printf 'ifname: wl0\nchannel: 44\nCLIENT_MAC |PHY|SECU|RSSI|NOISE|SNR|RX_RATE|a|b|c|d|TX_RATE|e|f|g|h|IDLE|MBAND|CONN_T|MAX\n'
  printf '3c:07:54:11:22:33 ax WPA2 -49 -95 46 175.0 0 0 0 0 1921.0 0 0 0 0 0 0 3600 2401\n'
elif [ "$1" = "wl1" ]; then
  printf '64:09:80:77:88:99  -61 dBm / -95 dBm (SNR 34)  120 ms ago\n'
fi
EOS
cat > "$TMP/bin/uci" <<'EOS'
#!/bin/sh
if [ "$2" = "show" ] && [ "$3" = "dhcp" ]; then
  echo "dhcp.@host[0].mac='00:11:22:33:44:55'"
  echo "dhcp.@host[0].name='nas-box'"
fi
EOS
chmod +x "$TMP/bin/iwinfo" "$TMP/bin/uci"
printf 'b8:27:eb:aa:bb:cc pi-box\n' > "$TMP/ethers"
export ETHERS_FILE="$TMP/ethers" HOSTS_SYS_FILE="$TMP/no-hosts"
_body='mac=02%3A2e%3Acb%3A44%3A55%3A66&name=My%20Phone'
out="$(printf '%s' "$_body" | cgi POST 'action=device-rename' "${#_body}" "ruinyan_session=$token")"
case "$out" in *'"ok":true'*'My Phone'*) ok "web 设备改名落别名" ;; *) bad "web 设备改名落别名" ;; esac
out="$(cgi GET 'action=status' 0 "ruinyan_session=$token")"
case "$out" in *'"name":"My Phone","name_kind":"alias"'*) ok "web 设备名别名优先于随机MAC" ;; *) bad "web 设备名别名优先于随机MAC" ;; esac
case "$out" in *'"name":"nas-box","name_kind":"static"'*) ok "web 设备名UCI静态租约名" ;; *) bad "web 设备名UCI静态租约名" ;; esac
case "$out" in *'"name":"pi-box","name_kind":"ethers"'*) ok "web 设备名ethers" ;; *) bad "web 设备名ethers" ;; esac
case "$out" in *'"connection":"wifi-5g","signal_dbm":-49'*) ok "web 设备WiFi频段与信号" ;; *) bad "web 设备WiFi频段与信号" ;; esac
out="$(env DHCP_LEASES="$TMP/dhcp.leases" PROC_NET_ARP="$TMP/arp" UCI_BIN="$TMP/bin/uci" ETHERS_FILE="$TMP/ethers" sh "$ROOT/tools/device-watch/device-watch.sh" list)"
case "$out" in *'My Phone'*) case "$out" in *'nas-box'*) ok "device-watch 列表用别名与静态名" ;; *) bad "device-watch 列表用别名与静态名" ;; esac ;; *) bad "device-watch 列表用别名与静态名" ;; esac
_body='mac=02%3A2e%3Acb%3A44%3A55%3A66&hidden=1'
out="$(printf '%s' "$_body" | cgi POST 'action=device-hide' "${#_body}" "ruinyan_session=$token")"
case "$out" in *'"hidden":true'*) ok "web 设备可隐藏" ;; *) bad "web 设备可隐藏" ;; esac
out="$(cgi GET 'action=status' 0 "ruinyan_session=$token")"
case "$out" in *'"name":"My Phone"'*'"hidden":true'*) ok "web 隐藏设备状态回显" ;; *) bad "web 隐藏设备状态回显" ;; esac
_body='mac=02%3A2e%3Acb%3A44%3A55%3A66&hidden=0'
out="$(printf '%s' "$_body" | cgi POST 'action=device-hide' "${#_body}" "ruinyan_session=$token")"
case "$out" in *'"hidden":false'*) ok "web 设备可取消隐藏" ;; *) bad "web 设备可取消隐藏" ;; esac
rm -f "$TMP/bin/iwinfo" "$TMP/bin/uci"
unset ETHERS_FILE HOSTS_SYS_FILE
out="$(cgi GET 'action=config' 0 "ruinyan_session=$token")"
case "$out" in *'"placeholder":false'*'"password_is_default":false'*) ok "web 配置页实装（非占位）" ;; *) bad "web 配置页实装（非占位）" ;; esac
# 端口：配置页改端口（合法落盘/非法拒绝），改回默认
out="$(printf 'port=18099' | cgi POST 'action=set-port' 10 "ruinyan_session=$token")"
case "$out" in *'"ok":true'*'"port":18099'*) ok "web 配置页改端口" ;; *) bad "web 配置页改端口" ;; esac
out="$(printf 'port=80' | cgi POST 'action=set-port' 7 "ruinyan_session=$token")"
case "$out" in *'"ok":false'*) ok "web 改端口拒绝低端口" ;; *) bad "web 改端口拒绝低端口" ;; esac
check "web set-port 示例" sh "$ROOT/tools/web-ui/web-ui.sh" set-port 18080
# 端口冲突：假 netstat 报 18080/18081 被占，假 uhttpd 记录绑定，
# start 应顺延到 18082 并明说实际端口，配置端口不变
cat > "$TMP/bin/netstat" <<'EOS'
#!/bin/sh
for p in $FAKE_OCCUPIED; do
    echo "tcp        0      0 192.168.1.1:$p        0.0.0.0:*               LISTEN"
done
EOS
cat > "$TMP/bin/uhttpd" <<'EOS'
#!/bin/sh
echo "uhttpd $*" >> "${UHTTPD_LOG:?}"
exit 0
EOS
chmod +x "$TMP/bin/netstat" "$TMP/bin/uhttpd"
export UHTTPD_LOG="$TMP/uhttpd.log"; : > "$UHTTPD_LOG"
out="$(env PATH="$TMP/bin:$PATH" FAKE_OCCUPIED='18080 18081' \
    WEB_UI_LAN_IP=192.168.1.1 WEB_UI_TAILNET_IP= \
    sh "$ROOT/tools/web-ui/web-ui.sh" start 2>&1)"
case "$out" in *"18080 被占用"*"顺延到空闲端口 18082"*"实际端口 18082"*) ok "web 端口被占顺延并明说实际端口" ;; *) bad "web 端口被占顺延并明说实际端口" ;; esac
case "$out" in *"http://ruinyan.home:18082/"*"http://192.168.1.1:18082/"*) ok "web start 按实际端口显示完整地址" ;; *) bad "web start 按实际端口显示完整地址" ;; esac
grep -q '192.168.1.1:18082' "$UHTTPD_LOG" \
    && ok "web 顺延后绑实际端口" || bad "web 顺延后绑实际端口"
[ "$(cat "$RUINYAN_ROUTER_WEB_STATE/web-ui.port")" = "18082" ] \
    && ok "web 状态文件记实际端口" || bad "web 状态文件记实际端口"
grep -q '^port=18080$' "$RUINYAN_ROUTER_CONFIG/web-ui.conf" \
    && ok "web 顺延不改配置端口" || bad "web 顺延不改配置端口"
out="$(env PATH="$TMP/bin:$PATH" FAKE_OCCUPIED='18082' \
    sh "$ROOT/tools/web-ui/web-ui.sh" status)"
case "$out" in *"port=18080"*"actual_port=18082"*"running=yes"*) ok "web status 报配置与实际端口" ;; *) bad "web status 报配置与实际端口" ;; esac
rm -f "$RUINYAN_ROUTER_WEB_STATE/web-ui.port"
out="$(printf 'cmd=update' | cgi POST 'action=tailscale' 10 "ruinyan_session=$token")"
case "$out" in *'"needs_confirm":true'*|*'"code":"update_none"'*|*'"code":"check_failed"'*) ok "web 更新先检查不直接更" ;; *) bad "web 更新先检查不直接更" ;; esac
out="$(printf 'cmd=uninstall' | cgi POST 'action=tailscale' 13 "ruinyan_session=$token")"
case "$out" in *"400"*) ok "web 卸载须确认" ;; *) bad "web 卸载须确认" ;; esac
out="$(printf 'cmd=uninstall&confirm=1&keep_config=0' | cgi POST 'action=tailscale' 38 "ruinyan_session=$token")"
case "$out" in *"400"*) ok "web 卸干净须二次确认" ;; *) bad "web 卸干净须二次确认" ;; esac
out="$(printf 'cmd=rm%%20-rf' | cgi POST 'action=tailscale' 12 "ruinyan_session=$token")"
case "$out" in *"400"*) ok "web 拒绝自由命令" ;; *) bad "web 拒绝自由命令" ;; esac
grep -q 'data-i18n="login"' "$ROOT/tools/web-ui/www/index.html" && ok "web 静态页中文兜底骨架" || bad "web 静态页中文兜底骨架"
if grep -q 'JSON.stringify(s' "$ROOT/tools/web-ui/www/index.html"; then
    bad "web 状态卡片排版不露 JSON"
else
    ok "web 状态卡片排版不露 JSON"
fi
python3 -c "import json,sys; [json.load(open(p)) for p in sys.argv[1:]]" \
    "$ROOT/tools/web-ui/www/lang/en.json" "$ROOT/tools/web-ui/www/lang/ja.json" \
    "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && ok "web 语言包 JSON 合法（含繁体）" || bad "web 语言包 JSON 合法（含繁体）"
# 查更新即时反馈：点下马上「检查中…」+禁用防重复，失败明说不显示未知
grep -q 'checking:"检查中…"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'cmdBusy' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'x.disabled=true' "$ROOT/tools/web-ui/www/index.html" \
    && ok "web 查更新马上显示检查中并禁用按钮" || bad "web 查更新马上显示检查中并禁用按钮"
if grep -q 'r.ok?"OK":dict.unknown' "$ROOT/tools/web-ui/www/index.html"; then
    bad "web 动作失败不显示未知"
else
    ok "web 动作失败不显示未知"
fi
grep -q 'value="zh-TW"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'zh-hant\|hant' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"checking": "檢查中…"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && ok "web 繁体中文可选且跟随浏览器识别" || bad "web 繁体中文可选且跟随浏览器识别"
# 按钮显隐：已安装隐藏安装换卸载，未安装只显示安装；保留配置勾选
# 不常驻卡片，只在卸载确认对话框里（默认勾选）；更新先检查弹确认
grep -q 'tsInstalled' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'id="uninstall-modal"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'askUninstall' "$ROOT/tools/web-ui/www/index.html" \
    && [ "$(grep -c 'ts-keep-config' "$ROOT/tools/web-ui/www/index.html")" = "2" ] \
    && grep -q 'data-cmd="uninstall"' "$ROOT/tools/web-ui/www/index.html" \
    && ok "web 已安装换卸载+保留配置勾选只在确认对话框" || bad "web 已安装换卸载+保留配置勾选只在确认对话框"
grep -q 'confirmUninstallKeep' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'confirmUninstallClean' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'needs_confirm' "$ROOT/tools/web-ui/www/index.html" \
    && ok "web 卸载/更新有新版先弹确认" || bad "web 卸载/更新有新版先弹确认"
grep -q 'renderResult' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"binLatest"' "$ROOT/tools/web-ui/www/lang/en.json" \
    && grep -q '"scriptAvailable"' "$ROOT/tools/web-ui/www/lang/ja.json" \
    && grep -q '"updateNone"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && ok "web 检查/更新结果按语言渲染" || bad "web 检查/更新结果按语言渲染"
grep -q '"uninstall"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && grep -q '"keepConfig"' "$ROOT/tools/web-ui/www/lang/en.json" \
    && grep -q '"cancel"' "$ROOT/tools/web-ui/www/lang/ja.json" \
    && ok "web 卸载文案语言包齐" || bad "web 卸载文案语言包齐"
# 已是最新版只列一个版本号（本体同脚本），有新版才当前/最新两个
grep -q 'binLatest:"本体：已是最新版（{cur}）。"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"binLatest": "Binary: up to date ({cur})."' "$ROOT/tools/web-ui/www/lang/en.json" \
    && grep -q 'binAvailable:"本体：发现新版 {cur} -> {lat}。"' "$ROOT/tools/web-ui/www/index.html" \
    && ok "web 已最新只列一个版本号" || bad "web 已最新只列一个版本号"
# hosts 未挂载有挂载按钮（已挂载隐藏）
grep -q 'id="hosts-apply"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"mountHosts"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && grep -q 'hosts-apply.*hidden=!!h.applied' "$ROOT/tools/web-ui/www/index.html" \
    && ok "web hosts 未挂载显示挂载按钮" || bad "web hosts 未挂载显示挂载按钮"
# 接口输出为空也明说连不上/超时（假卡片无输出失败）
cat > "$TMP/empty-card.sh" <<'EOS'
#!/bin/sh
exit 1
EOS
chmod +x "$TMP/empty-card.sh"
out="$(printf 'cmd=check-update' | TAILSCALE_CARD="$TMP/empty-card.sh" cgi POST 'action=tailscale' 16 "ruinyan_session=$token")"
case "$out" in *'"ok":false'*'"code":"check"'*'"bin_status":"unknown"'*) ok "web 查更新空输出结构化失败" ;; *) bad "web 查更新空输出结构化失败" ;; esac


# --- 配置页：改密码/hosts/提醒通道（假 uci/dnsmasq/curl，不碰真机）---
cat > "$TMP/bin/uci" <<'EOS'
#!/bin/sh
state="${UCI_STATE:?}"
case "$1 $2" in
  "-q get") cat "$state" 2>/dev/null || exit 1 ;;
  "add_list"*) printf '%s ' "${2#*=}" >> "$state"; echo "add_list $2" >> "$state.log" ;;
  "commit"*) echo "commit $2" >> "$state.log" ;;
esac
exit 0
EOS
cat > "$TMP/bin/dnsmasq-init" <<'EOS'
#!/bin/sh
echo "dnsmasq $1" >> "${UCI_STATE:?}.log"
[ -f "$UCI_STATE.fail" ] && exit 1
exit 0
EOS
cat > "$TMP/bin/curl" <<'EOS'
#!/bin/sh
# 记录参数、curl 配置文件与 stdin（密钥应在配置/stdin 里，不在参数里），
# 按目标回各通道的成功形状
cfg=""; prev=""
for a in "$@"; do [ "$prev" = "-K" ] && cfg="$a"; prev="$a"; done
{ echo "args: $*"
  if [ -n "$cfg" ] && [ "$cfg" != "-" ] && [ -f "$cfg" ]; then echo "config:"; cat "$cfg"; fi
  echo "stdin:"; cat; echo; echo "---"; } >> "${CURL_LOG:?}"
case "$(cat "$cfg" 2>/dev/null)" in
  *getAppAccessToken*) printf '{"access_token":"qq-test-access","expires_in":7200}\n200' ;;
  *api.sgroup.qq.com*) printf '{"id":"m1","timestamp":"2026-01-01"}\n200' ;;
  *open.feishu.cn*) printf '{"code":0,"msg":"success"}\n200' ;;
  *qyapi.weixin.qq.com*|*oapi.dingtalk.com*) printf '{"errcode":0,"errmsg":"ok"}\n200' ;;
  *ilinkai.weixin.qq.com*) printf '{"ret":0}\n200' ;;
  *) printf '{"ok":true,"code":200}\n200' ;;
esac
EOS
chmod +x "$TMP/bin/uci" "$TMP/bin/dnsmasq-init" "$TMP/bin/curl"
export UCI_BIN="$TMP/bin/uci" DNSMASQ_INIT="$TMP/bin/dnsmasq-init" \
    CURL_BIN="$TMP/bin/curl" UCI_STATE="$TMP/uci-state" CURL_LOG="$TMP/curl.log" \
    SYSTEM_HOSTS_FILE="$TMP/no-system-hosts"
: > "$CURL_LOG"
urlenc() { python3 -c "import sys,urllib.parse;print(urllib.parse.quote(sys.argv[1],safe=''))" "$1"; }
post_cgi() { # post_cgi <action> <body>
    printf '%s' "$2" | cgi POST "action=$1" "${#2}" "ruinyan_session=$token"
}
# 改密码：旧密码错拒绝、对了换新且旧会话失效
out="$(post_cgi change-password 'old_password=wrong&new_password=newpass99')"
case "$out" in *"旧密码不对"*) ok "web 改密码验旧密码" ;; *) bad "web 改密码验旧密码" ;; esac
out="$(post_cgi change-password 'old_password=testpass&new_password=short')"
case "$out" in *"至少 6 位"*) ok "web 新密码太短拒绝" ;; *) bad "web 新密码太短拒绝" ;; esac
out="$(post_cgi change-password 'old_password=testpass&new_password=newpass99')"
case "$out" in *'"ok":true'*) ok "web 改密码成功" ;; *) bad "web 改密码成功" ;; esac
old_token="$token"; token="$(printf '%s' "$out" | sed -n 's/.*ruinyan_session=\([^;]*\).*/\1/p')"
[ "$token" != "$old_token" ] && ok "web 改密码轮换会话" || bad "web 改密码轮换会话"
out="$(cgi GET 'action=status' 0 "ruinyan_session=$old_token")"
case "$out" in *"401"*) ok "web 旧会话失效" ;; *) bad "web 旧会话失效" ;; esac
out="$(printf 'password=testpass' | cgi POST 'action=login' 17)"
case "$out" in *"401"*) ok "web 旧密码登不上" ;; *) bad "web 旧密码登不上" ;; esac
# hosts：未挂载点挂载（须确认；文件还没有先建空文件，挂完回读验证）
out="$(post_cgi hosts-apply '')"
case "$out" in *"400"*"挂载要确认"*) ok "hosts 挂载须确认" ;; *) bad "hosts 挂载须确认" ;; esac
out="$(post_cgi hosts-apply 'confirm=1')"
case "$out" in *'"ok":true'*'"applied":true'*'已挂载到 dnsmasq'*) ok "hosts 点挂载挂上 dnsmasq" ;; *) bad "hosts 点挂载挂上 dnsmasq" ;; esac
[ -f "$RUINYAN_ROUTER_CONFIG/hosts" ] \
    && ok "hosts 挂载自动建空文件" || bad "hosts 挂载自动建空文件"
out="$(cgi GET 'action=hosts' 0 "ruinyan_session=$token")"
case "$out" in *'"applied":true'*) ok "hosts 挂载后状态已挂载" ;; *) bad "hosts 挂载后状态已挂载" ;; esac
# hosts：预览校验/关键域名/差异，保存须确认+base_hash，挂载走假 uci
hosts_v1='192.168.1.10 nas.lan'
out="$(post_cgi hosts-preview "content=$(urlenc '10.0.0.1 miwifi.com')")"
case "$out" in *"关键域名受保护"*) ok "hosts 关键域名保护" ;; *) bad "hosts 关键域名保护" ;; esac
out="$(post_cgi hosts-preview "content=$(urlenc '999.1.1.1 bad.lan')")"
case "$out" in *"IP 不合法"*) ok "hosts 校验坏 IP" ;; *) bad "hosts 校验坏 IP" ;; esac
out="$(post_cgi hosts-preview "content=$(urlenc "$hosts_v1")")"
case "$out" in *'"valid":true'*'+ 192.168.1.10 nas.lan'*) ok "hosts 预览差异" ;; *) bad "hosts 预览差异" ;; esac
base_hash="$(printf '%s' "$out" | sed -n 's/.*"base_hash":"\([^"]*\)".*/\1/p')"
out="$(post_cgi hosts-save "content=$(urlenc "$hosts_v1")&base_hash=$base_hash")"
case "$out" in *"400"*"先预览"*) ok "hosts 保存须确认" ;; *) bad "hosts 保存须确认" ;; esac
out="$(post_cgi hosts-save "content=$(urlenc "$hosts_v1")&confirm=1&base_hash=deadbeef")"
case "$out" in *"409"*) ok "hosts base_hash 不符拒绝" ;; *) bad "hosts base_hash 不符拒绝" ;; esac
out="$(post_cgi hosts-save "content=$(urlenc "$hosts_v1")&confirm=1&base_hash=$base_hash")"
case "$out" in *'"ok":true'*'"applied":true'*) ok "hosts 保存并挂载" ;; *) bad "hosts 保存并挂载" ;; esac
grep -q 'add_list dhcp.@dnsmasq\[0\].addnhosts=' "$UCI_STATE.log" \
    && grep -q 'dnsmasq restart' "$UCI_STATE.log" \
    && ok "hosts 走 UCI addnhosts+重启 dnsmasq" || bad "hosts 走 UCI addnhosts+重启 dnsmasq"
out="$(cgi GET 'action=hosts' 0 "ruinyan_session=$token")"
case "$out" in *'"applied":true'*'nas.lan'*) ok "hosts 读取回显" ;; *) bad "hosts 读取回显" ;; esac
# 第二版保存生成备份；dnsmasq 重启失败自动回滚上一版
base_hash="$(printf '%s' "$out" | sed -n 's/.*"base_hash":"\([^"]*\)".*/\1/p')"
hosts_v2='192.168.1.10 nas.lan
192.168.1.11 printer.lan'
out="$(post_cgi hosts-save "content=$(urlenc "$hosts_v2")&confirm=1&base_hash=$base_hash")"
case "$out" in *'"ok":true'*'旧版已备份'*) ok "hosts 保存备份旧版" ;; *) bad "hosts 保存备份旧版" ;; esac
ls "$RUINYAN_ROUTER_CONFIG"/hosts.bak-* >/dev/null 2>&1 \
    && ok "hosts 备份文件存在" || bad "hosts 备份文件存在"
out="$(cgi GET 'action=hosts' 0 "ruinyan_session=$token")"
base_hash="$(printf '%s' "$out" | sed -n 's/.*"base_hash":"\([^"]*\)".*/\1/p')"
: > "$UCI_STATE.fail"
out="$(post_cgi hosts-save "content=$(urlenc '192.168.1.12 other.lan')&confirm=1&base_hash=$base_hash")"
case "$out" in *'"ok":false'*'已自动回滚'*) ok "hosts 挂载失败自动回滚" ;; *) bad "hosts 挂载失败自动回滚" ;; esac
grep -q 'printer.lan' "$RUINYAN_ROUTER_CONFIG/hosts" \
    && ok "hosts 回滚后是上一版内容" || bad "hosts 回滚后是上一版内容"
rm -f "$UCI_STATE.fail"
out="$(post_cgi hosts-rollback 'confirm=1')"
case "$out" in *'"ok":true'*'已回滚到'*) ok "hosts 手动回滚备份" ;; *) bad "hosts 手动回滚备份" ;; esac
# 米家 hosts：没有该文件时只读区隐藏（exists=false）不报错，保存照常
out="$(cgi GET 'action=hosts' 0 "ruinyan_session=$token")"
case "$out" in *'"system":{"exists":false'*'"content":""'*) ok "hosts 无米家文件隐藏只读区" ;; *) bad "hosts 无米家文件隐藏只读区" ;; esac
# 假米家 custom_hosts：只读框展示条数+全文，保存以它为基准去重/冲突
printf '192.168.1.10 nas.lan\n192.168.1.20 tv.lan\n# 注释\n10.0.0.5 box.lan extra.lan\n' \
    > "$TMP/custom_hosts"
export SYSTEM_HOSTS_FILE="$TMP/custom_hosts"
out="$(cgi GET 'action=hosts' 0 "ruinyan_session=$token")"
case "$out" in *'"system":{"exists":true'*'"entries":3'*) ok "hosts 米家只读区条数" ;; *) bad "hosts 米家只读区条数" ;; esac
case "$out" in *'"content":"192.168.1.10 nas.lan\n192.168.1.20 tv.lan\n# 注释\n10.0.0.5 box.lan extra.lan"'*) ok "hosts 米家只读框全文" ;; *) bad "hosts 米家只读框全文" ;; esac
base_hash="$(printf '%s' "$out" | sed -n 's/.*"base_hash":"\([^"]*\)".*/\1/p')"
# 同域名同 IP 重复：预览报 duplicates 且差异不含重复条，保存自动去掉
hosts_dup='192.168.1.10 nas.lan
192.168.1.30 cam.lan'
out="$(post_cgi hosts-preview "content=$(urlenc "$hosts_dup")")"
case "$out" in *'+ 192.168.1.30 cam.lan'*'"duplicates":[{"domain":"nas.lan","ip":"192.168.1.10"}]'*) ok "hosts 预览报与米家重复" ;; *) bad "hosts 预览报与米家重复" ;; esac
case "$out" in *'+ 192.168.1.10 nas.lan'*) bad "hosts 重复条不进差异" ;; *) ok "hosts 重复条不进差异" ;; esac
out="$(post_cgi hosts-save "content=$(urlenc "$hosts_dup")&confirm=1&base_hash=$base_hash")"
case "$out" in *'"ok":true'*'重复的 1 条已自动去掉'*) ok "hosts 保存自动去重" ;; *) bad "hosts 保存自动去重" ;; esac
if grep -q 'nas.lan' "$RUINYAN_ROUTER_CONFIG/hosts"; then
    bad "hosts 重复条没存进增量"
else
    ok "hosts 重复条没存进增量"
fi
grep -q 'cam.lan' "$RUINYAN_ROUTER_CONFIG/hosts" \
    && ok "hosts 非重复条正常保存" || bad "hosts 非重复条正常保存"
grep -q '192.168.1.10 nas.lan' "$TMP/custom_hosts" \
    && ok "hosts 米家文件没被改" || bad "hosts 米家文件没被改"
# 同域名不同 IP 冲突：预览报冲突，没选保存 409，选 drop 去掉用米家的
out="$(cgi GET 'action=hosts' 0 "ruinyan_session=$token")"
base_hash="$(printf '%s' "$out" | sed -n 's/.*"base_hash":"\([^"]*\)".*/\1/p')"
hosts_conf='192.168.1.30 cam.lan
192.168.1.99 tv.lan'
out="$(post_cgi hosts-preview "content=$(urlenc "$hosts_conf")")"
case "$out" in *'"conflicts":[{"domain":"tv.lan","ours":"192.168.1.99","system":"192.168.1.20"}]'*) ok "hosts 预览报与米家冲突" ;; *) bad "hosts 预览报与米家冲突" ;; esac
out="$(post_cgi hosts-save "content=$(urlenc "$hosts_conf")&confirm=1&base_hash=$base_hash")"
case "$out" in *"409"*'先选保留我们的还是用米家的'*) ok "hosts 冲突没选拒绝保存" ;; *) bad "hosts 冲突没选拒绝保存" ;; esac
out="$(post_cgi hosts-preview "content=$(urlenc "$hosts_conf")&conflict_choice=drop")"
case "$out" in *'+ 192.168.1.99 tv.lan'*) bad "hosts 选 drop 差异不含冲突条" ;; *) ok "hosts 选 drop 差异不含冲突条" ;; esac
out="$(post_cgi hosts-save "content=$(urlenc "$hosts_conf")&confirm=1&base_hash=$base_hash&conflict_choice=drop")"
case "$out" in *'"ok":true'*'冲突的 1 条已去掉，用米家的'*) ok "hosts 冲突选 drop 保存" ;; *) bad "hosts 冲突选 drop 保存" ;; esac
if grep -q 'tv.lan' "$RUINYAN_ROUTER_CONFIG/hosts"; then
    bad "hosts drop 后增量无冲突条"
else
    ok "hosts drop 后增量无冲突条"
fi
# 选 keep 保留我们的冲突条
out="$(cgi GET 'action=hosts' 0 "ruinyan_session=$token")"
base_hash="$(printf '%s' "$out" | sed -n 's/.*"base_hash":"\([^"]*\)".*/\1/p')"
out="$(post_cgi hosts-save "content=$(urlenc "$hosts_conf")&confirm=1&base_hash=$base_hash&conflict_choice=keep")"
case "$out" in *'"ok":true'*'冲突的 1 条保留我们的'*) ok "hosts 冲突选 keep 保存" ;; *) bad "hosts 冲突选 keep 保存" ;; esac
grep -q '192.168.1.99 tv.lan' "$RUINYAN_ROUTER_CONFIG/hosts" \
    && ok "hosts keep 后增量有冲突条" || bad "hosts keep 后增量有冲突条"
grep -q 'id="hosts-system"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '<details id="hosts-system-details">' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '<textarea id="hosts-system-content" readonly' "$ROOT/tools/web-ui/www/index.html" \
    && ! grep -q 'hosts-system-search\|hosts-system-q' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'hosts-system.*hidden=!sys.exists' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"hostsSystemTitle"' "$ROOT/tools/web-ui/www/lang/en.json" \
    && grep -q '"hostsConflictDrop"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && grep -q '"hostsDupNote"' "$ROOT/tools/web-ui/www/lang/ja.json" \
    && ok "web 米家只读区无文件隐藏+文案语言包齐" || bad "web 米家只读区无文件隐藏+文案语言包齐"
export SYSTEM_HOSTS_FILE="$TMP/no-system-hosts"
# ruinyan.home：ensure 写入/幂等/IP 变更新标记条/米家去重冲突/移除
# 没装 Tailscale：只展示局域网 IP+域名，不报错不硬凑 tailnet IP
out="$(env TAILSCALE_BIN="$TMP/no-tailscale" WEB_UI_LAN_IP=192.168.1.1 sh "$ROOT/tools/web-ui/web-ui.sh" enable)"
case "$out" in *"http://ruinyan.home:18080/"*"http://192.168.1.1:18080/"*) ok "没装 Tailscale 展示局域网 IP+域名" ;; *) bad "没装 Tailscale 展示局域网 IP+域名" ;; esac
case "$out" in *"tailnet 地址"*|*"tailnet IP"*) bad "没装 Tailscale 不硬凑 tailnet 地址" ;; *) ok "没装 Tailscale 不硬凑 tailnet 地址" ;; esac
case "$out" in *"外网装对应平台"*|*"子网路由已生效"*) bad "没装 Tailscale 不提外网客户端" ;; *) ok "没装 Tailscale 不提外网客户端" ;; esac
cat > "$TMP/bin/tailscale" <<EOS
#!/bin/sh
echo call >> "$TMP/tailscale-calls.log"
cat <<'JSON'
{"Self":{"DNSName":"router-test.example.ts.net.","TailscaleIPs":[
"100.64.0.5"],"PrimaryRoutes":[
"192.168.1.0/24"]},"Peer":{"nodekey:x":{"DNSName":"phone.example.ts.net.","TailscaleIPs":["100.64.0.99"]}}}
JSON
EOS
: > "$TMP/tailscale-calls.log"
chmod +x "$TMP/bin/tailscale"
export TAILSCALE_BIN="$TMP/bin/tailscale" WEB_UI_LAN_IP=192.168.1.1
out="$(sh "$ROOT/tools/web-ui/web-ui.sh" home-host ensure)"
case "$out" in *"ruinyan.home 已"*"挂载"*) ok "home-host ensure 写入并挂载" ;; *) bad "home-host ensure 写入并挂载" ;; esac
out="$(sh "$ROOT/tools/web-ui/web-ui.sh" enable)"
case "$out" in *"局域网域名（内网用）:"*"http://ruinyan.home:18080/"*"局域网地址（内网用）:"*"http://192.168.1.1:18080/"*"tailnet 地址（外网装 Tailscale 用，MagicDNS）:"*"http://router-test.example.ts.net:18080/"*"外网装对应平台 Tailscale 客户端，登同一账号后用 tailnet 地址打开；内网不用 tailnet 地址。"*"子网路由已生效，外网经 Tailscale 用局域网地址也行:"*) ok "已有 Tailscale 显示 tailnet 地址+外网提示" ;; *) bad "已有 Tailscale 显示 tailnet 地址+外网提示" ;; esac
restarts_before="$(grep -c 'dnsmasq restart' "$UCI_STATE.log" || true)"
out="$(sh "$ROOT/tools/web-ui/web-ui.sh" home-host ensure)"
case "$out" in *"已是最新"*) ok "home-host 已有映射已是最新不重写" ;; *) bad "home-host 已有映射已是最新不重写" ;; esac
[ "$(grep -c 'dnsmasq restart' "$UCI_STATE.log" || true)" = "$restarts_before" ] \
    && ok "home-host 已有映射不重启 dnsmasq" || bad "home-host 已有映射不重启 dnsmasq"
[ "$(grep -c 'ruinyan.home' "$RUINYAN_ROUTER_CONFIG/hosts")" = "1" ] \
    && ok "home-host ensure 幂等不重复" || bad "home-host ensure 幂等不重复"
out="$(cgi GET 'action=config' 0 "ruinyan_session=$token")"
case "$out" in *'"home":{"host":"ruinyan.home","state":"active"'*'"lan_url":"http://ruinyan.home:18080/"'*'"magicdns":"router-test.example.ts.net"'*'"subnet_route":"yes"'*'"tailscale_url":"http://router-test.example.ts.net:18080/"'*) ok "web 配置页显示局域网+Tailscale 两种地址" ;; *) bad "web 配置页显示局域网+Tailscale 两种地址" ;; esac
[ ! -e "$RUINYAN_ROUTER_CONFIG/home-host.state" ] \
    && ok "home-host 不落状态文件/complete 缓存" || bad "home-host 不落状态文件/complete 缓存"
export WEB_UI_LAN_IP=192.168.1.2
out="$(cgi GET 'action=config' 0 "ruinyan_session=$token")"
case "$out" in *'"state":"stale"'*) ok "home-host 局域网 IP 变报 stale" ;; *) bad "home-host 局域网 IP 变报 stale" ;; esac
out="$(sh "$ROOT/tools/web-ui/web-ui.sh" home-host status)"
case "$out" in *"状态: stale"*"Split DNS"*) ok "home-host 局域网 IP 变报 stale 并明说 Split DNS" ;; *) bad "home-host 局域网 IP 变报 stale 并明说 Split DNS" ;; esac
sh "$ROOT/tools/web-ui/web-ui.sh" home-host ensure >/dev/null
grep -q '^192.168.1.2 ruinyan.home # RuiNyanRouter$' "$RUINYAN_ROUTER_CONFIG/hosts" \
    && ok "home-host 标记条随局域网 IP 更新" || bad "home-host 标记条随局域网 IP 更新"
# 米家同 IP 去重：移除我们的后 ensure 不重复写
out="$(post_cgi home-host 'op=remove&confirm=1')"
case "$out" in *'"ok":true'*'已从我们的 hosts 移除'*) ok "web 配置页移除映射" ;; *) bad "web 配置页移除映射" ;; esac
printf '192.168.1.2 ruinyan.home\n' > "$TMP/custom_hosts"
export SYSTEM_HOSTS_FILE="$TMP/custom_hosts"
out="$(sh "$ROOT/tools/web-ui/web-ui.sh" home-host ensure)"
case "$out" in *"米家 hosts 里"*"去重不重复写"*) ok "home-host 米家同 IP 去重" ;; *) bad "home-host 米家同 IP 去重" ;; esac
if grep -q 'ruinyan.home' "$RUINYAN_ROUTER_CONFIG/hosts"; then
    bad "home-host 去重后我们不重复存"
else
    ok "home-host 去重后我们不重复存"
fi
# 米家不同 IP 冲突：不写、不改米家
printf '192.168.1.99 ruinyan.home\n' > "$TMP/custom_hosts"
if sh "$ROOT/tools/web-ui/web-ui.sh" home-host ensure >/dev/null 2>&1; then
    bad "home-host 米家冲突拒绝"
else
    ok "home-host 米家冲突拒绝"
fi
grep -q '^192.168.1.99 ruinyan.home$' "$TMP/custom_hosts" \
    && ok "home-host 冲突不改米家文件" || bad "home-host 冲突不改米家文件"
export SYSTEM_HOSTS_FILE="$TMP/no-system-hosts"
# 我们手写的同名不同 IP 不覆盖
printf '192.168.1.55 ruinyan.home\n' >> "$RUINYAN_ROUTER_CONFIG/hosts"
if sh "$ROOT/tools/web-ui/web-ui.sh" home-host ensure >/dev/null 2>&1; then
    bad "home-host 手写冲突不覆盖"
else
    ok "home-host 手写冲突不覆盖"
fi
grep -q '^192.168.1.55 ruinyan.home$' "$RUINYAN_ROUTER_CONFIG/hosts" \
    && ok "home-host 手写条目保留" || bad "home-host 手写条目保留"
# disable 默认保留映射，--remove-home 可选移除；再 enable 写回
sh "$ROOT/tools/web-ui/web-ui.sh" home-host remove >/dev/null
sh "$ROOT/tools/web-ui/web-ui.sh" enable >/dev/null
out="$(sh "$ROOT/tools/web-ui/web-ui.sh" disable)"
case "$out" in *"映射保留"*) ok "web disable 默认保留映射" ;; *) bad "web disable 默认保留映射" ;; esac
grep -q 'ruinyan.home' "$RUINYAN_ROUTER_CONFIG/hosts" \
    && ok "web disable 后映射还在" || bad "web disable 后映射还在"
out="$(sh "$ROOT/tools/web-ui/web-ui.sh" disable --remove-home)"
case "$out" in *"已从我们的 hosts 移除"*) ok "web disable --remove-home 移除映射" ;; *) bad "web disable --remove-home 移除映射" ;; esac
if grep -q 'ruinyan.home' "$RUINYAN_ROUTER_CONFIG/hosts"; then
    bad "web disable --remove-home 后映射没了"
else
    ok "web disable --remove-home 后映射没了"
fi
sh "$ROOT/tools/web-ui/web-ui.sh" enable >/dev/null
# disable 的 stop 会踢掉会话，重新登录再测提醒通道
out="$(printf 'password=newpass99' | cgi POST 'action=login' 18)"
token="$(printf '%s' "$out" | sed -n 's/.*ruinyan_session=\([^;]*\).*/\1/p')"
# 卡片安装成功不做补映射动作；配置页现查展示 tailnet 地址
cat > "$TMP/fake-card.sh" <<'EOS'
#!/bin/sh
[ "$1" = "install" ] && { echo installed; exit 0; }
echo '{"form":"native","installed":true}'
EOS
chmod +x "$TMP/fake-card.sh"
out="$(TAILSCALE_CARD="$TMP/fake-card.sh" post_cgi tailscale 'cmd=install')"
case "$out" in *'"home"'*) bad "卡片安装不附带补映射" ;; *'"ok":true'*) ok "卡片安装不附带补映射" ;; *) bad "卡片安装不附带补映射" ;; esac
out="$(cgi GET 'action=config' 0 "ruinyan_session=$token")"
case "$out" in *'"tailscale_url":"http://router-test.example.ts.net:18080/"'*) ok "配置页现查展示 tailnet 地址" ;; *) bad "配置页现查展示 tailnet 地址" ;; esac
grep -q 'home-ts-row.*hidden=!h.tailscale_url' "$ROOT/tools/web-ui/www/index.html" \
    && ok "没装 Tailscale 配置页隐藏 tailnet 行" || bad "没装 Tailscale 配置页隐藏 tailnet 行"
grep -q 'id="home-lan-links"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'id="home-ts-url"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'a,a:visited{color:#fbbf24}' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '.access .links{' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"homeHostNote"' "$ROOT/tools/web-ui/www/lang/en.json" \
    && grep -q '"homeRemove"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && grep -q '"lanAccess"' "$ROOT/tools/web-ui/www/lang/ja.json" \
    && ok "web 配置页两种打开方式文案语言包齐" || bad "web 配置页两种打开方式文案语言包齐"
# 提醒通道：默认关、保存 600、明文回填编辑框、测试发送走假 curl
out="$(cgi GET 'action=notify' 0 "ruinyan_session=$token")"
case "$out" in *'"webhook":{"enabled":false'*'"telegram":{"enabled":false'*'"pushplus":{"enabled":false'*) ok "notify 默认全关" ;; *) bad "notify 默认全关" ;; esac
out="$(post_cgi notify-test 'channel=webhook')"
case "$out" in *'"ok":false'*'还没配好'*) ok "notify 未配置测试拒绝" ;; *) bad "notify 未配置测试拒绝" ;; esac
out="$(post_cgi notify-save 'webhook_enabled=1&webhook_url=https%3A%2F%2Fexample.com%2Fhook&telegram_enabled=1&telegram_bot_token=123456%3AAATESTTOKENVALUE&telegram_chat_id=-100123&pushplus_enabled=0&pushplus_token=pp-test-token-9876')"
case "$out" in *'"ok":true'*) ok "notify 保存" ;; *) bad "notify 保存" ;; esac
[ "$(stat -c %a "$RUINYAN_ROUTER_CONFIG/notify.conf")" = "600" ] \
    && ok "notify 配置 600" || bad "notify 配置 600"
out="$(cgi GET 'action=notify' 0 "ruinyan_session=$token")"
case "$out" in *'AATESTTOKENVALUE'*'pp-test-token-9876'*) ok "notify 明文回填" ;; *) bad "notify 明文回填" ;; esac
out="$(post_cgi notify-save 'webhook_enabled=1&webhook_url=ftp%3A%2F%2Fexample.com&telegram_enabled=0&telegram_bot_token=&telegram_chat_id=&pushplus_enabled=0&pushplus_token=')"
case "$out" in *"400"*) ok "notify 坏 Webhook 地址拒绝" ;; *) bad "notify 坏 Webhook 地址拒绝" ;; esac
# 未带密钥参数=不改保留旧值（前端 dirty 未改不带参数）
out="$(post_cgi notify-save 'webhook_enabled=1&webhook_url=https%3A%2F%2Fexample.com%2Fhook&telegram_enabled=1&telegram_bot_token=&telegram_chat_id=-100123&pushplus_enabled=1&pushplus_token=')"
case "$out" in *'"ok":true'*) ok "notify 未带密钥参数保留旧值保存" ;; *) bad "notify 未带密钥参数保留旧值保存" ;; esac
grep -q '^telegram_bot_token=123456:AATESTTOKENVALUE$' "$RUINYAN_ROUTER_CONFIG/notify.conf" \
    && grep -q '^pushplus_token=pp-test-token-9876$' "$RUINYAN_ROUTER_CONFIG/notify.conf" \
    && ok "notify 旧密钥未被清空" || bad "notify 旧密钥未被清空"
for ch in webhook telegram pushplus; do
    out="$(post_cgi notify-test "channel=$ch")"
    case "$out" in *'"ok":true'*'已发送'*) ok "notify 测试发送 $ch" ;; *) bad "notify 测试发送 $ch" ;; esac
done
grep -q 'api.telegram.org' "$CURL_LOG" && grep -q 'pushplus.plus' "$CURL_LOG" \
    && grep -q 'example.com/hook' "$CURL_LOG" \
    && ok "notify 三通道都真发了请求" || bad "notify 三通道都真发了请求"
if grep '^args:' "$CURL_LOG" | grep -q 'AATESTTOKENVALUE\|pp-test-token'; then
    bad "notify 密钥不进 curl 参数"
else
    ok "notify 密钥不进 curl 参数"
fi
# 新提醒通道：默认关、校验、明文回填、测试发送、密钥不进参数
out="$(cgi GET 'action=notify' 0 "ruinyan_session=$token")"
case "$out" in *'"qq":{"enabled":false'*'"discord":{"enabled":false'*'"clawbot":{"enabled":false'*'"wecom":{"enabled":false'*'"dingtalk":{"enabled":false'*'"feishu":{"enabled":false'*'"bark":{"enabled":false'*'"email":{"enabled":false'*)
    ok "notify 新通道默认全关" ;; *) bad "notify 新通道默认全关" ;; esac
out="$(post_cgi notify-save 'qq_enabled=1&qq_appid=102000000&qq_secret=qq-secret-1111&qq_target_type=group&qq_target=')"
case "$out" in *"400"*"目标 openid"*) ok "notify QQ 没目标拒绝" ;; *) bad "notify QQ 没目标拒绝" ;; esac
out="$(post_cgi notify-save 'email_enabled=1&email_smtp_host=smtp.example.com&email_smtp_port=abc&email_from=me%40example.com&email_to=a%40example.com')"
case "$out" in *"400"*"端口"*) ok "notify 邮件坏端口拒绝" ;; *) bad "notify 邮件坏端口拒绝" ;; esac
out="$(post_cgi notify-save 'discord_enabled=1&discord_webhook_url=&discord_bot_token=&discord_channel_id=')"
case "$out" in *"400"*"Discord"*) ok "notify Discord 没凭证拒绝" ;; *) bad "notify Discord 没凭证拒绝" ;; esac
out="$(post_cgi notify-save 'qq_enabled=1&qq_appid=102000000&qq_secret=qq-secret-1111&qq_target_type=group&qq_target=groupopenid1&discord_enabled=1&discord_webhook_url=https%3A%2F%2Fdiscord.com%2Fapi%2Fwebhooks%2F123%2Fdcwhkey2222&clawbot_enabled=1&clawbot_token=claw-token-3333&clawbot_target=user1%40im.wechat&wecom_enabled=1&wecom_webhook_url=https%3A%2F%2Fqyapi.weixin.qq.com%2Fcgi-bin%2Fwebhook%2Fsend%3Fkey%3Dwecomkey4444&dingtalk_enabled=1&dingtalk_webhook_url=https%3A%2F%2Foapi.dingtalk.com%2Frobot%2Fsend%3Faccess_token%3Ddingtoken5555&dingtalk_keyword=%E8%B7%AF%E7%94%B1%E5%99%A8&dingtalk_secret=SECding6666&feishu_enabled=1&feishu_webhook_url=https%3A%2F%2Fopen.feishu.cn%2Fopen-apis%2Fbot%2Fv2%2Fhook%2Ffeishukey7777&feishu_secret=feishu-secret-8888&bark_enabled=1&bark_key=barkkey9999&email_enabled=1&email_smtp_host=smtp.example.com&email_smtp_port=587&email_smtp_security=auto&email_smtp_user=me%40example.com&email_smtp_pass=mailpass0000&email_from=me%40example.com&email_to=a%40example.com%2C+b%40example.com')"
case "$out" in *'"ok":true'*) ok "notify 新通道保存（只传新通道不影响旧三通道）" ;; *) bad "notify 新通道保存（只传新通道不影响旧三通道）" ;; esac
grep -q '^telegram_bot_token=123456:' "$RUINYAN_ROUTER_CONFIG/notify.conf" \
    && ok "notify 部分保存保留旧通道" || bad "notify 部分保存保留旧通道"
out="$(cgi GET 'action=notify' 0 "ruinyan_session=$token")"
case "$out" in *'qq-secret-1111'*'dcwhkey2222'*'claw-token-3333'*'wecomkey4444'*'dingtoken5555'*'feishukey7777'*'barkkey9999'*'mailpass0000'*)
    ok "notify 新通道明文回填" ;; *) bad "notify 新通道明文回填" ;; esac
# 删空保存真清空：关通道+_clear 后配置里密钥为空
out="$(post_cgi notify-save 'pushplus_enabled=0&pushplus_token_clear=1')"
case "$out" in *'"ok":true'*) : ;; *) bad "notify 删空清空保存" ;; esac
grep -q '^pushplus_token=$' "$RUINYAN_ROUTER_CONFIG/notify.conf" \
    && ok "notify 删空保存真清空" || bad "notify 删空保存真清空"
for ch in qq discord clawbot wecom dingtalk feishu bark email; do
    out="$(post_cgi notify-test "channel=$ch")"
    case "$out" in *'"ok":true'*'已发送'*) ok "notify 测试发送 $ch" ;; *) bad "notify 测试发送 $ch" ;; esac
done
grep -q 'bots.qq.com/app/getAppAccessToken' "$CURL_LOG" \
    && grep -q 'api.sgroup.qq.com/v2/groups/groupopenid1/messages' "$CURL_LOG" \
    && grep -q 'Authorization: QQBot qq-test-access' "$CURL_LOG" \
    && ok "notify QQ 换 token 后发群消息" || bad "notify QQ 换 token 后发群消息"
grep -q 'ilinkai.weixin.qq.com/ilink/bot/sendmessage' "$CURL_LOG" \
    && grep -q 'AuthorizationType: ilink_bot_token' "$CURL_LOG" \
    && ok "notify ClawBot 走 iLink" || bad "notify ClawBot 走 iLink"
grep -q 'oapi.dingtalk.com' "$CURL_LOG" && grep -q 'sign=' "$CURL_LOG" \
    && grep -q '【路由器】' "$CURL_LOG" \
    && ok "notify 钉钉加签+关键词" || bad "notify 钉钉加签+关键词"
grep -q 'open.feishu.cn' "$CURL_LOG" && grep -q '"sign":' "$CURL_LOG" \
    && ok "notify 飞书加签" || bad "notify 飞书加签"
grep -q 'api.day.app/push' "$CURL_LOG" && grep -q '"device_key":"barkkey9999"' "$CURL_LOG" \
    && ok "notify Bark 走 /push" || bad "notify Bark 走 /push"
grep -q 'url = "smtp://smtp.example.com:587"' "$CURL_LOG" \
    && grep -q 'ssl-reqd' "$CURL_LOG" \
    && grep -q 'mail-rcpt = "<a@example.com>"' "$CURL_LOG" \
    && grep -q 'mail-rcpt = "<b@example.com>"' "$CURL_LOG" \
    && grep -q 'Subject: =?UTF-8?B?' "$CURL_LOG" \
    && grep -q 'Content-Type: text/plain; charset=utf-8' "$CURL_LOG" \
    && grep -q 'RuiNyanRouter 路由器提醒' "$CURL_LOG" \
    && ok "notify 邮件 SMTP STARTTLS 多收件人可读正文" || bad "notify 邮件 SMTP STARTTLS 多收件人可读正文"
if grep '^args:' "$CURL_LOG" | grep -q 'qq-secret-1111\|dcwhkey2222\|claw-token-3333\|wecomkey4444\|dingtoken5555\|SECding6666\|feishukey7777\|feishu-secret-8888\|barkkey9999\|mailpass0000\|qq-test-access'; then
    bad "notify 新通道密钥不进 curl 参数"
else
    ok "notify 新通道密钥不进 curl 参数"
fi
# Discord 切 Bot Token 路径（清 webhook，只传 discord 部分）
out="$(post_cgi notify-save 'discord_enabled=1&discord_webhook_url_clear=1&discord_bot_token=dc-bot-token-1212&discord_channel_id=987654321')"
case "$out" in *'"ok":true'*) ok "notify Discord 切 Bot 保存" ;; *) bad "notify Discord 切 Bot 保存" ;; esac
out="$(post_cgi notify-test 'channel=discord')"
case "$out" in *'"ok":true'*) ok "notify Discord Bot 测试发送" ;; *) bad "notify Discord Bot 测试发送" ;; esac
grep -q 'discord.com/api/v10/channels/987654321/messages' "$CURL_LOG" \
    && grep -q 'Authorization: Bot dc-bot-token-1212' "$CURL_LOG" \
    && ok "notify Discord Bot 走频道接口" || bad "notify Discord Bot 走频道接口"
grep -q '^qq_appid=102000000' "$RUINYAN_ROUTER_CONFIG/notify.conf" \
    && ok "notify 只传 discord 不清 qq" || bad "notify 只传 discord 不清 qq"
# 统一发送入口：已开启通道都发（假 curl 计数），单通道模式
_n1="$(grep -c '^args:' "$CURL_LOG")"
sh "$ROOT/tools/web-ui/notify.sh" "统一标题" "统一内容" >/dev/null 2>&1 \
    && ok "notify.sh 已开启通道群发" || bad "notify.sh 已开启通道群发"
_n2="$(grep -c '^args:' "$CURL_LOG")"
[ "$_n2" -gt "$_n1" ] && ok "notify.sh 真发了请求" || bad "notify.sh 真发了请求"
sh "$ROOT/tools/web-ui/notify.sh" --channel bark "单发" "内容" >/dev/null 2>&1 \
    && ok "notify.sh 单通道" || bad "notify.sh 单通道"
grep -q 'notify-group' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'data-test="qq"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'data-test="email"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"notifyQq"' "$ROOT/tools/web-ui/www/lang/en.json" \
    && grep -q '"notifyClawbot"' "$ROOT/tools/web-ui/www/lang/ja.json" \
    && grep -q '"smtpHost"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && ok "web 提醒通道分组卡片与语言包齐" || bad "web 提醒通道分组卡片与语言包齐"
check "web reset-password 示例" sh "$ROOT/tools/web-ui/web-ui.sh" reset-password
out="$(printf 'password=ruinyan' | cgi POST 'action=login' 16)"
case "$out" in *'"ok":true'*) ok "web 重置后默认密码能登录" ;; *) bad "web 重置后默认密码能登录" ;; esac
grep -q 'reset-password' "$ROOT/tools/web-ui/www/index.html" \
    && ok "web 页面写明 SSH 重置密码" || bad "web 页面写明 SSH 重置密码"
# 登录页不写默认密码值（仓 README 可写，页面只给 SSH 重置路）
if grep -rq '默认密码 ruinyan\|default password ruinyan\|default ruinyan\|初期パスワード ruinyan\|初期値 ruinyan' "$ROOT/tools/web-ui/www"; then
    bad "web 登录页不显示默认密码值"
else
    ok "web 登录页不显示默认密码值"
fi


# --- 纯 shell 工具批：默认关/监测/唤醒/备份/提醒/审计/二维码/信道/流量 ---
export RUINYAN_ROUTER_CONFIG="$TMP/toolconfig"
export RUINYAN_ROUTER_STATE="$TMP/toolstate"
export RUINYAN_ROUTER_LOG="$TMP/toollog"
mkdir -p "$TMP/toolbin"
cat > "$TMP/toolbin/notify" <<EOS
#!/bin/sh
echo "\$1 \$2" >> "$TMP/notify.log"
EOS
cat > "$TMP/toolbin/ping" <<'EOS'
#!/bin/sh
for a in "$@"; do last="$a"; done
case "$last" in
  *bad*) echo "3 packets transmitted, 0 received, 100% packet loss"; exit 1 ;;
  *slow*) printf '3 packets transmitted, 3 received, 0%% packet loss\nround-trip min/avg/max = 300.1/350.5/400.9 ms\n' ;;
  *) printf '3 packets transmitted, 3 received, 0%% packet loss\nrtt min/avg/max/mdev = 10.1/12.5/15.9/1.0 ms\n' ;;
esac
EOS
cat > "$TMP/toolbin/nc" <<EOS
#!/bin/sh
echo "args:\$*" >> "$TMP/nc.log"
cat > "$TMP/packet.bin"
EOS
chmod +x "$TMP/toolbin/notify" "$TMP/toolbin/ping" "$TMP/toolbin/nc"
export RUINYAN_NOTIFY_CMD="$TMP/toolbin/notify"
: > "$TMP/notify.log"

# 管理器转发与工具列表
out="$(sh "$ROOT/ruinyan-router.sh" tools)"
case "$out" in *net-monitor*wifi-qr*traffic-stats*) ok "管理器工具列表含新工具" ;; *) bad "管理器工具列表含新工具" ;; esac
check "管理器 net status" sh "$ROOT/ruinyan-router.sh" net status
check "管理器 wol list" sh "$ROOT/ruinyan-router.sh" wol list

# 默认关：tick 类工具未 enable 不执行
for t in net-monitor device-watch config-backup power-notify temp-alert exposure-audit firmware-ssh-check channel-scan traffic-stats; do
    out="$(sh "$ROOT/tools/$t/$t.sh" tick 2>&1)"
    case "$out" in *"默认关"*) ok "$t 默认关 tick 不执行" ;; *) bad "$t 默认关 tick 不执行" ;; esac
done

# net-monitor：ok/degraded/down/恢复边沿通知不重复
export PING_BIN="$TMP/toolbin/ping"
out="$(sh "$ROOT/tools/net-monitor/net-monitor.sh" check)"
case "$out" in *"result=ok"*) ok "net check 正常" ;; *) bad "net check 正常" ;; esac
sh "$ROOT/tools/net-monitor/net-monitor.sh" set targets slow1 >/dev/null
out="$(sh "$ROOT/tools/net-monitor/net-monitor.sh" check)"
case "$out" in *"result=degraded"*) ok "net 高延迟 degraded" ;; *) bad "net 高延迟 degraded" ;; esac
sh "$ROOT/tools/net-monitor/net-monitor.sh" set targets bad1 bad2 >/dev/null
if sh "$ROOT/tools/net-monitor/net-monitor.sh" check >/dev/null; then bad "net 断网退出码"; else ok "net 断网退出码"; fi
sh "$ROOT/tools/net-monitor/net-monitor.sh" enable >/dev/null
sh "$ROOT/tools/net-monitor/net-monitor.sh" set targets good1 >/dev/null
check "net tick 恢复" sh "$ROOT/tools/net-monitor/net-monitor.sh" tick
grep -q "net-monitor 网络恢复" "$TMP/notify.log" && ok "net 恢复通知" || bad "net 恢复通知"
n1="$(grep -c . "$TMP/notify.log")"
sh "$ROOT/tools/net-monitor/net-monitor.sh" tick >/dev/null
n2="$(grep -c . "$TMP/notify.log")"
[ "$n1" = "$n2" ] && ok "net 同状态不重复通知" || bad "net 同状态不重复通知"
[ "$(stat -c %a "$RUINYAN_ROUTER_CONFIG/net-monitor.conf")" = "600" ] && ok "工具配置 600" || bad "工具配置 600"

# device-watch：list/基线/上下线通知
printf '1700000000 aa:bb:cc:dd:ee:01 192.168.1.50 phone-1 01:aa\n1700000000 aa:bb:cc:dd:ee:02 192.168.1.51 laptop *\n' > "$TMP/dhcp2.leases"
printf 'IP address HW type Flags HW address Mask Device\n192.168.1.50 0x1 0x2 aa:bb:cc:dd:ee:01 * br-lan\n' > "$TMP/arp2"
out="$(env DHCP_LEASES="$TMP/dhcp2.leases" PROC_NET_ARP="$TMP/arp2" sh "$ROOT/tools/device-watch/device-watch.sh" list)"
case "$out" in *phone-1*在线*laptop*离线*) ok "devices list 在线判定" ;; *) bad "devices list 在线判定" ;; esac
sh "$ROOT/tools/device-watch/device-watch.sh" enable >/dev/null
out="$(env DHCP_LEASES="$TMP/dhcp2.leases" PROC_NET_ARP="$TMP/arp2" sh "$ROOT/tools/device-watch/device-watch.sh" check)"
case "$out" in *"首次快照"*) ok "devices 首次基线不通知" ;; *) bad "devices 首次基线不通知" ;; esac
printf 'IP address HW type Flags HW address Mask Device\n192.168.1.51 0x1 0x2 aa:bb:cc:dd:ee:02 * br-lan\n' > "$TMP/arp2"
out="$(env DHCP_LEASES="$TMP/dhcp2.leases" PROC_NET_ARP="$TMP/arp2" sh "$ROOT/tools/device-watch/device-watch.sh" check)"
case "$out" in *"新上线"*ee:02*"已离线"*ee:01*) ok "devices 上下线检出" ;; *) bad "devices 上下线检出" ;; esac
grep -q "device-watch 设备上下线" "$TMP/notify.log" && ok "devices 变化通知" || bad "devices 变化通知"

# wol：存设备/魔术包 102 字节/非法 MAC 拒绝
export NC_BIN="$TMP/toolbin/nc"
check "wol add" sh "$ROOT/tools/wol/wol.sh" add desktop aa:bb:cc:dd:ee:ff
out="$(sh "$ROOT/tools/wol/wol.sh" list)"
case "$out" in *"desktop aa:bb:cc:dd:ee:ff"*) ok "wol list" ;; *) bad "wol list" ;; esac
check "wol wake" sh "$ROOT/tools/wol/wol.sh" wake desktop
[ "$(wc -c < "$TMP/packet.bin")" = "102" ] && ok "wol 魔术包 102 字节" || bad "wol 魔术包 102 字节"
head -c 12 "$TMP/packet.bin" | od -An -tx1 | grep -q "ff ff ff ff ff ff aa bb cc dd ee ff" \
    && ok "wol 魔术包内容" || bad "wol 魔术包内容"
if sh "$ROOT/tools/wol/wol.sh" add bad not-a-mac >/dev/null 2>&1; then bad "wol 非法 MAC 拒绝"; else ok "wol 非法 MAC 拒绝"; fi

# config-backup：备份/轮转/dry-run 不落文件/confirm 恢复/校验拦截
mkdir -p "$TMP/backupsrc/sub"; echo hello-backup > "$TMP/backupsrc/sub/file.txt"
export RUINYAN_BACKUP_SOURCES="$TMP/backupsrc" RUINYAN_BACKUP_DIR="$TMP/backupdir"
check "backup 当场备" sh "$ROOT/tools/config-backup/config-backup.sh" backup
bf="$(ls "$TMP/backupdir"/ruinyan-backup-*.tar.gz | head -n 1)"
[ -f "$bf.sha256" ] && ok "backup sha256 sidecar" || bad "backup sha256 sidecar"
out="$(sh "$ROOT/tools/config-backup/config-backup.sh" restore "$bf" --dry-run)"
case "$out" in *"[dry-run]"*file.txt*) ok "backup restore dry-run 列内容" ;; *) bad "backup restore dry-run 列内容" ;; esac
[ ! -e "$TMP/restored" ] && ok "backup dry-run 不落文件" || bad "backup dry-run 不落文件"
check "backup restore confirm" env RUINYAN_RESTORE_ROOT="$TMP/restored" \
    sh "$ROOT/tools/config-backup/config-backup.sh" restore "$bf" --confirm
grep -rq hello-backup "$TMP/restored" && ok "backup 恢复内容一致" || bad "backup 恢复内容一致"
echo tampered >> "$bf"
if sh "$ROOT/tools/config-backup/config-backup.sh" restore "$bf" --dry-run >/dev/null 2>&1; then
    bad "backup 篡改校验拦截"
else ok "backup 篡改校验拦截"; fi
sh "$ROOT/tools/config-backup/config-backup.sh" set keep 2 >/dev/null
touch -t 202001010000 "$TMP/backupdir/ruinyan-backup-20200101-000000.tar.gz"
touch -t 202101010000 "$TMP/backupdir/ruinyan-backup-20210101-000000.tar.gz"
sh "$ROOT/tools/config-backup/config-backup.sh" backup >/dev/null
[ "$(ls "$TMP/backupdir"/ruinyan-backup-*.tar.gz | wc -l)" = "2" ] && ok "backup 轮转保留份数" || bad "backup 轮转保留份数"
sh "$ROOT/tools/config-backup/config-backup.sh" enable >/dev/null
out="$(sh "$ROOT/tools/config-backup/config-backup.sh" tick)"
case "$out" in *"跳过"*) ok "backup tick 间隔内跳过" ;; *) bad "backup tick 间隔内跳过" ;; esac

# power-notify：基线/同开机/重启通知带停机估算
echo boot-aaa > "$TMP/boot_id"; echo "3600.00 7000.00" > "$TMP/uptime"
export BOOT_ID_FILE="$TMP/boot_id" PROC_UPTIME="$TMP/uptime"
sh "$ROOT/tools/power-notify/power-notify.sh" enable >/dev/null
out="$(sh "$ROOT/tools/power-notify/power-notify.sh" check)"
case "$out" in *"首次记录"*) ok "power 首次基线" ;; *) bad "power 首次基线" ;; esac
out="$(sh "$ROOT/tools/power-notify/power-notify.sh" check)"
case "$out" in *"没重启"*) ok "power 同开机" ;; *) bad "power 同开机" ;; esac
# 把心跳拨回 2 小时前，再换 boot_id 模拟停电重启
sed -i "s/^last_seen_epoch=.*/last_seen_epoch=$(( $(date +%s) - 7200 ))/" "$RUINYAN_ROUTER_STATE/power-notify.state"
echo boot-bbb > "$TMP/boot_id"; echo "60.00 100.00" > "$TMP/uptime"
out="$(sh "$ROOT/tools/power-notify/power-notify.sh" check)"
case "$out" in *"重启/来电恢复"*"分钟"*) ok "power 重启检出" ;; *) bad "power 重启检出" ;; esac
grep -q "power-notify 路由器重启" "$TMP/notify.log" && ok "power 来电通知" || bad "power 来电通知"

# temp-alert：过热首报/恢复/无传感器 unknown
mkdir -p "$TMP/thermal/thermal_zone0"
echo cpu-thermal > "$TMP/thermal/thermal_zone0/type"; echo 91000 > "$TMP/thermal/thermal_zone0/temp"
export THERMAL_DIR="$TMP/thermal"
sh "$ROOT/tools/temp-alert/temp-alert.sh" enable >/dev/null
if sh "$ROOT/tools/temp-alert/temp-alert.sh" check >/dev/null; then bad "temp 过热退出码"; else ok "temp 过热退出码"; fi
grep -q "temp-alert 路由器过热" "$TMP/notify.log" && ok "temp 过热首报通知" || bad "temp 过热首报通知"
echo 70000 > "$TMP/thermal/thermal_zone0/temp"
check "temp 恢复" sh "$ROOT/tools/temp-alert/temp-alert.sh" check
grep -q "temp-alert 路由器温度恢复" "$TMP/notify.log" && ok "temp 恢复通知" || bad "temp 恢复通知"
out="$(env THERMAL_DIR="$TMP/no-thermal" sh "$ROOT/tools/temp-alert/temp-alert.sh" check || true)"
case "$out" in *"result=unknown"*) ok "temp 无传感器 unknown" ;; *) bad "temp 无传感器 unknown" ;; esac

# exposure-audit：发现/不重复/干净
printf 'tcp 0 0 0.0.0.0:23 0.0.0.0:* LISTEN\ntcp 0 0 192.168.1.1:80 0.0.0.0:* LISTEN\n' > "$TMP/netstat-audit.txt"
printf -- '-A MINIUPNPD -d 192.168.1.50/32 -p tcp --dport 8080 -j DNAT --to-destination 192.168.1.50:8080\n' > "$TMP/iptables-audit.txt"
sh "$ROOT/tools/exposure-audit/exposure-audit.sh" enable >/dev/null
out="$(env NETSTAT_FILE="$TMP/netstat-audit.txt" IPTABLES_FILE="$TMP/iptables-audit.txt" sh "$ROOT/tools/exposure-audit/exposure-audit.sh" check || true)"
case "$out" in *"23 (Telnet)"*"UPnP 自动转发"*) ok "audit 发现暴露" ;; *) bad "audit 发现暴露" ;; esac
grep -q "exposure-audit 端口暴露审计有新发现" "$TMP/notify.log" && ok "audit 新发现通知" || bad "audit 新发现通知"
n1="$(grep -c . "$TMP/notify.log")"
env NETSTAT_FILE="$TMP/netstat-audit.txt" IPTABLES_FILE="$TMP/iptables-audit.txt" sh "$ROOT/tools/exposure-audit/exposure-audit.sh" check >/dev/null 2>&1 || true
n2="$(grep -c . "$TMP/notify.log")"
[ "$n1" = "$n2" ] && ok "audit 同批不重复通知" || bad "audit 同批不重复通知"
printf 'tcp 0 0 192.168.1.1:22 0.0.0.0:* LISTEN\n' > "$TMP/netstat-audit.txt"; : > "$TMP/iptables-audit.txt"
out="$(env NETSTAT_FILE="$TMP/netstat-audit.txt" IPTABLES_FILE="$TMP/iptables-audit.txt" sh "$ROOT/tools/exposure-audit/exposure-audit.sh" check)"
case "$out" in *"审计通过"*) ok "audit 干净通过" ;; *) bad "audit 干净通过" ;; esac

# firmware-ssh-check：基线/通过/固件变化通知/公钥缺失
mkdir -p "$TMP/router-ssh-test"; touch "$TMP/router-ssh-test/restore-ssh.sh"
echo 'ssh-rsa AAAATESTKEY test@example' > "$TMP/authorized_keys_test"
printf 'DISTRIB_RELEASE="1.0.0"\n' > "$TMP/fw_release"
printf 'tcp 0 0 192.168.1.1:22 0.0.0.0:* LISTEN\n' > "$TMP/netstat-fw.txt"
export FIRMWARE_FILE="$TMP/fw_release" AUTHORIZED_KEYS="$TMP/authorized_keys_test" \
    ROUTER_SSH_DIR="$TMP/router-ssh-test" NETSTAT_FILE="$TMP/netstat-fw.txt"
check "fw record 基线" sh "$ROOT/tools/firmware-ssh-check/firmware-ssh-check.sh" record
check "fw check 通过" sh "$ROOT/tools/firmware-ssh-check/firmware-ssh-check.sh" check
printf 'DISTRIB_RELEASE="1.1.0"\n' > "$TMP/fw_release"
sh "$ROOT/tools/firmware-ssh-check/firmware-ssh-check.sh" enable >/dev/null
if sh "$ROOT/tools/firmware-ssh-check/firmware-ssh-check.sh" check >/dev/null; then
    bad "fw 固件变化退出码"
else ok "fw 固件变化退出码"; fi
grep -q "firmware-ssh-check 固件版本变了" "$TMP/notify.log" && ok "fw 固件变化通知" || bad "fw 固件变化通知"
sh "$ROOT/tools/firmware-ssh-check/firmware-ssh-check.sh" record >/dev/null
out="$(env AUTHORIZED_KEYS="$TMP/no-keys" sh "$ROOT/tools/firmware-ssh-check/firmware-ssh-check.sh" check || true)"
case "$out" in *"公钥文件不存在"*) ok "fw 公钥缺失检出" ;; *) bad "fw 公钥缺失检出" ;; esac

# wifi-qr：载荷转义/终端图/SVG/分享页/矩阵尺寸/超长拒绝
out="$(sh "$ROOT/tools/wifi-qr/wifi-qr.sh" payload --ssid 'Example;WiFi' --password 'p@ss:word,1')"
[ "$out" = 'WIFI:T:WPA;S:Example\;WiFi;P:p@ss\:word\,1;;' ] && ok "wifi-qr 载荷转义" || bad "wifi-qr 载荷转义"
out="$(sh "$ROOT/tools/wifi-qr/wifi-qr.sh" text --ssid ExampleWiFi --password example-password)"
case "$out" in *█*) ok "wifi-qr 终端二维码" ;; *) bad "wifi-qr 终端二维码" ;; esac
out="$(sh "$ROOT/tools/wifi-qr/wifi-qr.sh" svg --ssid ExampleWiFi --password example-password)"
case "$out" in *'<svg'*'</svg>'*) ok "wifi-qr SVG" ;; *) bad "wifi-qr SVG" ;; esac
check "wifi-qr html 分享页" sh "$ROOT/tools/wifi-qr/wifi-qr.sh" html --ssid ExampleWiFi --password example-password
grep -q ExampleWiFi "$RUINYAN_ROUTER_STATE/wifi-qr.html" && ok "wifi-qr 分享页含 SSID" || bad "wifi-qr 分享页含 SSID"
[ "$(stat -c %a "$RUINYAN_ROUTER_STATE/wifi-qr.html")" = "600" ] && ok "wifi-qr 分享页 600" || bad "wifi-qr 分享页 600"
# busybox awk 兼容：变量后跟括号会被当函数调用，拼接须带 ""；svg 不用 \" 转义
if grep -Eq '(bits|final|line)=[a-z]+ \(' "$ROOT/tools/wifi-qr/wifi-qr.sh"; then
    bad "wifi-qr busybox awk 拼接兼容"
else ok "wifi-qr busybox awk 拼接兼容"; fi
case "$out" in *'\\"'*) bad "wifi-qr SVG 无反斜杠引号";; *) ok "wifi-qr SVG 无反斜杠引号";; esac
lines="$(sh "$ROOT/tools/wifi-qr/wifi-qr.sh" matrix --ssid ExampleWiFi --password example-password | wc -l)"
[ "$lines" = "33" ] && ok "wifi-qr 矩阵版本4尺寸" || bad "wifi-qr 矩阵版本4尺寸"
if sh "$ROOT/tools/wifi-qr/wifi-qr.sh" svg --ssid "$(printf 'A%.0s' $(seq 1 80))" --password "$(printf 'B%.0s' $(seq 1 80))" >/dev/null 2>&1; then
    bad "wifi-qr 超长载荷拒绝"
else ok "wifi-qr 超长载荷拒绝"; fi

# channel-scan：拥堵打分与建议
cat > "$TMP/iwscan.txt" <<'EOF'
BSS aa:bb:cc:dd:ee:01(on wlan0)
	freq: 2412
	signal: -40.00 dBm
	SSID: NeighborA
	DS Parameter set: channel 1
BSS aa:bb:cc:dd:ee:02(on wlan0)
	freq: 2437
	signal: -80.00 dBm
	SSID: NeighborB
	DS Parameter set: channel 6
BSS aa:bb:cc:dd:ee:03(on wlan0)
	freq: 5180
	signal: -60.00 dBm
	SSID: Neighbor5G
EOF
out="$(env IW_SCAN_FILE="$TMP/iwscan.txt" CURRENT_CHANNEL=1 sh "$ROOT/tools/channel-scan/channel-scan.sh" scan)"
case "$out" in *"建议：2.4G 用信道 11"*"当前信道：1"*) ok "channel 扫描建议" ;; *) bad "channel 扫描建议" ;; esac

# channel-scan：iw 不通（博通 nl80211 缺失）时 iwinfo 探测 wl 接口双频扫描
mkdir -p "$TMP/netdir/wl0" "$TMP/netdir/wl1" "$TMP/netdir/wl5" "$TMP/netdir/eth0"
cat > "$TMP/toolbin/iwinfo" <<'EOS'
#!/bin/sh
case "$1 $2" in
  "wl0 info") echo "wl0 ESSID: Home5G"; echo " Mode: Master  Channel: 44 (5.220 GHz)" ;;
  "wl1 info") echo "wl1 ESSID: Home24"; echo " Mode: Master  Channel: 7 (2.442 GHz)" ;;
  "wl5 info") echo "wl5 ESSID: MiMesh_x"; echo " Mode: Master  Channel: 44 (5.220 GHz)" ;;
  "wl1 scan") printf 'Cell 01 - Address: AA:BB:CC:DD:EE:01\n ESSID: NeighborA\n Mode: ax  Channel: 1\n Signal: -52  Quality: 0/0\n\nCell 02 - Address: AA:BB:CC:DD:EE:02\n ESSID: NeighborB\n Mode: n  Channel: 11\n Signal: -70  Quality: 0/0\n' ;;
  "wl0 scan") printf 'Cell 01 - Address: AA:BB:CC:DD:EE:03\n ESSID: Neighbor5G\n Mode: ax  Channel: 36\n Signal: -60  Quality: 0/0\n' ;;
  *) exit 1 ;;
esac
EOS
chmod +x "$TMP/toolbin/iwinfo"
out="$(env PATH="$TMP/toolbin:$PATH" IW_BIN="$TMP/toolbin/no-iw" RUINYAN_NET_DIR="$TMP/netdir" sh "$ROOT/tools/channel-scan/channel-scan.sh" scan)"
case "$out" in *NeighborA*Neighbor5G*"当前信道：7"*) ok "channel-scan iwinfo 双频探测";; *) bad "channel-scan iwinfo 双频探测";; esac

# traffic-stats：采样增量/日统计/每设备/setup 门禁
cat > "$TMP/netdev" <<'EOF'
Inter-|   Receive                                                |  Transmit
 face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
    lo: 1000 10 0 0 0 0 0 0 1000 10 0 0 0 0 0 0
  eth0: 1048576 100 0 0 0 0 0 0 524288 50 0 0 0 0 0 0
EOF
export PROC_NET_DEV="$TMP/netdev"
out="$(sh "$ROOT/tools/traffic-stats/traffic-stats.sh" sample)"
case "$out" in *eth0*"首次采样"*) ok "traffic 首次采样" ;; *) bad "traffic 首次采样" ;; esac
sed -i 's/1048576 100/3145728 300/; s/524288 50/1048576 100/' "$TMP/netdev"
out="$(sh "$ROOT/tools/traffic-stats/traffic-stats.sh" sample)"
case "$out" in *"收+2.00MB"*) ok "traffic 增量计算" ;; *) bad "traffic 增量计算" ;; esac
out="$(sh "$ROOT/tools/traffic-stats/traffic-stats.sh" daily)"
case "$out" in *eth0*"2.00MB"*) ok "traffic 日统计" ;; *) bad "traffic 日统计" ;; esac
cat > "$TMP/ipt-traffic.txt" <<'EOF'
Chain RUINYAN_TRAFFIC (1 references)
 pkts bytes target prot opt in out source destination
  100 1048576 RETURN all -- * * 192.168.1.50 0.0.0.0/0
  200 2097152 RETURN all -- * * 0.0.0.0/0 192.168.1.50
EOF
out="$(env IPTABLES_FILE="$TMP/ipt-traffic.txt" sh "$ROOT/tools/traffic-stats/traffic-stats.sh" devices)"
case "$out" in *"192.168.1.50"*"上传 1.00MB"*"下载 2.00MB"*) ok "traffic 每设备计数" ;; *) bad "traffic 每设备计数" ;; esac
out="$(env DHCP_LEASES="$TMP/dhcp2.leases" sh "$ROOT/tools/traffic-stats/traffic-stats.sh" setup --dry-run)"
case "$out" in *"[dry-run]"*RUINYAN_TRAFFIC*) ok "traffic setup dry-run" ;; *) bad "traffic setup dry-run" ;; esac
if sh "$ROOT/tools/traffic-stats/traffic-stats.sh" setup --confirm >/dev/null 2>&1; then
    bad "traffic setup 未 enable 拒绝"
else ok "traffic setup 未 enable 拒绝"; fi

# README 示例原样（仓库根目录相对路径，假数据源已注入）
out="$(cd "$ROOT" && sh tools/net-monitor/net-monitor.sh status)"
case "$out" in *"tool=net-monitor"*) ok "示例 net-monitor status" ;; *) bad "示例 net-monitor status" ;; esac
out="$(cd "$ROOT" && sh tools/wifi-qr/wifi-qr.sh payload --ssid ExampleWiFi --password example-password)"
[ "$out" = 'WIFI:T:WPA;S:ExampleWiFi;P:example-password;;' ] && ok "示例 wifi-qr payload" || bad "示例 wifi-qr payload"
out="$(cd "$ROOT" && IW_SCAN_FILE="$TMP/iwscan.txt" CURRENT_CHANNEL=1 sh tools/channel-scan/channel-scan.sh scan)"
case "$out" in *"建议"*) ok "示例 channel-scan scan" ;; *) bad "示例 channel-scan scan" ;; esac
out="$(cd "$ROOT" && sh tools/traffic-stats/traffic-stats.sh sample)"
case "$out" in *eth0*) ok "示例 traffic-stats sample" ;; *) bad "示例 traffic-stats sample" ;; esac


# --- 规划工具批：device-control/ddns/dns-filter/speedtest/topology/file-share/guest/mqtt/pxe ---
# device-control：登记/dry-run/非法拒绝/未enable apply拒绝
out="$(sh "$ROOT/tools/device-control/device-control.sh" block aa:bb:cc:dd:ee:ff 60)"
case "$out" in *已登记禁网*) ok "control block 登记";; *) bad "control block 登记";; esac
out="$(sh "$ROOT/tools/device-control/device-control.sh" apply --dry-run)"
case "$out" in *RUINYAN_CONTROL*DROP*) ok "control apply dry-run";; *) bad "control apply dry-run";; esac
if sh "$ROOT/tools/device-control/device-control.sh" block not-a-target >/dev/null 2>&1; then bad "control 非法目标拒绝"; else ok "control 非法目标拒绝"; fi
if sh "$ROOT/tools/device-control/device-control.sh" apply >/dev/null 2>&1; then bad "control 未enable apply拒绝"; else ok "control 未enable apply拒绝"; fi
sh "$ROOT/tools/device-control/device-control.sh" limit 192.168.1.50 2048 >/dev/null
out="$(sh "$ROOT/tools/device-control/device-control.sh" apply --dry-run)"
case "$out" in *htb*2048kbit*) ok "control limit dry-run";; *) bad "control limit dry-run";; esac

# ddns：check 私网明说/更新/不变不重复/token不回显
echo 100.100.1.2 > "$TMP/ddns_ip"; echo "" > "$TMP/ddns_ip6"
export DDNS_IP_FILE="$TMP/ddns_ip" DDNS_IP6_FILE="$TMP/ddns_ip6"
out="$(sh "$ROOT/tools/ddns/ddns.sh" check)"
case "$out" in *私网*) ok "ddns 私网明说";; *) bad "ddns 私网明说";; esac
cat > "$TMP/toolbin/ddns-fetch" <<'EOS'
#!/bin/sh
echo "$1" >> "$DDNS_FETCH_LOG"; echo OK
EOS
chmod +x "$TMP/toolbin/ddns-fetch"; export DDNS_FETCH_CMD="$TMP/toolbin/ddns-fetch" DDNS_FETCH_LOG="$TMP/ddns_fetch.log"; : > "$DDNS_FETCH_LOG"
sh "$ROOT/tools/ddns/ddns.sh" set host example >/dev/null
sh "$ROOT/tools/ddns/ddns.sh" set url 'https://example.com/update?host={host}&token=SECRETTOKEN&ip={ip}' >/dev/null
out="$(sh "$ROOT/tools/ddns/ddns.sh" update)"
case "$out" in *已更新*) ok "ddns update";; *) bad "ddns update";; esac
case "$out" in *SECRETTOKEN*) bad "ddns token不回显";; *) ok "ddns token不回显";; esac
out="$(sh "$ROOT/tools/ddns/ddns.sh" update)"
case "$out" in *没变*) ok "ddns 不变不重复";; *) bad "ddns 不变不重复";; esac
grep -q 'ip=100.100.1.2' "$DDNS_FETCH_LOG" && ok "ddns 模板替换" || bad "ddns 模板替换"

# dns-filter：生成/白名单/去重/apply dry-run
cat > "$TMP/toolbin/dns-fetch" <<'EOS'
#!/bin/sh
printf '0.0.0.0 ads.example.com\n127.0.0.1 tracker.example.net\nplain.example.org\n# comment\n0.0.0.0 ads.example.com\n'
EOS
chmod +x "$TMP/toolbin/dns-fetch"; export DNS_FILTER_FETCH_CMD="$TMP/toolbin/dns-fetch"
sh "$ROOT/tools/dns-filter/dns-filter.sh" set urls https://example.com/hosts.txt >/dev/null
sh "$ROOT/tools/dns-filter/dns-filter.sh" allow tracker.example.net >/dev/null
out="$(sh "$ROOT/tools/dns-filter/dns-filter.sh" update)"
case "$out" in *"2 条"*) ok "dns-filter 生成去重白名单";; *) bad "dns-filter 生成去重白名单";; esac
out="$(sh "$ROOT/tools/dns-filter/dns-filter.sh" apply --dry-run)"
case "$out" in *addnhosts*) ok "dns-filter apply dry-run";; *) bad "dns-filter apply dry-run";; esac

# speedtest：假下载计速/历史
cat > "$TMP/toolbin/speed-fetch" <<'EOS'
#!/bin/sh
echo 12500000
EOS
chmod +x "$TMP/toolbin/speed-fetch"; export SPEEDTEST_FETCH_CMD="$TMP/toolbin/speed-fetch"
sh "$ROOT/tools/speedtest/speedtest.sh" set url https://example.com/big.bin >/dev/null
out="$(sh "$ROOT/tools/speedtest/speedtest.sh" run)"
case "$out" in *Mbps*) ok "speedtest run";; *) bad "speedtest run";; esac
out="$(sh "$ROOT/tools/speedtest/speedtest.sh" history 1)"
case "$out" in *down_mbps*) ok "speedtest history";; *) bad "speedtest history";; esac

# topology：text/json/html
out="$(env DHCP_LEASES="$TMP/dhcp2.leases" PROC_NET_ARP="$TMP/arp2" TOPOLOGY_LAN_IP=192.168.1.1 sh "$ROOT/tools/topology/topology.sh" text)"
case "$out" in *路由器*laptop*) ok "topology text";; *) bad "topology text";; esac
out="$(env DHCP_LEASES="$TMP/dhcp2.leases" PROC_NET_ARP="$TMP/arp2" sh "$ROOT/tools/topology/topology.sh" json)"
case "$out" in *'"devices"'*laptop*) ok "topology json";; *) bad "topology json";; esac
check "topology html" env DHCP_LEASES="$TMP/dhcp2.leases" PROC_NET_ARP="$TMP/arp2" sh "$ROOT/tools/topology/topology.sh" html

# file-share：牵线直传（信令中转不存文件）/未enable拒绝/旧暂存已移除
export RUINYAN_SHARE_DIR="$TMP/share-test"
if sh "$ROOT/tools/file-share/file-share.sh" start 5 >/dev/null 2>&1; then bad "share 未enable拒绝"; else ok "share 未enable拒绝"; fi
if sh "$ROOT/tools/file-share/file-share.sh" put "$TMP/share-file.txt" >/dev/null 2>&1; then bad "share 旧暂存 put 已移除"; else ok "share 旧暂存 put 已移除"; fi
cat > "$TMP/toolbin/uhttpd" <<'EOS'
#!/bin/sh
echo "uhttpd $*" >> "$UHTTPD_LOG"; sleep 30
EOS
chmod +x "$TMP/toolbin/uhttpd"
sh "$ROOT/tools/file-share/file-share.sh" enable >/dev/null
out="$(env PATH="$TMP/toolbin:$PATH" FILE_SHARE_IP=192.168.1.1 sh "$ROOT/tools/file-share/file-share.sh" start 5)"
case "$out" in *"只牵线不存文件"*) ok "share start 直传说明";; *) bad "share start 直传说明";; esac
tok="$(ls "$TMP/share-test/www")"
grep -q RTCPeerConnection "$TMP/share-test/www/$tok/index.html" \
    && grep -q 'cgi-bin/signal.cgi' "$TMP/share-test/www/$tok/index.html" \
    && ok "share 页面 WebRTC 直传" || bad "share 页面 WebRTC 直传"
[ ! -e "$TMP/share-test/www/$tok/upload.cgi" ] && [ -x "$TMP/share-test/www/$tok/cgi-bin/signal.cgi" ] && [ ! -d "$TMP/share-test/files" ] \
    && ok "share 无暂存上传/目录" || bad "share 无暂存上传/目录"
# 信令 CGI：offer 存取、ICE 追加、非法 kind 拒绝、超大拒绝
printf '{"sdp":"offer-x"}' | env REQUEST_METHOD=POST QUERY_STRING='room=abc123&kind=offer' CONTENT_LENGTH=17 \
    sh "$TMP/share-test/www/$tok/cgi-bin/signal.cgi" >/dev/null
out="$(env REQUEST_METHOD=GET QUERY_STRING='room=abc123&kind=offer' sh "$TMP/share-test/www/$tok/cgi-bin/signal.cgi")"
case "$out" in *offer-x*) ok "share 信令 offer 存取";; *) bad "share 信令 offer 存取";; esac
printf '{"candidate":"c1"}' | env REQUEST_METHOD=POST QUERY_STRING='room=abc123&kind=ice-a' CONTENT_LENGTH=18 \
    sh "$TMP/share-test/www/$tok/cgi-bin/signal.cgi" >/dev/null
printf '{"candidate":"c2"}' | env REQUEST_METHOD=POST QUERY_STRING='room=abc123&kind=ice-a' CONTENT_LENGTH=18 \
    sh "$TMP/share-test/www/$tok/cgi-bin/signal.cgi" >/dev/null
out="$(env REQUEST_METHOD=GET QUERY_STRING='room=abc123&kind=ice-a' sh "$TMP/share-test/www/$tok/cgi-bin/signal.cgi")"
case "$out" in *c1*c2*) ok "share 信令 ICE 追加";; *) bad "share 信令 ICE 追加";; esac
out="$(env REQUEST_METHOD=GET QUERY_STRING='room=abc123&kind=evil' sh "$TMP/share-test/www/$tok/cgi-bin/signal.cgi")"
case "$out" in *"400"*) ok "share 信令非法 kind 拒绝";; *) bad "share 信令非法 kind 拒绝";; esac
out="$(printf 'x' | env REQUEST_METHOD=POST QUERY_STRING='room=abc123&kind=offer' CONTENT_LENGTH=999999 \
    sh "$TMP/share-test/www/$tok/cgi-bin/signal.cgi")"
case "$out" in *"413"*) ok "share 信令超大拒绝";; *) bad "share 信令超大拒绝";; esac
out="$(sh "$ROOT/tools/file-share/file-share.sh" status)"
case "$out" in *"mode=direct-only"*) ok "share status 直传模式";; *) bad "share status 直传模式";; esac
case "$out" in *"url=http://192.168.1.1:18081/$tok/"*) ok "share status 带完整直传链接";; *) bad "share status 带完整直传链接";; esac
grep -q 'share-url' "$ROOT/tools/web-ui/www/index.html" && grep -q 'share-copy' "$ROOT/tools/web-ui/www/index.html" \
    && ok "share 网页卡片显示可复制链接" || bad "share 网页卡片显示可复制链接"
sh "$ROOT/tools/file-share/file-share.sh" stop >/dev/null
[ ! -e "$TMP/share-test" ] && ok "share stop清信令目录" || bad "share stop清信令目录"
sh "$ROOT/tools/file-share/file-share.sh" disable >/dev/null

# 本体卸载：dry-run/无确认拒绝/purge 二次确认/保留配置/cron+hosts 清理
mkdir -p "$TMP/install/tools/file-share" "$TMP/install/web-ui" "$TMP/install/config" "$TMP/install/state" "$TMP/install/custom"
cp "$ROOT/ruinyan-router.sh" "$TMP/install/ruinyan-router.sh"
printf '#!/bin/sh\necho disabled >> "$UNINSTALL_LOG"\n' > "$TMP/install/tools/file-share/file-share.sh"
printf '#!/bin/sh\necho web-disabled >> "$UNINSTALL_LOG"\n' > "$TMP/install/web-ui/web-ui.sh"
echo "keepme=1" > "$TMP/install/config/web-ui.conf"
printf '0 3 * * * /bin/true # system\n* * * * * sh x tick # RuiNyanRouter tool:file-share\n' > "$TMP/crontab"
cat > "$TMP/toolbin/uci" <<'EOS'
#!/bin/sh
echo "uci $*" >> "$UNINSTALL_LOG"
EOS
chmod +x "$TMP/toolbin/uci"
export UNINSTALL_LOG="$TMP/uninstall.log"; : > "$UNINSTALL_LOG"
out="$(env RUINYAN_INSTALL_DIR="$TMP/install" RUINYAN_CRONTAB_FILE="$TMP/crontab" UCI_BIN="$TMP/toolbin/uci" DNSMASQ_INIT=/bin/true sh "$TMP/install/ruinyan-router.sh" uninstall --dry-run)"
case "$out" in *dry-run*) ok "uninstall dry-run";; *) bad "uninstall dry-run";; esac
if env RUINYAN_INSTALL_DIR="$TMP/install" sh "$TMP/install/ruinyan-router.sh" uninstall >/dev/null 2>&1; then
    bad "uninstall 无确认拒绝"; else ok "uninstall 无确认拒绝"; fi
if env RUINYAN_INSTALL_DIR="$TMP/install" sh "$TMP/install/ruinyan-router.sh" uninstall --purge --confirm >/dev/null 2>&1; then
    bad "uninstall purge 二次确认"; else ok "uninstall purge 二次确认"; fi
env RUINYAN_INSTALL_DIR="$TMP/install" RUINYAN_CRONTAB_FILE="$TMP/crontab" UCI_BIN="$TMP/toolbin/uci" DNSMASQ_INIT=/bin/true \
    sh "$TMP/install/ruinyan-router.sh" uninstall --confirm >/dev/null
[ ! -e "$TMP/install/ruinyan-router.sh" ] && [ -f "$TMP/install/config/web-ui.conf" ] \
    && ok "uninstall 保留配置删程序" || bad "uninstall 保留配置删程序"
grep -q "system" "$TMP/crontab" && ! grep -q "RuiNyanRouter tool" "$TMP/crontab" \
    && ok "uninstall cron 只摘标记行" || bad "uninstall cron 只摘标记行"
grep -q "del_list.*addnhosts" "$UNINSTALL_LOG" && grep -q "web-disabled" "$UNINSTALL_LOG" \
    && ok "uninstall 停服务卸 hosts" || bad "uninstall 停服务卸 hosts"
mkdir -p "$TMP/install2/config"; cp "$ROOT/ruinyan-router.sh" "$TMP/install2/ruinyan-router.sh"
env RUINYAN_INSTALL_DIR="$TMP/install2" RUINYAN_CRONTAB_FILE="$TMP/crontab" UCI_BIN="$TMP/toolbin/uci" DNSMASQ_INIT=/bin/true \
    sh "$TMP/install2/ruinyan-router.sh" uninstall --purge --confirm --confirm-delete-config >/dev/null
[ ! -e "$TMP/install2" ] && ok "uninstall purge 卸干净" || bad "uninstall purge 卸干净"
grep -q 'rr-uninstall' "$ROOT/tools/web-ui/www/index.html" && grep -q 'uninstall-router' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
    && ok "uninstall 网页入口" || bad "uninstall 网页入口"

# 恢复出厂：dry-run/无确认拒绝/二次确认/清配置保程序与 Tailscale/SSH 标记不动
mkdir -p "$TMP/factory/tools/file-share" "$TMP/factory/tools/web-ui" "$TMP/factory/config" \
         "$TMP/factory/state" "$TMP/factory/custom" "$TMP/factory/backup"
cp "$ROOT/ruinyan-router.sh" "$TMP/factory/ruinyan-router.sh"
printf '#!/bin/sh\necho disabled >> "$UNINSTALL_LOG"\n' > "$TMP/factory/tools/file-share/file-share.sh"
printf '#!/bin/sh\necho "web $1" >> "$UNINSTALL_LOG"\n' > "$TMP/factory/tools/web-ui/web-ui.sh"
echo "secret=1" > "$TMP/factory/config/notify.conf"
echo x > "$TMP/factory/state/s"; echo x > "$TMP/factory/custom/c"; echo x > "$TMP/factory/backup/b"
printf '0 3 * * * /bin/true # system\n* * * * * sh x tick # RuiNyanRouter tool:file-share\n' > "$TMP/crontab2"
out="$(env RUINYAN_INSTALL_DIR="$TMP/factory" sh "$TMP/factory/ruinyan-router.sh" factory-reset --dry-run)"
case "$out" in *Tailscale*dry-run*) ok "factory-reset dry-run";; *) bad "factory-reset dry-run";; esac
if env RUINYAN_INSTALL_DIR="$TMP/factory" sh "$TMP/factory/ruinyan-router.sh" factory-reset >/dev/null 2>&1; then
    bad "factory-reset 无确认拒绝"; else ok "factory-reset 无确认拒绝"; fi
if env RUINYAN_INSTALL_DIR="$TMP/factory" sh "$TMP/factory/ruinyan-router.sh" factory-reset --confirm >/dev/null 2>&1; then
    bad "factory-reset 二次确认"; else ok "factory-reset 二次确认"; fi
env RUINYAN_INSTALL_DIR="$TMP/factory" RUINYAN_ROUTER_CONFIG="$TMP/factory/config" RUINYAN_CRONTAB_FILE="$TMP/crontab2" \
    UCI_BIN="$TMP/toolbin/uci" DNSMASQ_INIT=/bin/true RUINYAN_FACTORY_NO_RESTART=1 \
    sh "$TMP/factory/ruinyan-router.sh" factory-reset --confirm --confirm-delete-config >/dev/null
[ -f "$TMP/factory/ruinyan-router.sh" ] && [ ! -e "$TMP/factory/config/notify.conf" ] \
    && [ ! -e "$TMP/factory/state" ] && [ ! -e "$TMP/factory/custom" ] && [ ! -e "$TMP/factory/backup" ] \
    && ok "factory-reset 清配置保程序" || bad "factory-reset 清配置保程序"
grep -q "system" "$TMP/crontab2" && ! grep -q "RuiNyanRouter tool" "$TMP/crontab2" \
    && grep -q "web reset-password" "$UNINSTALL_LOG" && grep -q "web enable" "$UNINSTALL_LOG" \
    && ok "factory-reset cron+网页回默认" || bad "factory-reset cron+网页回默认"
grep -q 'rr-factory' "$ROOT/tools/web-ui/www/index.html" && grep -q 'factory-reset' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
    && grep -q '"rrFactoryTitle"' "$ROOT/tools/web-ui/www/lang/en.json" \
    && grep -q '"rrFactoryTitle"' "$ROOT/tools/web-ui/www/lang/ja.json" \
    && grep -q '"rrFactoryTitle"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && ok "factory-reset 网页入口四语" || bad "factory-reset 网页入口四语"


# shell-shortcuts：enable 生成 bin+profile+alias，短命令可跑，disable 摘干净保自加 alias
mkdir -p "$TMP/shortcut/tools/opkg" "$TMP/shortcut/tools/shell-shortcuts" "$TMP/shortcut/profile.d"
cp "$ROOT/ruinyan-router.sh" "$TMP/shortcut/ruinyan-router.sh"
cp "$ROOT/tools/shell-shortcuts/shell-shortcuts.sh" "$TMP/shortcut/tools/shell-shortcuts/shell-shortcuts.sh"
printf '#!/bin/sh\necho "opkg-wrapper $*"\n' > "$TMP/shortcut/tools/opkg/opkg.sh"
SC_ENV="RUINYAN_ROUTER_CONFIG=$TMP/shortcut/config RUINYAN_INSTALL_DIR=$TMP/shortcut RUINYAN_PROFILE_D=$TMP/shortcut/profile.d UCI_BIN=$TMP/toolbin/uci"
env $SC_ENV sh "$TMP/shortcut/tools/shell-shortcuts/shell-shortcuts.sh" enable >/dev/null
[ -x "$TMP/shortcut/bin/opkg" ] && [ -x "$TMP/shortcut/bin/ruinyan" ] && [ ! -e "$TMP/shortcut/bin/rr" ] && [ ! -e "$TMP/shortcut/bin/ruinyan-router" ] && [ ! -e "$TMP/shortcut/bin/web-ui" ] && [ ! -e "$TMP/shortcut/bin/clash" ] && [ ! -e "$TMP/shortcut/bin/extras" ] \
    && [ -f "$TMP/shortcut/profile.d/ruinyan-router.sh" ] \
    && grep -q "bin" "$TMP/shortcut/profile.d/ruinyan-router.sh" \
    && ok "shell-shortcuts enable bin+profile" || bad "shell-shortcuts enable bin+profile"
out="$(env PATH="$TMP/shortcut/bin:$PATH" opkg search htop)"
[ "$out" = "opkg-wrapper search htop" ] && ok "shell-shortcuts opkg 短命令" || bad "shell-shortcuts opkg 短命令"
echo "alias mine='echo mine'" > "$TMP/shortcut/config/shell-shortcuts/aliases.local.sh"
env $SC_ENV sh "$TMP/shortcut/tools/shell-shortcuts/shell-shortcuts.sh" disable >/dev/null
[ ! -e "$TMP/shortcut/bin/opkg" ] && [ ! -e "$TMP/shortcut/profile.d/ruinyan-router.sh" ] \
    && grep -q "alias mine" "$TMP/shortcut/config/shell-shortcuts/aliases.local.sh" \
    && ok "shell-shortcuts disable 摘干净保自加alias" || bad "shell-shortcuts disable 摘干净保自加alias"
env $SC_ENV sh "$TMP/shortcut/tools/shell-shortcuts/shell-shortcuts.sh" enable >/dev/null
mkdir -p "$TMP/shortcut/config/extras/opkg/root/usr/bin"
printf '#!/bin/sh\necho shim-htop "$LD_LIBRARY_PATH"\n' > "$TMP/shortcut/config/extras/opkg/root/usr/bin/htop"
chmod +x "$TMP/shortcut/config/extras/opkg/root/usr/bin/htop"
env $SC_ENV sh "$TMP/shortcut/tools/shell-shortcuts/shell-shortcuts.sh" regen >/dev/null
out="$("$TMP/shortcut/bin/htop")"
case "$out" in shim-htop*extras/opkg/root/usr/lib*) ok "shell-shortcuts opkg shim 库路径";; *) bad "shell-shortcuts opkg shim 库路径";; esac
env $SC_ENV sh "$TMP/shortcut/tools/shell-shortcuts/shell-shortcuts.sh" alias-add ll2 "ls -la" >/dev/null \
    && grep -q "alias ll2='ls -la'" "$TMP/shortcut/config/shell-shortcuts/aliases.local.sh" \
    && ok "shell-shortcuts alias-add" || bad "shell-shortcuts alias-add"
if env $SC_ENV sh "$TMP/shortcut/tools/shell-shortcuts/shell-shortcuts.sh" alias-add bad 'ls; rm -rf /' >/dev/null 2>&1; then
    bad "shell-shortcuts alias 防注入"; else ok "shell-shortcuts alias 防注入"; fi
env $SC_ENV sh "$TMP/shortcut/tools/shell-shortcuts/shell-shortcuts.sh" alias-remove ll2 >/dev/null
grep -q "alias ll2" "$TMP/shortcut/config/shell-shortcuts/aliases.local.sh" \
    && bad "shell-shortcuts alias-remove" || ok "shell-shortcuts alias-remove"
grep -q 'shell-shortcuts' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'tool-shell-shortcuts' "$ROOT/tools/web-ui/www/lang/en.json" \
    && grep -q 'tool-shell-shortcuts' "$ROOT/tools/web-ui/www/lang/ja.json" \
    && grep -q 'tool-shell-shortcuts' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && ok "shell-shortcuts 网页卡四语" || bad "shell-shortcuts 网页卡四语"

# guest-portal：gen/redeem/重复兑换拒绝/apply dry-run
code="$(sh "$ROOT/tools/guest-portal/guest-portal.sh" gen 1 24)"
[ -n "$code" ] && ok "guest gen" || bad "guest gen"
out="$(sh "$ROOT/tools/guest-portal/guest-portal.sh" redeem "$code" aa:bb:cc:dd:ee:01)"
case "$out" in *兑换成功*) ok "guest redeem";; *) bad "guest redeem";; esac
if sh "$ROOT/tools/guest-portal/guest-portal.sh" redeem "$code" aa:bb:cc:dd:ee:02 >/dev/null 2>&1; then bad "guest 重复兑换拒绝"; else ok "guest 重复兑换拒绝"; fi
out="$(sh "$ROOT/tools/guest-portal/guest-portal.sh" apply --dry-run)"
case "$out" in *RUINYAN_GUEST*DROP*) ok "guest apply dry-run";; *) bad "guest apply dry-run";; esac

# mqtt：status 明说 mosquitto 在不在；没装 start 拒绝不装假
out="$(env MOSQUITTO_BIN=mosquitto-not-exist-xyz sh "$ROOT/tools/mqtt/mqtt.sh" status)"
case "$out" in *mosquitto=missing*) ok "mqtt status missing";; *) bad "mqtt status missing";; esac
sh "$ROOT/tools/mqtt/mqtt.sh" enable >/dev/null
if env MOSQUITTO_BIN=mosquitto-not-exist-xyz sh "$ROOT/tools/mqtt/mqtt.sh" start >/dev/null 2>&1; then bad "mqtt 没装拒绝"; else ok "mqtt 没装拒绝"; fi
sh "$ROOT/tools/mqtt/mqtt.sh" disable >/dev/null
# mqtt 误杀防护：stop 不许按进程名全杀（固件自带实例会被误杀），只认自己配置路径
if grep -q 'killall' "$ROOT/tools/mqtt/mqtt.sh"; then bad "mqtt stop 不全杀"; else ok "mqtt stop 不全杀"; fi
grep -q '明文条目 600' "$ROOT/tools/mqtt/mqtt.sh" && grep -q 'extras/opkg/root/usr/sbin/mosquitto' "$ROOT/tools/mqtt/mqtt.sh" && grep -q 'bin_source' "$ROOT/tools/mqtt/mqtt.sh" && grep -q 'install-broker' "$ROOT/tools/mqtt/mqtt.sh" && grep -q '不做 Extras 组件' "$ROOT/tools/mqtt/README.md" && ok "mqtt opkg版优先+bin_source+明文密码600" || bad "mqtt opkg版优先+bin_source+明文密码600"
grep -q 'bin_source==="self"' "$ROOT/tools/web-ui/www/index.html" && grep -q 'mqttBinSelf' "$ROOT/tools/web-ui/www/index.html" && grep -q 'mqttBinSystem' "$ROOT/tools/web-ui/www/index.html" && grep -q 'mqttBinMissing' "$ROOT/tools/web-ui/www/index.html" && ok "mqtt 已装自装版不露安装按钮+来源明说" || bad "mqtt 已装自装版不露安装按钮+来源明说"
grep -q 'probe_system()' "$ROOT/tools/mqtt/mqtt.sh" && grep -q 'mqtt-system-probe.cache' "$ROOT/tools/mqtt/mqtt.sh" && grep -q 'probe-system' "$ROOT/tools/mqtt/mqtt.sh" && grep -q 'system_usable' "$ROOT/tools/web-ui/www/index.html" && grep -q 'mqttBinSystemOk' "$ROOT/tools/web-ui/www/index.html" && ! grep -q '小米自带版只认' "$ROOT/tools/web-ui/www/index.html" && ok "mqtt 自带实测判定+缓存不写死个例" || bad "mqtt 自带实测判定+缓存不写死个例"
grep -q 'f-mqtt-root' "$ROOT/tools/web-ui/www/index.html" && grep -q 'firstFit' "$ROOT/tools/web-ui/www/index.html" && grep -q 'mqttInstallConfirm' "$ROOT/tools/web-ui/www/index.html" && grep -q 'install mosquitto-nossl "$root"' "$ROOT/tools/mqtt/mqtt.sh" && ok "mqtt 安装装到下拉+默认第一个够装+确认带位置" || bad "mqtt 安装装到下拉+默认第一个够装+确认带位置"
grep -q 'dispatch_preset_on' "$ROOT/tools/mqtt/mqtt.sh" && grep -q 'ruinyan/dispatch' "$ROOT/tools/mqtt/mqtt.sh" && grep -q 'mqttDispatchPreset' "$ROOT/tools/web-ui/www/index.html" && grep -q '联动三件套' "$ROOT/tools/mqtt/README.md" && ok "mqtt 调度预设默认关+协议对齐+README三件套" || bad "mqtt 调度预设默认关+协议对齐+README三件套"
# 假 mosquitto：拉起一个命令行带配置路径的 sleeper，验 start/status/stop 只认自己实例
cat > "$TMP/fake-mosquitto" <<'EOS'
#!/bin/sh
nohup sh -c 'sleep 20' "$2" >/dev/null 2>&1 &
exit 0
EOS
chmod +x "$TMP/fake-mosquitto"
mkdir -p "$RUINYAN_ROUTER_CONFIG" "$TMP/mqttlog"
printf 'seed\t1\tpw-seed\n' > "$RUINYAN_ROUTER_CONFIG/mqtt-accounts.conf"
mqtt_env() { env MOSQUITTO_BIN="$TMP/fake-mosquitto" MQTT_BIND_IP=192.0.2.1 RUINYAN_ROUTER_LOG="$TMP/mqttlog" sh "$ROOT/tools/mqtt/mqtt.sh" "$@"; }
out="$(mqtt_env status)"
case "$out" in *running=0*) ok "mqtt status 没跑报0";; *) bad "mqtt status 没跑报0";; esac
mqtt_env enable >/dev/null
mqtt_env start >/dev/null
out="$(mqtt_env status)"
case "$out" in *running=1*) ok "mqtt status 自己实例报1";; *) bad "mqtt status 自己实例报1";; esac
out="$(mqtt_env start)"
case "$out" in *不重复拉起*) ok "mqtt start 不重复拉起";; *) bad "mqtt start 不重复拉起";; esac
conf="$RUINYAN_ROUTER_CONFIG/mqtt-mosquitto.conf"
[ "$(grep -c '^listener ' "$conf")" = "2" ] && grep -q '^listener 1883 127.0.0.1$' "$conf" \
  && grep -q '^user root$' "$conf" \
  && [ "$(grep -c '^allow_anonymous false$' "$conf")" = "2" ] \
  && [ "$(grep -c '^password_file ' "$conf")" = "2" ] \
  && ok "mqtt 双listener带账号" || bad "mqtt 双listener带账号"
mqtt_env stop >/dev/null
out="$(mqtt_env status)"
case "$out" in *running=0*) ok "mqtt stop 只停自己";; *) bad "mqtt stop 只停自己";; esac
mqtt_env disable >/dev/null
rm -f "$RUINYAN_ROUTER_CONFIG/mqtt-accounts.conf" "$RUINYAN_ROUTER_CONFIG/mqtt.passwd"
# mqtt 账号列表：多条目、留空不改、删最后一个须确认、保留其他账号
mqtt_env account-add alice pw-a >/dev/null
mqtt_env account-add bob pw-b >/dev/null
out="$(mqtt_env accounts)"
[ "$(printf '%s\n' "$out" | grep -c .)" = 2 ] && printf '%s' "$out" | grep -qP '^alice\t1\t4$' && printf '%s' "$out" | grep -qP '^bob\t1\t4$' \
  && ok "mqtt 账号列表多条目带启用状态" || bad "mqtt 账号列表 [$out]"
mqtt_env account-set alice alice2 '*****' >/dev/null
grep -qx 'alice2:pw-a' "$RUINYAN_ROUTER_CONFIG/mqtt.passwd" \
  && ok "mqtt 编辑改用户名*****不改" || bad "mqtt 改名*****不改"
mqtt_env account-set alice2 alice pw-a2 >/dev/null
grep -qx 'alice:pw-a2' "$RUINYAN_ROUTER_CONFIG/mqtt.passwd" && grep -qx 'bob:pw-b' "$RUINYAN_ROUTER_CONFIG/mqtt.passwd" \
  && ok "mqtt 改一个保留其他账号" || bad "mqtt 改一个保留其他"
mqtt_env account-disable bob >/dev/null
out="$(mqtt_env accounts)"
printf '%s' "$out" | grep -qP '^bob\t0\t4$' && ! grep -q '^bob:' "$RUINYAN_ROUTER_CONFIG/mqtt.passwd" && grep -qx 'alice:pw-a2' "$RUINYAN_ROUTER_CONFIG/mqtt.passwd" \
  && ok "mqtt 停用保留配置不进password_file" || bad "mqtt 停用 [$out]"
mqtt_env account-enable bob >/dev/null
grep -qx 'bob:pw-b' "$RUINYAN_ROUTER_CONFIG/mqtt.passwd" \
  && ok "mqtt 启用恢复进password_file" || bad "mqtt 启用恢复"
mqtt_env account-set bob bob "" >/dev/null
out="$(mqtt_env accounts)"
printf '%s' "$out" | grep -qP '^bob\t0\t0$' && ! grep -q '^bob:' "$RUINYAN_ROUTER_CONFIG/mqtt.passwd" \
  && ok "mqtt 密码删空真清空并停用" || bad "mqtt 删空真清空 [$out]"
mqtt_env account-set bob bob pw-b >/dev/null; mqtt_env account-enable bob >/dev/null
mqtt_env account-del bob >/dev/null
out="$(mqtt_env account-del alice 2>&1)"; rc=$?
[ "$rc" = 4 ] && printf '%s' "$out" | grep -q 'need-confirm=empty-account' \
  && ok "mqtt 删最后一个须确认" || bad "mqtt 删空确认 rc=$rc"
mqtt_env account-del alice --confirm-empty >/dev/null
[ -z "$(mqtt_env accounts | grep .)" ] && ok "mqtt 删空确认后删掉" || bad "mqtt 删空后"
grep -q 'mqttAccountForm' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"mqttAccounts"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q 'mqtt:account-add' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && ok "mqtt 账号列表网页接线" || bad "mqtt 账号列表网页接线"
rm -f "$RUINYAN_ROUTER_CONFIG/mqtt.passwd" "$RUINYAN_ROUTER_CONFIG/mqtt-accounts.conf" "$conf"

# pxe：check/apply dry-run/未设boot_file拒绝
export RUINYAN_TFTP_DIR="$TMP/tftp"; mkdir -p "$TMP/tftp"; touch "$TMP/tftp/ipxe.efi"
sh "$ROOT/tools/pxe/pxe.sh" set boot_file ipxe.efi >/dev/null
out="$(sh "$ROOT/tools/pxe/pxe.sh" check)"
case "$out" in *tftp_file=present*) ok "pxe check";; *) bad "pxe check";; esac
out="$(env PXE_SERVER_IP=192.168.1.1 sh "$ROOT/tools/pxe/pxe.sh" apply --dry-run)"
case "$out" in *dhcp_option=67,ipxe.efi*) ok "pxe apply dry-run";; *) bad "pxe apply dry-run";; esac

# 管理器转发新工具
out="$(sh "$ROOT/ruinyan-router.sh" topology status)"
case "$out" in *tool=topology*) ok "管理器 topology 转发";; *) bad "管理器 topology 转发";; esac
out="$(sh "$ROOT/ruinyan-router.sh" tools)"
case "$out" in *device-control*pxe*) ok "管理器 tools 列新工具";; *) bad "管理器 tools 列新工具";; esac


# guest-ssid：假 UCI 认 guest 段/定时窗口/跨午夜/没 SSID 拒绝/手动覆盖
mkdir -p "$TMP/toolbin"
cat > "$TMP/toolbin/fake-uci" <<'EOS'
#!/bin/sh
# 假 UCI：状态存 $FAKE_UCI_STATE（sec.key=value 行）
case "$1" in
  show) cat <<EOF
wireless.@wifi-iface[0].network='lan'
wireless.@wifi-iface[0].ssid='HomeWiFi'
wireless.@wifi-iface[0].disabled='0'
wireless.guest_2G.network='guest'
wireless.guest_2G.disabled='$(sed -n 's/^guest_2G.disabled=//p' "$FAKE_UCI_STATE")'
wireless.guest_5G.network='guest'
wireless.guest_5G.ssid='GuestWiFi'
wireless.guest_5G.disabled='$(sed -n 's/^guest_5G.disabled=//p' "$FAKE_UCI_STATE")'
EOF
    ;;
  -q) key="${3#wireless.}"
    v="$(sed -n "s/^$key=//p" "$FAKE_UCI_STATE" | tail -n 1)"
    [ -n "$v" ] || exit 1; echo "$v" ;;
  set) kv="${2#wireless.}"; k="${kv%%=*}"; v="${kv#*=}"; v="$(printf '%s' "$v" | tr -d "'")"
    grep -v "^$k=" "$FAKE_UCI_STATE" > "$FAKE_UCI_STATE.tmp" || true
    echo "$k=$v" >> "$FAKE_UCI_STATE.tmp"; mv "$FAKE_UCI_STATE.tmp" "$FAKE_UCI_STATE" ;;
  commit) echo "commit $2" >> "$FAKE_UCI_LOG" ;;
esac
EOS
cat > "$TMP/toolbin/fake-wifi-reload" <<'EOS'
#!/bin/sh
echo reload >> "$FAKE_UCI_LOG"
EOS
chmod +x "$TMP/toolbin/fake-uci" "$TMP/toolbin/fake-wifi-reload"
printf 'guest_2G.disabled=1\nguest_5G.disabled=1\nguest_5G.ssid=GuestWiFi\n' > "$TMP/fake-uci.state"
: > "$TMP/fake-uci.log"
export UCI_BIN="$TMP/toolbin/fake-uci" WIFI_RELOAD_CMD="$TMP/toolbin/fake-wifi-reload" \
    FAKE_UCI_STATE="$TMP/fake-uci.state" FAKE_UCI_LOG="$TMP/fake-uci.log"
out="$(sh "$ROOT/tools/guest-ssid/guest-ssid.sh" status)"
case "$out" in *"sections=guest_2G guest_5G"*) ok "guest-ssid 认 guest 段" ;; *) bad "guest-ssid 认 guest 段" ;; esac
sh "$ROOT/tools/guest-ssid/guest-ssid.sh" set on 18:00 >/dev/null
sh "$ROOT/tools/guest-ssid/guest-ssid.sh" set off 23:00 >/dev/null
out="$(env GUEST_NOW_HM=19:00 GUEST_NOW_DOW=3 sh "$ROOT/tools/guest-ssid/guest-ssid.sh" status)"
case "$out" in *"desired_now=1"*) ok "guest-ssid 窗口内应开" ;; *) bad "guest-ssid 窗口内应开" ;; esac
out="$(env GUEST_NOW_HM=23:30 GUEST_NOW_DOW=3 sh "$ROOT/tools/guest-ssid/guest-ssid.sh" status)"
case "$out" in *"desired_now=0"*) ok "guest-ssid 窗口外应关" ;; *) bad "guest-ssid 窗口外应关" ;; esac
# guest_2G 没 SSID：apply 开拒绝硬开
if env GUEST_NOW_HM=19:00 sh "$ROOT/tools/guest-ssid/guest-ssid.sh" apply >/dev/null 2>&1; then
    bad "guest-ssid 没 SSID 拒绝硬开"; else ok "guest-ssid 没 SSID 拒绝硬开"; fi
sh "$ROOT/tools/guest-ssid/guest-ssid.sh" set ssid GuestWiFi >/dev/null
out="$(env GUEST_NOW_HM=19:00 sh "$ROOT/tools/guest-ssid/guest-ssid.sh" apply --dry-run)"
case "$out" in *"[dry-run]"*"guest_2G.disabled='0'"*) ok "guest-ssid apply dry-run" ;; *) bad "guest-ssid apply dry-run" ;; esac
out="$(env GUEST_NOW_HM=19:00 sh "$ROOT/tools/guest-ssid/guest-ssid.sh" apply)"
case "$out" in *"访客 WiFi 已开"*) ok "guest-ssid apply 开" ;; *) bad "guest-ssid apply 开" ;; esac
grep -q '^guest_2G.disabled=0$' "$TMP/fake-uci.state" && grep -q reload "$TMP/fake-uci.log" \
    && ok "guest-ssid UCI 落盘并重载" || bad "guest-ssid UCI 落盘并重载"
out="$(env GUEST_NOW_HM=19:30 sh "$ROOT/tools/guest-ssid/guest-ssid.sh" apply)"
case "$out" in *"不重复改"*) ok "guest-ssid 已开不重复重载" ;; *) bad "guest-ssid 已开不重复重载" ;; esac
# 跨午夜 18:00-02:00，周五开、周六凌晨还开、周日凌晨关（days=5）
sh "$ROOT/tools/guest-ssid/guest-ssid.sh" set off 02:00 >/dev/null
sh "$ROOT/tools/guest-ssid/guest-ssid.sh" set days 5 >/dev/null
out="$(env GUEST_NOW_HM=01:00 GUEST_NOW_DOW=6 sh "$ROOT/tools/guest-ssid/guest-ssid.sh" status)"
case "$out" in *"desired_now=1"*) ok "guest-ssid 跨午夜凌晨段" ;; *) bad "guest-ssid 跨午夜凌晨段" ;; esac
out="$(env GUEST_NOW_HM=01:00 GUEST_NOW_DOW=7 sh "$ROOT/tools/guest-ssid/guest-ssid.sh" status)"
case "$out" in *"desired_now=0"*) ok "guest-ssid 跨午夜非开日关" ;; *) bad "guest-ssid 跨午夜非开日关" ;; esac
sh "$ROOT/tools/guest-ssid/guest-ssid.sh" set days daily >/dev/null
sh "$ROOT/tools/guest-ssid/guest-ssid.sh" set off 23:00 >/dev/null
if sh "$ROOT/tools/guest-ssid/guest-ssid.sh" set on 25:00 >/dev/null 2>&1; then
    bad "guest-ssid 非法时间拒绝"; else ok "guest-ssid 非法时间拒绝"; fi
out="$(sh "$ROOT/tools/guest-ssid/guest-ssid.sh" off 30)"
case "$out" in *"手动覆盖"*) ok "guest-ssid 手动关覆盖" ;; *) bad "guest-ssid 手动关覆盖" ;; esac
grep -q '^guest_5G.disabled=1$' "$TMP/fake-uci.state" \
    && ok "guest-ssid 手动关落盘" || bad "guest-ssid 手动关落盘"
sh "$ROOT/tools/guest-ssid/guest-ssid.sh" auto >/dev/null 2>&1 || true
unset UCI_BIN WIFI_RELOAD_CMD FAKE_UCI_STATE FAKE_UCI_LOG

# custom-scripts：护栏（默认关/二次确认/名字白名单）/运行/审计/定时去重/删
export RUINYAN_CUSTOM_DIR="$TMP/custom-test"
printf '#!/bin/sh\necho hello-custom\n' > "$TMP/hello.sh"
out="$(sh "$ROOT/tools/custom-scripts/custom-scripts.sh" add hello "$TMP/hello.sh")"
case "$out" in *已收进来*) ok "custom add" ;; *) bad "custom add" ;; esac
[ "$(stat -c %a "$TMP/custom-test/hello.sh")" = "700" ] && ok "custom 脚本 700" || bad "custom 脚本 700"
if sh "$ROOT/tools/custom-scripts/custom-scripts.sh" add '../evil' "$TMP/hello.sh" >/dev/null 2>&1; then
    bad "custom 非法名字拒绝"; else ok "custom 非法名字拒绝"; fi
if sh "$ROOT/tools/custom-scripts/custom-scripts.sh" run hello --confirm >/dev/null 2>&1; then
    bad "custom 默认关拒绝运行"; else ok "custom 默认关拒绝运行"; fi
sh "$ROOT/tools/custom-scripts/custom-scripts.sh" enable >/dev/null
if sh "$ROOT/tools/custom-scripts/custom-scripts.sh" run hello >/dev/null 2>&1; then
    bad "custom 无确认拒绝运行"; else ok "custom 无确认拒绝运行"; fi
out="$(sh "$ROOT/tools/custom-scripts/custom-scripts.sh" run hello --confirm)"
case "$out" in *hello-custom*"退出码 0"*) ok "custom run 确认后运行" ;; *) bad "custom run 确认后运行" ;; esac
out="$(sh "$ROOT/tools/custom-scripts/custom-scripts.sh" audit)"
case "$out" in *"run hello src=manual rc=0"*) ok "custom 审计记录" ;; *) bad "custom 审计记录" ;; esac
out="$(sh "$ROOT/tools/custom-scripts/custom-scripts.sh" list)"
case "$out" in *"hello kind=script"*) ok "custom list" ;; *) bad "custom list" ;; esac
# 定时：设到当前分钟 tick 跑一次，同分钟再 tick 不重复
now_hm="$(date '+%H:%M')"
sh "$ROOT/tools/custom-scripts/custom-scripts.sh" schedule hello "$now_hm" >/dev/null
sh "$ROOT/tools/custom-scripts/custom-scripts.sh" tick >/dev/null
n1="$(grep -c 'run hello src=tick' "$RUINYAN_ROUTER_STATE/custom-scripts.audit")"
sh "$ROOT/tools/custom-scripts/custom-scripts.sh" tick >/dev/null
n2="$(grep -c 'run hello src=tick' "$RUINYAN_ROUTER_STATE/custom-scripts.audit")"
[ "$n1" = "1" ] && [ "$n2" = "1" ] && ok "custom 定时 tick 同分钟不重复" || bad "custom 定时 tick 同分钟不重复"
if sh "$ROOT/tools/custom-scripts/custom-scripts.sh" remove hello >/dev/null 2>&1; then
    bad "custom 删除须确认"; else ok "custom 删除须确认"; fi
out="$(sh "$ROOT/tools/custom-scripts/custom-scripts.sh" remove hello --confirm)"
case "$out" in *已删*) ok "custom remove" ;; *) bad "custom remove" ;; esac
[ ! -e "$TMP/custom-test/hello.sh" ] && ok "custom 删除清脚本文件" || bad "custom 删除清脚本文件"
sh "$ROOT/tools/custom-scripts/custom-scripts.sh" disable >/dev/null
unset RUINYAN_CUSTOM_DIR
out="$(sh "$ROOT/ruinyan-router.sh" guest-ssid status 2>&1 || true)"
case "$out" in *tool=guest-ssid*) ok "管理器 guest-ssid 转发" ;; *) bad "管理器 guest-ssid 转发" ;; esac
out="$(sh "$ROOT/ruinyan-router.sh" custom status)"
case "$out" in *tool=custom-scripts*) ok "管理器 custom 转发" ;; *) bad "管理器 custom 转发" ;; esac
out="$(sh "$ROOT/ruinyan-router.sh" tools)"
case "$out" in *guest-ssid*custom-scripts*) ok "管理器 tools 列最后两项" ;; *) bad "管理器 tools 列最后两项" ;; esac


export RUINYAN_ROUTER_LOG="$TMP/router-log"
# udp-relay：默认关/地址护栏/启停/token不回显/手动停tick不拉回
mkdir -p "$TMP/relay-bin"
printf '#!/bin/sh\nwhile true; do sleep 5; done\n' > "$TMP/relay-bin/udp-relay"
chmod +x "$TMP/relay-bin/udp-relay"
sh "$ROOT/tools/udp-relay/udp-relay.sh" set bin "$TMP/relay-bin/udp-relay" >/dev/null
if sh "$ROOT/tools/udp-relay/udp-relay.sh" set addr 0.0.0.0:1056 >/dev/null 2>&1; then
    bad "udp-relay 拒绝绑0.0.0.0"; else ok "udp-relay 拒绝绑0.0.0.0"; fi
out="$(sh "$ROOT/tools/udp-relay/udp-relay.sh" start)"
case "$out" in *"已启"*) ok "udp-relay start" ;; *) bad "udp-relay start" ;; esac
out="$(sh "$ROOT/tools/udp-relay/udp-relay.sh" status)"
case "$out" in *"running=1"*) ok "udp-relay status running" ;; *) bad "udp-relay status running" ;; esac
grep -q 'detach_prefix' "$ROOT/tools/udp-relay/udp-relay.sh" && grep -q 'command -v setsid' "$ROOT/tools/udp-relay/udp-relay.sh" && grep -q 'command -v nohup' "$ROOT/tools/udp-relay/udp-relay.sh" && ok "udp-relay 脱离会话启动 setsid/nohup兜底" || bad "udp-relay 脱离会话启动 setsid/nohup兜底"
[ "$(stat -c %a "$TMP/relay-bin/token")" = "600" ] && ok "udp-relay token 600" || bad "udp-relay token 600"
case "$out" in *"$(cat "$TMP/relay-bin/token")"*) bad "udp-relay status 不回显token" ;; *) ok "udp-relay status 不回显token" ;; esac
sh "$ROOT/tools/udp-relay/udp-relay.sh" stop >/dev/null
out="$(sh "$ROOT/tools/udp-relay/udp-relay.sh" status)"
case "$out" in *"running=0"*) ok "udp-relay stop" ;; *) bad "udp-relay stop" ;; esac
out="$(sh "$ROOT/tools/udp-relay/udp-relay.sh" set port 1057)"
case "$out" in *"1057"*) ok "udp-relay set port" ;; *) bad "udp-relay set port" ;; esac
out="$(sh "$ROOT/tools/udp-relay/udp-relay.sh" set target 8.8.8.8:53)"
case "$out" in *"固定目标已设"*) ok "udp-relay set target" ;; *) bad "udp-relay set target" ;; esac
if sh "$ROOT/tools/udp-relay/udp-relay.sh" set target "bad target" >/dev/null 2>&1; then
    bad "udp-relay 拒绝坏目标"; else ok "udp-relay 拒绝坏目标"; fi
sh "$ROOT/tools/udp-relay/udp-relay.sh" set target off >/dev/null
out="$(sh "$ROOT/tools/udp-relay/udp-relay.sh" status)"
case "$out" in *"mode=per-connection"*"autostart="*) ok "udp-relay status mode/autostart" ;; *) bad "udp-relay status mode/autostart" ;; esac
if sh "$ROOT/tools/udp-relay/udp-relay.sh" token-rotate >/dev/null 2>&1; then
    bad "udp-relay token-rotate 须确认"; else ok "udp-relay token-rotate 须确认"; fi
old_tok="$(cat "$TMP/relay-bin/token")"
sh "$ROOT/tools/udp-relay/udp-relay.sh" token-rotate --confirm >/dev/null
[ "$(cat "$TMP/relay-bin/token")" != "$old_tok" ] && ok "udp-relay token 已轮换" || bad "udp-relay token 已轮换"
out="$(sh "$ROOT/tools/udp-relay/udp-relay.sh" migrate --dry-run)"
case "$out" in *"迁移计划"*) ok "udp-relay migrate dry-run" ;; *) bad "udp-relay migrate dry-run" ;; esac
if sh "$ROOT/tools/udp-relay/udp-relay.sh" migrate >/dev/null 2>&1; then
    bad "udp-relay migrate 须确认"; else ok "udp-relay migrate 须确认"; fi
if sh "$ROOT/tools/udp-relay/udp-relay.sh" autostart on >/dev/null 2>&1; then
    bad "udp-relay autostart 须确认"; else ok "udp-relay autostart 须确认"; fi
# udp-relay 规则列表：预置 DC 语音/添加/撞址拒绝/逐条启停/编辑/删除
out="$(sh "$ROOT/tools/udp-relay/udp-relay.sh" rules)"
case "$out" in *"rule|dc-voice|Discord 语音|127.0.0.1:1057|||per-connection|"*)
    ok "udp-relay 预置DC语音规则（旧配置迁移）" ;; *) bad "udp-relay 预置DC语音规则" ;; esac
out="$(sh "$ROOT/tools/udp-relay/udp-relay.sh" rule-add DNS固定 127.0.0.1:1058 8.8.8.8:53 off fixed 0)"
case "$out" in *"规则已添加"*) ok "udp-relay rule-add" ;; *) bad "udp-relay rule-add" ;; esac
if sh "$ROOT/tools/udp-relay/udp-relay.sh" rule-add 撞址 127.0.0.1:1057 off off per-connection 0 >/dev/null 2>&1; then
    bad "udp-relay 规则撞址拒绝"; else ok "udp-relay 规则撞址拒绝"; fi
if sh "$ROOT/tools/udp-relay/udp-relay.sh" rule-add 公网 8.8.8.8:1059 off off per-connection 0 >/dev/null 2>&1; then
    bad "udp-relay 规则公网监听拒绝"; else ok "udp-relay 规则公网监听拒绝"; fi
out="$(sh "$ROOT/tools/udp-relay/udp-relay.sh" rule-enable r1)"
case "$out" in *"已启"*) ok "udp-relay rule-enable 单条启动" ;; *) bad "udp-relay rule-enable 单条启动" ;; esac
out="$(sh "$ROOT/tools/udp-relay/udp-relay.sh" status)"
case "$out" in *"rules=2"*"rules_running=1"*) ok "udp-relay status 规则计数" ;; *) bad "udp-relay status 规则计数" ;; esac
out="$(sh "$ROOT/tools/udp-relay/udp-relay.sh" rule-edit r1 DNS固定 127.0.0.1:1058 1.1.1.1:53 off fixed)"
case "$out" in *"规则已更新"*) ok "udp-relay rule-edit" ;; *) bad "udp-relay rule-edit" ;; esac
out="$(sh "$ROOT/tools/udp-relay/udp-relay.sh" rules)"
case "$out" in *"rule|r1|DNS固定|127.0.0.1:1058|1.1.1.1:53||fixed|1|1|"*)
    ok "udp-relay 编辑后单条重启仍在跑" ;; *) bad "udp-relay 编辑后单条重启仍在跑" ;; esac
sh "$ROOT/tools/udp-relay/udp-relay.sh" rule-disable r1 >/dev/null
out="$(sh "$ROOT/tools/udp-relay/udp-relay.sh" status)"
case "$out" in *"rules_running=0"*) ok "udp-relay rule-disable 单条停止" ;; *) bad "udp-relay rule-disable 单条停止" ;; esac
out="$(sh "$ROOT/tools/udp-relay/udp-relay.sh" rule-remove r1)"
case "$out" in *"规则已删除：DNS固定（r1）"*) ok "udp-relay rule-remove" ;; *) bad "udp-relay rule-remove" ;; esac
grep -q 'udp-relay:rule-add' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
    && grep -q 'udp-relay:rules' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
    && grep -q 'data-relay-rules' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'relay-rules-modal' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'relay-rule-form-modal' "$ROOT/tools/web-ui/www/index.html" \
    && ok "udp-relay 规则列表 api白名单+前端对话框" || bad "udp-relay 规则列表 api/前端"
for _lang in en ja zh-TW; do
    grep -q '"relayRules"' "$ROOT/tools/web-ui/www/lang/$_lang.json" || bad "udp-relay 规则四语 $_lang"
done
ok "udp-relay 规则四语词条"

# port-forward：规则表/敏感端口/冲突/dry-run/默认关不apply
out="$(sh "$ROOT/tools/port-forward/port-forward.sh" add web 18080 192.168.1.10 80 tcp)"
case "$out" in *"规则已存"*"默认关"*) ok "port-forward add 默认关不生效" ;; *) bad "port-forward add 默认关不生效" ;; esac
if sh "$ROOT/tools/port-forward/port-forward.sh" add sshx 22 192.168.1.10 22 tcp >/dev/null 2>&1; then
    bad "port-forward 敏感端口须确认"; else ok "port-forward 敏感端口须确认"; fi
if sh "$ROOT/tools/port-forward/port-forward.sh" add web2 18080 192.168.1.11 80 tcp >/dev/null 2>&1; then
    bad "port-forward 外部端口冲突拒绝"; else ok "port-forward 外部端口冲突拒绝"; fi
out="$(sh "$ROOT/tools/port-forward/port-forward.sh" apply --dry-run)"
case "$out" in *"[dry-run]"*"ruinyan_web"*) ok "port-forward apply dry-run" ;; *) bad "port-forward apply dry-run" ;; esac
if sh "$ROOT/tools/port-forward/port-forward.sh" apply >/dev/null 2>&1; then
    bad "port-forward 默认关拒绝apply"; else ok "port-forward 默认关拒绝apply"; fi
out="$(sh "$ROOT/tools/port-forward/port-forward.sh" list)"
case "$out" in *"web 18080 -> 192.168.1.10:80 tcp"*) ok "port-forward list" ;; *) bad "port-forward list" ;; esac
sh "$ROOT/tools/port-forward/port-forward.sh" remove web >/dev/null

# scheduled-reboot：默认关tick/非法时间/到点同日只一次（假reboot）
printf '#!/bin/sh\necho rebooted >> "%s/reboot.log"\n' "$TMP" > "$TMP/fake-reboot"
chmod +x "$TMP/fake-reboot"
out="$(env REBOOT_CMD="$TMP/fake-reboot" sh "$ROOT/tools/scheduled-reboot/scheduled-reboot.sh" tick)"
case "$out" in *"默认关"*) ok "scheduled-reboot 默认关tick" ;; *) bad "scheduled-reboot 默认关tick" ;; esac
if sh "$ROOT/tools/scheduled-reboot/scheduled-reboot.sh" set time 25:00 >/dev/null 2>&1; then
    bad "scheduled-reboot 非法时间拒绝"; else ok "scheduled-reboot 非法时间拒绝"; fi
if sh "$ROOT/tools/scheduled-reboot/scheduled-reboot.sh" reboot-now >/dev/null 2>&1; then
    bad "scheduled-reboot 立刻重启须确认"; else ok "scheduled-reboot 立刻重启须确认"; fi
sh "$ROOT/tools/scheduled-reboot/scheduled-reboot.sh" set time 04:30 >/dev/null
sh "$ROOT/tools/scheduled-reboot/scheduled-reboot.sh" enable >/dev/null
env REBOOT_CMD="$TMP/fake-reboot" REBOOT_NOW_HM=04:30 REBOOT_NOW_DOW=3 REBOOT_UPTIME_S=3600 \
    sh "$ROOT/tools/scheduled-reboot/scheduled-reboot.sh" tick >/dev/null
env REBOOT_CMD="$TMP/fake-reboot" REBOOT_NOW_HM=04:30 REBOOT_NOW_DOW=3 REBOOT_UPTIME_S=3600 \
    sh "$ROOT/tools/scheduled-reboot/scheduled-reboot.sh" tick >/dev/null
sleep 3
[ "$(grep -c rebooted "$TMP/reboot.log" 2>/dev/null || echo 0)" = "1" ] \
    && ok "scheduled-reboot 到点重启同日只一次" || bad "scheduled-reboot 到点重启同日只一次"
sh "$ROOT/tools/scheduled-reboot/scheduled-reboot.sh" disable >/dev/null

# log-viewer：只读直接可用/白名单/打码/搜索
if sh "$ROOT/tools/log-viewer/log-viewer.sh" list >/dev/null 2>&1; then
    ok "log-viewer 直接可用无开关"; else bad "log-viewer 直接可用无开关"; fi
mkdir -p "$RUINYAN_ROUTER_LOG"
echo "hello token=abc123secret world" > "$RUINYAN_ROUTER_LOG/selftest.log"
out="$(sh "$ROOT/tools/log-viewer/log-viewer.sh" show tools)"
case "$out" in *abc123secret*) bad "log-viewer 敏感串打码" ;; *"token=***"*) ok "log-viewer 敏感串打码" ;; *) bad "log-viewer 敏感串打码" ;; esac
out="$(sh "$ROOT/tools/log-viewer/log-viewer.sh" search tools hello)"
case "$out" in *hello*) ok "log-viewer search" ;; *) bad "log-viewer search" ;; esac
if sh "$ROOT/tools/log-viewer/log-viewer.sh" show /etc/passwd >/dev/null 2>&1; then
    bad "log-viewer 拒绝任意路径"; else ok "log-viewer 拒绝任意路径"; fi
sh "$ROOT/tools/log-viewer/log-viewer.sh" disable >/dev/null

# wifi-qr 双频：环境变量双频/bands/--band/html切换页
out="$(env WIFI_SSID=ExampleWiFi WIFI_PASSWORD=example-password \
    WIFI_SSID_5G=ExampleWiFi-5G WIFI_PASSWORD_5G=example-password5 \
    sh "$ROOT/tools/wifi-qr/wifi-qr.sh" bands)"
case "$out" in *"2.4G ExampleWiFi"*"5G ExampleWiFi-5G"*) ok "wifi-qr bands 双频" ;; *) bad "wifi-qr bands 双频" ;; esac
out="$(env WIFI_SSID=ExampleWiFi WIFI_PASSWORD=example-password \
    WIFI_SSID_5G=ExampleWiFi-5G WIFI_PASSWORD_5G=example-password5 \
    sh "$ROOT/tools/wifi-qr/wifi-qr.sh" payload --band 5)"
[ "$out" = 'WIFI:T:WPA;S:ExampleWiFi-5G;P:example-password5;;' ] \
    && ok "wifi-qr payload --band 5" || bad "wifi-qr payload --band 5"
env WIFI_SSID=ExampleWiFi WIFI_PASSWORD=example-password \
    WIFI_SSID_5G=ExampleWiFi-5G WIFI_PASSWORD_5G=example-password5 \
    sh "$ROOT/tools/wifi-qr/wifi-qr.sh" html >/dev/null
grep -q 'data-band="5"' "$RUINYAN_ROUTER_STATE/wifi-qr.html" \
    && grep -q 'ExampleWiFi-5G' "$RUINYAN_ROUTER_STATE/wifi-qr.html" \
    && ok "wifi-qr html 双频切换页" || bad "wifi-qr html 双频切换页"
grep -q 'shareHint' "$ROOT/tools/web-ui/www/index.html" \
    && ok "web 快传未启动显示启动提示" || bad "web 快传未启动显示启动提示"
grep -q 'data-band' "$ROOT/tools/web-ui/www/index.html" \
    && ok "web wifi-qr 卡片双频切换按钮" || bad "web wifi-qr 卡片双频切换按钮"

# device-watch 上下线带主机名/IP
printf '9999999999 aa:bb:cc:dd:ee:01 192.168.1.10 phone-1 *\n' > "$TMP/dw.leases"
printf 'IP HW Flags MAC Mask Dev\n192.168.1.10 0x1 0x2 aa:bb:cc:dd:ee:01 * br-lan\n' > "$TMP/dw.arp"
env DHCP_LEASES="$TMP/dw.leases" PROC_NET_ARP="$TMP/dw.arp" \
    sh "$ROOT/tools/device-watch/device-watch.sh" enable >/dev/null
env DHCP_LEASES="$TMP/dw.leases" PROC_NET_ARP="$TMP/dw.arp" \
    sh "$ROOT/tools/device-watch/device-watch.sh" check >/dev/null
printf '9999999999 aa:bb:cc:dd:ee:01 192.168.1.10 phone-1 *\n9999999999 aa:bb:cc:dd:ee:02 192.168.1.11 laptop *\n' > "$TMP/dw.leases"
printf 'IP HW Flags MAC Mask Dev\n192.168.1.10 0x1 0x2 aa:bb:cc:dd:ee:01 * br-lan\n192.168.1.11 0x1 0x2 aa:bb:cc:dd:ee:02 * br-lan\n' > "$TMP/dw.arp"
out="$(env DHCP_LEASES="$TMP/dw.leases" PROC_NET_ARP="$TMP/dw.arp" \
    sh "$ROOT/tools/device-watch/device-watch.sh" check)"
case "$out" in *"新上线:laptop(192.168.1.11"*) ok "device-watch 上线带主机名IP" ;; *) bad "device-watch 上线带主机名IP" ;; esac

out="$(sh "$ROOT/tools/firmware-api/firmware-api.sh" check)"
case "$out" in *"mode=auto"*"route="*) ok "firmware-api check 双路探测" ;; *) bad "firmware-api check 双路探测" ;; esac
sh "$ROOT/tools/firmware-api/firmware-api.sh" set mode compat >/dev/null
out="$(sh "$ROOT/tools/firmware-api/firmware-api.sh" route system)"
[ "$out" = "compat" ] || [ "$out" = "none" ] && ok "firmware-api compat 强制兼容" || bad "firmware-api compat 强制兼容"
if sh "$ROOT/tools/firmware-api/firmware-api.sh" set mode bogus >/dev/null 2>&1; then
    bad "firmware-api 非法模式拒绝"; else ok "firmware-api 非法模式拒绝"; fi
sh "$ROOT/tools/firmware-api/firmware-api.sh" set mode auto >/dev/null
grep -q 'mode-switch' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'data-op="set-mode" data-arg1' "$ROOT/tools/web-ui/www/index.html" \
    && ! grep -q '"firmware-api":{fields' "$ROOT/tools/web-ui/www/index.html" \
    && ok "web 固件API模式按钮切换无输入框" || bad "web 固件API模式按钮切换无输入框"
grep -q 'firmware-api:set-mode.*顺带\|切模式后顺带 check' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
    && ok "web 切模式后顺带 check 看效果" || bad "web 切模式后顺带 check 看效果"
out="$(sh "$ROOT/tools/firmware-api/firmware-api.sh" status)"
case "$out" in *"routes: devices="*"wifi="*"logs="*) ok "firmware-api status 每项标API/兼容" ;; *) bad "firmware-api status 每项标API/兼容" ;; esac
out="$(sh "$ROOT/tools/firmware-api/firmware-api.sh" check)"
case "$out" in *"system："*"（route="*) ok "firmware-api check 每项中文标注" ;; *) bad "firmware-api check 每项中文标注" ;; esac
out="$(sh "$ROOT/ruinyan-router.sh" tools)"
case "$out" in *udp-relay*port-forward*scheduled-reboot*log-viewer*firmware-api*) ok "管理器 tools 列新五项" ;; *) bad "管理器 tools 列新五项" ;; esac



# --- 米家对照批：新工具/首页网络卡/设备类型/离线/新设备/绑IP/诊断 ---
mkdir -p "$TMP/toolbin2"
cat > "$TMP/toolbin2/fake-uci2" <<'EOS'
#!/bin/sh
# 通用假 UCI：状态行 full.key=value，show 按配置前缀打印
[ "$1" = "-q" ] && [ "$2" = "show" ] && shift
case "$1" in
  show)
    cfg="$2"
    awk -v cfg="$cfg" 'index($0,cfg".")==1 {
      eq=index($0,"="); printf "%s='\''%s'\''\n", substr($0,1,eq-1), substr($0,eq+1) }' "$FAKE_UCI2_STATE"
    # 段类型行（wifi-settings status 靠它认段）
    awk -v cfg="$cfg" 'index($0,cfg".")==1 {
      rest=substr($0,length(cfg)+2); dot=index(rest,"."); sec=substr(rest,1,dot-1);
      key=substr(rest,dot+1); eq=index(key,"="); key=substr(key,1,eq-1);
      if (key=="ssid") type[sec]="wifi-iface";
      else if (key=="channel" && !(sec in type)) type[sec]="wifi-device";
      else if (!(sec in type)) type[sec]="section";
      if (!(sec in seen)) { seen[sec]=1; order[++n]=sec } }
      END { for (i=1;i<=n;i++) print cfg"."order[i]"="type[order[i]] }' "$FAKE_UCI2_STATE"
    ;;
  -q)
    key="$3"
    v="$(awk -v k="$key" 'index($0,k"=")==1 {print substr($0,length(k)+2); exit}' "$FAKE_UCI2_STATE")"
    if [ -n "$v" ]; then echo "$v"; exit 0; fi
    grep -q "^$key\." "$FAKE_UCI2_STATE" && { echo section; exit 0; }
    exit 1 ;;
  set)
    kv="$2"; k="${kv%%=*}"; v="${kv#*=}"
    grep -v "^$k=" "$FAKE_UCI2_STATE" > "$FAKE_UCI2_STATE.tmp" || true
    echo "$k=$v" >> "$FAKE_UCI2_STATE.tmp"; mv "$FAKE_UCI2_STATE.tmp" "$FAKE_UCI2_STATE" ;;
  delete)
    grep -v "^$2[.=]" "$FAKE_UCI2_STATE" > "$FAKE_UCI2_STATE.tmp" || true
    mv "$FAKE_UCI2_STATE.tmp" "$FAKE_UCI2_STATE" ;;
  commit) echo "commit $2" >> "$FAKE_UCI2_LOG" ;;
esac
EOS
cat > "$TMP/toolbin2/fake-reload" <<'EOS'
#!/bin/sh
echo reload >> "$FAKE_UCI2_LOG"
EOS
cat > "$TMP/toolbin2/fake-df" <<'EOS'
#!/bin/sh
echo "Filesystem 1K-blocks Used Available Use% Mounted on"
echo "/dev/sda1 1000000 400000 600000 40% $2"
EOS
cat > "$TMP/toolbin2/fake-ping" <<'EOS'
#!/bin/sh
exit 0
EOS
cat > "$TMP/toolbin2/fake-ip" <<'EOS'
#!/bin/sh
echo "default via 192.168.1.1 dev eth0"
EOS
chmod +x "$TMP/toolbin2/"*
cat > "$TMP/fake-uci2.state" <<'EOF'
wireless.radio0.channel=6
wireless.radio0.htmode=HE40
wireless.radio0.band=2g
wireless.lan_2g.network=lan
wireless.lan_2g.ssid=ExampleWiFi
wireless.lan_2g.encryption=psk2
wireless.lan_2g.key=example-secret-key
wireless.lan_2g.device=radio0
wireless.lan_2g.disabled=0
wireless.guest_2g.network=guest
wireless.guest_2g.ssid=GuestWiFi
wireless.guest_2g.encryption=psk2
wireless.guest_2g.device=radio0
network.wan.proto=dhcp
network.lan.proto=static
network.lan.ipaddr=192.168.1.1
dhcp.lan.start=100
dhcp.lan.limit=150
dhcp.lan.leasetime=12h
EOF
: > "$TMP/fake-uci2.log"
export UCI_BIN="$TMP/toolbin2/fake-uci2" WIFI_RELOAD_CMD="$TMP/toolbin2/fake-reload" \
    FAKE_UCI2_STATE="$TMP/fake-uci2.state" FAKE_UCI2_LOG="$TMP/fake-uci2.log"

# wifi-schedule：认 lan 段/窗口/手动覆盖
out="$(sh "$ROOT/tools/wifi-schedule/wifi-schedule.sh" status)"
case "$out" in *"sections=lan_2g"*) ok "wifi-schedule 认 lan 段";; *) bad "wifi-schedule 认 lan 段";; esac
sh "$ROOT/tools/wifi-schedule/wifi-schedule.sh" set on 07:00 >/dev/null
sh "$ROOT/tools/wifi-schedule/wifi-schedule.sh" set off 23:00 >/dev/null
out="$(env WIFI_SCHED_NOW_HM=23:30 WIFI_SCHED_NOW_DOW=3 sh "$ROOT/tools/wifi-schedule/wifi-schedule.sh" status)"
case "$out" in *"desired_now=0"*) ok "wifi-schedule 夜间应关";; *) bad "wifi-schedule 夜间应关";; esac
out="$(env WIFI_SCHED_NOW_HM=23:30 sh "$ROOT/tools/wifi-schedule/wifi-schedule.sh" apply --dry-run)"
case "$out" in *"[dry-run]"*"lan_2g.disabled='1'"*) ok "wifi-schedule apply dry-run";; *) bad "wifi-schedule apply dry-run";; esac
out="$(env WIFI_SCHED_NOW_HM=23:30 sh "$ROOT/tools/wifi-schedule/wifi-schedule.sh" apply)"
case "$out" in *"主 WiFi 已关"*) ok "wifi-schedule apply 关";; *) bad "wifi-schedule apply 关";; esac
out="$(sh "$ROOT/tools/wifi-schedule/wifi-schedule.sh" on 30)"
case "$out" in *"手动覆盖"*) ok "wifi-schedule 手动开覆盖";; *) bad "wifi-schedule 手动开覆盖";; esac
grep -q '^wireless.lan_2g.disabled=0$' "$TMP/fake-uci2.state" \
    && ok "wifi-schedule 手动开落盘" || bad "wifi-schedule 手动开落盘"

# led-control：假 LED 夜间关/恢复/无 LED
mkdir -p "$TMP/leds/led1"
echo 255 > "$TMP/leds/led1/brightness"; echo 255 > "$TMP/leds/led1/max_brightness"
echo "none [timer] heartbeat" > "$TMP/leds/led1/trigger"
sh "$ROOT/tools/led-control/led-control.sh" set off 23:00 >/dev/null
sh "$ROOT/tools/led-control/led-control.sh" set on 07:00 >/dev/null
env LED_DIR="$TMP/leds" LED_NOW_HM=23:30 LED_NOW_DOW=3 \
    sh "$ROOT/tools/led-control/led-control.sh" apply >/dev/null
[ "$(cat "$TMP/leds/led1/brightness")" = "0" ] \
    && ok "led-control 夜间关灯" || bad "led-control 夜间关灯"
out="$(env LED_DIR="$TMP/leds" LED_NOW_HM=23:40 LED_NOW_DOW=3 \
    sh "$ROOT/tools/led-control/led-control.sh" apply)"
case "$out" in *"定时未变"*) ok "led-control 不重复写";; *) bad "led-control 不重复写";; esac
env LED_DIR="$TMP/leds" LED_NOW_HM=08:00 LED_NOW_DOW=4 \
    sh "$ROOT/tools/led-control/led-control.sh" apply >/dev/null
[ "$(cat "$TMP/leds/led1/trigger")" = "timer" ] \
    && ok "led-control 早上恢复触发器" || bad "led-control 早上恢复触发器"
out="$(env LED_DIR="$TMP/no-leds" sh "$ROOT/tools/led-control/led-control.sh" status)"
case "$out" in *"无可控 LED"*) ok "led-control 无 LED 明说";; *) bad "led-control 无 LED 明说";; esac

# wifi-settings：默认关/须确认/密码不回显/双频同名
out="$(sh "$ROOT/tools/wifi-settings/wifi-settings.sh" status)"
case "$out" in *example-secret-key*) bad "wifi-settings status 不回显密码";; *ExampleWiFi*) ok "wifi-settings status 不回显密码";; *) bad "wifi-settings status 不回显密码";; esac
if sh "$ROOT/tools/wifi-settings/wifi-settings.sh" set-ssid lan_2g NewName --confirm >/dev/null 2>&1; then
    bad "wifi-settings 默认关拒绝改"; else ok "wifi-settings 默认关拒绝改"; fi
sh "$ROOT/tools/wifi-settings/wifi-settings.sh" enable >/dev/null
if sh "$ROOT/tools/wifi-settings/wifi-settings.sh" set-ssid lan_2g NewName >/dev/null 2>&1; then
    bad "wifi-settings 无确认拒绝"; else ok "wifi-settings 无确认拒绝"; fi
out="$(sh "$ROOT/tools/wifi-settings/wifi-settings.sh" set-ssid lan_2g NewName --confirm)"
case "$out" in *"未生效"*) ok "wifi-settings 改 SSID 只写 UCI";; *) bad "wifi-settings 改 SSID 只写 UCI";; esac
if sh "$ROOT/tools/wifi-settings/wifi-settings.sh" set-key lan_2g short --confirm >/dev/null 2>&1; then
    bad "wifi-settings 短密码拒绝"; else ok "wifi-settings 短密码拒绝"; fi
out="$(sh "$ROOT/tools/wifi-settings/wifi-settings.sh" set-channel radio0 11 --confirm)"
case "$out" in *"信道已写"*) ok "wifi-settings 改信道";; *) bad "wifi-settings 改信道";; esac
out="$(sh "$ROOT/tools/wifi-settings/wifi-settings.sh" set-same-ssid SameName --confirm)"
case "$out" in *"伪双频合一"*) ok "wifi-settings 双频同名明说伪";; *) bad "wifi-settings 双频同名明说伪";; esac
sh "$ROOT/tools/wifi-settings/wifi-settings.sh" disable >/dev/null

# network-settings：DHCP/LAN 私网护栏/DMZ/UPnP 缺失/中继计划/远程说明
sh "$ROOT/tools/network-settings/network-settings.sh" enable >/dev/null
out="$(sh "$ROOT/tools/network-settings/network-settings.sh" set-dhcp 100 150 12h --confirm)"
case "$out" in *"DHCP 池已写"*) ok "network-settings 改 DHCP 池";; *) bad "network-settings 改 DHCP 池";; esac
if sh "$ROOT/tools/network-settings/network-settings.sh" set-lan-ip 8.8.8.8 --confirm >/dev/null 2>&1; then
    bad "network-settings LAN 公网 IP 拒绝"; else ok "network-settings LAN 公网 IP 拒绝"; fi
out="$(sh "$ROOT/tools/network-settings/network-settings.sh" set-lan-ip 192.168.2.1 --confirm)"
case "$out" in *"没重启"*) ok "network-settings 改 LAN 只写 UCI";; *) bad "network-settings 改 LAN 只写 UCI";; esac
out="$(sh "$ROOT/tools/network-settings/network-settings.sh" dmz 192.168.1.10 --confirm)"
case "$out" in *"DMZ 已写"*) ok "network-settings DMZ";; *) bad "network-settings DMZ";; esac
if sh "$ROOT/tools/network-settings/network-settings.sh" upnp on --confirm >/dev/null 2>&1; then
    bad "network-settings 无 miniupnpd 明说"; else ok "network-settings 无 miniupnpd 明说"; fi
echo "upnpd.config.enabled=0" >> "$TMP/fake-uci2.state"
out="$(sh "$ROOT/tools/network-settings/network-settings.sh" upnp on --confirm)"
case "$out" in *"UPnP=on"*) ok "network-settings UPnP 开关";; *) bad "network-settings UPnP 开关";; esac
out="$(sh "$ROOT/tools/network-settings/network-settings.sh" set-mode repeater)"
case "$out" in *"不自动改"*) ok "network-settings 中继只给计划";; *) bad "network-settings 中继只给计划";; esac
out="$(sh "$ROOT/tools/network-settings/network-settings.sh" remote)"
case "$out" in *"公网远程管理不做"*) ok "network-settings 远程管理明说";; *) bad "network-settings 远程管理明说";; esac
sh "$ROOT/tools/network-settings/network-settings.sh" disable >/dev/null

# parental-control / mac-filter / qos
out="$(sh "$ROOT/tools/parental-control/parental-control.sh" add aa:bb:cc:dd:ee:ff 22:00 07:00 daily block)"
case "$out" in *"已登记"*) ok "parental-control 加规则";; *) bad "parental-control 加规则";; esac
out="$(env PARENTAL_NOW_HM=23:00 PARENTAL_NOW_DOW=3 sh "$ROOT/tools/parental-control/parental-control.sh" apply --dry-run)"
case "$out" in *"RUINYAN_PARENT"*"DROP"*) ok "parental-control 时段内 dry-run 断网";; *) bad "parental-control 时段内 dry-run 断网";; esac
out="$(env PARENTAL_NOW_HM=12:00 PARENTAL_NOW_DOW=3 sh "$ROOT/tools/parental-control/parental-control.sh" apply --dry-run)"
case "$out" in *"--mac-source aa:bb"*) bad "parental-control 时段外不拦";; *) ok "parental-control 时段外不拦";; esac
if sh "$ROOT/tools/parental-control/parental-control.sh" add bogus 22:00 07:00 >/dev/null 2>&1; then
    bad "parental-control 非法目标拒绝"; else ok "parental-control 非法目标拒绝"; fi
sh "$ROOT/tools/mac-filter/mac-filter.sh" set mode whitelist >/dev/null
if sh "$ROOT/tools/mac-filter/mac-filter.sh" apply --dry-run >/dev/null 2>&1; then
    bad "mac-filter 白名单无主人拒绝"; else ok "mac-filter 白名单无主人拒绝"; fi
sh "$ROOT/tools/mac-filter/mac-filter.sh" set owner aa:bb:cc:dd:ee:01 >/dev/null
sh "$ROOT/tools/mac-filter/mac-filter.sh" add aa:bb:cc:dd:ee:02 >/dev/null
out="$(sh "$ROOT/tools/mac-filter/mac-filter.sh" apply --dry-run)"
case "$out" in *"wl+"*"DROP"*) ok "mac-filter 白名单 dry-run";; *) bad "mac-filter 白名单 dry-run";; esac
sh "$ROOT/tools/qos/qos.sh" set down 50000 >/dev/null
out="$(sh "$ROOT/tools/qos/qos.sh" apply --dry-run)"
case "$out" in *"htb rate 50000kbit"*) ok "qos 总限速 dry-run";; *) bad "qos 总限速 dry-run";; esac

# usb-share / vpn-client / firmware-update
printf '/dev/sda1 /mnt/usb1 vfat rw 0 0\n' > "$TMP/mounts"
out="$(env MOUNTS_FILE="$TMP/mounts" DF_BIN="$TMP/toolbin2/fake-df" \
    SAMBA_INIT=/nonexistent FTP_INIT=/nonexistent sh "$ROOT/tools/usb-share/usb-share.sh" status)"
case "$out" in *"/mnt/usb1"*"samba=not-installed"*) ok "usb-share 挂载容量+无服务明说";; *) bad "usb-share 挂载容量+无服务明说";; esac
out="$(env OPENVPN_INIT=/nonexistent sh "$ROOT/tools/vpn-client/vpn-client.sh" status)"
case "$out" in *"openvpn=not-installed"*) ok "vpn-client 状态";; *) bad "vpn-client 状态";; esac
if sh "$ROOT/tools/vpn-client/vpn-client.sh" up wgclient --confirm >/dev/null 2>&1; then
    bad "vpn-client 默认关拒绝拉起"; else ok "vpn-client 默认关拒绝拉起"; fi
printf "DISTRIB_RELEASE='1.2.3'\nDISTRIB_TARGET='example/router'\n" > "$TMP/openwrt_release"
printf 'Example Router X1' > "$TMP/model"
out="$(env OPENWRT_RELEASE_FILE="$TMP/openwrt_release" DEVICE_TREE_MODEL="$TMP/model" \
    sh "$ROOT/tools/firmware-update/firmware-update.sh" status)"
case "$out" in *"model=Example Router X1"*"current=1.2.3"*) ok "firmware-update 型号版本";; *) bad "firmware-update 型号版本";; esac
if env OPENWRT_RELEASE_FILE="$TMP/openwrt_release" sh "$ROOT/tools/firmware-update/firmware-update.sh" upgrade >/dev/null 2>&1; then
    bad "firmware-update 不自动升级"; else ok "firmware-update 不自动升级"; fi

# device-watch 注册表/新设备提醒/离线历史
mkdir -p "$TMP/dw2cfg" "$TMP/dw2state"
printf '#!/bin/sh\necho "$2" >> "%s/notify.log"\n' "$TMP" > "$TMP/toolbin2/fake-notify"
chmod +x "$TMP/toolbin2/fake-notify"
printf '9999999999 aa:bb:cc:dd:ee:01 192.168.1.10 phone-1 *\n' > "$TMP/dw2.leases"
printf 'IP HW Flags MAC Mask Dev\n192.168.1.10 0x1 0x2 aa:bb:cc:dd:ee:01 * br-lan\n' > "$TMP/dw2.arp"
dw2() { env RUINYAN_ROUTER_CONFIG="$TMP/dw2cfg" RUINYAN_ROUTER_STATE="$TMP/dw2state" \
    DHCP_LEASES="$TMP/dw2.leases" PROC_NET_ARP="$TMP/dw2.arp" \
    RUINYAN_NOTIFY_CMD="$TMP/toolbin2/fake-notify" \
    sh "$ROOT/tools/device-watch/device-watch.sh" "$@"; }
rm -f "$TMP/notify.log"
dw2 enable >/dev/null
dw2 check >/dev/null
[ ! -f "$TMP/notify.log" ] && ok "device-watch 首次建表不通知" || bad "device-watch 首次建表不通知"
[ "$(stat -c %a "$TMP/dw2state/device-watch.registry")" = "600" ] \
    && ok "device-watch 注册表 600" || bad "device-watch 注册表 600"
printf '9999999999 aa:bb:cc:dd:ee:01 192.168.1.10 phone-1 *\n9999999999 aa:bb:cc:dd:ee:09 192.168.1.19 stranger *\n' > "$TMP/dw2.leases"
printf 'IP HW Flags MAC Mask Dev\n192.168.1.10 0x1 0x2 aa:bb:cc:dd:ee:01 * br-lan\n192.168.1.19 0x1 0x2 aa:bb:cc:dd:ee:09 * br-lan\n' > "$TMP/dw2.arp"
out="$(dw2 check)"
case "$out" in *"新设备接入"*"stranger"*) ok "device-watch 新设备单独报";; *) bad "device-watch 新设备单独报";; esac
grep -q '新设备接入' "$TMP/notify.log" \
    && ok "device-watch 新设备通知发出" || bad "device-watch 新设备通知发出"
out="$(dw2 known)"
case "$out" in *stranger*) ok "device-watch known 注册表";; *) bad "device-watch known 注册表";; esac
dw2 set new-device-notify off >/dev/null
printf '9999999999 aa:bb:cc:dd:ee:10 192.168.1.20 another *\n' >> "$TMP/dw2.leases"
printf '192.168.1.20 0x1 0x2 aa:bb:cc:dd:ee:10 * br-lan\n' >> "$TMP/dw2.arp"
: > "$TMP/notify.log"
dw2 check >/dev/null
if grep -q '新设备接入' "$TMP/notify.log"; then
    bad "device-watch 新设备提醒可关"; else ok "device-watch 新设备提醒可关"; fi

# 首页 status 网络卡/类型/离线/USB + 绑IP + 诊断（走 CGI）
printf 'aa:bb:cc:dd:ee:77\t192.168.1.77\told-tv\t1700000000\t1700003600\n' > "$TMP/registry"
mkdir -p "$TMP/thermal/thermal_zone0"; echo 55000 > "$TMP/thermal/thermal_zone0/temp"
printf '0.10 0.20 0.30 1/100 123\n' > "$TMP/loadavg"
printf 'nameserver 223.5.5.5\n' > "$TMP/resolv.conf"
export RUINYAN_ROUTER_CONFIG="$TMP/webconfig"
printf 'block 3c:07:54:11:22:33 0\nlimit 192.168.1.50 512\n' > "$RUINYAN_ROUTER_CONFIG/device-control.rules"
printf 'selftest-session\n' > "$TMP/webstate/web-session"
token="$(cat "$TMP/webstate/web-session")"
export OPENWRT_RELEASE_FILE="$TMP/openwrt_release" DEVICE_TREE_MODEL="$TMP/model" \
    PROC_LOADAVG="$TMP/loadavg" THERMAL_DIR="$TMP/thermal" RESOLV_CONF="$TMP/resolv.conf" \
    MOUNTS_FILE="$TMP/mounts" DF_BIN="$TMP/toolbin2/fake-df" DEVICE_REGISTRY="$TMP/registry" \
    IP_BIN="$TMP/toolbin2/fake-ip" PING_BIN="$TMP/toolbin2/fake-ping" \
    NSLOOKUP_BIN="$TMP/toolbin2/fake-ping" DNSMASQ_INIT="$TMP/toolbin2/fake-reload" \
    UBUS_BIN=/nonexistent-ubus
out="$(cgi GET 'action=status' 0 "ruinyan_session=$token")"
case "$out" in *'"model":"Example Router X1"'*'"firmware":"1.2.3"'*) ok "web 首页网络卡型号固件";; *) bad "web 首页网络卡型号固件";; esac
case "$out" in *'"gateway":"192.168.1.1"'*'"223.5.5.5"'*) ok "web 首页网关 DNS";; *) bad "web 首页网关 DNS";; esac
case "$out" in *'"temp_c":55.0'*) ok "web 首页温度";; *) bad "web 首页温度";; esac
case "$out" in *'"ssid":"SameName"'*) ok "web 首页 WiFi 概览";; *) bad "web 首页 WiFi 概览";; esac
case "$out" in *example-secret-key*) bad "web 首页不回显 WiFi 密码";; *) ok "web 首页不回显 WiFi 密码";; esac
case "$out" in *'"mount":"/mnt/usb1"'*) ok "web 首页 USB 存储";; *) bad "web 首页 USB 存储";; esac
case "$out" in *'"type":"phone"'*) ok "web 设备类型识别";; *) bad "web 设备类型识别";; esac
case "$out" in *'"blocked":true'*'"limit_kbps":512'*) ok "web 设备拉黑限速状态";; *) bad "web 设备拉黑限速状态";; esac
case "$out" in *'"offline_devices":[{"mac":"aa:bb:cc:dd:ee:77"'*'"name":"old-tv"'*) ok "web 离线设备历史";; *) bad "web 离线设备历史";; esac
_body='mac=3c%3A07%3A54%3A11%3A22%3A33&ip=192.168.1.50&confirm=1'
out="$(printf '%s' "$_body" | cgi POST 'action=device-static-bind' "${#_body}" "ruinyan_session=$token")"
case "$out" in *'"ok":true'*'dnsmasq 已重启'*) ok "web 绑静态 IP";; *) bad "web 绑静态 IP";; esac
out="$(cgi GET 'action=status' 0 "ruinyan_session=$token")"
case "$out" in *'"static_ip":"192.168.1.50","static_ours":true'*) ok "web 静态绑定状态";; *) bad "web 静态绑定状态";; esac
_body='mac=64%3A09%3A80%3A77%3A88%3A99&ip=192.168.1.50&confirm=1'
out="$(printf '%s' "$_body" | cgi POST 'action=device-static-bind' "${#_body}" "ruinyan_session=$token")"
case "$out" in *'400'*'已绑给'*) ok "web 绑 IP 冲突拒绝";; *) bad "web 绑 IP 冲突拒绝";; esac
_body='mac=3c%3A07%3A54%3A11%3A22%3A33&confirm=1'
out="$(printf '%s' "$_body" | cgi POST 'action=device-static-unbind' "${#_body}" "ruinyan_session=$token")"
case "$out" in *'"ok":true'*'已解绑'*) ok "web 解绑静态 IP";; *) bad "web 解绑静态 IP";; esac
out="$(printf '%s' "$_body" | cgi POST 'action=device-static-unbind' "${#_body}" "ruinyan_session=$token")"
case "$out" in *'400'*) ok "web 重复解绑拒绝";; *) bad "web 重复解绑拒绝";; esac
out="$(printf '' | cgi POST 'action=diagnose' 0 "ruinyan_session=$token")"
case "$out" in *'ok 网关'*'ok DNS'*'ok 互联网'*'ok WiFi'*) ok "web 一键诊断逐项";; *) bad "web 一键诊断逐项";; esac
out="$(cgi GET 'action=tools' 0 "ruinyan_session=$token")"
for _tid in wifi-schedule led-control parental-control \
    mac-filter qos usb-share vpn-client firmware-update; do
    case "$out" in *"\"id\":\"$_tid\""*) ;; *) bad "web 工具页含 $_tid" ;; esac
done
ok "web 工具页含本批新工具（官方设置两工具网页不露）"
grep -q '"tool-wifi-schedule"' "$ROOT/tools/web-ui/www/lang/en.json" \
    && grep -q '"netInfo"' "$ROOT/tools/web-ui/www/lang/ja.json" \
    && grep -q '"offlineDevices"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && grep -q 'data-bind' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'do-diagnose' "$ROOT/tools/web-ui/www/index.html" \
    && ok "web 本批四语与首页按钮齐" || bad "web 本批四语与首页按钮齐"
out="$(sh "$ROOT/ruinyan-router.sh" tools)"
case "$out" in *wifi-schedule*led-control*wifi-settings*network-settings*parental-control*mac-filter*qos*usb-share*vpn-client*firmware-update*) ok "管理器 tools 列本批十项";; *) bad "管理器 tools 列本批十项";; esac
unset UCI_BIN WIFI_RELOAD_CMD FAKE_UCI2_STATE FAKE_UCI2_LOG OPENWRT_RELEASE_FILE \
    DEVICE_TREE_MODEL PROC_LOADAVG THERMAL_DIR RESOLV_CONF MOUNTS_FILE DF_BIN \
    DEVICE_REGISTRY IP_BIN PING_BIN NSLOOKUP_BIN DNSMASQ_INIT UBUS_BIN



# 终端独立入口 + 每卡只留一个保存设置
grep -q 'id="terminal-entry"' "$ROOT/tools/web-ui/www/index.html" \
    && ! grep -q 'id="terminal-entry-home"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'openTerminalEntry' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'data-tool-card="terminal-entry"' "$ROOT/tools/web-ui/www/index.html" \
    && ok "web 终端入口只留工具页一处" || bad "web 终端入口只留工具页一处"
grep -q 'if(!termEnabled){' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'confirm(dict.terminalConfirm)' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"openTerminal"' "$ROOT/tools/web-ui/www/lang/en.json" \
    && grep -q '"openTerminal"' "$ROOT/tools/web-ui/www/lang/ja.json" \
    && grep -q '"openTerminal"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && ok "web 终端入口未开启走确认+四语" || bad "web 终端入口未开启走确认+四语"
[ "$(grep -c 'dict.saveSetting' "$ROOT/tools/web-ui/www/index.html")" = "5" ] \
    && grep -q 'relay-rule-form-save").textContent=dict.saveSetting' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'player-form-save").textContent=dict.saveSetting' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'data-save-all' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'saveRendered' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'SAVE_OPS\[it.id\]' "$ROOT/tools/web-ui/www/index.html" \
    && ok "web 每卡最多一个保存设置按钮" || bad "web 每卡最多一个保存设置按钮"

# 重复整合+开/关单切换（2027-01-01）：一个对象一个列表/一张卡，后端 op 不删
grep -q 'MERGED_HIDDEN' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'devices:\["topology","parental-control","presence","mac-filter","lan-sentinel"\]' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'devToolbar' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'data-wake' "$ROOT/tools/web-ui/www/index.html" \
    && ! grep -q '"device-watch":{ops' "$ROOT/tools/web-ui/www/index.html" \
    && ! grep -q '"log-center":{fields' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"log-center"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'id="notify-timer"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'device-watch:check' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
    && grep -q 'log-center:list' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
    && ok "web 重复卡整合/设备列表工具栏/后端op保留" || bad "web 重复卡整合"
grep -q '"@toggle","newNotify"' "$ROOT/tools/web-ui/www/index.html" || grep -q 'dict.newNotify' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"@toggle","bmAutoClean","auto_clean","auto-on","auto-off"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"@toggle","relayAutostart","autostart"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"@toggle","signinToggle","signin","signin-enable","signin-disable"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'id="mail-toggle"' "$ROOT/tools/web-ui/www/index.html" \
    && ! grep -q 'id="mail-enable"' "$ROOT/tools/web-ui/www/index.html" \
    && ! grep -q '\["signin-enable","signinEnable"\],\["signin-disable"' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q 'aria-pressed' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"newNotify"' "$ROOT/tools/web-ui/www/lang/en.json" \
    && grep -q '"newNotify"' "$ROOT/tools/web-ui/www/lang/ja.json" \
    && grep -q '"newNotify"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
    && ok "web 开关双按钮整合单切换/状态融进文案/四语" || bad "web 开关双按钮整合单切换"
grep -q '| 工具 | 说明 |' "$ROOT/README.md" \
    && grep -q 'stoppedState' "$ROOT/tools/web-ui/www/index.html" \
    && ok "README无状态列卡片只留运行状态" || bad "README无状态列卡片只留运行状态"
grep -q 'filter(j=>j.dirty)' "$ROOT/tools/web-ui/www/index.html" \
    && grep -q '"saveNothing"' "$ROOT/tools/web-ui/www/lang/en.json" \
    && ok "web 保存全部只写改动字段" || bad "web 保存全部只写改动字段"

# --- clash-card：默认关/订阅明文回填/set掩码回显/精简形态/配置剥端口/API 切换 ---
CL_T="$TMP/clash"; mkdir -p "$CL_T/cfg" "$CL_T/state" "$CL_T/log" "$CL_T/clash-bin"
printf '#!/bin/sh\necho "Mihomo Meta v1.0 test"\n' > "$CL_T/clash-bin/mihomo"; chmod +x "$CL_T/clash-bin/mihomo"
cat > "$CL_T/fetch.sh" <<'EOS'
#!/bin/sh
cat <<'YAML'
mixed-port: 1080
allow-lan: true
external-controller: 0.0.0.0:9999
secret: 'abc'
tun:
  enable: true
dns:
  enable: true
  listen: 0.0.0.0:53
listeners:
  - {name: SS-IN, type: shadowsocks, listen: '::', port: 10000, password: placeholder}
sniffer:
  enable: true
proxies:
  - {name: node-a, type: direct}
proxy-groups:
  - {name: PROXY, type: select, proxies: [node-a]}
rules:
  - MATCH,PROXY
YAML
EOS
chmod +x "$CL_T/fetch.sh"
cat > "$CL_T/api.sh" <<'EOS'
#!/bin/sh
echo "$1 $2 $3" >> "$CL_API_LOG"
case "$2" in /version) echo '{"version":"test"}';; /proxies) echo '{"proxies":{"PROXY":{"now":"node-a"}}}';; *) echo '{}';; esac
EOS
chmod +x "$CL_T/api.sh"
cat > "$CL_T/split-fetch.sh" <<'EOS'
#!/bin/sh
case "$1" in *chnroutes*) printf '1.0.1.0/24\n1.0.2.0/23\n# c\nbad\n' ;;
*) printf '[AutoProxy]\n||example.com\n@@||allowed.example.com\n|https://foo.example.net/x\n' | base64 ;;
esac
EOS
chmod +x "$CL_T/split-fetch.sh"
clash_run(){ CLASH_BIN="$CL_T/clash-bin/mihomo" CLASH_FETCH_CMD="$CL_T/fetch.sh" \
  CLASH_API_CMD="$CL_T/api.sh" CL_API_LOG="$CL_T/api.log" \
  RUINYAN_SPLIT_DIR="$CL_T/split-ram" CLASH_SPLIT_FETCH_CMD="$CL_T/split-fetch.sh" \
  RUINYAN_ROUTER_CONFIG="$CL_T/cfg" RUINYAN_ROUTER_STATE="$CL_T/state" \
  RUINYAN_ROUTER_LOG="$CL_T/log" sh "$ROOT/tools/clash-card/clash-card.sh" "$@"; }
out="$(clash_run status)"
echo "$out" | grep -q '^enabled=0' && echo "$out" | grep -q '^form=slim' \
  && echo "$out" | grep -q '^installed=1' && echo "$out" | grep -q '^subscription=none' \
  && ok "clash 默认关+精简形态+体积状态" || bad "clash 默认关+精简形态+体积状态"
out="$(clash_run set subscription 'https://example.com/sub?token=PLACEHOLDER1234')"
echo "$out" | grep -q '掩码' && ! echo "$out" | grep -q 'PLACEHOLDER1234' \
  && [ "$(stat -c %a "$CL_T/cfg/clash-card.conf" 2>/dev/null || stat -f %Lp "$CL_T/cfg/clash-card.conf")" = "600" ] \
  && ok "clash 订阅掩码回显+配置600不回显全文" || bad "clash 订阅掩码回显+配置600不回显全文"
out="$(clash_run status)"
echo "$out" | grep -qF 'subscription=https://example.com/sub' \
  && ok "clash status 订阅明文回填" || bad "clash status 订阅明文回填"
clash_run update-subscription >/dev/null
grep -q 'external-controller: 127.0.0.1:' "$CL_T/state/clash-card/config.yaml" \
  && ! grep -q '0.0.0.0:9999' "$CL_T/state/clash-card/config.yaml" \
  && ! grep -q "secret: 'abc'" "$CL_T/state/clash-card/config.yaml" \
  && grep -q 'bind-address: .127.0.0.1.' "$CL_T/state/clash-card/config.yaml" \
  && grep -q 'tun:' "$CL_T/state/clash-card/config.yaml" \
  && [ "$(grep -c '^tun:' "$CL_T/state/clash-card/config.yaml")" = "1" ] \
  && ! grep -q '^dns:' "$CL_T/state/clash-card/config.yaml" \
  && ! grep -q '^listeners:' "$CL_T/state/clash-card/config.yaml" \
  && ! grep -q '0.0.0.0:53' "$CL_T/state/clash-card/config.yaml" \
  && [ "$(stat -c %a "$CL_T/state/clash-card/config.yaml" 2>/dev/null || stat -f %Lp "$CL_T/state/clash-card/config.yaml")" = "600" ] \
  && ok "clash 生成配置剥订阅端口/控制器回环/精简头/600" || bad "clash 生成配置剥订阅端口/控制器回环/精简头/600"
clash_run start --confirm >/dev/null 2>&1; [ $? -ne 0 ] \
  && ok "clash 未 enable 拒绝 start" || bad "clash 未 enable 拒绝 start"
clash_run set mode global >/dev/null && grep -q '^mode: global' "$CL_T/state/clash-card/config.yaml" \
  && ok "clash 模式切换改配置" || bad "clash 模式切换改配置"
out="$(clash_run proxies)"; echo "$out" | grep -q 'PROXY' \
  && clash_run switch PROXY node-a >/dev/null \
  && grep -q 'PUT /proxies/PROXY' "$CL_T/api.log" \
  && ok "clash 节点列表/切换走控制器 API" || bad "clash 节点列表/切换走控制器 API"
clash_run set subscription 'https://***…/sub（已存，掩码）' >/dev/null 2>&1; [ $? -ne 0 ] \
  && clash_run status | grep -q '^subscription=https://example.com/sub?token=' \
  && ok "掩码字符串保存被拒不覆盖已存订阅" || bad "掩码字符串保存被拒"
out="$(clash_run nodes)"
echo "$out" | grep -q '^sub|node-a|' && echo "$out" | grep -q '^group|PROXY' \
  && ! echo "$out" | grep -q 'PLACEHOLDER1234' \
  && ok "clash nodes 结构化列表不露密钥" || bad "clash nodes 结构化列表不露密钥"
grep -q 'id="nodes-modal"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'data-node-switch' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'data-nodes' "$ROOT/tools/web-ui/www/index.html" \
  && ! grep -q '"switch","clashSwitch",0,\["group","node"\]' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'length<=3' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"nodeCurrent"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"nodeCurrent"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q '"nodeCurrent"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
  && ok "节点对话框每行切换+旧下拉撤掉+其他操作三项内按钮化+四语" || bad "节点对话框/按钮化"
grep -q 'minmax(min(330px,100%),1fr)' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'grid-template-columns:minmax(0,130px) minmax(0,1fr)' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '.field-row input,.field-row select,.field-row textarea{width:100%;max-width:100%;min-width:0;box-sizing:border-box}' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'Cache-Control" content="no-store"' "$ROOT/tools/web-ui/www/index.html" \
  && ok "布局 minmax防溢出/box-sizing/禁缓存" || bad "布局防溢出"
grep -q 'clash-card' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q '"clash-card"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"tool-clash-card"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"tool-clash-card"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q '"tool-clash-card"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
  && grep -q 'clash-card' "$ROOT/README.md" && grep -q 'clash-card' "$ROOT/docs/tools-status.md" \
  && ok "clash 网页卡+四语+README 同步" || bad "clash 网页卡+四语+README 同步"
# clash 分流模式：默认全代理/ipset生成不启用/切回撤/前端下拉+api白名单+四语
out="$(clash_run status)"
echo "$out" | grep -q '^split_mode=global' && echo "$out" | grep -q '^mode=global' \
  && ok "clash 分流默认全代理" || bad "clash 分流默认全代理"
clash_run set split-mode ipset >/dev/null \
  && grep -q '^redir-port: 7892' "$CL_T/state/clash-card/config.yaml" \
  && grep -q '^mode: global' "$CL_T/state/clash-card/config.yaml" \
  && grep -q 'ipset=/example.com/rr_gfw' "$CL_T/split-ram/dnsmasq-ipset.conf" \
  && grep -q 'nftset=/example.com/4#inet#rr_split#rr_gfw' "$CL_T/split-ram/dnsmasq-nftset.conf" \
  && grep -q 'add rr_chn 1.0.1.0/24' "$CL_T/split-ram/ipset.restore" \
  && grep -q 'RR_SPLIT' "$CL_T/split-ram/iptables-apply.sh" \
  && grep -q 'table inet rr_split' "$CL_T/split-ram/nft-apply.nft" \
  && clash_run split-status | grep -q '^split_applied=0' \
  && clash_run split-status | grep -q '^split_chn_count=2' \
  && ok "clash ipset分流生成 dnsmasq/ipset/iptables/nft 只生成不启用" || bad "clash ipset分流生成"
clash_run split-apply >/dev/null 2>&1; [ $? -ne 0 ] \
  && clash_run set split-mode rule >/dev/null \
  && grep -q '^mode: rule' "$CL_T/state/clash-card/config.yaml" \
  && ! grep -q '^redir-port' "$CL_T/state/clash-card/config.yaml" \
  && clash_run set split-mode global >/dev/null \
  && clash_run split-clear | grep -q '没启用' \
  && ok "clash split-apply须确认/切订阅规则撤redir/切回全代理" || bad "clash 分流切换撤规则"
grep -q '\[\["global","splitGlobal"\],\["ipset","splitIpset"\],\["rule","splitRule"\]\]' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'SPLIT_MODE_DEFAULT="global"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'SPLIT_MODE_DEFAULT="global"' "$ROOT/tools/clash-card/clash-card.sh" \
  && grep -q 'set-split-mode' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'clash-card:set-split-mode' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q 'clash-card:split-apply' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q '"fieldSplitMode"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"fieldSplitMode"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q '"fieldSplitMode"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
  && grep -q 'ipset轻量分流' "$ROOT/tools/clash-card/README.md" \
  && ok "clash 分流下拉默认全代理+api白名单+四语+README" || bad "clash 分流前端/api/四语"
grep -q '\[\["global","splitGlobal"\],\["ipset","splitIpset"\]\]' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'single-proxy:set-split-mode' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q '没有订阅规则档' "$ROOT/tools/single-proxy/single-proxy.sh" \
  && ok "其它代理卡分流只露全代理+ipset/api白名单" || bad "其它代理卡分流显隐"
grep -q 'gh-proxy.com/' "$ROOT/tools/clash-card/clash-card.sh" \
  && grep -q 'ghproxy.net/' "$ROOT/tools/clash-card/clash-card.sh" \
  && grep -q 'mirror.ghproxy.com/' "$ROOT/tools/clash-card/clash-card.sh" \
  && grep -q '用 RAM 旧缓存继续生成' "$ROOT/tools/clash-card/clash-card.sh" \
  && ok "clash 分流规则镜像优先直连兜底+失败用旧缓存明说" || bad "clash 分流拉取口径"
! grep -rq 'PLACEHOLDER1234' "$ROOT/tools/clash-card" "$ROOT/README.md" \
  && grep -q '订阅不入仓' "$ROOT/tools/clash-card/README.md" \
  && ok "clash 订阅不入仓（仓内只有占位）" || bad "clash 订阅不入仓（仓内只有占位）"

# clash 单节点：各 scheme 解析（占位）/掩码/合并同组/删改名/延迟
clash_run add-link 'ss://YWVzLTEyOC1nY206cGFzc3dvcmQxMjM=@example.com:8388#ss-node' >/dev/null
clash_run add-link "vmess://$(printf '{"v":"2","ps":"vm-node","add":"example.com","port":"443","id":"00000000-0000-4000-8000-000000000001","aid":"0","net":"ws","path":"/ws","tls":"tls"}' | base64 | tr -d '\n')" >/dev/null
clash_run add-link 'vless://00000000-0000-4000-8000-000000000002@example.com:443?security=tls&sni=example.com#vl-node' >/dev/null
clash_run add-link 'trojan://password123@example.com:443?sni=example.com#tj-node' >/dev/null
clash_run add-link 'hysteria2://password123@example.com:443?sni=example.com#hy-node' >/dev/null
clash_run add-link 'tuic://00000000-0000-4000-8000-000000000003:password123@example.com:443?sni=example.com#tu-node' >/dev/null
out="$(clash_run list-nodes)"
echo "$out" | grep -q 'ss-node ss example.com:8388' && echo "$out" | grep -q 'vm-node vmess' \
  && echo "$out" | grep -q 'vl-node vless' && echo "$out" | grep -q 'tj-node trojan' \
  && echo "$out" | grep -q 'hy-node hysteria2' && echo "$out" | grep -q 'tu-node tuic' \
  && ! echo "$out" | grep -q 'password123' \
  && [ "$(stat -c %a "$CL_T/cfg/clash-card-nodes.conf" 2>/dev/null || stat -f %Lp "$CL_T/cfg/clash-card-nodes.conf")" = "600" ] \
  && ok "clash 单节点各 scheme 解析+掩码+600" || bad "clash 单节点各 scheme 解析+掩码+600"
clash_run update-subscription >/dev/null
grep -q 'name: "ss-node"' "$CL_T/state/clash-card/config.yaml" \
  && grep -q 'proxies: \[node-a, ss-node' "$CL_T/state/clash-card/config.yaml" \
  && grep -q 'tls: true' "$CL_T/state/clash-card/config.yaml" \
  && ok "clash 手动节点合并订阅同策略组" || bad "clash 手动节点合并订阅同策略组"
clash_run add-link 'foo://x' >/dev/null 2>&1; [ $? -ne 0 ] \
  && clash_run add-link 'trojan://@example.com:443' >/dev/null 2>&1; [ $? -ne 0 ] \
  && ok "clash 解析失败明说拒绝" || bad "clash 解析失败明说拒绝"
clash_run rename-node ss-node ss-renamed >/dev/null \
  && clash_run list-nodes | grep -q 'ss-renamed' \
  && clash_run remove-node ss-renamed >/dev/null \
  && ! clash_run list-nodes | grep -q 'ss-renamed' \
  && ok "clash 节点改名/删除" || bad "clash 节点改名/删除"
clash_run add-link 'vless://00000000-0000-4000-8000-000000000009@example.com:443?security=tls&type=ws&path=%2Fws%3Fed%3D2048&host=cdn.example.com&sni=cdn.example.com&alpn=http%2F1.1&fp=chrome&insecure=1#vl-ws' >/dev/null
grep -q 'network: ws' "$CL_T/state/clash-card/config.yaml" \
  && grep -q 'path: "/ws?ed=2048"' "$CL_T/state/clash-card/config.yaml" \
  && grep -q 'Host: cdn.example.com' "$CL_T/state/clash-card/config.yaml" \
  && grep -q 'client-fingerprint: chrome' "$CL_T/state/clash-card/config.yaml" \
  && grep -q 'skip-cert-verify: true' "$CL_T/state/clash-card/config.yaml" \
  && ok "clash vless+ws 单节点字段齐全" || bad "clash vless+ws 单节点字段齐全"
clash_run clear-subscription --confirm >/dev/null
out="$(clash_run status)"
echo "$out" | grep -q '^subscription=none' && echo "$out" | grep -q '^sub_nodes=$' \
  && echo "$out" | grep -q 'vl-ws' \
  && grep -q 'name: "vl-ws"' "$CL_T/state/clash-card/config.yaml" \
  && ! grep -q 'node-a' "$CL_T/state/clash-card/config.yaml" \
  && ok "clash 删订阅保留手动单节点" || bad "clash 删订阅保留手动单节点"
clash_run delay vl-node >/dev/null && grep -q '/proxies/vl-node/delay' "$CL_T/api.log" \
  && ok "clash 节点测延迟走 API" || bad "clash 节点测延迟走 API"
grep -q 'add-link' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"clashAddLink"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"clashAddLink"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q '"clashAddLink"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
  && ok "clash 单节点网页卡+四语" || bad "clash 单节点网页卡+四语"

# clash 精简内核按需拉取 + extras 管理卡（假资产 file://，sha256 校验）
EX_T="$TMP/extras-test"; mkdir -p "$EX_T/assets" "$EX_T/cfg" "$EX_T/state" "$EX_T/log" "$EX_T/corebin" "$EX_T/extrasdir"
printf '#!/bin/sh\necho "Mihomo Meta v1.19.36-slim test"\n' > "$EX_T/fake-mihomo"; chmod +x "$EX_T/fake-mihomo"
case "$(uname -m)" in aarch64|arm64) TARCH=arm64;; armv7*) TARCH=armv7;; *) TARCH=amd64;; esac
cp "$EX_T/fake-mihomo" "$EX_T/assets/clash-mihomo-slim-$TARCH"
( cd "$EX_T/assets" && sha256sum "clash-mihomo-slim-$TARCH" > "clash-mihomo-slim-$TARCH.sha256" )
clash_core_run(){ CLASH_EXTRAS_BASE_URL="file://$EX_T/assets" CLASH_CORE_DIR="$EX_T/corebin" \
  RUINYAN_ROUTER_CONFIG="$EX_T/cfg" RUINYAN_ROUTER_STATE="$EX_T/state" \
  RUINYAN_ROUTER_LOG="$EX_T/log" sh "$ROOT/tools/clash-card/clash-card.sh" "$@"; }
clash_core_run install-core >/dev/null 2>&1; [ $? -ne 0 ] \
  && ok "clash install-core 无确认拒绝" || bad "clash install-core 无确认拒绝"
out="$(clash_core_run install-core --confirm)"
echo "$out" | grep -q 'sha256 校验通过' && [ -x "$EX_T/corebin/mihomo" ] \
  && clash_core_run status | grep -q 'core=mihomo-slim' \
  && clash_core_run status | grep -q 'form=slim' \
  && ok "clash 精简内核按需拉取+校验+状态" || bad "clash 精简内核按需拉取+校验+状态"
clash_core_run set core sing-box >/dev/null 2>&1; [ $? -ne 0 ] \
  && ok "clash sing-box 未做明说拒绝" || bad "clash sing-box 未做明说拒绝"
clash_core_run uninstall-core --confirm --purge-config >/dev/null 2>&1; [ $? -ne 0 ] \
  && [ -x "$EX_T/corebin/mihomo" ] \
  && ok "clash 连配置删须单独确认" || bad "clash 连配置删须单独确认"
clash_core_run uninstall-core --confirm >/dev/null && [ ! -e "$EX_T/corebin/mihomo" ] \
  && ok "clash 删内核保留配置" || bad "clash 删内核保留配置"
printf '#!/bin/sh\necho gost-test\n' > "$EX_T/fake-gost"; chmod +x "$EX_T/fake-gost"
cp "$EX_T/fake-gost" "$EX_T/assets/gost-slim-$TARCH"
( cd "$EX_T/assets" && sha256sum "gost-slim-$TARCH" > "gost-slim-$TARCH.sha256" )
extras_run(){ EXTRAS_BASE_URL="file://$EX_T/assets" EXTRAS_VERSION="v0.0.0" \
  EXTRAS_DIR="$EX_T/extrasdir" RUINYAN_ROUTER_CONFIG="$EX_T/cfg" \
  RUINYAN_ROUTER_STATE="$EX_T/state" sh "$ROOT/tools/extras/extras.sh" "$@"; }
extras_run status | grep -q 'enabled=0' && extras_run list | grep -q 'sing-box 未装' \
  && ok "extras 默认关+清单" || bad "extras 默认关+清单"
extras_run install gost >/dev/null 2>&1; [ $? -ne 0 ] \
  && extras_run install gost --confirm >/dev/null && [ -x "$EX_T/extrasdir/gost/gost" ] \
  && extras_run list | grep -q 'gost 已装' \
  && ok "extras 按需拉取+校验+确认" || bad "extras 按需拉取+校验+确认"
printf '[\n {\n  "tag_name": "gost-slim-v9.9.9",\n  "assets": [\n   {\n    "name": "gost-slim-%s",\n    "size": 5242880\n   },\n   {\n    "name": "gost-slim-%s.sha256",\n    "size": 90\n   }\n  ]\n }\n]\n' "$TARCH" "$TARCH" > "$EX_T/rel.json"
EXTRAS_RELEASES_FILE="$EX_T/rel.json" extras_run check-updates | grep -q 'latest_gost=v9.9.9' && EXTRAS_RELEASES_FILE="$EX_T/rel.json" extras_run check-updates | grep -q 'dl_size_kb_gost=5120' && grep -q 'dlSizes' "$ROOT/tools/web-ui/www/index.html" && grep -q 'fmtKb' "$ROOT/tools/web-ui/www/index.html" \
  && extras_run list | grep -q 'published_qbittorrent-nox=0' \
  && grep -q 'pkgCheckUpdates' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'extras:check-updates' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && ! grep -q 'checkUpdate)} (tailscale)' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'data-pkg-check' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'pkgBootOn' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'pkgCheckSummary' "$ROOT/tools/web-ui/www/index.html" \
  && ! grep -q 'dict.binLatest||""' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '\[ "$tid" != "extras" \]' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q 'page=$page' "$ROOT/tools/extras/extras.sh" \
  && ! grep -q 'extras:check-updates|' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && sh "$ROOT/tools/tailscale-card/tailscale-card.sh" exit-guide | grep -q 'Edit route settings' \
  && grep -q 'data-ts-ann' "$ROOT/tools/web-ui/www/index.html" \
  && ok "软件包Releases更新+exit批准引导+异机标注" || bad "软件包Releases更新+exit批准引导+异机标注"
# 更新徽标语义化比较：已装高于缓存最新版（降级）不提示，低于才提示，
# 多个 Release tag 取最高版本不按顺序取第一个
printf 'installed_gost=v10.0.0\n' >> "$EX_T/cfg/extras.conf"
EXTRAS_RELEASES_FILE="$EX_T/rel.json" extras_run check-updates > "$EX_T/upd1.txt"
printf 'installed_gost=v0.1.0\n' >> "$EX_T/cfg/extras.conf"
printf '[\n {"tag_name": "gost-slim-v0.1.0", "assets": []},\n {"tag_name": "gost-slim-v0.2.0", "assets": []}\n]\n' > "$EX_T/rel2.json"
EXTRAS_RELEASES_FILE="$EX_T/rel2.json" extras_run check-updates > "$EX_T/upd2.txt"
grep -q 'update_gost=0' "$EX_T/upd1.txt" && ! grep -q 'gost 有更新' "$EX_T/upd1.txt" \
  && grep -q 'latest_gost=v0.2.0' "$EX_T/upd2.txt" && grep -q 'update_gost=1' "$EX_T/upd2.txt" \
  && grep -q 'function verGt' "$ROOT/tools/web-ui/www/index.html" \
  && ok "更新徽标语义化比较（降级不提示/多tag取最高）" || bad "更新徽标语义化比较"
# 自由选版本+锁定：多版本降序缓存、选旧版锁定不催更、无本机包/不存在
# 明说不装、换回最新版解除锁定、旧缓存格式兼容、语言字段齐全
printf '[\n {"tag_name": "gost-slim-v0.1.0", "published_at": "2026-12-01T00:00:00Z", "assets": [{"name": "gost-slim-%s", "size": 1048576}]},\n {"tag_name": "gost-slim-v0.3.0", "published_at": "2026-12-25T00:00:00Z", "assets": [{"name": "gost-slim-mips", "size": 999}]},\n {"tag_name": "gost-slim-v0.2.0", "published_at": "2026-12-20T00:00:00Z", "assets": [{"name": "gost-slim-%s", "size": 2097152}]}\n]\n' "$TARCH" "$TARCH" > "$EX_T/rel3.json"
EXTRAS_RELEASES_FILE="$EX_T/rel3.json" extras_run check-updates > "$EX_T/ver1.txt"
extras_run install gost --confirm --version v0.1.0 > "$EX_T/ver2.txt" 2>&1
EXTRAS_RELEASES_FILE="$EX_T/rel3.json" extras_run check-updates > "$EX_T/ver3.txt"
grep -q 'versions_gost=v0.3.0||2026-12-25|0;v0.2.0|2048|2026-12-20|1;v0.1.0|1024|2026-12-01|1' "$EX_T/ver1.txt" \
  && grep -q 'gost 已锁定 v0.1.0，最新 v0.3.0' "$EX_T/ver2.txt" \
  && grep -q 'pinned_gost=v0.1.0' "$EX_T/ver3.txt" && grep -q 'update_gost=0' "$EX_T/ver3.txt" \
  && extras_run versions gost | grep -q 'gost v0.3.0 .*最新 无本机包不可选' \
  && extras_run versions gost | grep -q 'gost v0.1.0 .*已装.*已锁定' \
  && ok "选版本多版本排序+锁定不催更" || bad "选版本多版本排序+锁定不催更"
! extras_run install gost --confirm --version v0.3.0 >/dev/null 2>&1 \
  && ! extras_run install gost --confirm --version v9.9.9 >/dev/null 2>&1 \
  && grep -q 'data-pkg-version' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'extras-version-modal' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'pkgDowngradeConfirm' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q 'pkgDowngradeConfirm' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q 'pkgDowngradeConfirm' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
  && ok "无本机包/不存在版本不装+选版本对话框四语" || bad "无本机包/不存在版本不装+选版本对话框四语"
printf '[\n {"tag_name": "gost-slim-v0.1.0", "assets": [{"name": "gost-slim-%s", "size": 1048576}]},\n {"tag_name": "gost-slim-v0.2.0", "assets": [{"name": "gost-slim-%s", "size": 2097152}]}\n]\n' "$TARCH" "$TARCH" > "$EX_T/rel4.json"
EXTRAS_RELEASES_FILE="$EX_T/rel4.json" extras_run check-updates >/dev/null
extras_run install gost --confirm --version v0.2.0 >/dev/null 2>&1
extras_run status > "$EX_T/ver4.txt"
grep -q 'installed_gost=v0.2.0' "$EX_T/ver4.txt" && grep -q '^pinned_gost=$' "$EX_T/ver4.txt" \
  && ok "换回最新版解除锁定" || bad "换回最新版解除锁定"
printf 'gost\tv0.2.0\t2097152\n' > "$EX_T/state/extras-releases.tsv"
extras_run status > "$EX_T/ver5.txt"
grep -q 'latest_gost=v0.2.0' "$EX_T/ver5.txt" && grep -q 'versions_gost=v0.2.0|2048||1' "$EX_T/ver5.txt" \
  && ok "旧缓存格式兼容（单行最新版）" || bad "旧缓存格式兼容"

# 软件包单安装按钮+弹窗分区列表：外面只一个「安装」，装到下拉按
# 持久化>外接>挂载扩展>RAM 排序带可用空间，没挂不露
mkdir -p "$EX_T/mnt-usb"
printf '/dev/sda1 %s vfat rw 0 0\ntmpfs /tmp tmpfs rw 0 0\n' "$EX_T/mnt-usb" > "$EX_T/mounts"
# 外接挂载点须在 /mnt 等前缀下才认，测试用 bind 假路径改 MOUNTS 内容指向真实 tmp 目录时
# 前缀不符会被过滤；这里直接验排序函数输出结构与前端接线，外接真机只读验
MOUNTS_FILE="$EX_T/mounts" extras_run status > "$EX_T/targets.txt"
grep -q '^target_0=flash|flash|/data|[0-9]' "$EX_T/targets.txt" \
  && grep -q '^target_[0-9]=ram|ram|RAM|[0-9]' "$EX_T/targets.txt" \
  && [ "$(grep -c '^target_' "$EX_T/targets.txt")" -ge 2 ] \
  && grep -q 'dict.pkgInstall' "$ROOT/tools/web-ui/www/index.html" \
  && ! grep -q 'data-mode="flash"' "$ROOT/tools/web-ui/www/index.html" \
  && ! grep -q 'data-mode="extra"' "$ROOT/tools/web-ui/www/index.html" \
  && ! grep -q 'data-mode="ram"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'pkgTargetLabel' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"pkgTargetRam"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"pkgTargetRam"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q '"pkgTargetRam"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
  && grep -q 'external:/mnt/' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && ok "软件包单安装按钮+分区下拉排序带空间" || bad "软件包单安装按钮+分区下拉"


# 全站存放优先级一致：持久化>SD>USB>其他外接>挂载扩展>RAM，共用 lib 一份
SP_T="$(mktemp -d)"; mkdir -p "$SP_T/root/extra/data" "$SP_T/sys/sdb" "$SP_T/usb1/sdb"
ln -s "$SP_T/usb1/sdb" "$SP_T/sys/sdb/device"
printf '/dev/sdb1 /media vfat rw 0 0\n/dev/mmcblk0p1 /mnt vfat rw 0 0\nubi1:cfg %s/extra/data ubifs rw 0 0\ntmpfs /tmp tmpfs rw 0 0\n' "$SP_T/root" > "$SP_T/mounts"
sp_kinds="$(MOUNTS_FILE="$SP_T/mounts" SYS_BLOCK_DIR="$SP_T/sys" RUINYAN_INSTALL_DIR="$SP_T/root" sh -c '. "$1/tools/lib/storage-priority.sh"; sp_targets' _ "$ROOT" | cut -f1 | tr '\n' ' ')"
opkg_kinds="$(MOUNTS_FILE="$SP_T/mounts" SYS_BLOCK_DIR="$SP_T/sys" RUINYAN_INSTALL_DIR="$SP_T/root" RUINYAN_ROUTER_CONFIG="$SP_T/root/config" sh "$ROOT/tools/opkg/opkg.sh" roots | cut -f1 | tr '\n' ' ')"
extras_kinds="$(MOUNTS_FILE="$SP_T/mounts" SYS_BLOCK_DIR="$SP_T/sys" RUINYAN_INSTALL_DIR="$SP_T/root" extras_run status | grep '^target_' | cut -d'|' -f2 | tr '\n' ' ')"
[ "$sp_kinds" = "flash external-sd external-usb extra ram " ] \
  && [ "$extras_kinds" = "flash external-sd external-usb extra ram " ] \
  && [ "$opkg_kinds" = "data external-mnt external-media extra-data ram " ] \
  && grep -q 'storage-priority.sh' "$ROOT/tools/extras/extras.sh" \
  && grep -q 'storage-priority.sh' "$ROOT/tools/opkg/opkg.sh" \
  && grep -q 'storage-priority.sh' "$ROOT/tools/file-manager/file-manager.sh" \
  && grep -q '"pkgTargetSd"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"pkgTargetUsb"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q 'pkgSpaceShort' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'refreshModes' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'data-storage-target' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'storage_targets' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && ! grep -q 'data-op="set-target"' "$ROOT/tools/web-ui/www/index.html" \
  && ! grep -q 'inuse?(dict.extraInUse' "$ROOT/tools/web-ui/www/index.html" \
  && ok "全站存放优先级一致(持久化>SD>USB>其他>扩展>RAM)" || bad "全站存放优先级 sp=[$sp_kinds] extras=[$extras_kinds] opkg=[$opkg_kinds]"
rm -rf "$SP_T"

extras_run status > "$EX_T/lang.txt"
[ "$(grep -c '^lang_[a-z0-9-]*=.' "$EX_T/lang.txt")" = 38 ] \
  && grep -q '^lang_syncthing=Go$' "$EX_T/lang.txt" \
  && grep -q '^lang_filebrowser=Go$' "$EX_T/lang.txt" \
  && grep -q '^lang_minidlna=C$' "$EX_T/lang.txt" \
  && grep -q '^lang_qbittorrent-nox=C++$' "$EX_T/lang.txt" \
  && grep -q '^lang_tailscale=Go$' "$EX_T/lang.txt" \
  && grep -q '^bin_transmission=transmission-daemon$' "$EX_T/lang.txt" \
  && grep -q 'pkg-name' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'pkg-bin' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '.extras-table .act,#objects-list .act' "$ROOT/tools/web-ui/www/index.html" \
  && ok "软件包语言字段齐全（37组件+tailscale无空值）" || bad "软件包语言字段齐全"
extras_run uninstall gost --confirm >/dev/null && [ ! -d "$EX_T/extrasdir/gost" ] \
  && ok "extras 删除组件" || bad "extras 删除组件"
! grep -q '预留 10MB' "$ROOT/tools/extras/extras.sh" "$ROOT/tools/clash-card/clash-card.sh" \
  && grep -q 'flash_fits "$base" "$(asset_kb' "$ROOT/tools/extras/extras.sh" \
  && grep -q 'flash_fits_core "$dir"' "$ROOT/tools/clash-card/clash-card.sh" \
  && ok "闪存按包大小+1MB余量判断（不一刀切预留10MB）" || bad "闪存预留判断"
! grep -q 'asset="[^"]*slim-[^"]*\$ver' "$ROOT/tools/extras/extras.sh" "$ROOT/tools/clash-card/clash-card.sh" \
  && ok "Extras 资产名无版本号（版本号只在 Release Tag）" || bad "Extras 资产名带版本号"
grep -q '"tool-extras"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"tool-extras"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"tool-extras"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q '"tool-extras"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
  && grep -q 'extras:install' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q 'PKG_GROUPS' "$ROOT/tools/web-ui/www/index.html" \
  && ok "extras/clash 内核网页卡+四语+API 白名单" || bad "extras/clash 内核网页卡+四语+API 白名单"

grep -q 'TOP_PAGES=\["home","devices","network","proxy","extras","files","tools","config"\]' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'id="page-proxy"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'id="page-extras"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"navDevices"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"navProxy"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && ok "网页顶层八分类单层导航+四语" || bad "网页顶层八分类单层导航+四语"
! grep -q '"tool-web-ui"' "$ROOT/tools/web-ui/www/index.html" \
  && ! grep -q 'config:\["firmware-api","router-ssh","web-ui"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'prefillValue' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'wan_username' "$ROOT/tools/network-settings/network-settings.sh" \
  && grep -q 'groupWan' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'field-row' "$ROOT/tools/web-ui/www/index.html" \
  && ok "无网页界面重复卡+配置表单预填现有值" || bad "无网页界面重复卡+配置表单预填现有值"
grep -q '"splitmode","fieldSplitMode","select",SPLIT_MODE_DEFAULT' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'data-show-field' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'syncFieldShow' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"@act"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'data-save-form' "$ROOT/tools/web-ui/www/index.html" \
  && ! grep -q '"onoff","fieldOnOff","text"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"optExecute"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && ok "枚举下拉+字段显隐+动作下拉收敛" || bad "枚举下拉+字段显隐+动作下拉收敛"
grep -q 'pkgGroupProxy' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'data-goto-pkg' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'pkgUseCardsHtml' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'login.tailscale.com/admin' "$ROOT/tools/web-ui/www/index.html" \
  && ! grep -q '"Extras"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"navExtras": "Packages"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && ok "软件包分组+tailscale统一装卸+代理页只使用+使用入口" || bad "软件包分组+tailscale统一装卸+代理页只使用+使用入口"
printf '%s' '{"BackendState":"Running","Self":{"HostName":"r1","TailscaleIPs":["100.64.0.1"]},"Peer":{"k":{"HostName":"phone","TailscaleIPs":["100.64.0.2"],"Online":true,"ExitNodeOption":true}}}' > "$TMP/ts-usage.json"
out="$(TAILSCALE_STATUS_JSON_FILE="$TMP/ts-usage.json" sh "$ROOT/tools/tailscale-card/tailscale-card.sh" usage --json 2>/dev/null)"
case "$out" in *'"backend_state":"Running"'*'"name":"phone"'*) ok "tailscale usage 节点/登录状态" ;; *) bad "tailscale usage 节点/登录状态" ;; esac
# wos-redeem/wjdr-redeem 两卡：默认关、二进制没装明说、extras 清单、网页四语
WR_T="$TMP/wos-redeem-test"; mkdir -p "$WR_T/cfg"
out="$(RUINYAN_ROUTER_CONFIG="$WR_T/cfg" WOS_REDEEM_BIN= EXTRAS_DIR="$WR_T/none" sh "$ROOT/tools/wos-redeem/wos-redeem.sh" status)"
echo "$out" | grep -q 'enabled=0' && echo "$out" | grep -q 'bin=missing' \
  && out2="$(RUINYAN_ROUTER_CONFIG="$WR_T/cfg" sh "$ROOT/tools/wjdr-redeem/wjdr-redeem.sh" status)" \
  && echo "$out2" | grep -q 'game=wjdr' \
  && grep -q 'wos-redeem' "$ROOT/tools/extras/extras.sh" \
  && grep -q 'wos-redeem:mail-scan' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q '"tool-wos-redeem"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"tool-wjdr-redeem"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q '"mailEnable"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
  && ok "寒霜/无尽自动兑换两卡默认关+清单+网页四语" || bad "寒霜/无尽自动兑换两卡"
# mihoyo-helper 四卡：排寒霜无尽前、默认关、二进制没装明说、清单、网页四语、爱发电关于
MR_T="$TMP/mihoyo-helper-test"; mkdir -p "$MR_T/cfg"
out="$(RUINYAN_ROUTER_CONFIG="$MR_T/cfg" MIHOYO_HELPER_BIN= EXTRAS_DIR="$MR_T/none" sh "$ROOT/tools/genshin-helper/genshin-helper.sh" status)"
echo "$out" | grep -q 'enabled=0' && echo "$out" | grep -q 'bin=missing' \
  && out2="$(RUINYAN_ROUTER_CONFIG="$MR_T/cfg" sh "$ROOT/tools/bh3-helper/bh3-helper.sh" status)" \
  && echo "$out2" | grep -q 'game=bh3' \
  && grep -q 'mihoyo-helper wos-redeem' "$ROOT/tools/extras/extras.sh" \
  && grep -q 'genshin-helper:mail-scan' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q '"tool-genshin-helper"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"tool-bh3-helper"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q '"tool-zzz-helper"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
  && grep -q '"genshin-helper","starrail-helper","zzz-helper","bh3-helper","wos-redeem","wjdr-redeem"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'afdian.com/a/RuiNyan' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'github.com/KudouShinnyan/RuiNyanRouter' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'gitee.com/KudouShinnyan/RuiNyanRouter' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"aboutRepo"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q 'genshin-helper:signin' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q 'signinNow' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'signin-enable' "$ROOT/tools/mihoyo-helper/mihoyo-helper.sh" \
  && ok "米哈游助手四卡排前+默认关+签到+清单+网页四语+爱发电" || bad "米哈游助手四卡"
# subscribe-watch/stock-watch 两卡：默认关、二进制没装明说、清单、网页四语
SW_T="$TMP/subscribe-watch-test"; mkdir -p "$SW_T/cfg"
out="$(RUINYAN_ROUTER_CONFIG="$SW_T/cfg" SUBSCRIBE_WATCH_BIN= EXTRAS_DIR="$SW_T/none" sh "$ROOT/tools/subscribe-watch/subscribe-watch.sh" status)"
echo "$out" | grep -q 'enabled=0' && echo "$out" | grep -q 'bin=missing' \
  && out2="$(RUINYAN_ROUTER_CONFIG="$SW_T/cfg" STOCK_WATCH_BIN= EXTRAS_DIR="$SW_T/none" sh "$ROOT/tools/stock-watch/stock-watch.sh" status)" \
  && echo "$out2" | grep -q 'enabled=0' && echo "$out2" | grep -q 'bin=missing' \
  && grep -q 'subscribe-watch stock-watch' "$ROOT/tools/extras/extras.sh" \
  && grep -q 'stock-watch:add' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q '"tool-subscribe-watch"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"tool-stock-watch"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q '"tool-stock-watch"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
  && grep -q '"subscribe-watch","stock-watch"' "$ROOT/tools/web-ui/www/index.html" \
  && ok "订阅巡检/股票盯盘两卡默认关+清单+网页四语" || bad "订阅巡检/股票盯盘两卡"

# --- router-plus：Git同步+12点子，默认关/预览/快照/迁移不带敏感 ---
RP_TMP="$TMP/router-plus"; mkdir -p "$RP_TMP/config"
echo "enabled=1" > "$RP_TMP/config/net-monitor.conf"
echo "dummy=placeholder" > "$RP_TMP/config/notify.conf"
printf 'IP HW Flags HWaddr Mask Dev\n1.1.1.2 0x1 0x2 aa:bb:cc:dd:ee:ff * br-lan\n' > "$RP_TMP/arp"
rp() { env RUINYAN_ROUTER_CONFIG="$RP_TMP/config" RUINYAN_ROUTER_STATE="$RP_TMP/state" \
  RUINYAN_ROUTER_LOG="$RP_TMP/log" RUINYAN_BACKUP_DIR="$RP_TMP/backup" PROC_NET_ARP="$RP_TMP/arp" \
  sh "$ROOT/tools/$1/$1.sh" "$2" ${3:+"$3"}; }
for m in git-sync cloud-sync cert-manager dns-record update-sentinel notify-center \
  config-rollback service-watchdog lan-sentinel presence family-home traffic-insight migrate acme fail2ban; do
  check "router-plus $m status" rp "$m" status
  out="$(rp "$m" tick)"; case "$out" in *默认关*) ok "router-plus $m tick默认关" ;; *) bad "router-plus $m tick默认关" ;; esac
done
out="$(rp git-sync preview)"; case "$out" in *manifest.txt*敏感*) ok "git-sync 预览" ;; *) bad "git-sync 预览" ;; esac
rp family-home clip-set hello >/dev/null
out="$(rp family-home summary)"; case "$out" in *hello*) ok "family-home 剪贴板" ;; *) bad "family-home 剪贴板" ;; esac
rp presence set "people=me=aa:bb:cc:dd:ee:ff" >/dev/null 2>&1 || \
  env RUINYAN_ROUTER_CONFIG="$RP_TMP/config" sh "$ROOT/tools/presence/presence.sh" set people "me=aa:bb:cc:dd:ee:ff" >/dev/null
out="$(rp presence check)"; case "$out" in *home*) ok "presence 在家" ;; *) bad "presence 在家" ;; esac
check "config-rollback 快照" rp config-rollback snapshot
check "migrate 导出" rp migrate export
if tar -xzOf "$RP_TMP"/backup/ruinyan-migrate-*.tar.gz ./config/notify.conf >/dev/null 2>&1; then
  bad "迁移包不带敏感配置"; else ok "迁移包不带敏感配置"; fi
check "service-watchdog 可选服务保存" env RUINYAN_ROUTER_CONFIG="$RP_TMP/config" \
  sh "$ROOT/tools/service-watchdog/service-watchdog.sh" set services "web-ui dnsmasq"


# --- 只读账号/首次向导/表单校验/统一API ---
WA_TMP="$TMP/web-access"; mkdir -p "$WA_TMP/config" "$WA_TMP/state"
wa_hash() { printf '%s' "$1" | sha256sum | awk '{print $1}'; }
printf 'enabled=1\nport=18080\npassword_sha256=%s\nreadonly_password_sha256=%s\nwizard_done=0\nwizard_step=0\n' \
  "$(wa_hash adminpw)" "$(wa_hash readpw)" > "$WA_TMP/config/web-ui.conf"
wa_cgi() { printf '%s' "$4" | env RUINYAN_ROUTER_CONFIG="$WA_TMP/config" \
  RUINYAN_ROUTER_WEB_STATE="$WA_TMP/state" RUINYAN_TOOLS_DIR="$ROOT/tools" \
  REQUEST_METHOD="$1" QUERY_STRING="$2" HTTP_COOKIE="$3" CONTENT_LENGTH=${#4} \
  sh "$ROOT/tools/web-ui/www/cgi-bin/api.sh"; }
out="$(wa_cgi POST "action=api&v=1&resource=login" "" "password=adminpw")"
case "$out" in *'"role":"admin"'*) ok "统一API管理员登录" ;; *) bad "统一API管理员登录" ;; esac
wa_atok="$(printf '%s' "$out" | sed -n 's/.*ruinyan_session=\([A-Za-z0-9_-]*\).*/\1/p')"
out="$(wa_cgi POST "action=login" "" "password=readpw")"
case "$out" in *'"role":"readonly"'*) ok "只读密码登录分角色" ;; *) bad "只读密码登录分角色" ;; esac
wa_rtok="$(printf '%s' "$out" | sed -n 's/.*ruinyan_session=\([A-Za-z0-9_-]*\).*/\1/p')"
out="$(wa_cgi POST "action=api&v=1&resource=set-port" "ruinyan_session=$wa_rtok" "port=18081")"
case "$out" in *"403"*"只读账号只能看"*) ok "只读写操作服务端拦截" ;; *) bad "只读写操作服务端拦截" ;; esac
out="$(wa_cgi POST "action=tool" "ruinyan_session=$wa_rtok" "tool=firmware-plus&op=status")"
case "$out" in *'"ok":true'*) ok "只读可看工具状态" ;; *) bad "只读可看工具状态" ;; esac
out="$(wa_cgi GET "action=api&v=1&resource=validate&type=cidr&value=192.168.31.0%2F24" "ruinyan_session=$wa_atok" "")"
case "$out" in *'"valid":true'*) ok "表单校验 cidr 通过" ;; *) bad "表单校验 cidr 通过" ;; esac
out="$(wa_cgi GET "action=validate&type=web-port&value=80" "ruinyan_session=$wa_atok" "")"
case "$out" in *'"valid":false'*) ok "表单校验坏端口拦截" ;; *) bad "表单校验坏端口拦截" ;; esac
out="$(wa_cgi GET "action=wizard" "ruinyan_session=$wa_atok" "")"
case "$out" in *'"needed":true'*) ok "首次向导待完成" ;; *) bad "首次向导待完成" ;; esac
wa_cgi POST "action=wizard" "ruinyan_session=$wa_atok" "done=1&step=4" >/dev/null
out="$(wa_cgi GET "action=wizard" "ruinyan_session=$wa_atok" "")"
case "$out" in *'"needed":false'*'"done":true'*) ok "首次向导完成落盘" ;; *) bad "首次向导完成落盘" ;; esac
out="$(wa_cgi GET "action=api&v=1&resource=api-info" "ruinyan_session=$wa_atok" "")"
case "$out" in *'"api_version":1'*'"datatypes"'*) ok "统一API api-info" ;; *) bad "统一API api-info" ;; esac
grep -q 'wizard-modal' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'validateValue' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'action=api&v=1&resource=' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"readonlyTitle"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"wizardTitle"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q '"validateBad"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
  && ok "只读/向导/校验前端与四语" || bad "只读/向导/校验前端与四语"

# ssh-client 主机列表/密钥/远程路径 + 本机终端当前路径
SC_TMP="$TMP/ssh-client"; mkdir -p "$SC_TMP/config" "$SC_TMP/state" "$SC_TMP/bin" "$SC_TMP/home/sub"
printf '#!/bin/sh\nfor a in "$@"; do last="$a"; done\nHOME="%s" sh -c "$last"\n' "$SC_TMP/home" > "$SC_TMP/bin/dbclient"
chmod +x "$SC_TMP/bin/dbclient"
sc() { env RUINYAN_ROUTER_CONFIG="$SC_TMP/config" RUINYAN_ROUTER_STATE="$SC_TMP/state" DBCLIENT_BIN="$SC_TMP/bin/dbclient" sh "$ROOT/tools/ssh-client/ssh-client.sh" "$@"; }
out="$(sc run nas pwd 2>&1)"; case "$out" in *默认关*) ok "ssh-client 默认关拦连接" ;; *) bad "ssh-client 默认关拦连接" ;; esac
sc enable >/dev/null; sc add nas 192.168.31.10 22 root >/dev/null; sc keygen nas >/dev/null
out="$(sc run nas 'cd sub && pwd')"; case "$out" in *"$SC_TMP/home/sub"*"路径=$SC_TMP/home/sub"*) ok "ssh-client 远程 cd 记路径" ;; *) bad "ssh-client 远程 cd 记路径" ;; esac
out="$(sc run nas pwd)"; case "$out" in *"$SC_TMP/home/sub"*) ok "ssh-client 下一条还在原路径" ;; *) bad "ssh-client 下一条还在原路径" ;; esac
# 密码登录：假 dbclient 验 DROPBEAR_PASSWORD 喂入且不回显密码
sc add nas2 192.168.31.11 22 root >/dev/null; sc password-set nas2 's3cret-test' >/dev/null
printf '#!/bin/sh\n[ "$DROPBEAR_PASSWORD" = "s3cret-test" ] || exit 9\nfor a in "$@"; do last="$a"; done\nHOME="%s" sh -c "$last"\n' "$SC_TMP/home" > "$SC_TMP/bin/dbclient"; chmod +x "$SC_TMP/bin/dbclient"
out="$(sc connect nas2)"; case "$out" in *"root@192.168.31.11"*已连接*) ok "ssh-client 密码登录连接" ;; *) bad "ssh-client 密码登录连接" ;; esac
case "$out" in *s3cret-test*) bad "ssh-client 密码不回显" ;; *) ok "ssh-client 密码不回显" ;; esac
out="$(sc history nas2)"; case "$out" in *whoami*) ok "ssh-client 命令历史" ;; *) bad "ssh-client 命令历史" ;; esac
out="$(sc list)"; case "$out" in *nas2*密码*) ok "ssh-client 列表标密码登录" ;; *) bad "ssh-client 列表标密码登录" ;; esac
grep -q 'ssh-client:password-set' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" && grep -q 'fieldSshPass' "$ROOT/tools/web-ui/www/index.html" \
  && ok "ssh-client 密码卡片接线" || bad "ssh-client 密码卡片接线"
grep -q 'ssh-client:run' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" && grep -q '"ssh-client"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'termCwd' "$ROOT/tools/web-ui/www/index.html" && grep -q '__RR_PWD__' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && ok "ssh-client 卡片与终端路径接线" || bad "ssh-client 卡片与终端路径接线"

# acme/fail2ban shell 复现：JWS 原语离线验 + fail2ban 假日志计数/私网不封
AF_T="$TMP/acme-fail2ban"; mkdir -p "$AF_T/cfg" "$AF_T/state"
af() { env RUINYAN_ROUTER_CONFIG="$AF_T/cfg" RUINYAN_ROUTER_STATE="$AF_T/state" \
  RUINYAN_ROUTER_LOG="$AF_T/log" FAIL2BAN_NO_IPTABLES=1 FAIL2BAN_LOG_FILE="$AF_T/auth.log" \
  sh "$ROOT/tools/$1/$1.sh" "$2" ${3:+"$3"} ${4:+"$4"}; }
af acme add example.com >/dev/null
out="$(af acme list)"; case "$out" in *example.com*) ok "acme 域名列表" ;; *) bad "acme 域名列表" ;; esac
if command -v openssl >/dev/null 2>&1; then
  # der2raw 长度与 JWK 形状（不联网）
  out="$(env RUINYAN_ROUTER_CONFIG="$AF_T/cfg" sh -c '
    sed -n "/^# ---------- acme/,/^# ---------- fail2ban/p" "$1" > "$2/funcs.sh"
    cfg_get(){ echo "$2"; }; cfg_set(){ :; }; state_set(){ :; }; now_str(){ date; }
    is_enabled(){ return 1; }; notify(){ :; }; log_msg(){ :; }; tick_gate(){ return 0; }
    b64(){ base64 | tr -d "\n"; }
    json_str(){ sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" | head -n 1; }
    curl_auth(){ shift; curl "$@"; }
    . "$2/funcs.sh"
    acme_jwk | grep -q "\"crv\":\"P-256\"" || exit 1
    printf hello | openssl dgst -sha256 -sign "$(acme_account_key)" | acme_der2raw | wc -c
  ' _ "$ROOT/tools/router-plus/router-plus.sh" "$AF_T")"
  [ "$(printf '%s' "$out" | tr -d ' ')" = "64" ] && ok "acme JWK+DER转raw 64字节" || bad "acme JWK+DER转raw ($out)"
fi
python3 -c "
lines=['dropbear Bad password attempt from 203.0.113.9:22']*6
lines+=['dropbear Bad password attempt from 192.168.31.50:22']*6
lines+=['sshd Failed password for root from 198.51.100.7 port 22']*3
open('$AF_T/auth.log','w').write(chr(10).join(lines)+chr(10))"
out="$(af fail2ban scan)"
case "$out" in *"203.0.113.9"*"私网"*) ok "fail2ban 计数封公网不封私网" ;; *) bad "fail2ban 计数 ($out)" ;; esac
out="$(af fail2ban scan)"; case "$out" in *不重复封*) ok "fail2ban 不重复封" ;; *) bad "fail2ban 不重复封" ;; esac
af fail2ban unban 203.0.113.9 >/dev/null
out="$(af fail2ban list)"; case "$out" in *没封禁*) ok "fail2ban 解封" ;; *) bad "fail2ban 解封" ;; esac
grep -q '"tool-acme"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"tool-fail2ban"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q '"tool-acme"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
  && grep -q 'acme:issue' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q 'fail2ban:scan' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q '"acme","fail2ban"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"cert-manager"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"ddns","dns-record"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'smartmontools hdparm' "$ROOT/tools/extras/extras.sh" \
  && grep -q '"smartmontools","hdparm"' "$ROOT/tools/web-ui/www/index.html" \
  && ok "acme/fail2ban 卡片四语+smart/hdparm 软件包清单" || bad "acme/fail2ban 接线"
grep -q 'data-mail-template' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'mailto:' "$ROOT/tools/web-ui/www/index.html" \
  && [ "$(grep -o '@mailset' "$ROOT/tools/web-ui/www/index.html" | wc -l)" -ge 6 ] \
  && grep -q 'id="mail-template"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'id="mail-copy"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '邮件登记模板' "$ROOT/tools/wos-redeem/README.md" \
  && grep -q '邮件登记模板' "$ROOT/tools/mihoyo-helper/README.md" \
  && ok "邮件登记一键 mailto 模板+复制模板" || bad "邮件登记模板接线"

# opkg 卡：默认关、二进制没装明说、清单/网页登记
OPKG_T="$(mktemp -d)"; mkdir -p "$OPKG_T/cfg"
out="$(RUINYAN_ROUTER_CONFIG="$OPKG_T/cfg" OPKG_BIN= EXTRAS_DIR="$OPKG_T/none" sh "$ROOT/tools/opkg/opkg.sh" status)"
printf '%s' "$out" | grep -q 'enabled=0' && printf '%s' "$out" | grep -q 'bin=missing' \
  && grep -q 'hdparm opkg' "$ROOT/tools/extras/extras.sh" \
  && grep -q '"tool-opkg"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"tool-opkg"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && ok "opkg 卡默认关/没装明说/登记" || bad "opkg 卡"
rm -rf "$OPKG_T"
# 扩展空间：假 mtd 探测（系统分区/tmpfs 排除、overlay 有 UBI 数据、data 空）、
# 有数据不确认不挂、opkg 撞自带拦下、软件包三档接线
ES_T="$(mktemp -d)"; mkdir -p "$ES_T/dev" "$ES_T/root/config"
cat > "$ES_T/mtd" <<'EOF'
dev:    size   erasesize  name
mtd0: 08000000 00020000 "spi0.0"
mtd1: 00100000 00020000 "BL2"
mtd8: 02200000 00020000 "ubi"
mtd9: 02200000 00020000 "ubi1"
mtd10: 02000000 00020000 "overlay"
mtd11: 00c00000 00020000 "data"
mtd12: 00040000 00020000 "KF"
EOF
printf 'ubi1:cfg /data ubifs rw 0 0\ntmpfs /tmp tmpfs rw 0 0\nnone /etc ramfs rw 0 0\n' > "$ES_T/mounts"
printf 'UBI#junk' > "$ES_T/dev/mtdblock10"
python3 -c "import sys; open(sys.argv[1],'wb').write(b'\\xff'*131072)" "$ES_T/dev/mtdblock11"
mkdir -p "$ES_T/ubi/ubi1" "$ES_T/ubi/ubi1_1"; printf '10\n' > "$ES_T/ubi/ubi1/mtd_num"; printf 'cfg\n' > "$ES_T/ubi/ubi1_1/name"
es_run(){ MTD_FILE="$ES_T/mtd" MOUNTS_FILE="$ES_T/mounts" EXTRA_STORAGE_DEV_DIR="$ES_T/dev" UBI_SYS_DIR="$ES_T/ubi" RUINYAN_INSTALL_DIR="$ES_T/root" sh "$ROOT/tools/extra-storage/extra-storage.sh" "$@"; }
out="$(es_run probe)"
printf '%s' "$out" | grep -qP '^overlay\tmtd10\t32768\tinuse\t/data\tubi' \
  && printf '%s' "$out" | grep -qP '^data\tmtd11\t12288\tcandidate\t\tempty' \
  && printf '%s' "$out" | grep -qP '^ubi1\t.*\tsystem' \
  && ! es_run mount overlay --confirm --confirm-format >/dev/null 2>&1 \
  && grep -q 'data-fm-path' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'external_storage' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && ! es_run mount data --confirm >/dev/null 2>&1 \
  && grep -q 'extra-storage:mount' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q 'flashCard' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"extraSpace"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"extraSpace"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q '"extraSpace"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
  && grep -q 'data-pkg-version' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'pkgTargetExtra' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'bindToolOps(document.getElementById("status-cards"))' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'extraMountFormatConfirm' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'extraUsageUnknown' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q 'total_kb' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q 'extra|extra:\*)' "$ROOT/tools/extras/extras.sh" \
  && ok "扩展空间探测/确认门卫/三档接线" || bad "扩展空间"
# 开机自动挂：UCI include path 必须是 wrapper 脚本文件、不能带 boot 参数
# （带参数防火墙当文件名找不到就不执行，真机实锤）；boot 有限重试+持久日志。
grep -q 'boot-extra-storage.sh' "$ROOT/tools/extra-storage/extra-storage.sh" \
  && ! grep -q 'ruinyan_extra_storage.path="\$SELF_DIR/extra-storage.sh boot"' "$ROOT/tools/extra-storage/extra-storage.sh" \
  && grep -q 'extra-storage-boot.log' "$ROOT/tools/extra-storage/extra-storage.sh" \
  && grep -q 'EXTRA_BOOT_TRIES' "$ROOT/tools/extra-storage/extra-storage.sh" \
  && ok "扩展空间开机自动挂 wrapper登记/boot重试日志" || bad "扩展空间开机自动挂"
rm -rf "$ES_T"
# opkg libc 预置种子不进已装列表
grep -q 'libc 预置种子（空 list' "$ROOT/tools/opkg/opkg.sh" \
  && ! grep -q 'Version: 1.2.5-r4' "$ROOT/tools/opkg/opkg.sh" \
  && ok "opkg libc种子不显示/不写死假版本" || bad "opkg libc种子"
# opkg 撞自带：不无脑拦，返回需确认状态（变量文案），确认带 --force-builtin 放行
BC_T="$(mktemp -d)"; mkdir -p "$BC_T/sysbin" "$BC_T/cfg"
printf '#!/bin/sh\n' > "$BC_T/sysbin/mosquitto"; chmod +x "$BC_T/sysbin/mosquitto"
printf 'Package: mosquitto\nVersion: 2.0.13-1\n\n' > "$BC_T/status"
bc_env() { env SYS_BIN_DIRS="$BC_T/sysbin" SYS_OPKG_STATUS="$BC_T/status" RUINYAN_ROUTER_CONFIG="$BC_T/cfg" OPKG_BIN= EXTRAS_DIR="$BC_T/none" sh "$ROOT/tools/opkg/opkg.sh" "$@"; }
out="$(bc_env builtin-check mosquitto-nossl)"
printf '%s' "$out" | grep -q "builtin=$BC_T/sysbin/mosquitto" && printf '%s' "$out" | grep -q '2.0.13-1' \
  && ok "opkg builtin-check 变量路径版本" || bad "opkg builtin-check [$out]"
out="$(bc_env builtin-check no-such-pkg-xyz)"
[ "$out" = "builtin=none" ] && ok "opkg builtin-check 无自带" || bad "opkg builtin-check none [$out]"
bc_env enable >/dev/null 2>&1
out="$(bc_env install mosquitto-nossl data 2>&1)"; rc=$?
[ "$rc" = 4 ] && printf '%s' "$out" | grep -q 'need-confirm=builtin' \
  && printf '%s' "$out" | grep -q '系统里已有 mosquitto-nossl（2.0.13-1，' \
  && printf '%s' "$out" | grep -q '会和系统版并存，确定装吗' \
  && ! printf '%s' "$out" | grep -q '固件改版不能通用' \
  && ok "opkg 撞自带需确认状态+中性变量文案" || bad "opkg 撞自带需确认 rc=$rc [$out]"
out="$(bc_env install mosquitto-nossl data --force-builtin 2>&1)"
printf '%s' "$out" | grep -q 'need-confirm=builtin' && bad "opkg force-builtin 放行" || ok "opkg force-builtin 放行(不再需确认)"
grep -q 'opkgBuiltinConfirm' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"opkgBuiltinConfirm"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"opkgBuiltinConfirm"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q '"opkgBuiltinConfirm"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
  && grep -q 'opkg:builtin-check' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && ok "opkg 自带确认弹窗四语接线" || bad "opkg 自带确认弹窗接线"
rm -rf "$BC_T"
grep -q 'orphans-clean' "$ROOT/tools/opkg/opkg.sh" \
  && grep -q 'orphans-detail' "$ROOT/tools/opkg/opkg.sh" \
  && ! grep -q 'opkgOrphansClean' "$ROOT/tools/web-ui/www/index.html" \
  && ok "opkg 孤儿依赖弹窗入口(无外部清理按钮)" || bad "opkg 孤儿依赖"
python3 - "$ROOT/tools/web-ui/www/index.html" <<'PYEOF' && ok "提醒默认折叠/关于到底/各页重排" || bad "折叠排序"
import sys
s=open(sys.argv[1]).read()
assert '<details class="notify-group card" id="notify-details"><summary>' in s
assert 'notifyExpand' in s and 'notify-enabled-count' in s
assert s.index('id="cards-config"') < s.index('id="notify-details"') < s.index('id="rr-uninstall"') < s.index('data-i18n="aboutTitle"')
assert s.index('id="tg-enabled"') < s.index('id="em-enabled"') < s.index('id="wc-enabled"') < s.index('id="wh-enabled"')
assert 'tools:["genshin-helper"' in s and 'devices:["topology","parental-control","presence","mac-filter","lan-sentinel"]' in s
assert '"qbittorrent-nox":"files"' in s and 'PKG_DEDICATED' in s and 'PKG_ONESHOT' in s and 'use-run' in s
assert '["pkgGroupTools",["opkg","mihoyo-helper"' in s
PYEOF
# 排序审计同步（2027-01-01）：前端 PAGE_TOOLS 与 api page_tool_ids/TOOL_IDS
# 两边顺序锁死——api 每页=extras(数据)+前端顺序，合并隐藏项紧跟主卡/工具栏；
# opkg 须在 TOOL_IDS（否则操作判未知工具）、fail2ban 须在 tools 页（否则不露卡）。
python3 - "$ROOT/tools/web-ui/www/index.html" "$ROOT/tools/web-ui/www/cgi-bin/api.sh" <<'PYEOF' && ok "各页排序审计 前端/api顺序同步+opkg/fail2ban补登记" || bad "排序同步"
import re,sys
html,api=open(sys.argv[1]).read(),open(sys.argv[2]).read()
m=re.search(r'const PAGE_TOOLS=\{(.*?)\};',html,re.S)
pages={pm.group(1):re.findall(r'"([\w-]+)"',pm.group(2)) for pm in re.finditer(r'(\w+):\[([^\]]*)\]',m.group(1))}
expected={
 "devices":["topology","parental-control","presence","mac-filter","lan-sentinel"],
 "network":["wifi-qr","connections","traffic-stats","net-monitor","net-diag","channel-scan","ddns","dns-record","port-forward","guest-ssid","wifi-schedule","dns-filter","boost","qos","store-accel","udp-relay","exposure-audit","vpn-client","guest-portal","wan-import"],
 "proxy":["clash-card","single-proxy"],
 "extras":["extras","opkg"],
 "files":["file-manager","file-share","backup-manager","storage-clean","usb-share","git-sync","cloud-sync","config-rollback","migrate","pxe"],
 "tools":["genshin-helper","starrail-helper","zzz-helper","bh3-helper","wos-redeem","wjdr-redeem","subscribe-watch","stock-watch","log-viewer","task-manager","speedtest","cron-manager","autostart","ssh-client","shell-shortcuts","family-home","service-watchdog","temp-alert","power-notify","scheduled-reboot","led-control","custom-scripts","acme","fail2ban","firmware-plus","mqtt"],
 "config":["firmware-api","router-ssh","firmware-update","firmware-ssh-check"]}
assert pages==expected, pages
hidden={"device-watch","device-control","wol","log-center","cert-manager",
 "traffic-insight","update-sentinel","notify-center","config-backup",
 "extra-storage"}  # 扩展空间在首页闪存区，不单独出卡
fn=re.search(r'page_tool_ids\(\) \{.*?^\}',api,re.S|re.M).group(0)
api_pages={pm.group(1):pm.group(2).split() for pm in re.finditer(r'(\w+)\) echo "([^"]*)"',fn)}
for page,ids in expected.items():
    a=api_pages[page]
    assert a[0]=="extras", (page,a)
    assert [i for i in a if i not in hidden and i!="extras"]==[i for i in ids if i!="extras"], (page,a)
# 合并隐藏项在对应页、且紧跟主卡（设备三件套在工具栏区、notify 在提醒通道区垫后）
assert api_pages["devices"][1:4]==["device-watch","device-control","wol"]
for main,sub,page in [("traffic-stats","traffic-insight","network"),
 ("backup-manager","config-backup","files"),("log-viewer","log-center","tools"),
 ("acme","cert-manager","tools"),("firmware-update","update-sentinel","config")]:
    a=api_pages[page]; assert a[a.index(main)+1]==sub,(page,main,sub)
assert api_pages["config"][-1]=="notify-center"
tool_ids=re.search(r'TOOL_IDS="([^"]*)"',api).group(1).split()
assert len(tool_ids)==len(set(tool_ids))
assert set(tool_ids)==set(sum(expected.values(),[]))|hidden
assert "opkg" in tool_ids and "fail2ban" in api_pages["tools"]
# 已启用靠前机制不动：on/off 分组+未启用折叠仍在
assert 'const on=shown.filter(it=>it.enabled||it.kind==="manual"||it.kind==="hybrid"' in html
assert 'data-lazy-fold' in html
PYEOF
# opkg 服务 + 统一自启 + 任务管理器
SVC_T="$(mktemp -d)"; mkdir -p "$SVC_T/cfg/extras/opkg/root/etc/init.d" "$SVC_T/cfg/extras/opkg/root/etc/config" "$SVC_T/cfg/extras/opkg/root/usr/bin"
printf '#!/bin/sh\necho "faked $1" >> "%s/log"\nwhile true; do sleep 5; done\n' "$SVC_T" > "$SVC_T/cfg/extras/opkg/root/usr/bin/faked"; chmod +x "$SVC_T/cfg/extras/opkg/root/usr/bin/faked"
printf "config faked 'main'\n\toption port '1234'\n" > "$SVC_T/cfg/extras/opkg/root/etc/config/faked"
printf '#!/bin/sh /etc/rc.common\nSTART=50\nUSE_PROCD=1\nstart_service(){ config_load faked; config_get port main port 80; procd_open_instance; procd_set_param command /usr/bin/faked "$port"; procd_close_instance; }\n' > "$SVC_T/cfg/extras/opkg/root/etc/init.d/faked"
printf '#!/bin/sh /etc/rc.common\nSTART=60\nstart_service(){ ubus call x y; }\n' > "$SVC_T/cfg/extras/opkg/root/etc/init.d/badsvc"
export RUINYAN_ROUTER_CONFIG="$SVC_T/cfg" UCI_BIN=/bin/false
sh "$ROOT/tools/opkg/opkg.sh" enable >/dev/null
out="$(sh "$ROOT/tools/opkg/opkg.sh" service enable faked 2>/dev/null)"; sleep 1
out2="$(sh "$ROOT/tools/opkg/opkg.sh" service list)"
sh "$ROOT/tools/opkg/opkg.sh" service enable badsvc >/dev/null 2>&1; bad_rc=$?
printf '%s' "$out2" | grep -q 'faked .*boot=on state=running' && grep -q 'faked 1234' "$SVC_T/log" && [ "$bad_rc" != "0" ] \
  && ok "opkg服务 procd/uci垫片+登记+兼容不了明说" || bad "opkg服务"
sh "$ROOT/tools/opkg/opkg.sh" service disable faked >/dev/null
out="$(RUINYAN_INSTALL_DIR="$ROOT" sh "$ROOT/tools/autostart/autostart.sh" list)"
printf '%s' "$out" | grep -q 'special:tailscale' && printf '%s' "$out" | grep -q 'opkg:faked' \
  && grep -q '"tool-autostart"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && ok "统一自启 特殊只看+opkg项+四语" || bad "统一自启"
RUINYAN_INSTALL_DIR="$ROOT" sh "$ROOT/tools/autostart/autostart.sh" item-disable special:tailscale --confirm >/dev/null 2>&1; [ "$?" != "0" ] \
  && ok "统一自启 特殊项拒绝停用" || bad "统一自启特殊项"
sh "$ROOT/tools/task-manager/task-manager.sh" enable >/dev/null
out="$(sh "$ROOT/tools/task-manager/task-manager.sh" list sh cpu)"
sh "$ROOT/tools/task-manager/task-manager.sh" kill 1 --confirm >/dev/null 2>&1; kill_rc=$?
printf '%s' "$out" | grep -q 'PID' && [ "$kill_rc" != "0" ] \
  && grep -q '"tool-task-manager"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && ok "任务管理器 列表+关键进程拦下+四语" || bad "任务管理器"
unset RUINYAN_ROUTER_CONFIG UCI_BIN; rm -rf "$SVC_T"

# 五件：文件/日志/连接/定时/存储
FIVE_T="$(mktemp -d)"; mkdir -p "$FIVE_T/cfg" "$FIVE_T/data" "$FIVE_T/logs" "$FIVE_T/rr/backup-pre-a" "$FIVE_T/rr/backup-pre-b"
echo hi > "$FIVE_T/data/a.txt"; echo 'password=x error' > "$FIVE_T/logs/x.log"
printf '* * * * * echo t # ruinyan-router:net-monitor\n0 3 * * * echo u\n' > "$FIVE_T/cron"
export RUINYAN_ROUTER_CONFIG="$FIVE_T/cfg" FILE_MANAGER_ROOTS="$FIVE_T/data" LOG_CENTER_DIRS="$FIVE_T/logs" RUINYAN_CRONTAB_FILE="$FIVE_T/cron" STORAGE_DATA_ROOT="$FIVE_T/rr"
for _t in file-manager log-center connections cron-manager storage-clean; do sh "$ROOT/tools/$_t/$_t.sh" enable >/dev/null; done
out="$(sh "$ROOT/tools/file-manager/file-manager.sh" download "$FIVE_T/data/a.txt")"
out2="$(sh "$ROOT/tools/log-center/log-center.sh" show error)"
out3="$(sh "$ROOT/tools/cron-manager/cron-manager.sh" list)"
sh "$ROOT/tools/cron-manager/cron-manager.sh" remove 1 --confirm >/dev/null 2>&1; cron_rc=$?
sh "$ROOT/tools/file-manager/file-manager.sh" delete "$FIVE_T/data/a.txt" >/dev/null 2>&1; del_rc=$?
printf '%s' "$out" | grep -q 'aGkK' && printf '%s' "$out2" | grep -q 'password=\*\*\*' \
  && printf '%s' "$out3" | grep -q '工具' && [ "$cron_rc" != "0" ] && [ "$del_rc" != "0" ] \
  && sh "$ROOT/tools/connections/connections.sh" summary >/dev/null \
  && sh "$ROOT/tools/storage-clean/storage-clean.sh" list >/dev/null \
  && grep -q '"tool-file-manager"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"tool-storage-clean"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q 'files:\["file-manager"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"wifi-qr","connections","traffic-stats"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'TOOL_GROUPS' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'mihoyo-helper-group' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q 'wos-redeem-group' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && ok "五件 文件/日志/连接/定时/存储+排序归位+合并卡+四语" || bad "五件"
unset RUINYAN_ROUTER_CONFIG FILE_MANAGER_ROOTS LOG_CENTER_DIRS RUINYAN_CRONTAB_FILE STORAGE_DATA_ROOT; rm -rf "$FIVE_T"

# 文件管理全能版：扩展分区只读/解锁、符号链接逃逸、流式接口登记、四语
FM_T="$(mktemp -d)"; mkdir -p "$FM_T/data" "$FM_T/extra/overlay/ruinyan-router" "$FM_T/extra/overlay/old" "$FM_T/cfg" "$FM_T/unlock"
echo hi > "$FM_T/data/a.txt"; echo old > "$FM_T/extra/overlay/old/x.txt"; ln -s /etc "$FM_T/data/esc"
export RUINYAN_ROUTER_CONFIG="$FM_T/cfg" FILE_MANAGER_DATA_ROOT="$FM_T/data" FILE_MANAGER_EXTRA_BASE="$FM_T/extra" FILE_MANAGER_UNLOCK_DIR="$FM_T/unlock" FILE_MANAGER_EXTRA_ANY=1
sh "$ROOT/tools/file-manager/file-manager.sh" delete "$FM_T/extra/overlay/old/x.txt" --confirm >/dev/null 2>&1; fm_rc1=$?
sh "$ROOT/tools/file-manager/file-manager.sh" create "$FM_T/extra/overlay/ruinyan-router/new.txt" >/dev/null 2>&1; fm_rc2=$?
sh "$ROOT/tools/file-manager/file-manager.sh" list "$FM_T/data/esc" >/dev/null 2>&1; fm_rc3=$?
sh "$ROOT/tools/file-manager/file-manager.sh" unlock overlay --confirm >/dev/null 2>&1
sh "$ROOT/tools/file-manager/file-manager.sh" delete "$FM_T/extra/overlay/old/x.txt" --confirm >/dev/null 2>&1; fm_rc4=$?
sh "$ROOT/tools/file-manager/file-manager.sh" lock overlay >/dev/null 2>&1
printf 'raw' | sh "$ROOT/tools/file-manager/file-manager.sh" upload-raw "$FM_T/data/up.bin" --confirm >/dev/null 2>&1; fm_rc5=$?
[ "$fm_rc1" != "0" ] && [ "$fm_rc2" = "0" ] && [ "$fm_rc3" != "0" ] && [ "$fm_rc4" = "0" ] && [ "$fm_rc5" = "0" ] \
  && grep -q 'file-get' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q 'file-upload' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q 'fmUnlockConfirm' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q 'fmUnlockConfirm' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q 'fmUnlockConfirm' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
  && grep -q 'fm-modal' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'overscroll-behavior:contain' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'body:has(.modal:not(\[hidden\]))' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'data-fm-open="${i}" style=' "$ROOT/tools/web-ui/www/index.html" \
  && ! grep -q '下载(base64)\|改名确认\|删除确认\|上传确认' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'data-fm-cut' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'data-fm-copy' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'id="fm-paste"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'label.act{display:inline-block' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'fm-compact .act' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'sortedParts' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'bar=inuse?"":' "$ROOT/tools/web-ui/www/index.html" \
  && ! grep -q '30分钟\|30 分钟' "$ROOT/tools/file-manager/file-manager.sh" \
  && grep -q '"fmCut"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"fmPaste"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q '"fmCopy"' "$ROOT/tools/web-ui/www/lang/zh-TW.json" \
  && ok "文件管理全能 扩展只读解锁+逃逸拦+流式接口+四语+弹窗滚动锁+文件夹可点+剪切复制粘贴+紧凑按钮+overlay隐藏用量靠后+解锁切目录重置" || bad "文件管理全能"
unset RUINYAN_ROUTER_CONFIG FILE_MANAGER_DATA_ROOT FILE_MANAGER_EXTRA_BASE FILE_MANAGER_UNLOCK_DIR FILE_MANAGER_EXTRA_ANY; rm -rf "$FM_T"

# 极路由三件：boost/wan-import/store-accel + 整体重排
HI_T="$(mktemp -d)"; mkdir -p "$HI_T/cfg" "$HI_T/state"
export RUINYAN_ROUTER_CONFIG="$HI_T/cfg" RUINYAN_ROUTER_STATE="$HI_T/state" TC_BIN=/bin/true
sh "$ROOT/tools/boost/boost.sh" enable >/dev/null
sh "$ROOT/tools/boost/boost.sh" start 192.168.31.50 60 --dry-run | grep -q 'match ip dst 192.168.31.50' && b1=1 || b1=0
sh "$ROOT/tools/boost/boost.sh" start 192.168.31.50 60 >/dev/null 2>&1; b2=$?
sh "$ROOT/tools/wan-import/wan-import.sh" enable >/dev/null
sh "$ROOT/tools/wan-import/wan-import.sh" set username testuser >/dev/null
sh "$ROOT/tools/wan-import/wan-import.sh" set password testpass >/dev/null
out="$(sh "$ROOT/tools/wan-import/wan-import.sh" status)"
sh "$ROOT/tools/wan-import/wan-import.sh" apply --dry-run | grep -q 'password=\*\*\*' && b3=1 || b3=0
sh "$ROOT/tools/store-accel/store-accel.sh" status | grep -q 'apps.apple.com' && b4=1 || b4=0
[ "$b1" = 1 ] && [ "$b2" != 0 ] && [ "$b3" = 1 ] && [ "$b4" = 1 ] \
  && printf '%s' "$out" | grep -q 'password=testpass' \
  && grep -q '"boost","qos","store-accel"' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q '"tool-boost"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q '"tool-wan-import"' "$ROOT/tools/web-ui/www/lang/ja.json" \
  && grep -q 'boost:enable' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && ok "极路由三件 一键加速/旧路由迁移/商店加速+重排+四语" || bad "极路由三件"
unset RUINYAN_ROUTER_CONFIG RUINYAN_ROUTER_STATE TC_BIN; rm -rf "$HI_T"

# 首屏/分标签加速：语言包懒加载、按页拉 tools、折叠卡懒渲染、
# 状态缓存先渲染后刷新、hosts/notify 并行、卡片/详情/home 缓存
! grep -q 'const LANGS=' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'lang/"+code+".json' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'fetchTools(currentPage,force)' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'data-lazy-fold' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'groupedToolsHtml(t.items||\[\],html,page)' "$ROOT/tools/web-ui/www/index.html" \
  && grep -q 'page_tool_ids' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q 'tools-items-$_page' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q 'home_host_json_cached' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q 'card_status_json' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q 'tool_detail_cached' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && ok "分标签加速 按页拉取+懒渲染+缓存先渲染" || bad "分标签加速"

# 备份管理：手动命名备份+逐份列表/恢复/删除+保留N份
BM_T="$(mktemp -d)"; mkdir -p "$BM_T/cfg" "$BM_T/rr/backup-pre-a/tools/web-ui" "$BM_T/rr/tools/web-ui" "$BM_T/src"
echo old > "$BM_T/rr/backup-pre-a/tools/web-ui/index.html"; echo cur > "$BM_T/rr/tools/web-ui/index.html"; echo cfg > "$BM_T/src/x.conf"
export RUINYAN_ROUTER_CONFIG="$BM_T/cfg" BACKUP_MANAGER_DATA_ROOT="$BM_T/rr" RUINYAN_INSTALL_DIR="$BM_T/rr" RUINYAN_BACKUP_SOURCES="$BM_T/src"
sh "$ROOT/tools/backup-manager/backup-manager.sh" enable >/dev/null
sh "$ROOT/tools/backup-manager/backup-manager.sh" create myname >/dev/null
out="$(sh "$ROOT/tools/backup-manager/backup-manager.sh" list)"
sh "$ROOT/tools/backup-manager/backup-manager.sh" restore backup-pre-a --confirm >/dev/null
sh "$ROOT/tools/backup-manager/backup-manager.sh" delete backup-pre-a >/dev/null 2>&1; bm_del=$?
printf '%s' "$out" | grep -q 'ruinyan-backup-myname-' && printf '%s' "$out" | grep -q 'backup-pre-a' \
  && [ "$(cat "$BM_T/rr/tools/web-ui/index.html")" = old ] && [ "$bm_del" != 0 ] \
  && ls -d "$BM_T"/rr/backup-pre-restore-* >/dev/null 2>&1 \
  && grep -q '"tool-backup-manager"' "$ROOT/tools/web-ui/www/lang/en.json" \
  && grep -q 'backup-manager:create' "$ROOT/tools/web-ui/www/cgi-bin/api.sh" \
  && grep -q '"file-share","backup-manager"' "$ROOT/tools/web-ui/www/index.html" \
  && ok "备份管理 手动命名+列表+恢复快照+删除确认+四语" || bad "备份管理"
unset RUINYAN_ROUTER_CONFIG BACKUP_MANAGER_DATA_ROOT RUINYAN_INSTALL_DIR RUINYAN_BACKUP_SOURCES; rm -rf "$BM_T"

# 会话失效不卡死: fetch超时/401跳登录/退出清cookie/会话存/data持久
grep -q "AbortController" tools/web-ui/www/index.html && grep -q "15000" tools/web-ui/www/index.html && grep -q "showLogin" tools/web-ui/www/index.html && grep -q "SESSION_STATE_DIR" tools/web-ui/www/cgi-bin/api.sh && grep -q "/data/ruinyan-router/state" tools/web-ui/www/cgi-bin/api.sh && ok "会话超时/401跳登录/持久会话" || bad "会话超时/401跳登录/持久会话"
# 止血: tick降频+持久日志+负载轻原则
grep -q "net-monitor|file-share|custom-scripts|led-control|log-center" tools/web-ui/www/cgi-bin/api.sh && grep -q "persist.log" tools/log-center/log-center.sh && grep -q "默认负载轻" README.md && ok "止血 tick降频/持久日志/负载轻" || bad "止血 tick降频/持久日志/负载轻"
# 标签不串页: 未分配按全部PAGE_TOOLS判,网络二维码不串工具页
grep -q "Object.values(PAGE_TOOLS).flat()" tools/web-ui/www/index.html && grep -q "!assigned.has(it.id)" tools/web-ui/www/index.html && ok "标签不串页/page过滤" || bad "标签不串页/page过滤"
# 卡片标题可见: 不用content-visibility(X浏览器滚回不补画标题/内容只剩按钮)
! grep -q "content-visibility:auto" tools/web-ui/www/index.html && grep -q ".card h3{margin:0 0 8px}" tools/web-ui/www/index.html && grep -q 'data-lazy-fold' tools/web-ui/www/index.html && ok "卡片标题可见/无content-visibility" || bad "卡片标题可见/无content-visibility"
grep -q "clashNoCore" tools/web-ui/www/index.html && ! grep -q "coreRow" tools/web-ui/www/index.html && grep -q 'autocomplete="off" autocapitalize' tools/web-ui/www/index.html && grep -q '"subscription","fieldSubscription","text"' tools/web-ui/www/index.html && grep -q "manual_nodes=" tools/clash-card/clash-card.sh && grep -q "sub_nodes=" tools/clash-card/clash-card.sh && ok "代理页去冗余/节点列表/密码框关填充" || bad "代理页去冗余/节点列表/密码框关填充"
# 滚动保持+密码显示切换: 锚定卡片恢复/内容没变不重建/真凭证掩码可显示
grep -q "_renderedPage" tools/web-ui/www/index.html && grep -q "enhancePasswordFields" tools/web-ui/www/index.html && grep -q "setHtml(el,pageHtml" tools/web-ui/www/index.html && grep -q '"showPw"' tools/web-ui/www/lang/en.json && grep -q '"showPw"' tools/web-ui/www/lang/ja.json && grep -q '"showPw"' tools/web-ui/www/lang/zh-TW.json && ok "滚动保持/密码显示切换" || bad "滚动保持/密码显示切换"
# 止血1+2+3: 关预取只拉当前页/全局单飞锁/并行降3路/TTL拉长先回旧值
! grep -q "prefetchPages" tools/web-ui/www/index.html && grep -q "DATA_TTL={status:30000,config:120000,hosts:300000,notify:300000}" tools/web-ui/www/index.html && grep -q "toolsAt\[page\]<120000" tools/web-ui/www/index.html && grep -q "bg_refresh_acquire" tools/web-ui/www/cgi-bin/api.sh && grep -q "BG_REFRESH_HELD" tools/web-ui/www/cgi-bin/api.sh && grep -q '_n % 3' tools/web-ui/www/cgi-bin/api.sh && ! grep -q '_n % 8' tools/web-ui/www/cgi-bin/api.sh && grep -q '"$_age" -lt 180' tools/web-ui/www/cgi-bin/api.sh && ok "止血 关预取/单飞锁/并行3路/TTL拉长" || bad "止血 关预取/单飞锁/并行3路/TTL拉长"
# /tmp通用拉取: curl拉到/tmp跑install,整包装到探测持久目录,日志写位置
grep -q "curl -L -o /tmp/ruinyan-router.sh" README.md && grep -q "do_install" ruinyan-router.sh && grep -q "probe_persist_dir" ruinyan-router.sh && grep -q "安装完成，位置" ruinyan-router.sh && ok "/tmp拉取/install整包到持久目录" || bad "/tmp拉取/install整包到持久目录"
grep -q "/data /overlay /etc/storage" ruinyan-router.sh && grep -q "persist_avail_kb" ruinyan-router.sh && grep -q "8192" ruinyan-router.sh && ok "持久探测含overlay与8MB空间门槛" || bad "持久探测含overlay与8MB空间门槛"
# 安装补执行位: 整包解压后所有.sh补755,web-ui启动再保api.sh,防CGI跑不了登录失败
grep -q "find \"\$dest\" -name '\*.sh' -exec chmod 755" ruinyan-router.sh && grep -q 'chmod 755 "$SELF_DIR/www/cgi-bin/api.sh"' tools/web-ui/web-ui.sh && ok "安装/启动补api.sh执行位755" || bad "安装/启动补api.sh执行位755"
# 本体更新: ruinyan update整包覆盖保留配置,网页配置页按钮确认后执行,四语
grep -q "do_update" ruinyan-router.sh && grep -q "fetch_overlay" ruinyan-router.sh && grep -q 'id="rr-update"' tools/web-ui/www/index.html && grep -q "update-router" tools/web-ui/www/cgi-bin/api.sh && grep -q '"rrUpdateTitle"' tools/web-ui/www/lang/en.json && grep -q '"rrUpdateTitle"' tools/web-ui/www/lang/ja.json && grep -q '"rrUpdateTitle"' tools/web-ui/www/lang/zh-TW.json && ok "本体更新 ruinyan update/网页按钮确认/四语" || bad "本体更新 ruinyan update/网页按钮确认/四语"
# 兑换卡渠道弹窗+校验作用域: 渠道框不默认展示改弹窗列表增删改,校验只查本次参数不串分组
grep -q "sources-modal" tools/web-ui/www/index.html && grep -q "openSources" tools/web-ui/www/index.html && grep -q '"@sources","sourceManage"' tools/web-ui/www/index.html && ! grep -q '"surl","fieldSourceUrl"' tools/web-ui/www/index.html && grep -q '校验只查本次操作用到的参数字段' tools/web-ui/www/index.html && grep -q 'mail-fold' tools/web-ui/www/index.html && grep -q 'renderPlayers' tools/web-ui/www/index.html && grep -q '"sourceManage"' tools/web-ui/www/lang/en.json && grep -q '"sourceManage"' tools/web-ui/www/lang/ja.json && grep -q '"sourceManage"' tools/web-ui/www/lang/zh-TW.json && ok "兑换渠道弹窗/校验不串分组" || bad "兑换渠道弹窗/校验不串分组"

# 单节点代理卡+使用卡审计: 四内核兼容矩阵/配置生成/专属包不重复露卡/通用启停默认参数
SP_T="$(mktemp -d)"; mkdir -p "$SP_T/cfg" "$SP_T/state" "$SP_T/log"
printf '#!/bin/sh\nsleep 5\n' > "$SP_T/fakebin"; chmod +x "$SP_T/fakebin"
sp_run(){ RUINYAN_ROUTER_CONFIG="$SP_T/cfg" RUINYAN_ROUTER_STATE="$SP_T/state" RUINYAN_ROUTER_LOG="$SP_T/log" SINGLE_PROXY_BIN="$SP_T/fakebin" sh "$ROOT/tools/single-proxy/single-proxy.sh" "$@"; }
sp_run status | grep -q 'enabled=0' && sp_run enable >/dev/null \
  && sp_run add-link 'vless://11111111-2222-3333-4444-555555555555@cdn.example.com:443?security=tls&type=ws&path=%2Fws&host=cdn.example.com&sni=cdn.example.com#vl' >/dev/null \
  && sp_run set core hysteria >/dev/null && ! sp_run start --confirm >/dev/null 2>&1 \
  && sp_run set core xray >/dev/null && sp_run start --confirm >/dev/null \
  && grep -q '"streamSettings"' "$SP_T/state/single-proxy/xray.json" \
  && grep -q '"listen":"127.0.0.1"' "$SP_T/state/single-proxy/xray.json" \
  && [ "$(stat -c %a "$SP_T/cfg/single-proxy.conf" 2>/dev/null || stat -f %Lp "$SP_T/cfg/single-proxy.conf")" = "600" ] \
  && sp_run stop >/dev/null && sp_run disable >/dev/null \
  && grep -q 'proxy:\["clash-card","single-proxy"\]' tools/web-ui/www/index.html \
  && grep -q '"xray":1,"hysteria":1,"shadowsocks-rust":1,"gost":1' tools/web-ui/www/index.html \
  && grep -q '!PKG_DEDICATED\[c\]' tools/web-ui/www/index.html \
  && grep -q 'detail-fold' tools/web-ui/www/index.html && grep -q 'moreFields' tools/web-ui/www/index.html \
  && grep -q 'single-proxy:start' tools/web-ui/www/cgi-bin/api.sh \
  && grep -q 'transmission-daemon' tools/extras/extras.sh && grep -q 'need_cfg' tools/extras/extras.sh \
  && grep -q '"tool-single-proxy"' tools/web-ui/www/lang/en.json \
  && grep -q '"tool-single-proxy"' tools/web-ui/www/lang/ja.json \
  && grep -q '"tool-single-proxy"' tools/web-ui/www/lang/zh-TW.json \
  && grep -q 'single-proxy' README.md && grep -q 'single-proxy' docs/tools-status.md \
  && ok "单节点代理卡/兼容矩阵/使用卡去重复/通用默认参数" || bad "单节点代理卡/使用卡审计"
# xray 扁平 settings: 现行 slim 移除 vnext/servers/allowInsecure,生成不得再用
sp_run enable >/dev/null \
  && sp_run add-link 'vless://11111111-2222-3333-4444-555555555555@cdn.example.com:443?security=tls&type=ws&path=%2Fws%3Fed%3D2048&host=cdn.example.com&sni=cdn.example.com&alpn=http%2F1.1&fp=chrome&insecure=1#vl-ed' >/dev/null \
  && sp_run set core xray >/dev/null && sp_run start --confirm >/dev/null \
  && grep -q '"settings":{"address":"cdn.example.com","port":443,"id":' "$SP_T/state/single-proxy/xray.json" \
  && ! grep -q 'vnext' "$SP_T/state/single-proxy/xray.json" \
  && ! grep -q '"servers"' "$SP_T/state/single-proxy/xray.json" \
  && ! grep -q 'allowInsecure' "$SP_T/state/single-proxy/xray.json" \
  && grep -q '"path":"/ws?ed=2048"' "$SP_T/state/single-proxy/xray.json" \
  && grep -q '"alpn":\["http/1.1"\]' "$SP_T/state/single-proxy/xray.json" \
  && grep -q '"fingerprint":"chrome"' "$SP_T/state/single-proxy/xray.json" \
  && sp_run stop >/dev/null && sp_run disable >/dev/null \
  && ok "xray 扁平settings/无vnext-servers-allowInsecure/ed原样" || bad "xray 扁平settings"
rm -rf "$SP_T"
# sing-box 配置生成: vless/vmess/trojan tls+ws transport+ed 早数据拆分
clash_run set core sing-box-slim >/dev/null && clash_run enable >/dev/null
clash_run start --confirm >/dev/null 2>&1
grep -q '"max_early_data":2048' "$CL_T/state/clash-card/sing-box.json" \
  && grep -q '"early_data_header_name":"Sec-WebSocket-Protocol"' "$CL_T/state/clash-card/sing-box.json" \
  && grep -q '"path":"/ws"' "$CL_T/state/clash-card/sing-box.json" \
  && ! grep -q 'ed=2048' "$CL_T/state/clash-card/sing-box.json" \
  && grep -q '"server_name":"cdn.example.com"' "$CL_T/state/clash-card/sing-box.json" \
  && grep -q '"utls":{"enabled":true,"fingerprint":"chrome"}' "$CL_T/state/clash-card/sing-box.json" \
  && grep -q '"insecure":true' "$CL_T/state/clash-card/sing-box.json" \
  && grep -q '"transport":{"type":"ws"' "$CL_T/state/clash-card/sing-box.json" \
  && grep -q '"type":"trojan"' "$CL_T/state/clash-card/sing-box.json" \
  && grep -q '"type":"vmess"' "$CL_T/state/clash-card/sing-box.json" \
  && ok "sing-box tls/ws/ed早数据拆分生成" || bad "sing-box tls/ws/ed生成"
clash_run disable >/dev/null 2>&1; clash_run set core mihomo-slim >/dev/null
# 日志框跟随: 统一 scrollToolOutToBottom(rAF),新开/新结果滚底,刷新只恢复,翻看不强拽
grep -q 'function scrollToolOutToBottom' tools/web-ui/www/index.html \
  && grep -q 'function applyToolOutScroll' tools/web-ui/www/index.html \
  && grep -q 'progScrollUntil=Date.now()+300' tools/web-ui/www/index.html \
  && grep -q 'requestAnimationFrame(()=>{set();requestAnimationFrame(set);});' tools/web-ui/www/index.html \
  && grep -q 'stickBottom' tools/web-ui/www/index.html \
  && grep -q 'restoreToolOutScroll();' tools/web-ui/www/index.html \
  && [ "$(grep -c 'scrollToolOutToBottom();' tools/web-ui/www/index.html)" -ge 3 ] \
  && ! grep -qE '^  out\.scrollTop=out\.scrollHeight;$' tools/web-ui/www/index.html \
  && ok "日志框跟随统一滚底/贴底才跟/刷新恢复位置" || bad "日志框跟随"
# inferValidate 误伤审计: subscription/clip 含 ip 不误判,ip/dip 仍 ipv4,admin 不误判 uint
grep -q 'n.includes("subscription")' tools/web-ui/www/index.html \
  && grep -q '(^|_)ip(_|$)' tools/web-ui/www/index.html \
  && ! grep -q 'n.includes("ip")' tools/web-ui/www/index.html \
  && ! grep -q 'n.includes("min")' tools/web-ui/www/index.html \
  && ! grep -q 'n.includes("mac")' tools/web-ui/www/index.html \
  && ok "inferValidate subscription判url/ip词边界不误伤" || bad "inferValidate 误伤审计"
# 订阅明文回填: placeholder 普通提示/保存改了才写/清空走 clear-subscription/secret 仍掩码
grep -q '\["subscription","fieldSubscription","text","https://…"]' tools/web-ui/www/index.html \
  && ! grep -q 'it.id==="clash-card"&&f\[0\]==="subscription"' tools/web-ui/www/index.html \
  && grep -q 'changed("subscription")' tools/web-ui/www/index.html \
  && grep -q '{op:"clear-subscription",args:\[\]}' tools/web-ui/www/index.html \
  && grep -q '\["clear-subscription","clashClearSub",1]' tools/web-ui/www/index.html \
  && grep -q 'clash-card:clear-subscription) set -- clear-subscription --confirm' tools/web-ui/www/cgi-bin/api.sh \
  && grep -q '"clashClearSub"' tools/web-ui/www/lang/en.json \
  && grep -q '"clashClearSub"' tools/web-ui/www/lang/ja.json \
  && grep -q '"clashClearSub"' tools/web-ui/www/lang/zh-TW.json \
  && grep -q 'dict.secretHint' tools/web-ui/www/index.html \
  && ! grep -q 'keepBlank' tools/web-ui/www/index.html \
  && ok "订阅明文回填/placeholder/改了才写/清空路径/secret掩码不变" || bad "订阅明文回填"
clash_run clear-subscription --confirm >/dev/null && clash_run status | grep -q '^subscription=none' \
  && ok "clear-subscription 清空后 status none" || bad "clear-subscription 清空"
# 密码字段统一: 回填已存值/防自动填充/dirty未改不写/删空清空确认
grep -q "autocomplete','new-password'" tools/web-ui/www/index.html \
  && grep -q 'inp.readOnly=true' tools/web-ui/www/index.html \
  && grep -qF 'name="x-${esc(it.id)}-${esc(f[0])}"' tools/web-ui/www/index.html \
  && grep -q 'filter(j=>j.dirty)' tools/web-ui/www/index.html \
  && grep -q 'clearSecretConfirm' tools/web-ui/www/index.html \
  && grep -q 'body\[param+"_clear"\]="1"' tools/web-ui/www/index.html \
  && grep -q 'e.dataset.init=v||""' tools/web-ui/www/index.html \
  && ! grep -q '留空不改' tools/web-ui/www/index.html \
  && grep -q 'mailPassSetHint' tools/web-ui/www/index.html \
  && grep -qF 'echo "token=$(cfg_get token' tools/router-plus/router-plus.sh \
  && grep -qF 'echo "pass=$(cfg_get pass' tools/router-plus/router-plus.sh \
  && grep -qF 'echo "password=$(cfg password' tools/wan-import/wan-import.sh \
  && grep -q 'pass_set=' tools/mqtt/mqtt.sh \
  && ok "密码回填/防自动填充/dirty/删空清空" || bad "密码回填/防自动填充/dirty/删空清空"

# 兑换卡直觉化: 登记管理对话框/添加嵌套弹窗/主卡片无登记字段下拉/签名密钥高级折叠/日志框定位
grep -q 'id="players-modal"' tools/web-ui/www/index.html \
  && grep -q 'id="players-list"' tools/web-ui/www/index.html \
  && grep -q 'data-player-edit' tools/web-ui/www/index.html \
  && grep -q 'data-player-del' tools/web-ui/www/index.html \
  && grep -q 'async function openPlayers' tools/web-ui/www/index.html \
  && grep -q '"playerManage"' tools/web-ui/www/lang/en.json \
  && grep -q '"playerManage"' tools/web-ui/www/lang/ja.json \
  && grep -q '"playerManage"' tools/web-ui/www/lang/zh-TW.json \
  && ok "登记管理对话框列表行内编辑删除+四语" || bad "登记管理对话框"
grep -q 'id="player-form-modal" class="modal" hidden style="z-index:11"' tools/web-ui/www/index.html \
  && grep -q 'function openPlayerForm' tools/web-ui/www/index.html \
  && grep -q 'players-add").onclick=()=>openPlayerForm(null)' tools/web-ui/www/index.html \
  && grep -q 'id="player-form-fields"' tools/web-ui/www/index.html \
  && ok "添加登记嵌套弹窗(层级高于列表)" || bad "添加嵌套弹窗"
grep -q '"wos-redeem":{fields:\[\["code","fieldRedeemCode","text",""\]\],' tools/web-ui/www/index.html \
  && grep -q '"wjdr-redeem":{fields:\[\["code","fieldRedeemCode","text",""\]\],' tools/web-ui/www/index.html \
  && [ "$(grep -o '\["@players","playerManage"\]' tools/web-ui/www/index.html | wc -l)" = "6" ] \
  && [ "$(grep -c '\["pid","fieldPlayerId"' tools/web-ui/www/index.html)" = "1" ] \
  && ! grep -q '\["signkey","fieldSignKey"' tools/web-ui/www/index.html \
  && ! grep -q '"player-remove","playerRemove"' tools/web-ui/www/index.html \
  && ok "兑换主卡片无登记字段/删除下拉,登记管理按钮六卡" || bad "兑换主卡片精简"
grep -q '<details id="signkey-box" hidden>' tools/web-ui/www/index.html \
  && grep -q 'signKeyAdvanced' tools/web-ui/www/index.html \
  && grep -q '"signKeyAdvanced"' tools/web-ui/www/lang/en.json \
  && grep -q '"signKeyAdvanced"' tools/web-ui/www/lang/ja.json \
  && grep -q '"signKeyAdvanced"' tools/web-ui/www/lang/zh-TW.json \
  && grep -q 'id="signkey-input" type="password" autocomplete="new-password" readonly' tools/web-ui/www/index.html \
  && grep -q 'clear-sign-key' tools/web-ui/www/index.html \
  && ok "签名密钥高级折叠(一般不用填)+四语" || bad "签名密钥高级折叠"
grep -q 'function positionToolOut' tools/web-ui/www/index.html \
  && grep -q 'data-tool-section' tools/web-ui/www/index.html \
  && grep -q 'anchorCard' tools/web-ui/www/index.html \
  && grep -q 'const viewTop=-pageRect.top;' tools/web-ui/www/index.html \
  && ! grep -q 'viewTop=(window.scrollY' tools/web-ui/www/index.html \
  && grep -q 'placeToolOut();' tools/web-ui/www/index.html \
  && ok "日志框跟随定位锚卡片/分区+夹回视口(滚动量不算两遍)" || bad "日志框跟随定位"
# 日志框落点纯计算:多列网格滚动场景(中间列高卡)必须在视口内贴卡片
if command -v node >/dev/null 2>&1; then node - tools/web-ui/www/index.html <<'NODEEOF' && ok "日志框落点坐标(下方/上方/夹视口)" || bad "日志框落点坐标"
const fs=require('fs');const s=fs.readFileSync(process.argv[2],'utf8');
eval(s.match(/function toolOutTop[\s\S]*?\n}/)[0]);
const t=(a,h,b,v,vh)=>toolOutTop(a,h,b,v,vh);
if(t(100,200,190,0,860)!==312)process.exit(1);
if(t(1030,500,190,780,860)!==828)process.exit(1);
if(t(100,600,400,0,700)!==284)process.exit(1);
if(t(2000,300,190,1800,700)+190>2500)process.exit(1);
NODEEOF
else grep -q 'function toolOutTop' tools/web-ui/www/index.html && ok "日志框落点坐标(无node只查函数在)" || bad "日志框落点坐标"; fi
# opkg 镜像源:默认官方/切换生成源配置/不认的名字拒绝/网页下拉+接口登记
MIR_T="$(mktemp -d)"; mkdir -p "$MIR_T/cfg"
out="$(RUINYAN_ROUTER_CONFIG="$MIR_T/cfg" OPKG_DIR="$MIR_T/cfg/extras/opkg" sh "$ROOT/tools/opkg/opkg.sh" status)"
printf '%s' "$out" | grep -q 'mirror=official' \
  && RUINYAN_ROUTER_CONFIG="$MIR_T/cfg" OPKG_DIR="$MIR_T/cfg/extras/opkg" sh "$ROOT/tools/opkg/opkg.sh" set-mirror tuna >/dev/null \
  && grep -q 'src/gz openwrt_base https://mirrors.tuna.tsinghua.edu.cn/openwrt/releases/24.10.2/packages/' "$MIR_T/cfg/extras/opkg/opkg.conf" \
  && ! RUINYAN_ROUTER_CONFIG="$MIR_T/cfg" OPKG_DIR="$MIR_T/cfg/extras/opkg" sh "$ROOT/tools/opkg/opkg.sh" set-mirror bogus >/dev/null 2>&1 \
  && grep -q '"mirror","fieldOpkgMirror","select","official"' tools/web-ui/www/index.html \
  && grep -q '"update","opkgUpdate",0,\["mirror"\]' tools/web-ui/www/index.html \
  && ! grep -q 'opkgMirrorUpdate' tools/web-ui/www/index.html \
  && grep -q 'opkg:update) set -- update "$a1"' tools/web-ui/www/cgi-bin/api.sh \
  && ! RUINYAN_ROUTER_CONFIG="$MIR_T/cfg" OPKG_DIR="$MIR_T/cfg/extras/opkg" sh "$ROOT/tools/opkg/opkg.sh" update bogus >/dev/null 2>&1 \
  && RUINYAN_ROUTER_CONFIG="$MIR_T/cfg" OPKG_DIR="$MIR_T/cfg/extras/opkg" sh "$ROOT/tools/opkg/opkg.sh" update ustc 2>/dev/null | grep -q 'mirror=ustc（已切换）' \
  && grep -q 'mirrors.ustc.edu.cn' "$MIR_T/cfg/extras/opkg/opkg.conf" \
  && ! RUINYAN_ROUTER_CONFIG="$MIR_T/cfg" OPKG_DIR="$MIR_T/cfg/extras/opkg" sh "$ROOT/tools/opkg/opkg.sh" update ustc 2>/dev/null | grep -q '已切换' \
  && grep -q '"fieldOpkgMirror"' tools/web-ui/www/lang/en.json \
  && grep -q '"fieldOpkgMirror"' tools/web-ui/www/lang/ja.json \
  && grep -q '"fieldOpkgMirror"' tools/web-ui/www/lang/zh-TW.json \
  && ok "opkg 镜像源列表默认官方切换生成配置" || bad "opkg 镜像源"
rm -rf "$MIR_T"

# opkg 卡重排:搜索复用包名/根下拉/源常驻自动保存/安装前自动更新/孤儿跨根弹窗/已装跨根筛选
OC_T="$(mktemp -d)"; mkdir -p "$OC_T/cfg/extras/opkg/root/usr/lib/opkg/lists" "$OC_T/extra/data/ruinyan-router/opkg-root/usr/lib/opkg" "$OC_T/ram/usr/lib/opkg" "$OC_T/bin"
printf 'x %s/extra/data ext4 rw 0 0\n' "$OC_T" > "$OC_T/mounts"
printf '#!/bin/sh\necho "fake-opkg $*"\n' > "$OC_T/bin/opkg"; chmod +x "$OC_T/bin/opkg"
cat > "$OC_T/cfg/extras/opkg/root/usr/lib/opkg/status" <<'OCEOF'
Package: app
Version: 1.0
Depends: libshared
Installed-Size: 100

Package: orphan1
Version: 1.0
Auto-Installed: yes
Installed-Size: 2048

Package: libc
Version: 1.0
Auto-Installed: yes
Installed-Size: 10

OCEOF
cat > "$OC_T/extra/data/ruinyan-router/opkg-root/usr/lib/opkg/status" <<'OCEOF'
Package: libshared
Version: 2.0
Auto-Installed: yes
Installed-Size: 4096

Package: orphan2
Version: 1.0
Auto-Installed: yes
Installed-Size: 1024

OCEOF
printf 'Package: htop\nVersion: 3.3.0-r1\nSize: 123456\nDescription: Interactive process viewer\n\n' | gzip > "$OC_T/cfg/extras/opkg/root/usr/lib/opkg/lists/openwrt_base"
OC_ENV="RUINYAN_ROUTER_CONFIG=$OC_T/cfg OPKG_DIR=$OC_T/cfg/extras/opkg OPKG_MOUNTS_FILE=$OC_T/mounts OPKG_RAM_ROOT=$OC_T/ram OPKG_BIN=$OC_T/bin/opkg"
env $OC_ENV sh "$ROOT/tools/opkg/opkg.sh" enable >/dev/null
out="$(env $OC_ENV sh "$ROOT/tools/opkg/opkg.sh" orphans-detail)"
printf '%s' "$out" | grep -qP '^orphan1\t2048\tdata$' \
  && printf '%s' "$out" | grep -qP '^orphan2\t1024\textra-data$' \
  && ! printf '%s' "$out" | grep -q libshared \
  && env $OC_ENV sh "$ROOT/tools/opkg/opkg.sh" roots-detail | grep -qP '^extra-data\t' \
  && env $OC_ENV sh "$ROOT/tools/opkg/opkg.sh" search-detail htop | grep -qP '^htop\t3.3.0-r1\t123456\t' \
  && env $OC_ENV sh "$ROOT/tools/opkg/opkg.sh" status | grep -q 'lists_mtime=[1-9]' \
  && ! env $OC_ENV sh "$ROOT/tools/opkg/opkg.sh" orphan-remove libshared extra-data --confirm >/dev/null 2>&1 \
  && env $OC_ENV sh "$ROOT/tools/opkg/opkg.sh" orphan-remove orphan2 extra-data --confirm | grep -q -- '-d extra-data remove orphan2' \
  && grep -q 'opkg:search-detail' tools/web-ui/www/cgi-bin/api.sh \
  && grep -q 'opkg:orphans-detail' tools/web-ui/www/cgi-bin/api.sh \
  && grep -q 'opkg:roots-detail' tools/web-ui/www/cgi-bin/api.sh \
  && ok "opkg 跨根孤儿/搜索明细/roots明细/单删复核" || bad "opkg 跨根明细"
rm -rf "$OC_T"
python3 - "$ROOT/tools/web-ui/www/index.html" "$ROOT/tools/web-ui/www/lang" <<'PYEOF' && ok "opkg 卡形态:安装最前/根下拉/源常驻自动保存/孤儿弹窗/已装按根" || bad "opkg 卡形态"
import sys,json,os
s=open(sys.argv[1]).read()
assert 'fieldOpkgKw' not in s and 'opkgOrphansClean' not in s
assert 'opkg-adv' not in s and 'data-save-all="opkg"' not in s
card=s[s.index('function opkgCardHtml'):s.index('async function opkgInstallFlow')]
assert card.index('data-opkg-act="install"') < card.index('data-opkg-act="search"') < card.index('data-opkg-act="info"')
assert 'id="f-opkg-root"' in card and '<select id="f-opkg-root"' in card
assert 'id="f-opkg-mirror"' in card and 'id="f-opkg-release"' in card
assert card.index('f-opkg-mirror') < card.index('data-op="update"') < card.index('opkg-upgrade-all')
assert 'upgradable-detail' in s and 'opkgUpToDate' in s and 'opkgMaybeUpdateSource' in s
assert 'data-opkg-lists-mtime' in card and 'opkgLastUpdate' in card
assert 'rr-opkg-root' in s and 'roots-detail' in s and 'opkgAvail' in s
assert 'opkgAutoSave("set-mirror"' in s and 'opkgAutoSave("set-release"' in s
assert 'rr-opkg-source-dirty' in s and '86400' in s and 'opkgAutoUpdateFirst' in s
assert 'data-opkg-orph-del' in s and 'opkg-orph-all' in s and 'orphans-detail' in s
assert 'data-opkg-s-install' in s and 'search-detail' in s and 'opkgNeedPkg' in s
assert 'opkg-root-filter' in s and 'data-obj-root' in s and '--root=' in s
for lang in ('en','ja','zh-TW'):
    d=json.load(open(os.path.join(sys.argv[2],lang+'.json')))
    assert 'fieldOpkgKw' not in d and 'opkgOrphansClean' not in d
    for k in ('opkgNeedPkg','opkgSearchTitle','opkgOrphansTitle','opkgDeleteAll','opkgRootAll','opkgAvail','opkgLastUpdate','opkgSourceSaved','opkgAutoUpdateFirst','opkgUpgradeAll'):
        assert k in d, (lang,k)
PYEOF

# opkg RAM 重启重新下载:开关/清单格式/卸载同步移出/开机恢复日志/与 extras 清单不串
RR_T="$(mktemp -d)"; mkdir -p "$RR_T/cfg/extras/opkg/root/usr/lib/opkg" "$RR_T/ram/usr/lib/opkg" "$RR_T/bin"
printf '#!/bin/sh\necho "fake-opkg $*"\n' > "$RR_T/bin/opkg"; chmod +x "$RR_T/bin/opkg"
cat > "$RR_T/ram/usr/lib/opkg/status" <<'RREOF'
Package: htop
Version: 3.3.0-r1
Installed-Size: 100

Package: nano
Version: 8.0
Installed-Size: 50

RREOF
RR_ENV="RUINYAN_ROUTER_CONFIG=$RR_T/cfg OPKG_DIR=$RR_T/cfg/extras/opkg OPKG_RAM_ROOT=$RR_T/ram OPKG_BIN=$RR_T/bin/opkg UCI_BIN=/nonexistent-uci"
env $RR_ENV sh "$ROOT/tools/opkg/opkg.sh" enable >/dev/null
env $RR_ENV sh "$ROOT/tools/opkg/opkg.sh" ram-restore-on >/dev/null 2>&1
grep -qP '^htop\t3.3.0-r1\t0$' "$RR_T/cfg/opkg-ram-restore.list" \
  && grep -qP '^nano\t8.0\t0$' "$RR_T/cfg/opkg-ram-restore.list" \
  && env $RR_ENV sh "$ROOT/tools/opkg/opkg.sh" ram-restore-status | grep -q 'ram_restore=1' \
  && env $RR_ENV sh "$ROOT/tools/opkg/opkg.sh" status | grep -q 'ram_restore_count=2' \
  && env $RR_ENV sh "$ROOT/tools/opkg/opkg.sh" remove nano --root=ram >/dev/null \
  && ! grep -q '^nano' "$RR_T/cfg/opkg-ram-restore.list" \
  && env $RR_ENV sh "$ROOT/tools/opkg/opkg.sh" ram-restore-boot >/dev/null \
  && grep -q 'fake-opkg.*update' "$RR_T/cfg/opkg-ram-restore.log" \
  && grep -q -- '-d ram install htop=3.3.0-r1' "$RR_T/cfg/opkg-ram-restore.log" \
  && env $RR_ENV sh "$ROOT/tools/opkg/opkg.sh" ram-restore-off | grep -q 'ram_restore=0' \
  && [ -f "$RR_T/cfg/opkg-ram-restore.list" ] \
  && grep -q 'opkg:ram-restore-on' tools/web-ui/www/cgi-bin/api.sh \
  && grep -q 'opkg-ram-toggle' tools/web-ui/www/index.html \
  && grep -q 'opkgRamRegistered' tools/web-ui/www/index.html \
  && grep -q '"opkgRamRestore"' tools/web-ui/www/lang/en.json \
  && grep -q '"opkgRamRestore"' tools/web-ui/www/lang/ja.json \
  && grep -q '"opkgRamRestore"' tools/web-ui/www/lang/zh-TW.json \
  && ok "opkg RAM重启重新下载开关/清单/卸载同步/开机日志" || bad "opkg RAM恢复"
rm -rf "$RR_T"

# opkg RAM恢复自启+配置:清单含自启状态/勾选同步登记/conffiles备份恢复/开机顺序
RB_T="$(mktemp -d)"; mkdir -p "$RB_T/cfg/extras/opkg/root/usr/lib/opkg" "$RB_T/ram/usr/lib/opkg/info" "$RB_T/ram/etc/init.d" "$RB_T/ram/etc/config" "$RB_T/bin"
printf '#!/bin/sh\necho "fake-opkg $*"\n' > "$RB_T/bin/opkg"; chmod +x "$RB_T/bin/opkg"
printf '#!/bin/sh\necho "fake-mount $*" >> "%s/mount.log"\nfor a in "$@"; do last="$a"; done\necho "bindsrc $last bind 0 0" >> "%s/mounts"\n' "$RB_T" "$RB_T" > "$RB_T/bin/mount"; chmod +x "$RB_T/bin/mount"
printf '#!/bin/sh\necho "fake-umount $*" >> "%s/mount.log"\nfor a in "$@"; do last="$a"; done\ngrep -v " $last " "%s/mounts" > "%s/mounts.tmp" || true\nmv "%s/mounts.tmp" "%s/mounts"\n' "$RB_T" "$RB_T" "$RB_T" "$RB_T" "$RB_T" > "$RB_T/bin/umount"; chmod +x "$RB_T/bin/umount"
: > "$RB_T/mounts"; : > "$RB_T/mount.log"
cat > "$RB_T/ram/usr/lib/opkg/status" <<'RBEOF'
Package: mysvc
Version: 1.2
Installed-Size: 100

Package: plain
Version: 2.0
Installed-Size: 50

RBEOF
printf '#!/bin/sh /etc/rc.common\nSTART=60\nstart(){ echo started; }\n' > "$RB_T/ram/etc/init.d/mysvc"; chmod +x "$RB_T/ram/etc/init.d/mysvc"
printf '/etc/config/mysvc\n' > "$RB_T/ram/usr/lib/opkg/info/mysvc.conffiles"
printf "config mysvc 'main'\n\toption port '12345'\n" > "$RB_T/ram/etc/config/mysvc"
RB_ENV="RUINYAN_ROUTER_CONFIG=$RB_T/cfg OPKG_DIR=$RB_T/cfg/extras/opkg OPKG_RAM_ROOT=$RB_T/ram OPKG_BIN=$RB_T/bin/opkg UCI_BIN=/nonexistent-uci MOUNT_BIN=$RB_T/bin/mount UMOUNT_BIN=$RB_T/bin/umount OPKG_MOUNTS_FILE=$RB_T/mounts"
env $RB_ENV sh "$ROOT/tools/opkg/opkg.sh" enable >/dev/null
env $RB_ENV sh "$ROOT/tools/opkg/opkg.sh" ram-restore-on >/dev/null 2>&1
env $RB_ENV sh "$ROOT/tools/opkg/opkg.sh" service boot-on mysvc ram >/dev/null 2>&1
grep -qP '^mysvc\t1.2\t1$' "$RB_T/cfg/opkg-ram-restore.list" \
  && grep -qP '^plain\t2.0\t0$' "$RB_T/cfg/opkg-ram-restore.list" \
  && grep -q 12345 "$RB_T/cfg/opkg-ram-etc/config/mysvc" \
  && [ "$(grep -c 'fake-mount --bind' "$RB_T/mount.log")" = 1 ] \
  && grep -q "$RB_T/ram/etc " "$RB_T/mounts" \
  && printf 'junk\n' > "$RB_T/ram/etc/leftover.conf" \
  && env $RB_ENV sh "$ROOT/tools/opkg/opkg.sh" ram-etc-prune | grep -q '残留 etc/leftover.conf' \
  && env $RB_ENV sh "$ROOT/tools/opkg/opkg.sh" ram-etc-prune --confirm >/dev/null \
  && [ ! -e "$RB_T/ram/etc/leftover.conf" ] \
  && env $RB_ENV sh "$ROOT/tools/opkg/opkg.sh" ram-restore-boot >/dev/null \
  && grep -q 12345 "$RB_T/cfg/opkg-ram-etc/config/mysvc" \
  && grep -q '恢复自启并拉起 mysvc' "$RB_T/cfg/opkg-ram-restore.log" \
  && grep -q 'RAM etc 已 bind mount\|已恢复 plain' "$RB_T/cfg/opkg-ram-restore.log" \
  && awk '/fake-opkg.*update/{u=NR} /install mysvc=1.2/{i=NR} /已恢复 mysvc 1.2/{c=NR} /恢复自启并拉起 mysvc/{b=NR} END{exit !(u&&i&&c&&b&&u<i&&i<c&&c<b)}' "$RB_T/cfg/opkg-ram-restore.log" \
  && env $RB_ENV sh "$ROOT/tools/opkg/opkg.sh" service boot-off mysvc ram >/dev/null 2>&1 \
  && grep -qP '^mysvc\t1.2\t0$' "$RB_T/cfg/opkg-ram-restore.list" \
  && env $RB_ENV sh "$ROOT/tools/opkg/opkg.sh" ram-restore-off >/dev/null \
  && grep -q 12345 "$RB_T/ram/etc/config/mysvc" \
  && [ ! -e "$RB_T/cfg/opkg-ram-etc" ] \
  && ! grep -q "$RB_T/ram/etc " "$RB_T/mounts" \
  && grep -q 'fake-umount' "$RB_T/mount.log" \
  && ok "opkg RAM恢复清单自启/etc单挂载/残留清理/关开关迁回/开机顺序" || bad "opkg RAM恢复自启"
rm -rf "$RB_T"

# opkg 通用使用界面:probe 探测/配置编辑/命令运行/日志/网页登记/四语
PU_T="$(mktemp -d)"; PU_R="$PU_T/cfg/extras/opkg/root"
mkdir -p "$PU_R/usr/bin" "$PU_R/etc/config" "$PU_R/etc/init.d" "$PU_R/usr/lib/opkg/info" "$PU_R/www" "$PU_R/etc/crontabs"
printf '#!/bin/sh\ncase "$1" in --help) printf "Usage: faketool <command>\\nCommands:\\n  start  Start it\\n  status  Show status\\n";; start) echo started;; --version) echo faketool-1.0;; *) echo "ran $*";; esac\n' > "$PU_R/usr/bin/faketool"; chmod +x "$PU_R/usr/bin/faketool"
printf "config fakepkg 'main'\n\toption port '18099'\n" > "$PU_R/etc/config/fakepkg"
printf '#!/bin/sh /etc/rc.common\nSTART=50\nUSE_PROCD=1\nstart_service(){ procd_open_instance; procd_set_param command /usr/bin/faketool start; procd_close_instance; }\n' > "$PU_R/etc/init.d/fakepkg"
printf '%s/usr/bin/faketool\n%s/etc/config/fakepkg\n%s/etc/init.d/fakepkg\n%s/www/index.html\n%s/etc/crontabs/fakepkg\n' "$PU_R" "$PU_R" "$PU_R" "$PU_R" "$PU_R" > "$PU_R/usr/lib/opkg/info/fakepkg.list"
printf 'Package: fakepkg\nVersion: 1.2.3\nStatus: install ok installed\nDescription: Fake pkg\n\n' > "$PU_R/usr/lib/opkg/status"
printf '*/5 * * * * /usr/bin/faketool status\n' > "$PU_R/etc/crontabs/fakepkg"
printf '<html>x</html>\n' > "$PU_R/www/index.html"
PU_ENV="RUINYAN_ROUTER_CONFIG=$PU_T/cfg OPKG_DIR=$PU_T/cfg/extras/opkg OPKG_SYSTEM_CRONTAB=$PU_T/none"
out="$(env $PU_ENV sh "$ROOT/tools/opkg/opkg.sh" use-probe fakepkg)"
printf '%s' "$out" | grep -q '^meta	fakepkg	1.2.3	1.' \
  && printf '%s' "$out" | grep -q '^bin	faketool	usr/bin/faketool	1' \
  && printf '%s' "$out" | grep -q '^sub	faketool	start' \
  && printf '%s' "$out" | grep -q '^conf	etc/config/fakepkg	.*uci' \
  && printf '%s' "$out" | grep -q '^web	18099	config' \
  && printf '%s' "$out" | grep -q '^www	www' \
  && printf '%s' "$out" | grep -q '^cron.' \
  && env $PU_ENV sh "$ROOT/tools/opkg/opkg.sh" use-run fakepkg faketool --version "" | grep -q faketool-1.0 \
  && ! env $PU_ENV sh "$ROOT/tools/opkg/opkg.sh" use-run fakepkg faketool start 'x;rm' >/dev/null 2>&1 \
  && env $PU_ENV sh "$ROOT/tools/opkg/opkg.sh" use-conf-get fakepkg etc/config/fakepkg | grep -q 18099 \
  && ! env $PU_ENV sh "$ROOT/tools/opkg/opkg.sh" use-conf-get fakepkg ../etc/passwd >/dev/null 2>&1 \
  && env $PU_ENV sh "$ROOT/tools/opkg/opkg.sh" use-conf-set fakepkg etc/config/fakepkg "$(printf "config fakepkg 'main'\n\toption port '18100'\n" | base64 | tr -d '\n')" >/dev/null \
  && grep -q 18100 "$PU_R/etc/config/fakepkg" && [ -f "$PU_R/etc/config/fakepkg.bak-rr" ] \
  && env $PU_ENV sh "$ROOT/tools/opkg/opkg.sh" use-log fakepkg | grep -q '没探测到' \
  && grep -q 'pkguse-modal' tools/web-ui/www/index.html \
  && grep -q 'data-obj-use' tools/web-ui/www/index.html \
  && grep -q 'opkg:use-probe' tools/web-ui/www/cgi-bin/api.sh \
  && grep -q 'opkg:use-run' tools/web-ui/www/cgi-bin/api.sh \
  && grep -q '"opkgUseBtn"' tools/web-ui/www/lang/en.json \
  && grep -q '"opkgUseBtn"' tools/web-ui/www/lang/ja.json \
  && grep -q '"opkgUseBtn"' tools/web-ui/www/lang/zh-TW.json \
  && ok "opkg 通用使用界面 probe/配置/命令/日志/四语" || bad "opkg 通用使用界面"
rm -rf "$PU_T"

# opkg 使用界面 mosquitto 样本:服务名≠包名/工具托管/兼容真判/中文用途/无服务包不误报
MQ_T="$(mktemp -d)"; MQ_R="$MQ_T/cfg/extras/opkg/root"
mkdir -p "$MQ_R/usr/sbin" "$MQ_R/etc/config" "$MQ_R/etc/init.d" "$MQ_R/etc/mosquitto" "$MQ_R/usr/lib/opkg/info" "$MQ_T/cfg"
# 真 mosquitto 形态：--help/version 报错再打 usage，-h 干净且首行带版本号，-v 是 verbose
printf '#!/bin/sh\ncase "$1" in -h) printf "mosquitto version 2.0.23\\n\\nmosquitto is an MQTT v5.0/v3.1.1/v3.1 broker.\\n\\nUsage: mosquitto [-c config_file] [-d] [-h] [-p port]\\n\\n -c : specify the broker config file.\\n -d : put the broker into the background after starting.\\n -h : display this help.\\n -p : start the broker listening on the specified port.\\n -v : verbose mode - enable all logging types.\\n";; --help|version) printf "Error: Unknown option %s.\\nmosquitto version 2.0.23\\n\\nUsage: mosquitto [-c config_file] [-d] [-h] [-p port]\\n" "$1";; *) echo mq;; esac\n' > "$MQ_R/usr/sbin/mosquitto"; chmod +x "$MQ_R/usr/sbin/mosquitto"
printf "config owrt 'owrt'\n\toption use_uci '0'\n\nconfig mosquitto 'mosquitto'\n\toption password 'secretpw'\n" > "$MQ_R/etc/config/mosquitto"
awk 'BEGIN{for(i=0;i<700;i++)print "# mosquitto.conf sample padding line"}' > "$MQ_R/etc/mosquitto/mosquitto.conf"
printf '#!/bin/sh /etc/rc.common\nSTART=60\nUSE_PROCD=1\nstart_service(){ procd_open_instance; procd_set_param command /usr/sbin/mosquitto; procd_close_instance; }\n' > "$MQ_R/etc/init.d/mosquitto"
# 清单里大 conf 排 UCI 前面，验 probe 排序把 UCI 顶到第一
printf '%s/usr/sbin/mosquitto\n%s/etc/mosquitto/mosquitto.conf\n%s/etc/config/mosquitto\n%s/etc/init.d/mosquitto\n' "$MQ_R" "$MQ_R" "$MQ_R" "$MQ_R" > "$MQ_R/usr/lib/opkg/info/mosquitto-nossl.list"
printf 'Package: mosquitto-nossl\nVersion: 2.0.23-r2\nStatus: install ok installed\nArchitecture: aarch64_cortex-a53\nDepends: libc, librt\nDescription: Mosquitto MQTT broker\n\nPackage: librt\nVersion: 1.2.5-r4\nStatus: install ok installed\nArchitecture: aarch64_cortex-a53\nDescription: POSIX real-time extension library\n\n' > "$MQ_R/usr/lib/opkg/status"
printf '%s/usr/lib/librt.so\n' "$MQ_R" > "$MQ_R/usr/lib/opkg/info/librt.list"
printf 'enabled=1\n' > "$MQ_T/cfg/mqtt.conf"; printf 'arch=aarch64_cortex-a53\n' > "$MQ_T/cfg/opkg.conf"
MQ_ENV="RUINYAN_ROUTER_CONFIG=$MQ_T/cfg OPKG_DIR=$MQ_T/cfg/extras/opkg OPKG_SYSTEM_CRONTAB=$MQ_T/none"
out="$(env $MQ_ENV sh "$ROOT/tools/opkg/opkg.sh" use-probe mosquitto-nossl)"
printf '%s' "$out" | grep -qP '^meta\tmosquitto-nossl\t2.0.23-r2\t1\t' \
  && printf '%s' "$out" | grep -qP '\tyes\t.*\tmosquitto\tmqtt\t.*依赖齐全.*MQTT 消息服务器' \
  && printf '%s' "$out" | grep -qP '^conf\tetc/config/mosquitto\t.*uci' \
  && [ "$(printf '%s\n' "$out" | grep -P '^conf\t' | head -1 | cut -f2)" = "etc/config/mosquitto" ] \
  && printf '%s' "$out" | grep -qP '^bin\tmosquitto\tusr/sbin/mosquitto\t1\t-h\t-h$' \
  && ! printf '%s' "$out" | grep -qP '^sub\tmosquitto\tversion' \
  && env $MQ_ENV sh "$ROOT/tools/opkg/opkg.sh" use-run mosquitto-nossl mosquitto - "-h" | grep -q 'mosquitto version 2.0.23' \
  && ! env $MQ_ENV sh "$ROOT/tools/opkg/opkg.sh" use-run mosquitto-nossl mosquitto - "-h" | grep -q 'Error' \
  && grep -q 'pkguse-args-lab' tools/web-ui/www/index.html \
  && ! env $MQ_ENV sh "$ROOT/tools/opkg/opkg.sh" use-start mosquitto-nossl >/dev/null 2>&1 \
  && env $MQ_ENV sh "$ROOT/tools/opkg/opkg.sh" use-probe librt | grep -qP '^meta\tlibrt\t[^\t]*\t0\t.*基础运行库' \
  && grep -q 'opkgUseManaged' tools/web-ui/www/index.html \
  && grep -q 'pkgUseUciParse' tools/web-ui/www/index.html \
  && grep -q 'opkgUseCmdSvcOnly' tools/web-ui/www/index.html \
  && env $MQ_ENV sh "$ROOT/tools/opkg/opkg.sh" list-installed-detail | grep -qP '^mosquitto-nossl\t.*\tmqtt$' \
  && grep -q 'mqttAccounts:"账号列表"' tools/web-ui/www/index.html \
  && grep -q 'mqttInstallBroker:"用 opkg 装' tools/web-ui/www/index.html \
  && grep -q 'gotoToolCard' tools/web-ui/www/index.html \
  && grep -q 'card-flash' tools/web-ui/www/index.html \
  && grep -q 'opkgManagedState' tools/web-ui/www/lang/en.json \
  && grep -q 'opkgManagedState' tools/web-ui/www/lang/ja.json \
  && grep -q 'opkgManagedState' tools/web-ui/www/lang/zh-TW.json \
  && ok "opkg 使用界面 mosquitto样本 服务名/托管/兼容/中文/UCI表单" || bad "opkg 使用界面 mosquitto样本"
rm -rf "$MQ_T"

# --- net-diag 网络诊断（manual 纯手动，无启用开关）---
ND_T="$(mktemp -d)"; mkdir -p "$ND_T/cfg" "$ND_T/bin"
printf 'nameserver 192.168.31.1\n' > "$ND_T/resolv.conf"
cat > "$ND_T/bin/nslookup" <<'NDEOF'
#!/bin/sh
case "$1" in
  *.invalid)
    if [ -n "${2:-}" ]; then echo "** server can't find $1: NXDOMAIN"
    else printf 'Server: 192.168.31.1\nAddress: 192.168.31.1#53\n\nName: %s\nAddress: 6.6.6.6\n' "$1"; fi ;;
  *) printf 'Server: x\nAddress: 192.168.31.1#53\n\nName: %s\nAddress: 1.2.3.4\n' "$1" ;;
esac
NDEOF
cat > "$ND_T/bin/curl" <<'NDEOF'
#!/bin/sh
echo 203.0.113.7
NDEOF
cat > "$ND_T/bin/ip" <<'NDEOF'
#!/bin/sh
case "$*" in
  "-6 addr show") cat <<'IPOUT'
2: br-lan: <BROADCAST,MULTICAST,UP> mtu 1500 state UP
    inet6 2408:1234::1/64 scope global dynamic mngtmpaddr
       valid_lft 3600sec preferred_lft 1800sec
    inet6 fe80::1/64 scope link
       valid_lft forever preferred_lft forever
IPOUT
    ;;
  "-6 route show default") echo "default via fe80::1 dev br-lan proto ra metric 1024" ;;
esac
NDEOF
cat > "$ND_T/bin/net-diag-bin" <<'NDEOF'
#!/bin/sh
echo "fake-net-diag $*"
NDEOF
chmod +x "$ND_T/bin/"*
ND_ENV="RUINYAN_ROUTER_CONFIG=$ND_T/cfg RESOLV_CONF=$ND_T/resolv.conf NSLOOKUP_BIN=$ND_T/bin/nslookup CURL_BIN=$ND_T/bin/curl IP_BIN=$ND_T/bin/ip"
[ -f tools/net-diag/net-diag.sh ] && sh -n tools/net-diag/net-diag.sh \
  && env $ND_ENV sh tools/net-diag/net-diag.sh status | grep -q '^kind=manual' \
  && env $ND_ENV sh tools/net-diag/net-diag.sh help | grep -q 'dns-check' \
  && env $ND_ENV sh tools/net-diag/net-diag.sh help | grep -q 'dhcp-scan' \
  && env $ND_ENV sh tools/net-diag/net-diag.sh help | grep -q 'pppoe' \
  && ! env $ND_ENV sh tools/net-diag/net-diag.sh enable >/dev/null 2>&1 \
  && ok "net-diag 脚本存在/status manual/子命令齐/无 enable 开关" || bad "net-diag 基本"
out="$(env $ND_ENV sh tools/net-diag/net-diag.sh dns-check www.baidu.com)"
printf '%s' "$out" | grep -q '没看出劫持' \
  && printf '%s' "$out" | grep -q '不存在域名被系统 DNS 返回了 IP' \
  && printf '%s' "$out" | grep -q '私网地址' \
  && ok "net-diag dns-check 对比/不存在域名劫持/出口提示" || bad "net-diag dns-check"
out="$(env $ND_ENV sh tools/net-diag/net-diag.sh dns-speed www.baidu.com 223.5.5.5 8.8.8.8)"
printf '%s' "$out" | grep -q '最快：' \
  && ok "net-diag dns-speed 计时选最快" || bad "net-diag dns-speed"
out="$(env $ND_ENV sh tools/net-diag/net-diag.sh multi-egress)"
printf '%s' "$out" | grep -q '出口一致' \
  && env $ND_ENV sh tools/net-diag/net-diag.sh set egress-urls https://example.com/ip >/dev/null \
  && env $ND_ENV sh tools/net-diag/net-diag.sh status | grep -q '^egress_urls=https://example.com/ip' \
  && ok "net-diag multi-egress 对比/接口可配置" || bad "net-diag multi-egress"
cat > "$ND_T/dhcp.txt" <<'NDEOF'
IP 192.168.31.1.bootps > 255.255.255.255.bootpc: BOOTP/DHCP, Reply, length 300
    Your-IP 192.168.31.50
    DHCP-Message Option 53, length 1: Offer
    Server-ID Option 54, length 4: 192.168.31.1
IP 192.168.31.2.bootps > 255.255.255.255.bootpc: BOOTP/DHCP, Reply, length 300
    Your-IP 192.168.31.60
    DHCP-Message Option 53, length 1: Offer
    Server-ID Option 54, length 4: 192.168.31.2
NDEOF
out="$(env $ND_ENV DHCP_CAPTURE_FILE="$ND_T/dhcp.txt" sh tools/net-diag/net-diag.sh dhcp-scan)"
printf '%s' "$out" | grep -q '192.168.31.1 -> 192.168.31.50' \
  && printf '%s' "$out" | grep -q '疑似有私接' \
  && ! env $ND_ENV TCPDUMP_BIN=/nonexistent-tcpdump sh tools/net-diag/net-diag.sh dhcp-scan >/dev/null 2>&1 \
  && ok "net-diag dhcp-scan 解析 OFFER/双服务器疑似私接/没 tcpdump 明说" || bad "net-diag dhcp-scan"
out="$(env $ND_ENV sh tools/net-diag/net-diag.sh ipv6-info)"
printf '%s' "$out" | grep -q 'valid_lft=3600sec' \
  && printf '%s' "$out" | grep -q '全球单播' \
  && printf '%s' "$out" | grep -q '默认路由' \
  && ok "net-diag ipv6-info 地址/有效期/默认路由" || bad "net-diag ipv6-info"
cat > "$ND_T/iw.txt" <<'NDEOF'
BSS aa:bb:cc:dd:ee:01(on wlan0)
	freq: 2437
	signal: -50.00 dBm
	capability: ESS Privacy ShortSlotTime (0x0411)
	SSID: HomeWiFi
	RSN:	 * Version: 1
BSS aa:bb:cc:dd:ee:02(on wlan0)
	freq: 2412
	signal: -80.00 dBm
	capability: ESS ShortSlotTime (0x0401)
	SSID: OpenNet
NDEOF
cat > "$ND_T/iwinfo.txt" <<'NDEOF'
Cell 01 - Address: AA:BB:CC:DD:EE:03
          ESSID: "Neighbor5G"
          Mode: Master  Channel: 36
          Signal: -60 dBm  Quality: 50/70
          Encryption: WPA2 PSK (CCMP)
NDEOF
out="$(env $ND_ENV IW_SCAN_FILE="$ND_T/iw.txt" sh tools/net-diag/net-diag.sh wifi-scan)"
printf '%s' "$out" | grep -q 'HomeWiFi' \
  && printf '%s' "$out" | grep -q 'WPA2' \
  && printf '%s' "$out" | grep -q '开放' \
  && printf '%s' "$out" | grep -q '拥堵' \
  && env $ND_ENV IWINFO_SCAN_FILE="$ND_T/iwinfo.txt" sh tools/net-diag/net-diag.sh wifi-scan | grep -q 'Neighbor5G' \
  && ok "net-diag wifi-scan iw/iwinfo 解析+信道拥堵" || bad "net-diag wifi-scan"
! env $ND_ENV EXTRAS_DIR="$ND_T/no-extras" sh tools/net-diag/net-diag.sh nat >/dev/null 2>&1 \
  && env $ND_ENV EXTRAS_DIR="$ND_T/no-extras" sh tools/net-diag/net-diag.sh nat 2>&1 | grep -q '去软件包装' \
  && env $ND_ENV NET_DIAG_BIN="$ND_T/bin/net-diag-bin" sh tools/net-diag/net-diag.sh pppoe | grep -q 'fake-net-diag pppoe' \
  && ok "net-diag nat/pppoe 没装明说去软件包装/装了转调二进制" || bad "net-diag nat/pppoe"
grep -q 'net-monitor net-diag channel-scan' tools/web-ui/www/cgi-bin/api.sh \
  && grep -q 'network) echo "extras wifi-qr connections traffic-stats traffic-insight net-monitor net-diag' tools/web-ui/www/cgi-bin/api.sh \
  && grep -q 'wol|wifi-qr|net-diag|topology' tools/web-ui/www/cgi-bin/api.sh \
  && grep -q 'net-diag:dns-check|net-diag:dns-speed' tools/web-ui/www/cgi-bin/api.sh \
  && grep -q 'net-diag:multi-egress|net-diag:dhcp-scan|net-diag:ipv6-info|net-diag:wifi-scan|net-diag:nat|net-diag:pppoe' tools/web-ui/www/cgi-bin/api.sh \
  && grep -q 'net-diag:set-egress' tools/web-ui/www/cgi-bin/api.sh \
  && ok "net-diag api TOOL_IDS/network页/manual归类/白名单各op" || bad "net-diag api 接入"
grep -q '"net-diag":{fields:\[\["domain","fieldNdDomain"' tools/web-ui/www/index.html \
  && grep -q '\["prefix","fieldNdPrefix","number","24"\]' tools/web-ui/www/index.html \
  && grep -q '\["@subnet","ndSubnet"\]' tools/web-ui/www/index.html \
  && grep -q '"net-diag","channel-scan","ddns"' tools/web-ui/www/index.html \
  && grep -q '"tool-net-diag"' tools/web-ui/www/index.html \
  && grep -q '"tool-net-diag"' tools/web-ui/www/lang/en.json \
  && grep -q '"tool-net-diag"' tools/web-ui/www/lang/ja.json \
  && grep -q '"tool-net-diag"' tools/web-ui/www/lang/zh-TW.json \
  && grep -q '"ndSubnet"' tools/web-ui/www/lang/en.json \
  && grep -q '"ndSubnet"' tools/web-ui/www/lang/ja.json \
  && grep -q '"ndSubnet"' tools/web-ui/www/lang/zh-TW.json \
  && grep -q '"subnetBad"' tools/web-ui/www/lang/en.json \
  && grep -q '"subnetBad"' tools/web-ui/www/lang/ja.json \
  && grep -q '"subnetBad"' tools/web-ui/www/lang/zh-TW.json \
  && ok "net-diag 前端卡片/子网字段/network顺序/i18n四语键" || bad "net-diag 前端/i18n"
if command -v node >/dev/null 2>&1; then node - tools/web-ui/www/index.html <<'NODEEOF' && ok "net-diag 子网计算纯JS逻辑" || bad "net-diag 子网计算"
const fs=require('fs');const s=fs.readFileSync(process.argv[2],'utf8');
eval(s.match(/function subnetCalc[\s\S]*?\n}/)[0]);
const r=subnetCalc('192.168.31.1','24');
if(r.network!=='192.168.31.0'||r.broadcast!=='192.168.31.255'||r.first!=='192.168.31.1'||r.last!=='192.168.31.254'||r.mask!=='255.255.255.0'||r.count!==256)process.exit(1);
if(subnetCalc('10.0.0.5',30).network!=='10.0.0.4')process.exit(1);
if(subnetCalc('999.1.1.1',24)!==null||subnetCalc('1.2.3.4',33)!==null)process.exit(1);
NODEEOF
else grep -q 'function subnetCalc' tools/web-ui/www/index.html && ok "net-diag 子网计算(无node只查函数在)" || bad "net-diag 子网计算"; fi
grep -q '灵感来源' README.md \
  && grep -q 'Yumeyo23/NetInfoCheckerX](https://github.com/Yumeyo23/NetInfoCheckerX)' README.md \
  && grep -q '作者已允许复刻' README.md \
  && grep -q 'tools/net-diag/' docs/tools-status.md \
  && grep -q 'router-diag net-diag smartmontools' tools/extras/extras.sh \
  && ok "net-diag README灵感来源表链接/tools-status/Extras组件清单" || bad "net-diag 文档同步"
rm -rf "$ND_T"

# firmware-plus 固件交互地基
[ -f tools/firmware-plus/firmware-plus.sh ] && grep -q "confirm window" tools/firmware-plus/firmware-plus.sh && grep -q firmware-plus tools/web-ui/www/cgi-bin/api.sh && ok "firmware-plus 回滚/注册表/钩子" || bad "firmware-plus"


# Tailscale 合并到网络页:首页无卡(标题2处=真卡+占位卡)/路由器已运行进网络信息/已装无软件包链接/
# 未装有指引/unknown 占位不覆盖真数据/空结果不落缓存
[ "$(grep -c '<h3>Tailscale</h3>' tools/web-ui/www/index.html)" = "2" ] \
  && grep -q 'routerUptime' tools/web-ui/www/index.html \
  && grep -q '"routerUptime"' tools/web-ui/www/lang/en.json \
  && grep -q '"routerUptime"' tools/web-ui/www/lang/ja.json \
  && grep -q '"routerUptime"' tools/web-ui/www/lang/zh-TW.json \
  && grep -q 'tsInstallGuide' tools/web-ui/www/index.html \
  && grep -q '"tsInstallGuide"' tools/web-ui/www/lang/en.json \
  && grep -q '"tsInstallGuide"' tools/web-ui/www/lang/ja.json \
  && grep -q '"tsInstallGuide"' tools/web-ui/www/lang/zh-TW.json \
  && grep -q 'data-ts-use="ping"' tools/web-ui/www/index.html \
  && grep -q 'data-ts-use="routes"' tools/web-ui/www/index.html \
  && grep -q 'data-ts-use="exit-node"' tools/web-ui/www/index.html \
  && grep -q 'data-ts-use="exit-advertise"' tools/web-ui/www/index.html \
  && grep -q 'tsConsole' tools/web-ui/www/index.html \
  && grep -q "card_json='null'" tools/web-ui/www/cgi-bin/api.sh \
  && grep -q 'card_json_real' tools/web-ui/www/cgi-bin/api.sh \
  && ok "Tailscale 合并网络页/首页删卡/指引四语/占位不覆盖" || bad "Tailscale 合并网络页"
if command -v node >/dev/null 2>&1; then node - tools/web-ui/www/index.html <<'NODEEOF' && ok "Tailscale unknown 占位判定" || bad "Tailscale unknown 占位判定"
const fs=require('fs');const s=fs.readFileSync(process.argv[2],'utf8');
eval(s.match(/function tsReal[\s\S]*?\n}/)[0]);
if(!tsReal({form:'native'}))process.exit(1);
if(tsReal({form:'unknown'})||tsReal({})||tsReal(null)||tsReal(undefined))process.exit(1);
NODEEOF
else grep -q 'function tsReal' tools/web-ui/www/index.html && ok "Tailscale unknown 占位判定(无node只查函数在)" || bad "Tailscale unknown 占位判定"; fi

# Tailscale 卡回归:数据没回来显示加载/失败重试不误报没装不消失;
# 后端 {} 不拼非法 JSON;登录密码框短框不被 pw-wrap 撑满
grep -q 'function tsPlaceholderHtml' tools/web-ui/www/index.html \
  && grep -q 'if(!tsReal(ts))html=tsPlaceholderHtml(page);' tools/web-ui/www/index.html \
  && grep -q 'page==="network"&&!lastTools' tools/web-ui/www/index.html \
  && grep -q 'data-ts-retry' tools/web-ui/www/index.html \
  && grep -q 'toolsError\[page\]=(t&&t.error)||dict.requestFailed' tools/web-ui/www/index.html \
  && grep -q 'tsLoading' tools/web-ui/www/index.html \
  && grep -q '"tsLoading"' tools/web-ui/www/lang/en.json \
  && grep -q '"tsLoading"' tools/web-ui/www/lang/ja.json \
  && grep -q '"tsLoading"' tools/web-ui/www/lang/zh-TW.json \
  && grep -q '"tsRetry"' tools/web-ui/www/lang/en.json \
  && grep -q '"tsRetry"' tools/web-ui/www/lang/ja.json \
  && grep -q '"tsRetry"' tools/web-ui/www/lang/zh-TW.json \
  && grep -q "case \"\$card_json\" in ''|'{}') card_json='{\"form\":\"unknown\"}'" tools/web-ui/www/cgi-bin/api.sh \
  && grep -q '#login .pw-wrap{width:auto' tools/web-ui/www/index.html \
  && grep -q '#pw{flex:none;width:220px' tools/web-ui/www/index.html \
  && grep -q '.pw-wrap input{flex:1' tools/web-ui/www/index.html \
  && ok "Tailscale 占位卡/失败重试/非法JSON/登录密码框短框" || bad "Tailscale 占位卡/密码框回归"
if command -v node >/dev/null 2>&1; then node - tools/web-ui/www/index.html <<'NODEEOF' && ok "Tailscale 占位卡逻辑模拟" || bad "Tailscale 占位卡逻辑模拟"
const fs=require('fs');const s=fs.readFileSync(process.argv[2],'utf8');
const dict={form:'f',unknown:'u',tsLoginState:'l',tsLoading:'LOADING',tsLoadFailed:'FAILED',tsRetry:'RETRY','desc-tailscale':'d'};
const esc=x=>String(x??'');
let toolsError={};
eval(s.match(/function tsReal[\s\S]*?\n}/)[0]);
eval(s.match(/function tsPlaceholderHtml[\s\S]*?\n}/)[0]);
let h=tsPlaceholderHtml('network');
if(!h.includes('LOADING')||h.includes('data-ts-retry'))process.exit(1);
toolsError={network:'timeout'};
h=tsPlaceholderHtml('network');
if(!h.includes('FAILED')||!h.includes('data-ts-retry'))process.exit(1);
if(tsReal(null)||tsReal({})||tsReal({form:'unknown'}))process.exit(1);
if(!tsReal({form:'none'})||!tsReal({form:'native'}))process.exit(1);
NODEEOF
else grep -q 'function tsPlaceholderHtml' tools/web-ui/www/index.html && ok "Tailscale 占位卡逻辑(无node只查函数在)" || bad "Tailscale 占位卡逻辑"; fi

# 软件包显示名:全部包(含 tailscale)四语非空且不与二进制名完全相同
if command -v node >/dev/null 2>&1; then node - <<'NODEEOF' && ok "软件包显示名四语齐全不重二进制名" || bad "软件包显示名"
const fs=require('fs');
const s=fs.readFileSync('tools/web-ui/www/index.html','utf8');
const groups=eval(s.match(/const PKG_GROUPS=([\s\S]*?);\nconst PKG_PIN/)[1]);
const comps=groups.flatMap(g=>g[1]);
if(comps.length!==38)process.exit(1);
const binMap={transmission:'transmission-daemon',frp:'frpc','shadowsocks-rust':'sslocal',smartmontools:'smartctl','wireguard-tools':'wg'};
const zh={};for(const m of s.matchAll(/"pkgName-([\w-]+)":"([^"]*)"/g))zh[m[1]]=m[2];
const langs={zh};
for(const code of ['en','ja','zh-TW'])langs[code]=JSON.parse(fs.readFileSync('tools/web-ui/www/lang/'+code+'.json','utf8'));
for(const c of comps){
  const bin=binMap[c]||c;
  for(const code of ['zh','en','ja','zh-TW']){
    const name=code==='zh'?zh[c]:langs[code]['pkgName-'+c];
    if(!name||name===bin||name===c){console.error(code,c,name);process.exit(1);}
  }
}
if(!s.includes('function pkgDisplayName'))process.exit(1);
NODEEOF
else grep -q 'function pkgDisplayName' tools/web-ui/www/index.html && ok "软件包显示名(无node只查函数在)" || bad "软件包显示名"; fi

echo "selftest: $PASS passed, $FAIL failed"
[ "$FAIL" = "0" ]
