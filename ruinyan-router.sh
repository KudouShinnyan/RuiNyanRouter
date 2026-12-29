#!/bin/sh
# RuiNyanRouter 管理器入口：工具列表与转发。各工具默认关
# （自动/定时/通知需在工具里 enable，手动命令当场执行）。
set -u
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"

usage() {
    cat <<'EOF'
用法: ruinyan-router.sh <命令>
  tools                 列工具与状态
  tailscale <参数...>   转发 Tailscale 卡片（status/install/update/...）
  ssh-restore           SSH 自动恢复安装说明入口（--dry-run 先看）
  web <参数...>         网页管理界面（默认关，enable/set-password/start）
  net <参数...>         断网/延迟监测（默认关）
  devices <参数...>     设备在线检测（默认关）
  wol <参数...>         远程唤醒电脑
  backup <参数...>      配置备份（定时默认关）
  power <参数...>       停电/重启来电提醒（默认关）
  temp <参数...>        温度过热告警（默认关）
  audit <参数...>       UPnP/端口暴露审计（默认关）
  fw-ssh <参数...>      固件更新与 SSH 固化检测（默认关）
  wifi-qr <参数...>     WiFi 二维码分享页
  channel <参数...>     WiFi 信道扫描建议（默认关）
  traffic <参数...>     流量统计（定时采样默认关）
  control <参数...>     设备管控禁网/限速（默认关）
  ddns <参数...>        DDNS（默认关）
  dns-filter <参数...>  DNS 广告过滤（默认关）
  speed <参数...>       定时测速（默认关）
  topology <参数...>    网络拓扑图
  share <参数...>       临时文件快传（默认关）
  guest <参数...>       访客兑换码 portal（实验，默认关）
  mqtt <参数...>        MQTT mosquitto 管理（默认关）
  pxe <参数...>         PXE 网络启动（实验，默认关）
  guest-ssid <参数...>  访客 SSID 定时开关（默认关）
  custom <参数...>      自定义脚本/二进制（主人专属，默认关）
  help                  本说明
EOF
}

forward() { # forward <工具目录名> <参数...>
    tool="$1"; shift
    exec sh "$SELF_DIR/tools/$tool/$tool.sh" "$@"
}

case "${1:-help}" in
    tools)
        echo "tailscale-card    已实装（包装层，逻辑在 tailscale-start.sh）"
        echo "router-ssh        已实装（开机时序未重启验证）"
        echo "web-ui            已实装（默认关，只绑局域网+tailnet；配置页改端口/改密码/hosts/提醒通道）"
        echo "net-monitor       已实装（默认关，断网/延迟监测）"
        echo "device-watch      已实装（默认关，设备在线检测）"
        echo "wol               已实装（远程唤醒，无常驻）"
        echo "config-backup     已实装（定时默认关，配置备份）"
        echo "power-notify      已实装（默认关，来电/重启提醒）"
        echo "temp-alert        已实装（默认关，温度告警）"
        echo "exposure-audit    已实装（默认关，暴露审计）"
        echo "firmware-ssh-check 已实装（默认关，固件/SSH固化检测）"
        echo "wifi-qr           已实装（WiFi 二维码页，无常驻）"
        echo "channel-scan      已实装（默认关，信道扫描建议）"
        echo "traffic-stats     已实装（定时采样默认关，流量统计）"
        echo "device-control    已实装（默认关，禁网/限速）"
        echo "ddns              已实装（默认关）"
        echo "dns-filter        已实装（默认关，DNS 过滤）"
        echo "speedtest         已实装（默认关，定时测速）"
        echo "topology          已实装（拓扑图，无常驻）"
        echo "file-share        已实装（默认关，临时快传）"
        echo "guest-portal      实验（默认关，访客兑换码）"
        echo "mqtt              已实装管理层（默认关，需 mosquitto）"
        echo "pxe               实验（默认关，PXE）"
        echo "guest-ssid        已实装（默认关，访客 SSID 定时开关）"
        echo "custom-scripts    已实装（主人专属，默认关，自定义脚本/二进制）"
        echo "其余规划见 docs/tools-status.md 状态表。"
        ;;
    tailscale) shift; forward tailscale-card "$@" ;;
    ssh-restore)
        shift
        exec sh "$SELF_DIR/tools/router-ssh/install-router-ssh.sh" "$@"
        ;;
    web) shift; forward web-ui "$@" ;;
    net) shift; forward net-monitor "$@" ;;
    devices) shift; forward device-watch "$@" ;;
    wol) shift; forward wol "$@" ;;
    backup) shift; forward config-backup "$@" ;;
    power) shift; forward power-notify "$@" ;;
    temp) shift; forward temp-alert "$@" ;;
    audit) shift; forward exposure-audit "$@" ;;
    fw-ssh) shift; forward firmware-ssh-check "$@" ;;
    wifi-qr) shift; forward wifi-qr "$@" ;;
    channel) shift; forward channel-scan "$@" ;;
    traffic) shift; forward traffic-stats "$@" ;;
    control) shift; forward device-control "$@" ;;
    ddns) shift; forward ddns "$@" ;;
    dns-filter) shift; forward dns-filter "$@" ;;
    speed) shift; forward speedtest "$@" ;;
    topology) shift; forward topology "$@" ;;
    share) shift; forward file-share "$@" ;;
    guest) shift; forward guest-portal "$@" ;;
    mqtt) shift; forward mqtt "$@" ;;
    pxe) shift; forward pxe "$@" ;;
    guest-ssid) shift; forward guest-ssid "$@" ;;
    custom) shift; forward custom-scripts "$@" ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
