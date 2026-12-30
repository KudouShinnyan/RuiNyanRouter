#!/bin/sh
# firmware-plus：借鉴 OpenWrt/Padavan/梅林/TP-Link/小米/华为交互的
# shell 地基（纯 shell、默认关、无常驻，cron tick 短跑）：
# 未保存变更+diff+限时确认回滚、声明式注册表、生命周期钩子、
# Addons 页签槽、生成配置三档、家长档案、安全体检、设备策略汇总、
# 备份三分离预览、访客规则校验、精选目录。占闪存几十 KB。
set -u
CMD="${1:-status}"; [ $# -gt 0 ] && shift
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
LOG_DIR="${RUINYAN_ROUTER_LOG:-/tmp/ruinyan-router}"
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
CONF="$CONFIG_DIR/firmware-plus.conf"
STAGE="$STATE_DIR/firmware-plus.stage"
SNAP="$STATE_DIR/firmware-plus.snapshot"
PENDING="$STATE_DIR/firmware-plus.pending"
HOOK_DIR="$CONFIG_DIR/hooks"
SLOT_DIR="$CONFIG_DIR/addons"
FRAG_DIR="$CONFIG_DIR/fragments"
PROFILE_DIR="$CONFIG_DIR/parental-profiles"
kv_get(){ [ -f "$1" ] && sed -n "s/^$2=//p" "$1"|tail -n1; }
cfg(){ v="$(kv_get "$CONF" "$1")"; [ -n "$v" ] && echo "$v" || echo "$2"; }
kv_set(){ mkdir -p "$(dirname "$1")"; t="$1.tmp.$$"; [ -f "$1" ] && grep -v "^$2=" "$1" >"$t" || :>"$t"; printf '%s=%s\n' "$2" "$3">>"$t"; chmod 600 "$t"; mv "$t" "$1"; }
enabled(){ [ "$(cfg enabled 0)" = 1 ]; }
need(){ enabled || { echo "firmware-plus 默认关，先 enable。"; exit 1; }; }
log(){ mkdir -p "$LOG_DIR"; printf '%s %s\n' "$(date '+%F %T')" "$1" >>"$LOG_DIR/firmware-plus.log"; }
valid_name(){ case "$1" in ''|*[!A-Za-z0-9_.-]*) return 1;; *) return 0;; esac; }
case "$CMD" in
 enable) kv_set "$CONF" enabled 1; mkdir -p "$HOOK_DIR" "$SLOT_DIR" "$FRAG_DIR" "$PROFILE_DIR"; echo "已启用 firmware-plus（钩子/槽位/片段/档案目录已建，默认无内容不执行）。";;
 disable) kv_set "$CONF" enabled 0; echo "已关闭（暂存/钩子保留不执行）。";;
 status)
  echo "enabled=$(cfg enabled 0)"
  echo "staged=$([ -s "$STAGE" ] && grep -c . "$STAGE" || echo 0)"
  echo "pending_confirm=$([ -f "$PENDING" ] && cat "$PENDING" || echo none)"
  echo "hooks=$(ls "$HOOK_DIR" 2>/dev/null | grep -c . || true) addons=$(ls "$SLOT_DIR" 2>/dev/null | grep -c . || true) profiles=$(ls "$PROFILE_DIR" 2>/dev/null | grep -c . || true)"
  echo "registry=$SELF_DIR/registry.tsv";;
 # --- 1/8 未保存变更：stage 攒批 -> diff -> apply(快照+90秒确认) -> confirm/revert，tick 超时自动回滚
 stage) need; valid_name "${1:-}" || { echo "键名不合法"; exit 2; }
  mkdir -p "$STATE_DIR"; kv_set "$STAGE" "$1" "${2:-}"; echo "已暂存 $1（未生效，diff 看变更，apply 应用）。";;
 diff) need; [ -s "$STAGE" ] || { echo "无未保存变更。"; exit 0; }
  while IFS='=' read -r k v; do old="$(kv_get "$CONFIG_DIR/staged-target.conf" "$k")"
   printf '%s: %s -> %s\n' "$k" "${old:-（空）}" "$v"; done <"$STAGE";;
 apply) need; [ -s "$STAGE" ] || { echo "无未保存变更。"; exit 0; }
  mkdir -p "$STATE_DIR"; cp "$CONFIG_DIR/staged-target.conf" "$SNAP" 2>/dev/null || :>"$SNAP"; chmod 600 "$SNAP"
  while IFS='=' read -r k v; do kv_set "$CONFIG_DIR/staged-target.conf" "$k" "$v"; done <"$STAGE"
  echo $(( $(date +%s) + 90 )) >"$PENDING"; log "apply staged, confirm window 90s"
  echo "已应用。90 秒内 confirm 确认，否则 tick 自动回滚。";;
 confirm) need; rm -f "$PENDING" "$STAGE"; echo "已确认，变更保留。";;
 revert) need; [ -f "$SNAP" ] && cp "$SNAP" "$CONFIG_DIR/staged-target.conf"; rm -f "$PENDING" "$STAGE"; echo "已回滚到应用前。";;
 tick) enabled || exit 0
  if [ -f "$PENDING" ] && [ "$(date +%s)" -gt "$(cat "$PENDING")" ]; then
   [ -f "$SNAP" ] && cp "$SNAP" "$CONFIG_DIR/staged-target.conf"; rm -f "$PENDING" "$STAGE"; log "confirm timeout, auto rollback"; fi;;
 # --- 2 声明式注册表：id 分类 order depends，depends 不满足标 hidden
 registry) need; while IFS='	' read -r id cat ord dep; do
   case "$id" in ''|'#'*) continue;; esac; vis=visible
   [ -n "$dep" ] && [ "$dep" != "-" ] && [ ! -e "$CONFIG_DIR/$dep.conf" ] && [ ! -d "$SELF_DIR/../$dep" ] && vis=hidden
   printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$cat" "$ord" "$dep" "$vis"; done <"$SELF_DIR/registry.tsv";;
 # --- 3 生命周期钩子：hooks/<event>.d/*.sh，事件白名单，超时 15s，日志
 hook-list) need; ls -R "$HOOK_DIR" 2>/dev/null || echo "无钩子。事件: boot wan-up wan-down firewall service usb ddns";;
 hook-run) need; case "${1:-}" in boot|wan-up|wan-down|firewall|service|usb|ddns) ;;
   *) echo "事件只认 boot/wan-up/wan-down/firewall/service/usb/ddns"; exit 2;; esac
  for h in "$HOOK_DIR/$1.d"/*.sh; do [ -f "$h" ] || continue
   log "hook $1 $h"; timeout -t 15 sh "$h" >>"$LOG_DIR/firmware-plus.log" 2>&1 || timeout 15 sh "$h" >>"$LOG_DIR/firmware-plus.log" 2>&1 || true; done
  echo "钩子 $1 已跑（无钩子则空跑），日志 firmware-plus.log。";;
 # --- 4 Addons 页签槽：addons/<包>.slot 内容 category=tools 等，卸载清槽
 slot-list) need; for f in "$SLOT_DIR"/*.slot; do [ -f "$f" ] && echo "$(basename "$f" .slot) $(cat "$f")"; done; echo "（空=无软件包挂页签）";;
 slot-set) need; valid_name "${1:-}" || exit 2; mkdir -p "$SLOT_DIR"; printf 'category=%s\n' "${2:-tools}" >"$SLOT_DIR/$1.slot"; echo "已挂 $1 到 ${2:-tools}。";;
 slot-remove) need; valid_name "${1:-}" || exit 2; rm -f "$SLOT_DIR/$1.slot"; echo "已清 $1 页签槽。";;
 # --- 5 生成配置三档：fragments/<名>.add 追加 / .conf 替换 / .postconf 改写说明，preview 只预览不写系统
 frag-preview) need; valid_name "${1:-}" || exit 2
  for ext in add conf postconf; do f="$FRAG_DIR/$1.$ext"
   [ -f "$f" ] && { echo "== $1.$ext =="; head -c 2000 "$f"; echo; }; done; echo "预览完，未写任何系统配置。";;
 # --- 7 家长档案：档案>多设备，工作日/周末分钟、就寝、暂停、奖励
 profile-add) need; valid_name "${1:-}" || exit 2; mkdir -p "$PROFILE_DIR"
  printf 'devices=%s\nweekday_min=%s\nweekend_min=%s\nbedtime=%s\npaused=0\nbonus_min=0\n' "${2:-}" "${3:-120}" "${4:-180}" "${5:-22:00}" >"$PROFILE_DIR/$1.profile"; chmod 600 "$PROFILE_DIR/$1.profile"
  echo "档案 $1 已建（设备 $2，工作日 $3 分/周末 $4 分，就寝 $5）。";;
 profile-list) need; for f in "$PROFILE_DIR"/*.profile; do [ -f "$f" ] && { echo "== $(basename "$f" .profile)"; cat "$f"; }; done; echo "（空=无档案）";;
 profile-pause) need; valid_name "${1:-}" || exit 2; kv_set "$PROFILE_DIR/$1.profile" paused "${2:-1}"; echo "档案 $1 paused=${2:-1}。";;
 profile-bonus) need; valid_name "${1:-}" || exit 2; kv_set "$PROFILE_DIR/$1.profile" bonus_min "${2:-10}"; echo "档案 $1 奖励 ${2:-10} 分钟（当天有效，tick 清零需配合家长控制）。";;
 # --- 9 安全体检清单（只读）
 health) need
  [ -f "$CONFIG_DIR/web-ui.conf" ] && echo "web-ui: 已设密码哈希（默认密码请自行确认已改）" || echo "web-ui: 未见配置"
  grep -qi upnp "$CONFIG_DIR"/*.conf 2>/dev/null && echo "UPnP: 有相关配置，去暴露审计看" || echo "UPnP: 未见开启配置"
  ss -tln 2>/dev/null | grep -q ':23 ' && echo "Telnet: 23 端口开着，建议关" || echo "Telnet: 未见 23 端口"
  echo "陌生设备: 去 lan-sentinel/设备页看；WPS/远程管理在官方界面确认。";;
 # --- 14 访客规则校验：时长预设+密码不得同主 WiFi（只校验不改无线）
 guest-check) need; case "${1:-}" in 4h|1d|permanent) ;; *) echo "时长只认 4h/1d/permanent"; exit 2;; esac
  [ -n "${2:-}" ] && [ "$2" = "${3:-}" ] && { echo "访客密码不能和主 WiFi 相同。"; exit 1; }
  echo "访客规则 ok：时长 $1，到期自动关由 guest-ssid 定时执行。";;
 # --- 15 设备策略汇总（只读聚合各工具配置存在性）
 policy) need; for t in vpn-client clash-card dns-filter qos parental-control mac-filter; do
   echo "$t: $([ -f "$CONFIG_DIR/$t.conf" ] && echo 有配置 || echo 无配置)"; done;;
 # --- 16 备份三分离预览：设置/钩子/插件设置分别列，敏感排除
 backup-preview) need; echo "[settings]"; ls "$CONFIG_DIR"/*.conf 2>/dev/null | grep -v -i 'token\|pass\|cookie\|secret\|notify\|web-ui' || true
  echo "[hooks]"; ls -R "$HOOK_DIR" 2>/dev/null || true; echo "[addons]"; ls "$SLOT_DIR" 2>/dev/null || true
  echo "预览完。真备份走 config-backup/git-sync，敏感文件不进包。";;
 # --- 18 拦截统计（读 dns-filter 日志粗计数）
 intercept-stats) need; f="$LOG_DIR/dns-filter.log"
  [ -f "$f" ] && { echo "dns-filter 日志行数: $(grep -c . "$f")"; tail -n 20 "$f"; } || echo "无 dns-filter 日志（未启用或无拦截）。";;
 # --- 19 精选目录
 catalog) need; cat "$SELF_DIR/registry.tsv";;
 logs) tail -n 50 "$LOG_DIR/firmware-plus.log" 2>/dev/null || echo "无日志。";;
 *) echo "用法: firmware-plus.sh enable|disable|status|stage|diff|apply|confirm|revert|registry|hook-list|hook-run|slot-list|frag-preview|profile-add|profile-list|health|guest-check|policy|backup-preview|intercept-stats|catalog|logs"; exit 2;;
esac
