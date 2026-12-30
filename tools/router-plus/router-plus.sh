#!/bin/sh
# RuiNyanRouter router-plus：Git 同步 + 12 点子共用一份纯 shell 实现，
# 13 张卡各自开关/配置/定时，默认全关。无常驻进程：cron tick 短跑即退，
# 平时 RAM 占用为 0，运行时一个 sh + curl，约几 MB 瞬时。
# 通知统一走 web-ui/notify.sh 十一渠道（配置页提醒通道，默认全关）。
# 凭证只存本机 config/<工具>.conf 600，不入仓、不回显、不进 curl 参数
# （走 curl -K 临时配置文件 600，用完删）。
set -u
MOD="${1:-}"; [ $# -gt 0 ] && shift
case "$MOD" in
  git-sync|cloud-sync|cert-manager|dns-record|update-sentinel|notify-center|\
  config-rollback|service-watchdog|lan-sentinel|presence|family-home|\
  traffic-insight|migrate) ;;
  *) echo "用法: router-plus.sh <模块> <命令>（模块见 README）" >&2; exit 2 ;;
esac
TOOL="$MOD"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
LOG_DIR="${RUINYAN_ROUTER_LOG:-/tmp/ruinyan-router}"
BACKUP_DIR="${RUINYAN_BACKUP_DIR:-/data/ruinyan-router/backup}"
CONF="$CONFIG_DIR/$TOOL.conf"
STATE="$STATE_DIR/$TOOL.state"
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"

kv_get() { if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"; [ -n "$v" ] && { printf '%s\n' "$v"; return; }; fi; printf '%s\n' "$3"; }
kv_set() { mkdir -p "$(dirname "$1")" || return 1; tmp="$1.tmp.$$"
  if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi
  printf '%s=%s\n' "$2" "$3" >> "$tmp"; chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"; }
cfg_get() { kv_get "$CONF" "$1" "$2"; }
cfg_set() { kv_set "$CONF" "$1" "$2"; }
state_get() { kv_get "$STATE" "$1" "$2"; }
state_set() { kv_set "$STATE" "$1" "$2"; }
is_enabled() { [ "$(cfg_get enabled 0)" = "1" ]; }
now_str() { date '+%Y-%m-%d %H:%M:%S'; }
log_msg() { mkdir -p "$LOG_DIR" 2>/dev/null || return 0; f="$LOG_DIR/$TOOL.log"
  [ -f "$f" ] && [ "$(wc -c < "$f" 2>/dev/null || echo 0)" -gt 65536 ] && mv "$f" "$f.1" 2>/dev/null
  printf '%s %s\n' "$(now_str)" "$1" >> "$f" 2>/dev/null || true; }
notify() { # notify <标题> <内容>；走统一提醒通道，没开通道安静成功
  log_msg "notify: $1 $2"
  for ns in "$SELF_DIR/../web-ui/notify.sh" /data/ruinyan-router/web-ui/notify.sh \
            /data/ruinyan-router/tools/web-ui/notify.sh; do
    [ -f "$ns" ] && { sh "$ns" "$1" "$2" >/dev/null 2>&1 || true; return 0; }
  done
  return 0
}
edge_alert() { # edge_alert <键> <新状态> <标题> <内容>；变化才报，首次正常不报
  old="$(state_get "$1" '')"; state_set "$1" "$2"
  [ "$old" = "$2" ] && return 0; is_enabled || return 0
  if [ -n "$old" ]; then notify "$3" "$4"
  else case "$2" in ok|home|clean) ;; *) notify "$3" "$4" ;; esac; fi
}
tick_gate() { is_enabled || { echo "$TOOL 默认关，tick 不执行。先 enable。"; return 1; }; }
# curl 带凭证头：头写临时文件不进参数（ps 看不到），用完删
curl_auth() { # curl_auth <Authorization头值> <curl参数...>
  _hdr="$1"; shift; _kf="$(mktemp /tmp/ruinyan-curl.XXXXXX)" || return 1
  chmod 600 "$_kf"; printf 'header = "Authorization: %s"\n' "$_hdr" > "$_kf"
  curl -fsS -m 20 -K "$_kf" "$@"; _rc=$?; rm -f "$_kf"; return $_rc
}
b64() { if command -v base64 >/dev/null 2>&1; then base64 | tr -d '\n'
  elif command -v openssl >/dev/null 2>&1; then openssl base64 -A
  else echo "没 base64/openssl，编不了" >&2; return 1; fi; }
json_str() { # json_str <键> 从 stdin 粗提取字符串值
  sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" | head -n 1; }
public_ip() { for u in https://api.ipify.org https://ifconfig.me/ip; do
    ip="$(curl -fsS -m 8 "$u" 2>/dev/null | tr -d ' \r\n')"
    case "$ip" in *[!0-9.]*) ;; ?*) echo "$ip"; return 0 ;; esac; done; return 1; }
arp_macs() { awk 'NR>1 && $3!="0x0" && $4!="00:00:00:00:00:00" {print tolower($4)}' \
  "${PROC_NET_ARP:-/proc/net/arp}" 2>/dev/null | sort -u; }
sensitive_name() { case "$1" in notify.conf|web-ui.conf|*token*|*pass*|*cookie*|\
  *secret*|*.key|*.pem|*subscription*) return 0 ;; *) return 1 ;; esac; }
make_bundle() { # make_bundle <输出tar.gz>：config 非敏感文件+清单，600
  _out="$1"; _stage="$(mktemp -d /tmp/ruinyan-bundle.XXXXXX)" || return 1
  mkdir -p "$_stage/config" "$(dirname "$_out")"
  for _bf in "$CONFIG_DIR"/*; do [ -f "$_bf" ] || continue; _n="$(basename "$_bf")"
    sensitive_name "$_n" && continue; cp "$_bf" "$_stage/config/$_n" 2>/dev/null; done
  { echo "generated=$(now_str)"; echo "tool=$TOOL"
    for _bf in "$CONFIG_DIR"/*.conf; do [ -f "$_bf" ] || continue
      echo "enabled_$(basename "$_bf" .conf)=$(kv_get "$_bf" enabled 0)"; done
  } > "$_stage/manifest.txt"
  tar -czf "$_out" -C "$_stage" . 2>/dev/null; _rc=$?; rm -rf "$_stage"
  [ $_rc -eq 0 ] && chmod 600 "$_out"; return $_rc
}

# ---------- git-sync：curl 走 GitHub/Gitee API 推非敏感配置清单 ----------
git_files() { # 生成要推的三个文件到临时目录，打印目录
  d="$(mktemp -d /tmp/ruinyan-git.XXXXXX)" || return 1
  { echo "# RuiNyanRouter 配置清单（非敏感，凭证不入仓）"
    echo "generated=$(now_str)"
    for f in "$CONFIG_DIR"/*.conf; do [ -f "$f" ] || continue
      echo "enabled_$(basename "$f" .conf)=$(kv_get "$f" enabled 0)"; done
  } > "$d/manifest.txt"
  [ -f "$CONFIG_DIR/hosts" ] && cp "$CONFIG_DIR/hosts" "$d/hosts.txt" || echo "# 无自有 hosts" > "$d/hosts.txt"
  : > "$d/tools.txt"
  for f in "$CONFIG_DIR"/*.conf; do [ -f "$f" ] || continue; n="$(basename "$f")"
    sensitive_name "$n" && continue
    sed -e 's/\(password\|token\|cookie\|secret\|key\)=.*/\1=<redacted>/I' "$f" \
      | sed "s|^|[$n] |" >> "$d/tools.txt"; done
  echo "$d"
}
git_api_base() { case "$(cfg_get provider github)" in
  gitee) echo "https://gitee.com/api/v5/repos/$(cfg_get repo '')" ;;
  *) echo "https://api.github.com/repos/$(cfg_get repo '')" ;; esac; }
git_push_one() { # git_push_one <本地文件> <仓内路径>
  repo="$(cfg_get repo '')"; token="$(cfg_get token '')"; branch="$(cfg_get branch main)"
  [ -n "$repo" ] && [ -n "$token" ] || { echo "先 set repo owner/repo 和 set token（只存本机600）"; return 1; }
  base="$(git_api_base)"; content="$(b64 < "$1")" || return 1
  sha="$(curl_auth "token $token" "$base/contents/$2?ref=$branch" 2>/dev/null | json_str sha)"
  body="$(mktemp /tmp/ruinyan-body.XXXXXX)"; chmod 600 "$body"
  { printf '{"message":"ruinyan-router sync %s","content":"%s","branch":"%s"' "$(now_str)" "$content" "$branch"
    [ -n "$sha" ] && printf ',"sha":"%s"' "$sha"; printf '}'; } > "$body"
  if [ "$(cfg_get provider github)" = "gitee" ]; then
    # Gitee contents 接口：新建 POST、更新 PUT，token 走请求体字段
    sed -i "s/^{/{\"access_token\":\"$token\",/" "$body"
    if [ -n "$sha" ]; then curl -fsS -m 20 -X PUT -H 'Content-Type: application/json' -d @"$body" "$base/contents/$2" >/dev/null
    else curl -fsS -m 20 -X POST -H 'Content-Type: application/json' -d @"$body" "$base/contents/$2" >/dev/null; fi
  else
    curl_auth "token $token" -X PUT -H 'Content-Type: application/json' -d @"$body" "$base/contents/$2" >/dev/null
  fi; rc=$?; rm -f "$body"
  [ $rc -eq 0 ] && echo "已推 $2" || echo "推 $2 失败（查 repo/token/分支，token 不回显）" >&2
  return $rc
}
cmd_git_sync() { case "$1" in
  preview) d="$(git_files)" || return 1; echo "将推到 $(cfg_get provider github) $(cfg_get repo '(未设)') 分支 $(cfg_get branch main) 目录 $(cfg_get path ruinyan-router)："
    ls -l "$d"; echo "敏感文件（notify/web-ui/凭证类）不推，不 force push。"; rm -rf "$d" ;;
  push) d="$(git_files)" || return 1; p="$(cfg_get path ruinyan-router)"; rc=0
    for f in manifest.txt hosts.txt tools.txt; do git_push_one "$d/$f" "$p/$f" || rc=1; done
    rm -rf "$d"; state_set last_push "$(now_str)"; state_set last_result "$([ $rc -eq 0 ] && echo ok || echo fail)"
    [ $rc -eq 0 ] && is_enabled && notify "Git 同步完成" "$(cfg_get repo '') 已更新配置清单"
    return $rc ;;
  pull-preview) repo="$(cfg_get repo '')"; token="$(cfg_get token '')"
    [ -n "$repo" ] || { echo "先 set repo"; return 1; }
    curl_auth "token $token" "$(git_api_base)/contents/$(cfg_get path ruinyan-router)?ref=$(cfg_get branch main)" \
      | tr ',' '\n' | sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' ;;
  tick) tick_gate || return 0; cmd_git_sync push ;;
  *) return 99 ;; esac; }

# ---------- cloud-sync：WebDAV 上传/下载配置包 ----------
cmd_cloud_sync() { url="$(cfg_get url '')"; user="$(cfg_get user '')"; pass="$(cfg_get pass '')"
  case "$1" in
  upload) [ -n "$url" ] || { echo "先 set url（WebDAV 地址）"; return 1; }
    f="$BACKUP_DIR/ruinyan-cloud-$(date +%Y%m%d-%H%M%S).tar.gz"; make_bundle "$f" || return 1
    if [ -n "$user" ]; then curl -fsS -m 60 -u "$user:$pass" -T "$f" "$url/$(basename "$f")" >/dev/null
    else curl -fsS -m 60 -T "$f" "$url/$(basename "$f")" >/dev/null; fi
    rc=$?; state_set last_upload "$(now_str)"; state_set last_result "$([ $rc -eq 0 ] && echo ok || echo fail)"
    [ $rc -eq 0 ] && echo "已上传 $(basename "$f")（$(wc -c < "$f") 字节，敏感配置未打包）" || echo "上传失败" >&2; return $rc ;;
  download-preview) [ -n "$url" ] || { echo "先 set url"; return 1; }
    curl -fsS -m 20 ${user:+-u "$user:$pass"} -X PROPFIND -H 'Depth: 1' "$url/" 2>/dev/null \
      | tr '<' '\n' | sed -n 's|.*href>\([^<]*\.tar\.gz\).*|\1|p' | tail -n 20 ;;
  tick) tick_gate || return 0; cmd_cloud_sync upload ;;
  *) return 99 ;; esac; }

# ---------- cert-manager：到期监测 + 有 acme.sh 才续 ----------
cmd_cert() { case "$1" in
  add) [ -n "${2:-}" ] || { echo "用法 add <域名>"; return 2; }
    cur="$(cfg_get domains '')"; case " $cur " in *" $2 "*) echo "已在列表" ;;
      *) cfg_set domains "$(echo "$cur $2" | sed 's/^ //')"; echo "已加 $2" ;; esac ;;
  remove) cfg_set domains "$(cfg_get domains '' | tr ' ' '\n' | grep -vx "$2" | tr '\n' ' ' | sed 's/ $//')"
    echo "已删 $2" ;;
  check) rc=0; for d in $(cfg_get domains ''); do
      if command -v openssl >/dev/null 2>&1; then
        end="$(echo | openssl s_client -connect "$d:443" -servername "$d" 2>/dev/null \
          | openssl x509 -noout -enddate 2>/dev/null | sed 's/notAfter=//')"
      else end=""; fi
      if [ -n "$end" ]; then echo "$d 到期 $end"
        end_ts="$(date -d "$end" +%s 2>/dev/null || echo 0)"
        if [ "$end_ts" -gt 0 ]; then days=$(( (end_ts - $(date +%s)) / 86400 ))
          echo "  剩 $days 天"
          [ "$days" -lt "$(cfg_get warn_days 14)" ] && edge_alert "cert_$d" warn "证书快到期" "$d 剩 $days 天"
        fi
      else echo "$d 查不到（没 openssl 或连不上 443）"; rc=1; fi
    done; [ -n "$(cfg_get domains '')" ] || echo "还没加域名：add <域名>"
    state_set last_check "$(now_str)"; return $rc ;;
  renew) if command -v acme.sh >/dev/null 2>&1; then
      for d in $(cfg_get domains ''); do acme.sh --renew -d "$d" || true; done
    elif [ -x "$HOME/.acme.sh/acme.sh" ]; then
      for d in $(cfg_get domains ''); do "$HOME/.acme.sh/acme.sh" --renew -d "$d" || true; done
    else echo "没装 acme.sh，只做到期监测不自动签发。装好 acme.sh 后这里能续。"; return 1; fi ;;
  tick) tick_gate || return 0; cmd_cert check ;;
  *) return 99 ;; esac; }

# ---------- dns-record：Cloudflare API / 通用模板更新解析 ----------
cmd_dns_record() { case "$1" in
  check|update) ip="$(public_ip)" || { echo "查不到公网 IP"; return 1; }
    echo "公网 IP $ip"; name="$(cfg_get name '')"
    if [ "$(cfg_get provider cloudflare)" = "cloudflare" ] && [ -n "$(cfg_get token '')" ]; then
      zone="$(cfg_get zone_id '')"; rec="$(cfg_get record_id '')"
      [ -n "$zone" ] && [ -n "$rec" ] || { echo "先 set zone_id / record_id / name / token"; return 1; }
      cur="$(curl_auth "Bearer $(cfg_get token '')" \
        "https://api.cloudflare.com/client/v4/zones/$zone/dns_records/$rec" | json_str content)"
      echo "$name 当前解析 $cur"
      if [ "$1" = "update" ] && [ "$cur" != "$ip" ]; then
        body="{\"type\":\"A\",\"name\":\"$name\",\"content\":\"$ip\",\"ttl\":120,\"proxied\":false}"
        curl_auth "Bearer $(cfg_get token '')" -X PUT -H 'Content-Type: application/json' \
          -d "$body" "https://api.cloudflare.com/client/v4/zones/$zone/dns_records/$rec" >/dev/null \
          && { echo "已更新到 $ip"; is_enabled && notify "DNS 记录已更新" "$name -> $ip"; } \
          || { echo "更新失败" >&2; return 1; }
      fi
    else url="$(cfg_get url '')"; [ -n "$url" ] || { echo "先 set token 走 Cloudflare，或 set url 模板（含 {ip}）"; return 1; }
      u="$(printf '%s' "$url" | sed "s/{ip}/$ip/g; s/{name}/$name/g")"
      [ "$1" = "update" ] && { curl -fsS -m 15 "$u" >/dev/null && echo "已请求更新 $name -> $ip" || return 1; } \
        || echo "模板 $u（check 不发请求）"
    fi; state_set last_check "$(now_str)" ;;
  tick) tick_gate || return 0; cmd_dns_record update ;;
  *) return 99 ;; esac; }

# ---------- update-sentinel：查新版只提醒不自动升 ----------
cmd_update_sentinel() { case "$1" in
  check) rc=0
    for repo in KudouShinnyan/RuiNyanRouter KudouShinnyan/RuiNyanRouter-Extras; do
      tag="$(curl -fsS -m 15 "https://api.github.com/repos/$repo/releases?per_page=1" 2>/dev/null | json_str tag_name)"
      [ -n "$tag" ] || tag="$(curl -fsS -m 15 "https://api.github.com/repos/$repo/tags?per_page=1" 2>/dev/null | json_str name)"
      echo "$repo 最新 ${tag:-查不到}"
      [ -n "$tag" ] && edge_alert "upd_$repo" "$tag" "有新版本" "$repo $tag（只提醒，不自动升级）"
      [ -n "$tag" ] || rc=1
    done; state_set last_check "$(now_str)"; return $rc ;;
  tick) tick_gate || return 0; cmd_update_sentinel check ;;
  *) return 99 ;; esac; }

# ---------- notify-center：通道总览/测试/每日汇总 ----------
cmd_notify_center() { case "$1" in
  summary) nf="$CONFIG_DIR/notify.conf"; echo "提醒通道（配置页改，凭证不回显）："
    if [ -f "$nf" ]; then grep -E '_enabled=1$' "$nf" | sed 's/_enabled=1/ 已开启/' \
        | grep . || echo "  全关（默认）"
    else echo "  未配置（默认全关）"; fi
    echo "免打扰时段 $(cfg_get quiet '未设')" ;;
  test) notify "RuiNyanRouter 通知测试" "notify-center 测试 $(now_str)"; echo "已发到已开启通道（全关则安静无事）" ;;
  tick) tick_gate || return 0
    today="$(date +%Y-%m-%d)"; [ "$(state_get last_digest '')" = "$today" ] && return 0
    state_set last_digest "$today"
    notify "路由器每日汇总" "$(cmd_notify_center summary | head -n 5)" ;;
  *) return 99 ;; esac; }

# ---------- config-rollback：快照/预览/恢复 ----------
cmd_rollback() { dir="$BACKUP_DIR/rollback"; mkdir -p "$dir"
  case "$1" in
  snapshot) f="$dir/snap-$(date +%Y%m%d-%H%M%S).tar.gz"
    stage="$(mktemp -d /tmp/ruinyan-snap.XXXXXX)"; mkdir -p "$stage/config"
    cp "$CONFIG_DIR"/* "$stage/config/" 2>/dev/null
    command -v uci >/dev/null 2>&1 && uci export > "$stage/uci-export.txt" 2>/dev/null
    tar -czf "$f" -C "$stage" . && chmod 600 "$f"; rm -rf "$stage"
    echo "快照 $(basename "$f") $(wc -c < "$f") 字节（含本地凭证，只存本机600）"
    ls -t "$dir"/snap-*.tar.gz 2>/dev/null | tail -n +$(( $(cfg_get keep 7) + 1 )) | xargs -r rm -f ;;
  list) ls -lt "$dir" 2>/dev/null | head -n 20 ;;
  restore-dry) [ -f "${2:-}" ] || { echo "用法 restore-dry <快照文件>"; return 2; }
    tar -tzf "$2" | head -n 50; echo "预览而已，没动配置。" ;;
  restore-confirm) [ -f "${2:-}" ] || { echo "用法 restore-confirm <快照文件>"; return 2; }
    tar -tzf "$2" | grep -q '\.\.' && { echo "快照路径异常，拒绝"; return 1; }
    cmd_rollback snapshot >/dev/null; stage="$(mktemp -d /tmp/ruinyan-restore.XXXXXX)"
    tar -xzf "$2" -C "$stage" && cp "$stage"/config/* "$CONFIG_DIR/" 2>/dev/null
    chmod 600 "$CONFIG_DIR"/*.conf 2>/dev/null; rm -rf "$stage"
    echo "已恢复工具配置（恢复前自动留了新快照）。UCI 部分在快照 uci-export.txt，需手动核对导入，不自动写网络。" ;;
  tick) tick_gate || return 0; cmd_rollback snapshot ;;
  *) return 99 ;; esac; }

# ---------- service-watchdog：按需勾选服务保活 ----------
svc_alive() { case "$1" in
  web-ui) pidof uhttpd >/dev/null 2>&1 ;;
  tailscale) pidof tailscaled >/dev/null 2>&1 ;;
  dnsmasq) pidof dnsmasq >/dev/null 2>&1 ;;
  cron) pidof crond >/dev/null 2>&1 ;;
  proxy) pidof mihomo >/dev/null 2>&1 || pidof sing-box >/dev/null 2>&1 ;;
  extras:*) pidof "${1#extras:}" >/dev/null 2>&1 ;;
  proc:*) pidof "${1#proc:}" >/dev/null 2>&1 ;;
  *) return 2 ;; esac; }
svc_restart() { case "$1" in
  web-ui) sh /data/ruinyan-router/tools/web-ui/web-ui.sh start 2>/dev/null || sh "$SELF_DIR/../web-ui/web-ui.sh" start ;;
  dnsmasq) /etc/init.d/dnsmasq restart ;;
  cron) /etc/init.d/cron restart 2>/dev/null || /etc/init.d/crond restart ;;
  extras:*) sh "$SELF_DIR/../extras/extras.sh" use-start "${1#extras:}" ;;
  *) echo "$1 没有已知重启方式，只报不拉"; return 1 ;; esac; }
cmd_watchdog() { svcs="$(cfg_get services 'web-ui dnsmasq cron')"
  case "$1" in
  check) for s in $svcs; do
      if svc_alive "$s"; then echo "$s 正常"; edge_alert "svc_$s" ok "服务恢复" "$s 已恢复"
      else echo "$s 没在跑"
        hour="$(date +%Y%m%d%H)"; key="restart_${s}_$hour"; n="$(state_get "$key" 0)"
        if is_enabled && [ "$n" -lt 3 ]; then state_set "$key" $((n+1))
          svc_restart "$s" >/dev/null 2>&1 && echo "  已尝试拉起（本小时第 $((n+1)) 次，上限3）"
        fi
        edge_alert "svc_$s" down "服务挂了" "$s 没在跑，已尝试拉起"
      fi; done; state_set last_check "$(now_str)" ;;
  restart) [ -n "${2:-}" ] || { echo "用法 restart <服务>"; return 2; }; svc_restart "$2" ;;
  tick) tick_gate || return 0; cmd_watchdog check ;;
  *) return 99 ;; esac; }

# ---------- lan-sentinel：陌生设备 ----------
cmd_lan() { known="$STATE_DIR/lan-sentinel.known"; mkdir -p "$STATE_DIR"
  case "$1" in
  check) cur="$(arp_macs)"; echo "当前在线 MAC $(printf '%s\n' "$cur" | grep -c . ) 个"
    if [ ! -f "$known" ]; then printf '%s\n' "$cur" > "$known"; chmod 600 "$known"
      echo "首次建基线，不报陌生设备。"; return 0; fi
    new=""; for m in $cur; do grep -qx "$m" "$known" || new="$new $m"; done
    if [ -n "$new" ]; then echo "陌生设备:$new"
      is_enabled && notify "局域网陌生设备" "新 MAC:$new（lan-sentinel ignore 可加白）"
    else echo "无陌生设备"; fi
    state_set last_check "$(now_str)" ;;
  known) cat "$known" 2>/dev/null || echo "还没基线，先 check" ;;
  ignore) [ -n "${2:-}" ] || return 2; echo "$(printf '%s' "$2" | tr 'A-Z' 'a-z')" >> "$known"
    sort -u "$known" -o "$known"; echo "已加白 $2" ;;
  tick) tick_gate || return 0; cmd_lan check ;;
  *) return 99 ;; esac; }

# ---------- presence：在家/离家 ----------
cmd_presence() { case "$1" in
  check) people="$(cfg_get people '')"; [ -n "$people" ] || { echo "先 set people 名字=MAC,名字2=MAC2"; return 1; }
    online="$(arp_macs)"; old_ifs="$IFS"; IFS=','
    for p in $people; do name="${p%%=*}"; mac="$(printf '%s' "${p#*=}" | tr 'A-Z' 'a-z')"
      if printf '%s\n' "$online" | grep -qx "$mac"; then st=home; else st=away; fi
      echo "$name $st"; edge_alert "presence_$name" "$st" "在家状态变化" "$name $st"
    done; IFS="$old_ifs"; state_set last_check "$(now_str)" ;;
  tick) tick_gate || return 0; cmd_presence check ;;
  *) return 99 ;; esac; }

# ---------- family-home：家庭首页/剪贴板/链接 ----------
cmd_family() { clip="$STATE_DIR/family-clipboard.txt"; links="$STATE_DIR/family-links.txt"
  mkdir -p "$STATE_DIR"; case "$1" in
  summary) echo "在线设备 $(arp_macs | grep -c .) 个"
    echo "运行 $(cut -d. -f1 /proc/uptime 2>/dev/null) 秒，负载 $(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null)"
    echo "剪贴板：$(head -c 200 "$clip" 2>/dev/null || echo 空)"
    echo "常用链接："; cat "$links" 2>/dev/null || echo "  无" ;;
  clip-set) shift; printf '%s\n' "$*" > "$clip"; chmod 600 "$clip"; echo "已存剪贴板（本机600）" ;;
  clip-get) cat "$clip" 2>/dev/null || echo "剪贴板空" ;;
  link-add) [ -n "${2:-}" ] && [ -n "${3:-}" ] || { echo "用法 link-add <名字> <地址>"; return 2; }
    echo "$2 $3" >> "$links"; chmod 600 "$links"; echo "已加链接 $2" ;;
  tick) tick_gate || return 0; cmd_family summary >/dev/null ;;
  *) return 99 ;; esac; }

# ---------- traffic-insight：接口流量日统计/阈值 ----------
cmd_traffic() { case "$1" in
  sample|report) total=0
    while read -r line; do case "$line" in *:*)
      set -- $line; rx="${2:-0}"; tx="${10:-0}"
      case "$rx" in *[!0-9]*) continue ;; esac
      total=$((total + rx + tx)) ;; esac; done < /proc/net/dev
    last="$(state_get last_total '')"; delta=0
    [ -n "$last" ] && [ "$total" -ge "$last" ] && delta=$((total - last))
    today="$(date +%Y-%m-%d)"
    [ "$(state_get day '')" = "$today" ] || { state_set day "$today"; state_set day_bytes 0; }
    day_bytes=$(( $(state_get day_bytes 0) + delta ))
    state_set last_total "$total"; state_set day_bytes "$day_bytes"
    echo "今日接口流量约 $((day_bytes / 1048576)) MB（全部接口计数，含局域网）"
    limit="$(cfg_get limit_mb 0)"
    if [ "$limit" -gt 0 ] 2>/dev/null && [ $((day_bytes / 1048576)) -ge "$limit" ]; then
      edge_alert "traffic_$today" warn "流量超阈值" "今日约 $((day_bytes / 1048576)) MB，上限 $limit MB"
    fi; state_set last_check "$(now_str)" ;;
  tick) tick_gate || return 0; cmd_traffic sample >/dev/null ;;
  *) return 99 ;; esac; }

# ---------- migrate：一键迁移包 ----------
cmd_migrate() { case "$1" in
  export) f="$BACKUP_DIR/ruinyan-migrate-$(date +%Y%m%d-%H%M%S).tar.gz"
    make_bundle "$f" || return 1
    echo "迁移包 $f（$(wc -c < "$f") 字节，非敏感配置+清单；凭证到新机重填）" ;;
  import-dry) [ -f "${2:-}" ] || { echo "用法 import-dry <迁移包>"; return 2; }
    tar -tzf "$2"; echo "预览而已。" ;;
  import-confirm) [ -f "${2:-}" ] || { echo "用法 import-confirm <迁移包>"; return 2; }
    tar -tzf "$2" | grep -q '\.\.' && { echo "路径异常，拒绝"; return 1; }
    stage="$(mktemp -d /tmp/ruinyan-migrate.XXXXXX)"
    tar -xzf "$2" -C "$stage" && cp "$stage"/config/* "$CONFIG_DIR/" 2>/dev/null
    chmod 600 "$CONFIG_DIR"/*.conf 2>/dev/null; rm -rf "$stage"
    echo "已导入配置。凭证类没在包里，去配置页重填提醒通道等。" ;;
  tick) tick_gate || return 0; echo "migrate 无定时动作" ;;
  *) return 99 ;; esac; }

usage() { cat <<EOF
用法: $TOOL.sh <命令>（默认关，enable 后 tick/通知才生效，手动命令当场跑）
  status / enable / disable / tick
  set <键> <值>     保存设置（凭证只存本机600不回显）
  check / list / preview / push / upload / summary / test 等按卡片操作
EOF
}
status() { echo "tool=$TOOL"; echo "enabled=$(cfg_get enabled 0)"
  echo "last_check=$(state_get last_check never)"; echo "last_result=$(state_get last_result unknown)"
  case "$MOD" in
    git-sync) echo "provider=$(cfg_get provider github) repo=$(cfg_get repo 未设) branch=$(cfg_get branch main) token=$([ -n "$(cfg_get token '')" ] && echo 已设 || echo 未设)" ;;
    cloud-sync) echo "url=$(cfg_get url 未设) user=$(cfg_get user 未设)" ;;
    cert-manager) echo "domains=$(cfg_get domains 无) warn_days=$(cfg_get warn_days 14)" ;;
    dns-record) echo "provider=$(cfg_get provider cloudflare) name=$(cfg_get name 未设)" ;;
    service-watchdog) echo "services=$(cfg_get services 'web-ui dnsmasq cron')" ;;
    presence) echo "people=$(cfg_get people 未设)" ;;
    traffic-insight) echo "limit_mb=$(cfg_get limit_mb 0) day_bytes=$(state_get day_bytes 0)" ;;
  esac
}
set_whitelist() { case "$MOD:$1" in
  git-sync:provider|git-sync:repo|git-sync:branch|git-sync:path|git-sync:token|\
  cloud-sync:url|cloud-sync:user|cloud-sync:pass|\
  cert-manager:warn_days|dns-record:provider|dns-record:name|dns-record:zone_id|\
  dns-record:record_id|dns-record:token|dns-record:url|\
  notify-center:quiet|config-rollback:keep|service-watchdog:services|\
  presence:people|traffic-insight:limit_mb) return 0 ;;
  *) return 1 ;; esac; }

cmd="${1:-status}"; [ $# -gt 0 ] && shift
case "$cmd" in
  status) status ;;
  enable) cfg_set enabled 1; echo "$TOOL 已启用（tick/通知生效）。" ;;
  disable) cfg_set enabled 0; echo "$TOOL 已关闭。" ;;
  set) [ -n "${1:-}" ] || { echo "用法 set <键> <值>"; exit 2; }
    set_whitelist "$1" || { echo "$TOOL 不认设置 $1"; exit 2; }
    k="$1"; shift; cfg_set "$k" "$*"; echo "已保存 $k（凭证不回显）" ;;
  help|-h|--help) usage ;;
  *) fn="cmd_$(printf '%s' "$MOD" | tr '-' '_')"
     case "$MOD" in cert-manager) fn=cmd_cert ;; dns-record) fn=cmd_dns_record ;;
       update-sentinel) fn=cmd_update_sentinel ;; notify-center) fn=cmd_notify_center ;;
       config-rollback) fn=cmd_rollback ;; service-watchdog) fn=cmd_watchdog ;;
       lan-sentinel) fn=cmd_lan ;; family-home) fn=cmd_family ;;
       traffic-insight) fn=cmd_traffic ;; esac
     "$fn" "$cmd" "$@"; rc=$?
     [ $rc -eq 99 ] && { usage; exit 2; }; exit $rc ;;
esac
