#!/bin/sh
# RuiNyanRouter file-share：局域网临时文件快传
# 纯 shell（busybox 兼容），默认关：自动/定时/通知（tick）需先 enable，
# 手动命令当场执行不受影响。配置 device-watch.conf（600），状态存 state，
# 日志写 /tmp 轮转护闪存。通知：配置 webhook_url 通用 JSON POST
# {"tool":"device-watch","text":"..."}，或 RUINYAN_NOTIFY_CMD 可执行文件
# 以 <工具名> <文本> 调用（接 PushPlus/Telegram 等自备小脚本）。
set -u
TOOL="file-share"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
STATE_DIR="${RUINYAN_ROUTER_STATE:-/data/ruinyan-router/state}"
LOG_DIR="${RUINYAN_ROUTER_LOG:-/tmp/ruinyan-router}"
CONF="$CONFIG_DIR/$TOOL.conf"
STATE="$STATE_DIR/$TOOL.state"

kv_get() { # kv_get <文件> <键> <默认>
    if [ -f "$1" ]; then
        v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"
        [ -n "$v" ] && { printf '%s\n' "$v"; return; }
    fi
    printf '%s\n' "$3"
}
kv_set() { # kv_set <文件> <键> <值>
    mkdir -p "$(dirname "$1")" || return 1
    tmp="$1.tmp.$$"
    if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi
    printf '%s=%s\n' "$2" "$3" >> "$tmp"
    chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"
}
cfg_get() { kv_get "$CONF" "$1" "$2"; }
cfg_set() { kv_set "$CONF" "$1" "$2"; }
state_get() { kv_get "$STATE" "$1" "$2"; }
state_set() { kv_set "$STATE" "$1" "$2"; }
is_enabled() { [ "$(cfg_get enabled 0)" = "1" ]; }
now_epoch() { date +%s; }
now_str() { date '+%Y-%m-%d %H:%M:%S'; }
log_msg() {
    mkdir -p "$LOG_DIR" 2>/dev/null || return 0
    f="$LOG_DIR/$TOOL.log"
    [ -f "$f" ] && [ "$(wc -c < "$f" 2>/dev/null || echo 0)" -gt 65536 ] && mv "$f" "$f.1" 2>/dev/null
    printf '%s %s\n' "$(now_str)" "$1" >> "$f" 2>/dev/null || true
}
notify() { # notify <文本>；只在已 enable 时由调用方触发
    log_msg "notify: $1"
    if [ -n "${RUINYAN_NOTIFY_CMD:-}" ] && [ -x "$RUINYAN_NOTIFY_CMD" ]; then
        "$RUINYAN_NOTIFY_CMD" "$TOOL" "$1" >/dev/null 2>&1 || true
        return 0
    fi
    url="$(cfg_get webhook_url '')"
    [ -n "$url" ] || return 0
    esc="$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\n' ' ')"
    body="{\"tool\":\"$TOOL\",\"text\":\"$esc\"}"
    if command -v curl >/dev/null 2>&1; then
        curl -fsS -m 5 -H 'Content-Type: application/json' -d "$body" "$url" >/dev/null 2>&1 || true
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 5 --header='Content-Type: application/json' --post-data="$body" -O /dev/null "$url" 2>/dev/null || true
    fi
}
# 状态变化才提醒（边沿触发防刷屏）；未 enable 只记状态不发
edge_alert() { # edge_alert <键> <新状态> <提醒文本>
    old="$(state_get "$1" '')"
    state_set "$1" "$2"
    # 首次就异常要报；首次正常不报"恢复"（没坏过）
    if [ "$old" != "$2" ] && is_enabled; then
        if [ -n "$old" ]; then notify "$3"
        else case "$2" in ok|clean) ;; *) notify "$3" ;; esac; fi
    fi
}
tick_gate() {
    if ! is_enabled; then
        echo "$TOOL 默认关，tick 不执行。先 enable 再挂 cron。"
        return 1
    fi
    return 0
}
base_status() {
    echo "tool=$TOOL"
    echo "enabled=$(cfg_get enabled 0)"
    echo "last_check=$(state_get last_check never)"
    echo "last_result=$(state_get last_result unknown)"
}
base_cmd() { # 处理 enable/disable，命中返回 0
    case "$1" in
        enable) cfg_set enabled 1; echo "$TOOL 已启用（tick/通知生效）。" ;;
        disable) cfg_set enabled 0; echo "$TOOL 已关闭（手动命令仍可当场跑）。" ;;
        *) return 1 ;;
    esac
    return 0
}


SHARE_DIR="${RUINYAN_SHARE_DIR:-/tmp/ruinyan-share}"
usage(){ cat <<'EOF'
用法: file-share.sh <命令>
  status                 状态（默认关）
  enable|disable         开关（默认关；disable 停服务）
  start [分钟]           启动临时快传（默认 30 分钟到期自动停）
  stop                   停止并清临时目录
  put <文件>             放文件进分享目录
  list                   列分享文件
  tick                   cron 用：到期自动停
只绑局域网 IP、带随机令牌路径、到期自停；别分享敏感文件，
同局域网拿到链接的人都能下。上传走网页表单（CGI）。
EOF
}
token(){ cfg_get token ''; }
lan_ip(){ ip -4 addr show dev br-lan 2>/dev/null | awk '/inet /{sub(/\/.*/,"",$2);print $2;exit}'; }
do_start(){ mins="${1:-30}"; case "$mins" in *[!0-9]*|'') echo "分钟要数字" >&2; return 2;; esac
  is_enabled || { echo "默认关，先 enable。" >&2; return 1; }
  ip="$(lan_ip)"; [ -n "$ip" ] || ip="${FILE_SHARE_IP:-}"
  [ -n "$ip" ] || { echo "取不到局域网 IP，不启动（不绑 0.0.0.0）。" >&2; return 1; }
  tok="$(head -c 12 /dev/urandom 2>/dev/null | od -An -tx1 | tr -d ' \n')"; [ -n "$tok" ] || tok="t$(date +%s)"
  cfg_set token "$tok"; cfg_set expire_epoch $(( $(now_epoch)+mins*60 ))
  mkdir -p "$SHARE_DIR/www/$tok" "$SHARE_DIR/files"; chmod 700 "$SHARE_DIR"
  cat > "$SHARE_DIR/www/$tok/index.html" <<HTML
<!DOCTYPE html><html><head><meta charset="utf-8"><title>临时快传</title></head>
<body><h1>临时快传</h1><p>${mins} 分钟后自动关闭。</p>
<form method="post" enctype="multipart/form-data" action="upload.cgi">
<input type="file" name="file"><button>上传</button></form>
<p><a href="list.cgi">文件列表</a></p></body></html>
HTML
  for cgi in upload list; do :; done
  cat > "$SHARE_DIR/www/$tok/list.cgi" <<CGI
#!/bin/sh
echo "Content-Type: text/html; charset=utf-8"; echo
echo "<h1>文件</h1><ul>"
for f in "$SHARE_DIR/files"/*; do [ -f "\$f" ] && echo "<li>\$(basename "\$f")</li>"; done
echo "</ul>"
CGI
  cat > "$SHARE_DIR/www/$tok/upload.cgi" <<CGI
#!/bin/sh
# 极简 multipart 落盘：整包存 /tmp 再抽文件段（小文件快传，大文件请走 SCP）
echo "Content-Type: text/plain; charset=utf-8"; echo
tmp="/tmp/ruinyan-upload.\$\$"; cat > "\$tmp"
name=\$(sed -n 's/.*filename="\\([^"]*\\)".*/\\1/p' "\$tmp" | head -n1 | tr -cd 'A-Za-z0-9._-')
[ -n "\$name" ] || name="upload-\$(date +%s)"
# 去掉 multipart 头尾（首个空行后到末尾 boundary 前）
awk 'BEGIN{p=0} /^\\r?\$/{if(!p){p=1;next}} p' "\$tmp" | sed '\$d' > "$SHARE_DIR/files/\$name"
rm -f "\$tmp"; echo "已上传 \$name"
CGI
  chmod +x "$SHARE_DIR/www/$tok/"*.cgi
  port="$(cfg_get port 18081)"
  if command -v uhttpd >/dev/null 2>&1; then
    uhttpd -p "$ip:$port" -h "$SHARE_DIR/www" -I index.html -f >/dev/null 2>&1 &
  elif command -v busybox >/dev/null 2>&1 && busybox httpd -h 2>&1 | grep -q .; then
    busybox httpd -p "$ip:$port" -h "$SHARE_DIR/www" >/dev/null 2>&1 &
  else echo "没 uhttpd/httpd，起不来。" >&2; return 1; fi
  echo $! > "$SHARE_DIR/pid"; state_set last_result running; state_set last_check "$(now_str)"
  echo "快传已开：http://$ip:$port/$tok/ （${mins}分钟到期，只局域网）"; }
do_stop(){ [ -f "$SHARE_DIR/pid" ] && kill "$(cat "$SHARE_DIR/pid")" 2>/dev/null; rm -rf "$SHARE_DIR"
  cfg_set token ''; state_set last_result stopped; echo "快传已停，临时目录已清。"; }
case "${1:-status}" in
  status) base_status; echo "running=$([ -f "$SHARE_DIR/pid" ] && kill -0 "$(cat "$SHARE_DIR/pid")" 2>/dev/null && echo 1 || echo 0)";;
  enable) base_cmd enable;;
  disable) base_cmd disable; do_stop;;
  start) shift; do_start "$@";;
  stop) do_stop;;
  put) [ -f "${2:-}" ] || { echo "文件不存在" >&2; exit 1; }; mkdir -p "$SHARE_DIR/files"
    cp "$2" "$SHARE_DIR/files/"; echo "已放入 $(basename "$2")";;
  list) ls -l "$SHARE_DIR/files" 2>/dev/null || echo "分享目录空/未启动";;
  tick) if [ "$(now_epoch)" -ge "$(cfg_get expire_epoch 0)" ] && [ -f "$SHARE_DIR/pid" ]; then do_stop; else echo "未到期"; fi;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
