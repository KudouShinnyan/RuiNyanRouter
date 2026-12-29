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
# 模拟重启冲掉 /etc 后恢复
rm -f "$TMP/etc/dropbear/authorized_keys" "$TMP/etc/dropbear/dropbear_rsa_host_key"
check "restore-ssh 恢复" env ROUTER_SSH_DIR="$TMP/data/router-ssh" \
    SSH_AUTHORIZED_KEYS_TARGET="$TMP/etc/dropbear/authorized_keys" \
    SSH_HOSTKEY_TARGET_DIR="$TMP/etc/dropbear" \
    sh "$ROOT/tools/router-ssh/restore-ssh.sh"
[ -f "$TMP/etc/dropbear/authorized_keys" ] && ok "公钥已恢复" || bad "公钥已恢复"
[ -f "$TMP/etc/dropbear/dropbear_rsa_host_key" ] && ok "主机密钥已恢复" || bad "主机密钥已恢复"

echo "selftest: $PASS passed, $FAIL failed"
[ "$FAIL" = "0" ]
