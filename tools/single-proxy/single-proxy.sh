#!/bin/sh
# RuiNyanRouter single-proxy：单节点代理卡（xray/hysteria/shadowsocks-rust/gost，默认关）
# 与订阅代理（clash-card，mihomo/sing-box）分工：这张只管一个节点，
# 内核在「软件包」按需装，这里只生成配置+启停，SOCKS 口默认只绑回环。
# 节点密钥只存本地配置 600，不入仓、不回显。
set -u
TOOL="single-proxy"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
LOG_DIR="${RUINYAN_ROUTER_LOG:-/tmp/ruinyan-router}"
CONF="$CONFIG_DIR/$TOOL.conf"
EXTRAS_CONF="$CONFIG_DIR/extras.conf"
WORK="$STATE_DIR/$TOOL"
LOG_FILE="$LOG_DIR/$TOOL.log"
CORES="xray hysteria shadowsocks-rust gost"

kv_get(){ if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"
  [ -n "$v" ] && { printf '%s\n' "$v"; return; }; fi; printf '%s\n' "$3"; }
kv_set(){ mkdir -p "$(dirname "$1")" || return 1; tmp="$1.tmp.$$"
  if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi
  printf '%s=%s\n' "$2" "$3" >> "$tmp"; chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"; }
cfg_get(){ kv_get "$CONF" "$1" "$2"; }
cfg_set(){ kv_set "$CONF" "$1" "$2"; }
is_enabled(){ [ "$(cfg_get enabled 0)" = "1" ]; }
extra_get(){ printf '%s\n' "$1" | tr ';' '\n' | sed -n "s/^$2=//p" | head -n 1; }
json_esc(){ printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
yaml_sq(){ printf "'%s'" "$(printf '%s' "$1" | sed "s/'/''/g")"; }

usage(){ cat <<'EOF'
用法: single-proxy.sh <命令>
  status                 状态（默认关、已装内核、节点掩码、运行）
  enable|disable         开关本卡（默认关；disable 同时停内核）
  set core xray|hysteria|shadowsocks-rust|gost   选内核（软件包里装）
  set port <端口>        SOCKS 口（默认 10808）
  set allow-lan on|off   SOCKS 绑局域网（默认 off 只绑回环；on 明说风险）
  set split-mode global|ipset
                         分流模式（默认 global 全代理；ipset 轻量分流
                         国内直连/国外代理，无订阅规则这一档）
  split-gen|split-apply --confirm|split-clear|split-status
                         ipset 分流配置生成/启用/撤除/状态（规则与
                         clash-card 共用 RAM 缓存，redir 口 7892）
  add-link <分享链接>    存单节点 ss/vmess/vless/trojan/hysteria2
  add-node <名> <类型> <服务器> <端口> <密码或UUID> [k=v;k=v]
  list-nodes             当前节点（密钥掩码）
  remove-node --confirm  删当前节点
  start --confirm        生成配置并启动（须已 enable+内核已装+节点兼容）
  stop                   停止
  logs [行数]            内核日志尾
兼容：xray=ss/vmess/vless/trojan，hysteria=hysteria2，
shadowsocks-rust=ss，gost=ss/trojan。不兼容启动时明说换哪个内核，
不裸跑、不假装。订阅多节点用订阅代理卡（clash-card）。
EOF
}

core_bin(){ # <core> -> 路径
  [ -n "${SINGLE_PROXY_BIN:-}" ] && [ -x "$SINGLE_PROXY_BIN" ] && { echo "$SINGLE_PROXY_BIN"; return; }
  d="$(kv_get "$EXTRAS_CONF" "dir_$1" '')"
  case "$1" in
    shadowsocks-rust) names="sslocal shadowsocks-rust" ;;
    *) names="$1" ;;
  esac
  for n in $names; do
    for cand in "$d/$n" "$d/bin/$n" "/data/extras/$1/$n" "/tmp/extras/$1/$n"; do
      [ -n "$d" ] || case "$cand" in /data/*|/tmp/*) ;; *) continue;; esac
      [ -x "$cand" ] && { echo "$cand"; return; }
    done
    p="$(command -v "$n" 2>/dev/null)" && [ -n "$p" ] && { echo "$p"; return; }
  done
  echo ""; }
core_installed(){ [ -n "$(kv_get "$EXTRAS_CONF" "installed_$1" '')" ] || [ -n "$(core_bin "$1")" ]; }
compat(){ # <core> <type>
  case "$1:$2" in
    xray:ss|xray:vmess|xray:vless|xray:trojan) return 0 ;;
    hysteria:hysteria2) return 0 ;;
    shadowsocks-rust:ss) return 0 ;;
    gost:ss|gost:trojan) return 0 ;;
    *) return 1 ;;
  esac; }
compat_hint(){ case "$1" in
  ss) echo "ss 可用 xray/shadowsocks-rust/gost" ;;
  vmess|vless) echo "$1 用 xray（或订阅代理 mihomo/sing-box）" ;;
  trojan) echo "trojan 可用 xray/gost" ;;
  hysteria2) echo "hysteria2 用 hysteria（或订阅代理）" ;;
  *) echo "这个类型单节点卡不认" ;; esac; }
core_pid(){ if [ -f "$WORK/core.pid" ]; then p="$(cat "$WORK/core.pid" 2>/dev/null)"
  case "$p" in ''|*[!0-9]*) ;; *) kill -0 "$p" 2>/dev/null && { echo "$p"; return; };; esac; fi; echo ""; }
bind_addr(){ [ "$(cfg_get allow_lan 0)" = "1" ] && echo 0.0.0.0 || echo 127.0.0.1; }

do_status(){
  echo "tool=$TOOL"; echo "enabled=$(cfg_get enabled 0)"
  echo "core=$(cfg_get core xray)"; echo "socks=$(bind_addr):$(cfg_get socks_port 10808)"
  echo "split_mode=$(cfg_get split_mode global)"; echo "split_applied=$(cfg_get split_applied 0)"
  for c in $CORES; do
    if core_installed "$c"; then echo "installed_$c=$(kv_get "$EXTRAS_CONF" "installed_$c" present)"
    else echo "installed_$c="; fi
  done
  n="$(cfg_get node_name '')"
  if [ -n "$n" ]; then
    echo "node=$n"; echo "node_type=$(cfg_get node_type '')"
    echo "node_server=$(cfg_get node_server ''):$(cfg_get node_port '')"
    echo "node_secret=***（已存，掩码）"
    compat "$(cfg_get core xray)" "$(cfg_get node_type '')" \
      && echo "compat=ok" || echo "compat=no（$(compat_hint "$(cfg_get node_type '')")）"
  else echo "node=none"; fi
  p="$(core_pid)"; [ -n "$p" ] && echo "running=1 pid=$p" || echo "running=0"
}
node_save(){ # name type server port secret extra
  case "$1" in ''|*'|'*|*'='*) echo "节点名不能为空/不能带 | =" >&2; return 2;; esac
  case "$2" in ss|vmess|vless|trojan|hysteria2) ;; *) echo "类型只认 ss/vmess/vless/trojan/hysteria2：$2" >&2; return 2;; esac
  case "$4" in ''|*[!0-9]*) echo "端口不对：$4" >&2; return 2;; esac
  [ -n "$3" ] && [ -n "$5" ] || { echo "服务器和密码/UUID 不能为空" >&2; return 2; }
  cfg_set node_name "$1"; cfg_set node_type "$2"; cfg_set node_server "$3"
  cfg_set node_port "$4"; cfg_set node_secret "$5"; cfg_set node_extra "$6"
  echo "节点已存（本地 600，密钥掩码）：$1 $2 $3:$4（$(compat_hint "$2")）"
}
b64d(){ v="$(printf '%s' "$1" | tr '_-' '/+' | tr -d ' \n')"
  pad=$(( (4 - ${#v} % 4) % 4 )); i=0; while [ $i -lt $pad ]; do v="$v="; i=$((i+1)); done
  printf '%s' "$v" | base64 -d 2>/dev/null; }
urldec(){ printf '%s' "$1" | sed 's/+/ /g' | awk '
  BEGIN{ for(i=0;i<16;i++){ h[sprintf("%x",i)]=i; h[sprintf("%X",i)]=i } }
  { s=$0; out=""; while(match(s,/%[0-9A-Fa-f][0-9A-Fa-f]/)){
      out=out substr(s,1,RSTART-1); hex=substr(s,RSTART+1,2)
      out=out sprintf("%c", h[substr(hex,1,1)]*16+h[substr(hex,2,1)])
      s=substr(s,RSTART+3) } printf "%s", out s }'; }
qget(){ v="$(printf '%s' "$1" | tr '&' '\n' | sed -n "s/^$2=//p" | head -n 1)"; urldec "$v"; }
parse_link(){ link="$1"; scheme="${link%%://*}"; rest="${link#*://}"
  name=""; case "$rest" in *'#'*) name="$(urldec "${rest##*#}")"; rest="${rest%%#*}";; esac
  query=""; case "$rest" in *'?'*) query="${rest#*\?}"; rest="${rest%%\?*}";; esac
  case "$scheme" in
    ss)
      case "$rest" in *@*) userinfo="$(b64d "${rest%%@*}")"; hostport="${rest##*@}"
          method="${userinfo%%:*}"; pass="${userinfo#*:}" ;;
        *) decoded="$(b64d "$rest")"; method="${decoded%%:*}"; tmp="${decoded#*:}"
           pass="${tmp%%@*}"; hostport="${tmp##*@}" ;; esac
      [ -n "$method" ] && [ -n "$pass" ] && [ "$pass" != "$method" ] \
        || { echo "ss 链接解析失败：缺加密方式或密码" >&2; return 2; }
      node_save "${name:-ss-${hostport%%:*}}" ss "${hostport%%:*}" "${hostport##*:}" "$pass" "cipher=$method" ;;
    vmess)
      json="$(b64d "$rest")"; [ -n "$json" ] || { echo "vmess 链接解析失败" >&2; return 2; }
      jget(){ printf '%s' "$json" | sed -n "s/.*\"$1\"[ ]*:[ ]*\"\([^\"]*\)\".*/\1/p" | head -n 1; }
      jnum(){ printf '%s' "$json" | sed -n "s/.*\"$1\"[ ]*:[ ]*\([0-9]*\).*/\1/p" | head -n 1; }
      server="$(jget add)"; port="$(jget port)"; [ -n "$port" ] || port="$(jnum port)"
      [ -n "$name" ] || name="$(jget ps)"
      extra="alterId=$(jget aid)"; [ -n "$(jget aid)" ] || extra="alterId=0"
      [ "$(jget net)" = "ws" ] && extra="$extra;network=ws;ws-path=$(jget path);ws-host=$(jget host)"
      [ "$(jget tls)" = "tls" ] && extra="$extra;tls=true;sni=$(jget sni)"
      node_save "${name:-vmess-$server}" vmess "$server" "$port" "$(jget id)" "$extra" ;;
    vless|trojan|hysteria2|hy2)
      case "$rest" in *@*) ;; *) echo "$scheme 链接解析失败：缺 凭证@服务器:端口" >&2; return 2;; esac
      cred="$(urldec "${rest%%@*}")"; hostport="${rest##*@}"
      server="${hostport%%:*}"; port="${hostport##*:}"
      type="$scheme"; [ "$scheme" = "hy2" ] && type="hysteria2"
      extra=""; for k in sni security type path host serviceName flow fp pbk sid alpn insecure obfs obfs-password; do
        v="$(qget "$query" "$k")"; [ -n "$v" ] || continue
        case "$k" in
          type) [ "$v" != "tcp" ] && extra="${extra:+$extra;}network=$v" ;;
          path) extra="${extra:+$extra;}ws-path=$v" ;;
          host) extra="${extra:+$extra;}ws-host=$v" ;;
          serviceName) extra="${extra:+$extra;}grpc-service=$v" ;;
          security) [ "$v" = "tls" ] && extra="${extra:+$extra;}tls=true"
                    [ "$v" = "reality" ] && extra="${extra:+$extra;}tls=reality" ;;
          *) extra="${extra:+$extra;}$k=$v" ;;
        esac
      done
      [ "$type" = "trojan" ] && case ";$extra;" in *";tls="*) ;; *) extra="${extra:+$extra;}tls=true";; esac
      node_save "${name:-$type-$server}" "$type" "$server" "$port" "$cred" "$extra" ;;
    *) echo "不认的链接类型：$scheme（ss/vmess/vless/trojan/hysteria2）" >&2; return 2 ;;
  esac
}

gen_config(){ # 按当前 core+node 生成配置到 $WORK，打印路径
  core="$(cfg_get core xray)"; type="$(cfg_get node_type '')"
  server="$(cfg_get node_server '')"; port="$(cfg_get node_port '')"
  secret="$(cfg_get node_secret '')"; extra="$(cfg_get node_extra '')"
  bind="$(bind_addr)"; sport="$(cfg_get socks_port 10808)"
  mkdir -p "$WORK"; chmod 700 "$WORK" 2>/dev/null || true
  sni="$(extra_get "$extra" sni)"; [ -n "$sni" ] || sni="$server"
  insecure=false; [ "$(extra_get "$extra" insecure)" = "1" ] && insecure=true
  case "$core" in
  xray)
    out="$WORK/xray.json"
    # 现行 xray slim 移除了 settings.vnext/servers 数组，扁平 settings
    case "$type" in
      ss) cipher="$(extra_get "$extra" cipher)"; [ -n "$cipher" ] || cipher="aes-128-gcm"
        ob="{\"protocol\":\"shadowsocks\",\"settings\":{\"address\":\"$(json_esc "$server")\",\"port\":$port,\"method\":\"$(json_esc "$cipher")\",\"password\":\"$(json_esc "$secret")\"}}" ;;
      vmess) aid="$(extra_get "$extra" alterId)"; case "$aid" in ''|*[!0-9]*) aid=0;; esac
        ob="{\"protocol\":\"vmess\",\"settings\":{\"address\":\"$(json_esc "$server")\",\"port\":$port,\"id\":\"$(json_esc "$secret")\",\"alterId\":$aid,\"security\":\"auto\"}}" ;;
      vless) flow="$(extra_get "$extra" flow)"
        ob="{\"protocol\":\"vless\",\"settings\":{\"address\":\"$(json_esc "$server")\",\"port\":$port,\"id\":\"$(json_esc "$secret")\",\"encryption\":\"none\"${flow:+,\"flow\":\"$(json_esc "$flow")\"}}}" ;;
      trojan) ob="{\"protocol\":\"trojan\",\"settings\":{\"address\":\"$(json_esc "$server")\",\"port\":$port,\"password\":\"$(json_esc "$secret")\"}}" ;;
    esac
    net="$(extra_get "$extra" network)"; [ -n "$net" ] || net="tcp"
    stream="\"network\":\"$net\""
    [ "$net" = "ws" ] && stream="$stream,\"wsSettings\":{\"path\":\"$(json_esc "$(extra_get "$extra" ws-path)")\",\"headers\":{\"Host\":\"$(json_esc "$(extra_get "$extra" ws-host)")\"}}"
    [ "$net" = "grpc" ] && stream="$stream,\"grpcSettings\":{\"serviceName\":\"$(json_esc "$(extra_get "$extra" grpc-service)")\"}"
    tls="$(extra_get "$extra" tls)"
    if [ "$tls" = "reality" ]; then
      stream="$stream,\"security\":\"reality\",\"realitySettings\":{\"serverName\":\"$(json_esc "$sni")\",\"fingerprint\":\"$(json_esc "$(extra_get "$extra" fp)")\",\"publicKey\":\"$(json_esc "$(extra_get "$extra" pbk)")\",\"shortId\":\"$(json_esc "$(extra_get "$extra" sid)")\"}"
    elif [ "$tls" = "true" ] || [ "$type" = "trojan" ]; then
      # 现行 xray slim 移除了 allowInsecure：insecure 节点不再写该字段
      # （自签证书节点需 pinnedPeerCertSha256，本卡暂不生成，明说不假装）
      stream="$stream,\"security\":\"tls\",\"tlsSettings\":{\"serverName\":\"$(json_esc "$sni")\""
      alpn="$(extra_get "$extra" alpn)"
      if [ -n "$alpn" ]; then
        alpn_json=""; oldifs="$IFS"; IFS=','
        for a in $alpn; do [ -n "$a" ] && alpn_json="${alpn_json:+$alpn_json,}\"$(json_esc "$a")\""; done
        IFS="$oldifs"
        [ -n "$alpn_json" ] && stream="$stream,\"alpn\":[$alpn_json]"
      fi
      fp="$(extra_get "$extra" fp)"
      [ -n "$fp" ] && stream="$stream,\"fingerprint\":\"$(json_esc "$fp")\""
      stream="$stream}"
    fi
    # 把 streamSettings 拼进 outbound（去掉末尾 }} 再补）
    ob="${ob%\}},\"streamSettings\":{$stream}}"
    redir_in=""
    [ "$(cfg_get split_mode global)" = ipset ] && redir_in=',{"tag":"redir-in","port":7892,"listen":"0.0.0.0","protocol":"dokodemo-door","settings":{"network":"tcp","followRedirect":true}}'
    printf '{"log":{"loglevel":"warning"},"inbounds":[{"tag":"socks-in","port":%s,"listen":"%s","protocol":"socks","settings":{"udp":true}}%s],"outbounds":[%s,{"protocol":"freedom","tag":"direct"}]}\n' \
      "$sport" "$bind" "$redir_in" "$ob" > "$out.tmp.$$" ;;
  hysteria)
    out="$WORK/hysteria.yaml"
    { printf 'server: %s\n' "$(yaml_sq "$server:$port")"
      printf 'auth: %s\n' "$(yaml_sq "$secret")"
      printf 'tls:\n  sni: %s\n  insecure: %s\n' "$(yaml_sq "$sni")" "$insecure"
      obfs="$(extra_get "$extra" obfs)"
      [ -n "$obfs" ] && printf 'obfs:\n  type: %s\n  %s:\n    password: %s\n' \
        "$(yaml_sq "$obfs")" "$obfs" "$(yaml_sq "$(extra_get "$extra" obfs-password)")"
      printf 'socks5:\n  listen: %s\n' "$(yaml_sq "$bind:$sport")"
    } > "$out.tmp.$$" ;;
  shadowsocks-rust)
    out="$WORK/sslocal.json"; cipher="$(extra_get "$extra" cipher)"; [ -n "$cipher" ] || cipher="aes-128-gcm"
    printf '{"server":"%s","server_port":%s,"password":"%s","method":"%s","local_address":"%s","local_port":%s,"mode":"tcp_and_udp","timeout":300}\n' \
      "$(json_esc "$server")" "$port" "$(json_esc "$secret")" "$(json_esc "$cipher")" "$bind" "$sport" > "$out.tmp.$$" ;;
  gost)
    out="$WORK/gost.yaml"; cipher="$(extra_get "$extra" cipher)"; [ -n "$cipher" ] || cipher="aes-128-gcm"
    { printf 'services:\n- name: single-proxy\n  addr: %s\n' "$(yaml_sq "$bind:$sport")"
      printf '  handler:\n    type: socks5\n  listener:\n    type: tcp\n'
      printf '  forwarder:\n    nodes:\n    - name: node\n      addr: %s\n' "$(yaml_sq "$server:$port")"
      printf '      connector:\n        type: %s\n        auth:\n' "$type"
      if [ "$type" = "ss" ]; then
        printf '          username: %s\n          password: %s\n' "$(yaml_sq "$cipher")" "$(yaml_sq "$secret")"
        printf '      dialer:\n        type: tcp\n'
      else
        printf '          password: %s\n' "$(yaml_sq "$secret")"
        printf '      dialer:\n        type: tls\n        metadata:\n          serverName: %s\n' "$(yaml_sq "$sni")"
      fi
    } > "$out.tmp.$$" ;;
  esac
  mv "$out.tmp.$$" "$out"; chmod 600 "$out"; echo "$out"
}

# ---- 分流：全代理 / ipset 轻量（无订阅规则档）----
# 规则生成复用 clash-card 的 split-gen（chnroute+gfwlist，RAM 缓存
# 共用 /tmp/ruinyan-router/clash-split，redir 口 7892）；透明入口
# 目前 xray 用 dokodemo-door 真接，其它内核没接透明入口时明说，
# 不假装 ipset 能跑。
SPLIT_DIR="${RUINYAN_SPLIT_DIR:-/tmp/ruinyan-router/clash-split}"
clash_card_sh(){ for c in "$(dirname "$0")/../clash-card/clash-card.sh" \
    /data/ruinyan-router/tools/clash-card/clash-card.sh; do
    [ -f "$c" ] && { echo "$c"; return; }; done; echo ""; }
split_gen(){ cc="$(clash_card_sh)"
  [ -n "$cc" ] || { echo "找不到 clash-card，分流规则生成不了。" >&2; return 1; }
  RUINYAN_SPLIT_DIR="$SPLIT_DIR" sh "$cc" split-gen; }
split_apply(){ [ "$(cfg_get split_mode global)" = ipset ] \
    || { echo "当前是全代理，不启用分流规则。" >&2; return 1; }
  core="$(cfg_get core xray)"
  [ "$core" = xray ] || { echo "$core 还没接透明入口，ipset 分流暂只 xray 能真跑（或用 mihomo 卡）；没改现网。" >&2; return 1; }
  [ -s "$SPLIT_DIR/chnroute.txt" ] || split_gen || return 1
  if command -v nft >/dev/null 2>&1; then
    nft -f "$SPLIT_DIR/nft-apply.nft" || { echo "nft 规则装失败。" >&2; return 1; }
    frag="$SPLIT_DIR/dnsmasq-nftset.conf"; kind=nft
  elif command -v iptables >/dev/null 2>&1 && command -v ipset >/dev/null 2>&1; then
    sh "$SPLIT_DIR/iptables-apply.sh" || { echo "iptables/ipset 规则装失败。" >&2; return 1; }
    frag="$SPLIT_DIR/dnsmasq-ipset.conf"; kind=iptables
  elif command -v iptables >/dev/null 2>&1; then
    echo "有 iptables 但没 ipset 命令，ipset 分流跑不了，没改现网。" >&2; return 1
  else echo "没 ipset 命令也没有 nft，ipset 分流跑不了，没改现网。" >&2; return 1; fi
  for d in /etc/dnsmasq.d /tmp/dnsmasq.d; do
    [ -d "$d" ] && cp "$frag" "$d/ruinyan-clash-split.conf" && break
  done
  [ -x /etc/init.d/dnsmasq ] && /etc/init.d/dnsmasq restart >/dev/null 2>&1
  cfg_set split_applied 1
  echo "ipset 分流已启用（$kind，xray 透明入口 7892）：国内直连、国外与 gfwlist 走代理（TCP）。"; }
split_clear(){ command -v nft >/dev/null 2>&1 && nft delete table inet rr_split 2>/dev/null
  if command -v iptables >/dev/null 2>&1; then
    iptables -t nat -D PREROUTING -j RR_SPLIT 2>/dev/null
    iptables -t nat -F RR_SPLIT 2>/dev/null; iptables -t nat -X RR_SPLIT 2>/dev/null; fi
  command -v ipset >/dev/null 2>&1 && { ipset destroy rr_gfw 2>/dev/null; ipset destroy rr_chn 2>/dev/null; }
  for d in /etc/dnsmasq.d /tmp/dnsmasq.d; do rm -f "$d/ruinyan-clash-split.conf" 2>/dev/null; done
  was="$(cfg_get split_applied 0)"; cfg_set split_applied 0
  [ "$was" = 1 ] && [ -x /etc/init.d/dnsmasq ] && /etc/init.d/dnsmasq restart >/dev/null 2>&1
  echo "分流规则已撤（自有链/表/集/片段干净撤掉）。"; }

do_start(){ [ "${1:-}" = "--confirm" ] || { echo "start 要 --confirm（启动单节点代理）。" >&2; return 2; }
  is_enabled || { echo "single-proxy 默认关，先 enable。" >&2; return 1; }
  core="$(cfg_get core xray)"; type="$(cfg_get node_type '')"
  [ -n "$type" ] || { echo "还没存节点：先 add-link 或 add-node。" >&2; return 1; }
  compat "$core" "$type" || { echo "$core 不兼容 $type 节点，没启动。$(compat_hint "$type")，set core 换内核。" >&2; return 1; }
  b="$(core_bin "$core")"; [ -n "$b" ] || { echo "$core 还没装：去「软件包」装 $core 后回来，没裸跑。" >&2; return 1; }
  [ -n "$(core_pid)" ] && { echo "已在运行 pid=$(core_pid)（SOCKS $(bind_addr):$(cfg_get socks_port 10808)）。"; return 0; }
  cfg="$(gen_config)" || return 1
  mkdir -p "$LOG_DIR"
  [ -f "$LOG_FILE" ] && [ "$(wc -c < "$LOG_FILE" 2>/dev/null || echo 0)" -gt 262144 ] && mv "$LOG_FILE" "$LOG_FILE.1" 2>/dev/null
  case "$core" in
    xray) ( trap '' HUP; exec "$b" run -c "$cfg" ) >> "$LOG_FILE" 2>&1 < /dev/null & ;;
    hysteria) ( trap '' HUP; HYSTERIA_DISABLE_UPDATE_CHECK=1 exec "$b" client -c "$cfg" ) >> "$LOG_FILE" 2>&1 < /dev/null & ;;
    shadowsocks-rust) ( trap '' HUP; exec "$b" -c "$cfg" ) >> "$LOG_FILE" 2>&1 < /dev/null & ;;
    gost) ( trap '' HUP; exec "$b" -C "$cfg" ) >> "$LOG_FILE" 2>&1 < /dev/null & ;;
  esac
  echo $! > "$WORK/core.pid"; sleep 1
  if [ -n "$(core_pid)" ]; then
    echo "单节点代理已启动：$core + $(cfg_get node_name '')（$type），SOCKS $(bind_addr):$(cfg_get socks_port 10808) pid=$(core_pid)。"
    if [ "$(cfg_get split_mode global)" = ipset ]; then split_apply; fi
  else echo "启动后退出了，看 logs（多半节点/参数不对）。" >&2; tail -n 10 "$LOG_FILE" >&2; return 1; fi
}
do_stop(){ split_clear >/dev/null 2>&1; p="$(core_pid)"; [ -n "$p" ] || { echo "没在运行。"; return 0; }
  kill "$p" 2>/dev/null; rm -f "$WORK/core.pid"; echo "单节点代理已停（pid=$p）。"; }

case "${1:-status}" in
  status) do_status ;;
  enable) cfg_set enabled 1; echo "single-proxy 已启用（默认关，手动 start 才跑内核）。" ;;
  disable) do_stop >/dev/null 2>&1; cfg_set enabled 0; echo "single-proxy 已关闭（内核已停）。" ;;
  set) case "${2:-}" in
      core) case "${3:-}" in xray|hysteria|shadowsocks-rust|gost) cfg_set core "$3"; echo "内核已选 $3（软件包里装，没装 start 会明说）。" ;;
              *) echo "core 只认 xray/hysteria/shadowsocks-rust/gost" >&2; exit 2;; esac ;;
      port) case "${3:-}" in ''|*[!0-9]*) echo "端口不对" >&2; exit 2;; esac
            cfg_set socks_port "$3"; echo "SOCKS 口已设 $3（重启内核生效）。" ;;
      allow-lan) case "${3:-}" in
              on) cfg_set allow_lan 1; echo "SOCKS 将绑局域网：同网设备都能用这个代理，注意别暴露到公网（重启生效）。" ;;
              off) cfg_set allow_lan 0; echo "SOCKS 只绑回环（重启生效）。" ;;
              *) echo "allow-lan 只认 on/off" >&2; exit 2;; esac ;;
      split-mode) case "${3:-}" in
              global) split_clear >/dev/null 2>&1; cfg_set split_mode global; echo "分流模式：全代理（默认）。" ;;
              ipset) cfg_set split_mode ipset; echo "分流模式：ipset 轻量分流（国内直连/国外代理；xray 透明入口，其它内核明说未接）。"
                     split_gen || echo "规则还没拉到，split-gen 可重试。" >&2 ;;
              *) echo "其它代理卡分流只认 global（全代理）/ipset（轻量分流），没有订阅规则档" >&2; exit 2;; esac ;;
      *) echo "set 只认 core/port/allow-lan/split-mode" >&2; exit 2;; esac ;;
  add-link) [ -n "${2:-}" ] || { echo "add-link 要分享链接" >&2; exit 2; }; parse_link "$2" ;;
  add-node) node_save "${2:-}" "${3:-}" "${4:-}" "${5:-}" "${6:-}" "${7:-}" ;;
  list-nodes) n="$(cfg_get node_name '')"
    if [ -n "$n" ]; then echo "$n $(cfg_get node_type '') $(cfg_get node_server ''):$(cfg_get node_port '') 密钥***（$(compat_hint "$(cfg_get node_type '')")）"
    else echo "还没存节点。"; fi ;;
  remove-node) [ "${2:-}" = "--confirm" ] || { echo "remove-node 要 --confirm" >&2; exit 2; }
    for k in node_name node_type node_server node_port node_secret node_extra; do cfg_set "$k" ""; done
    echo "节点已删（配置里的密钥一并清掉）。" ;;
  start) shift; do_start "$@" ;;
  stop) do_stop ;;
  logs) tail -n "${2:-30}" "$LOG_FILE" 2>/dev/null || echo "还没日志（没启动过）。" ;;
  split-gen) split_gen ;;
  split-apply) [ "${2:-}" = "--confirm" ] || { echo "split-apply 要 --confirm" >&2; exit 2; }; split_apply ;;
  split-clear) split_clear ;;
  split-status) echo "split_mode=$(cfg_get split_mode global)"; echo "split_applied=$(cfg_get split_applied 0)"
    echo "split_chn_count=$([ -f "$SPLIT_DIR/chnroute.txt" ] && wc -l < "$SPLIT_DIR/chnroute.txt" | tr -d ' ' || echo 0)"
    echo "split_gfw_count=$([ -f "$SPLIT_DIR/gfwlist.domains" ] && wc -l < "$SPLIT_DIR/gfwlist.domains" | tr -d ' ' || echo 0)" ;;
  tick) echo "single-proxy 无定时任务，tick 不执行。" ;;
  help|-h|--help) usage ;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
