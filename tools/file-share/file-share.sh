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
  enable|disable         开关（默认关；enable 即启动生成链接，disable 停服务）
  start [分钟]           启动牵线直传（默认 30 分钟到期自动停）
  stop                   停止并清信令目录
  tick                   cron 用：到期自动停
只牵线不存文件：两台设备都打开链接，路由器只中转 WebRTC
信令（offer/answer/ICE 小文本），文件在两台设备间直传，
不占路由器闪存/内存，大小不受路由器空间限制（同局域网，
浏览器要支持 WebRTC；不支持的浏览器传不了，没有暂存兜底）。
只绑局域网 IP、带随机令牌路径、到期自停；同局域网拿到
链接的人都能接，别分享敏感文件。
EOF
}
token(){ cfg_get token ''; }
lan_ip(){ ip -4 addr show dev br-lan 2>/dev/null | awk '/inet /{sub(/\/.*/,"",$2);print $2;exit}'; }
write_page(){ # write_page <目录> <分钟>
  cat > "$1/index.html" <<HTML
<!DOCTYPE html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>临时快传</title></head><body>
<h1>临时快传</h1><p>$2 分钟后自动关闭。路由器只牵线，文件在两台设备间直传。</p>
<h2>设备直传（主路，不占路由器空间）</h2>
<p id="st">选文件发起，或打开对方发的链接接收。</p>
<input type="file" id="f"><button id="send">发起直传</button>
<p id="link"></p><p id="prog"></p><p id="dl"></p>
<script>
const \$=id=>document.getElementById(id),st=m=>\$("st").textContent=m;
const room=(location.hash.match(/room=([A-Za-z0-9]+)/)||[])[1];
async function sig(kind,body){const r=await fetch("cgi-bin/signal.cgi?room="+curRoom+"&kind="+kind,
 body?{method:"POST",body}:{cache:"no-store"});return r.ok?await r.text():"";}
let curRoom=room||"",pc,dc,chunks=[],meta=null,got=0;
function newPC(){pc=new RTCPeerConnection({iceServers:[]});
 pc.onicecandidate=async e=>{if(e.candidate)await sig(role==="a"?"ice-a":"ice-b",JSON.stringify(e.candidate));};
 pc.onconnectionstatechange=()=>st("连接状态："+pc.connectionState);return pc;}
let role=room?"b":"a",seenIce={};
async function pollIce(kind){const t=await sig(kind);if(!t)return;
 for(const line of t.split("\n")){if(!line||seenIce[line])continue;seenIce[line]=1;
  try{await pc.addIceCandidate(JSON.parse(line));}catch(e){}}}
async function waitFor(kind,ms){const end=Date.now()+ms;
 while(Date.now()<end){const t=await sig(kind);if(t)return t;
  await new Promise(r=>setTimeout(r,1000));}return "";}
\$("send").onclick=async()=>{
 const file=\$("f").files[0];if(!file){st("先选文件");return;}
 curRoom=Math.random().toString(36).slice(2,10);role="a";
 const link=location.origin+location.pathname+"#room="+curRoom;
 \$("link").innerHTML="把链接发给另一台设备打开：<br>"+link;
 newPC();dc=pc.createDataChannel("file");dc.binaryType="arraybuffer";
 dc.onopen=async()=>{st("已直连，发送中…");
  dc.send(JSON.stringify({name:file.name,size:file.size,type:file.type}));
  const buf=await file.arrayBuffer();let off=0;
  while(off<buf.byteLength){while(dc.bufferedAmount>1048576)
    await new Promise(r=>setTimeout(r,50));
   const end=Math.min(off+65536,buf.byteLength);
   dc.send(buf.slice(off,end));off=end;
   \$("prog").textContent="已发 "+Math.round(off*100/file.size)+"%";}
  dc.send(JSON.stringify({done:true}));st("直传完成，路由器没存文件。");};
 const offer=await pc.createOffer();await pc.setLocalDescription(offer);
 await sig("offer",JSON.stringify(offer));st("等对方打开链接…");
 const ans=await waitFor("answer",180000);
 if(!ans){st("等太久没人接，链接可能过期，重新发起。");return;}
 await pc.setRemoteDescription(JSON.parse(ans));
 (async()=>{for(let i=0;i<120;i++){await pollIce("ice-b");
   await new Promise(r=>setTimeout(r,1000));}})();};
if(room){(async()=>{st("收到直传邀请，等对方文件…");newPC();
 pc.ondatachannel=e=>{dc=e.channel;dc.binaryType="arraybuffer";
  dc.onmessage=ev=>{if(typeof ev.data==="string"){const m=JSON.parse(ev.data);
    if(m.done){const blob=new Blob(chunks,{type:meta.type||"application/octet-stream"});
     const a=document.createElement("a");a.href=URL.createObjectURL(blob);
     a.download=meta.name;a.textContent="下载 "+meta.name;
     \$("dl").appendChild(a);st("直传完成，点下面下载。");}
    else{meta=m;st("接收 "+m.name+" …");}}
   else{chunks.push(ev.data);got+=ev.data.byteLength;
    if(meta)\$("prog").textContent="已收 "+Math.round(got*100/meta.size)+"%";}};};
 const offer=await waitFor("offer",180000);
 if(!offer){st("邀请已过期，让对方重新发起。");return;}
 await pc.setRemoteDescription(JSON.parse(offer));
 const ans=await pc.createAnswer();await pc.setLocalDescription(ans);
 await sig("answer",JSON.stringify(ans));
 (async()=>{for(let i=0;i<120;i++){await pollIce("ice-a");
   await new Promise(r=>setTimeout(r,1000));}})();})();}
</script></body></html>
HTML
}
write_cgis(){ # write_cgis <目录>；uhttpd 只认 cgi-bin 前缀，放子目录
  mkdir -p "$1/cgi-bin"
  cat > "$1/cgi-bin/signal.cgi" <<CGI
#!/bin/sh
# WebRTC 信令中转：只存 offer/answer/ICE 小文本，不存文件
room=\$(printf '%s' "\$QUERY_STRING" | tr '&' '\n' | sed -n 's/^room=//p' | tr -cd 'A-Za-z0-9' | cut -c1-32)
kind=\$(printf '%s' "\$QUERY_STRING" | tr '&' '\n' | sed -n 's/^kind=//p')
case "\$kind" in offer|answer|ice-a|ice-b) ;; *) echo "Status: 400"; echo; echo "bad kind"; exit 0;; esac
[ -n "\$room" ] || { echo "Status: 400"; echo; echo "bad room"; exit 0; }
dir="$SHARE_DIR/signal/\$room"; mkdir -p "\$dir"
if [ "\$REQUEST_METHOD" = "POST" ]; then
  len="\${CONTENT_LENGTH:-0}"; case "\$len" in ''|*[!0-9]*) len=0;; esac
  [ "\$len" -le 65536 ] || { echo "Status: 413"; echo; echo "信令太大了"; exit 0; }
  if [ "\$kind" = "ice-a" ] || [ "\$kind" = "ice-b" ]; then
    head -c "\$len" >> "\$dir/\$kind"; echo >> "\$dir/\$kind"
  else
    head -c "\$len" > "\$dir/\$kind"
  fi
  echo "Content-Type: text/plain"; echo; echo ok
else
  if [ -f "\$dir/\$kind" ]; then echo "Content-Type: text/plain"; echo; cat "\$dir/\$kind"
  else echo "Status: 404"; echo; fi
fi
CGI
  chmod +x "$1/cgi-bin/signal.cgi"
}
do_start(){ mins="${1:-30}"; case "$mins" in *[!0-9]*|'') echo "分钟要数字" >&2; return 2;; esac
  is_enabled || { echo "默认关，先 enable。" >&2; return 1; }
  ip="$(lan_ip)"; [ -n "$ip" ] || ip="${FILE_SHARE_IP:-}"
  [ -n "$ip" ] || { echo "取不到局域网 IP，不启动（不绑 0.0.0.0）。" >&2; return 1; }
  # 小米 busybox 没 od，走 uuid/urandom+md5（与 web-ui 同法）
  tok="$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-' | cut -c1-24)"
  [ -n "$tok" ] || tok="$(head -c 32 /dev/urandom 2>/dev/null | md5sum 2>/dev/null | awk '{print $1}')"
  [ -n "$tok" ] || tok="t$(date +%s)$$"
  cfg_set token "$tok"; cfg_set ip "$ip"; cfg_set expire_epoch $(( $(now_epoch)+mins*60 ))
  mkdir -p "$SHARE_DIR/www/$tok" "$SHARE_DIR/signal"; chmod 700 "$SHARE_DIR"
  write_page "$SHARE_DIR/www/$tok" "$mins"
  write_cgis "$SHARE_DIR/www/$tok"
  port="$(cfg_get port 18081)"
  if command -v uhttpd >/dev/null 2>&1; then
    uhttpd -p "$ip:$port" -h "$SHARE_DIR/www" -I index.html -x "/$tok/cgi-bin" -f >/dev/null 2>&1 &
  elif command -v busybox >/dev/null 2>&1 && busybox httpd -h 2>&1 | grep -q .; then
    busybox httpd -p "$ip:$port" -h "$SHARE_DIR/www" >/dev/null 2>&1 &
  else echo "没 uhttpd/httpd，起不来。" >&2; return 1; fi
  echo $! > "$SHARE_DIR/pid"; state_set last_result running; state_set last_check "$(now_str)"
  echo "快传已开：http://$ip:$port/$tok/ （${mins}分钟到期，只局域网）"
  echo "两台设备打开链接直传，路由器只牵线不存文件。"; }
do_stop(){ [ -f "$SHARE_DIR/pid" ] && kill "$(cat "$SHARE_DIR/pid")" 2>/dev/null; rm -rf "$SHARE_DIR"
  cfg_set token ''; state_set last_result stopped; echo "快传已停，信令目录已清。"; }
case "${1:-status}" in
  status) base_status
    _run=0; [ -f "$SHARE_DIR/pid" ] && kill -0 "$(cat "$SHARE_DIR/pid")" 2>/dev/null && _run=1
    echo "running=$_run"
    if [ "$_run" = "1" ] && [ -n "$(token)" ]; then
      _ip="$(cfg_get ip '')"; [ -n "$_ip" ] || _ip="$(lan_ip)"
      [ -n "$_ip" ] && echo "url=http://$_ip:$(cfg_get port 18081)/$(token)/"
      _left=$(( $(cfg_get expire_epoch 0) - $(now_epoch) ))
      [ "$_left" -gt 0 ] && echo "expire_in_min=$(( (_left+59)/60 ))"
    fi
    echo "mode=direct-only（WebRTC 设备直传，路由器只中转信令，不存文件）";;
  enable) base_cmd enable
    # 启用即启动生成链接，卡片里直接能看到/复制，不用再点一次启动
    if [ -f "$SHARE_DIR/pid" ] && kill -0 "$(cat "$SHARE_DIR/pid")" 2>/dev/null; then
      echo "快传已在跑，链接见 status。"
    else do_start 30; fi;;
  disable) base_cmd disable; do_stop;;
  start) shift; do_start "$@";;
  stop) do_stop;;
  tick) if [ "$(now_epoch)" -ge "$(cfg_get expire_epoch 0)" ] && [ -f "$SHARE_DIR/pid" ]; then do_stop; else echo "未到期"; fi;;
  help|-h|--help) usage;;
  *) echo "未知命令：$1" >&2; usage >&2; exit 2;;
esac
