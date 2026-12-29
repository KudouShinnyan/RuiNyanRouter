# 工具状态表

状态分三档：已实装 / 实验 / 规划中。做完一个改一个，不贪多。

| 工具 | 状态&nbsp;&nbsp;&nbsp;&nbsp; | 备注 |
|---|---|---|
| Tailscale 卡片（包装层） | 已实装 | 逻辑在 router-tailscale 的 tailscale-start.sh |
| SSH 自动恢复 | 已实装 | 开机时序未重启验证 |
| 管理器入口 | 已实装（最小版） | 工具列表与转发 |
| 断网/延迟监测 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/net-monitor/`，ping 多目标，断网/变差/恢复边沿通知，真机待验 |
| 设备在线检测 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/device-watch/`，DHCP 租约 + ARP，上下线通知带主机名/IP，接统一提醒通道（notify.conf）+自有 webhook，真机待验 |
| 设备管控（禁网/限速） | 已实装&nbsp;&nbsp;<br>默认关 | `tools/device-control/`，iptables 链+tc HTB，到期自动解除；硬件加速可能绕过，真机待验 |
| 远程唤醒电脑 | 已实装 | `tools/wol/`，纯 shell 魔术包，无常驻，真机待验 |
| 配置自动备份 | 已实装&nbsp;&nbsp;<br>定时默认关 | `tools/config-backup/`，tar.gz+sha256+轮转，恢复默认 dry-run，真机待验 |
| 网页管理界面/状态面板 | 已实装&nbsp;&nbsp;<br>默认关 | 静态页+CGI，只绑局域网+tailnet、要登录、端口 18080；工具页全部工具露面，未启用只露启用、已启用露状态与操作（白名单固定动作，网页启停同步 cron tick 标记行）；配置页含改密码（验旧密码，SSH reset-password 兜底）/hosts/提醒通道；enable/start 写 ruinyan.home 映射并按实际端口显示局域网+MagicDNS/tailnet IP 地址 |
| hosts 编辑 | 已实装 | 网页配置页编辑，/data 持久 hosts 挂 dnsmasq addn-hosts（UCI 追加列表），保存前差异确认、校验+备份+回滚、关键域名保护；真机挂载重启待验 |
| 提醒通道配置 | 已实装基础版，默认关 | 网页配置页 Webhook/Telegram/PushPlus，配置 600、掩码回显、测试发送；真机真发待验 |
| WiFi 信道扫描/优化建议 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/channel-scan/`，只建议不自动改，真机待验 |
| 每设备流量统计 | 已实装基础版<br>定时默认关 | `tools/traffic-stats/`，接口计数+日统计，可选 iptables 记账链（硬件加速可能绕过），真机待验 |
| 定时宽带测速 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/speedtest/`，下载+延迟，iperf3 可选，真机待验 |
| 来电/重启提醒 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/power-notify/`，boot_id+心跳估停机时长，真机待验 |
| 温度过热告警 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/temp-alert/`，thermal_zone，滞回防抖，没传感器报 unknown，真机待验 |
| UPnP/端口暴露审计 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/exposure-audit/`，只查不改，真机待验 |
| 固件更新与 SSH 固化失效检测 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/firmware-ssh-check/`，版本基线+SSH/公钥/恢复件核对，真机待验 |
| 访客网络定时开关 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/guest-ssid/`，认 network=guest 段，时段/星期/跨午夜/手动覆盖，只在变化时重载 WiFi，没 SSID 拒绝硬开，真机待验 |
| WiFi 二维码分享页 | 已实装 | `tools/wifi-qr/`，shell+awk 生成 QR 不联网，2.4G/5G 双频认 band 映射、分享页与网页卡片可切换，无常驻，真机待验 |
| 局域网临时文件快传 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/file-share/`，牵线直传：路由器只中转 WebRTC 信令不存文件，令牌路径+到期自停，真机待验 |
| 网络拓扑图 | 已实装 | `tools/topology/`，文本/JSON/HTML，只看局域网一层 |
| 访客兑换码 portal | 实验&nbsp;&nbsp;<br>默认关 | `tools/guest-portal/`，码手动发/自动发卡，DROP 链先 dry-run，真机待验 |
| MQTT 小服务器 | 已实装管理层<br>默认关 | `tools/mqtt/`，管 mosquitto，没装明说，真机待验 |
| PXE 网络启动 | 实验&nbsp;&nbsp;<br>默认关 | `tools/pxe/`，dnsmasq TFTP+DHCP 66/67，启动文件自备，真机待验 |
| DNS 广告过滤 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/dns-filter/`，白名单+条数上限+卸挂载，真机待验 |
| DDNS（IPv4/IPv6） | 已实装&nbsp;&nbsp;<br>默认关 | `tools/ddns/`，模板更新，私网/CGNAT 明说，真机待验 |
| 自定义脚本/二进制 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/custom-scripts/`，主人专属：运行二次确认、超时、审计、名字白名单，网页不收脚本内容，真机待验 |
| UDP 中继卡片 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/udp-relay/`，UDP-over-TCP 中继管理层，源码 main.go 自编译，已有部署认领，只绑私网+token 鉴权，守护 tick 拉起，真机待验 |
| 端口转发 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/port-forward/`，UCI firewall redirect 只动 ruinyan_ 前缀，敏感端口确认，没公网 IP 明说，真机待验 |
| 定时重启 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/scheduled-reboot/`，星期/时刻，开机不满10分钟跳过、同日只一次，真机待验 |
| 日志查看 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/log-viewer/`，只读白名单来源，行数上限+敏感串打码 |
| 固件API/兼容模式 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/firmware-api/`，六项功能逐项探固件API路（ubus/UCI）与兼容路（/proc/租约/iptables），模式 auto（默认跟固件自动选）/api/compat 可切换，真机待验 |
| 首页网络信息/诊断 | 已实装（只读） | web-ui status 扩展 network（型号/固件/WAN/网关/DNS/负载/温度/WiFi 概览/USB 存储），一键诊断只读逐项报；设备类型标签、离线历史、绑 IP/拉黑/限速快捷操作在设备表 |
| 新设备提醒/离线历史 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/device-watch/` 注册表（首次/最近在线，600），新 MAC 单独通知（可关），首次建表不报 |
| WiFi 定时开关 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/wifi-schedule/`，主 WiFi 时段/星期/跨午夜/手动覆盖，只在变化时重载，真机未真关验 |
| 指示灯 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/led-control/`，sysfs 列/开关/夜间关灯，无 LED 明说，真机未真关验 |
| WiFi 设置 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/wifi-settings/`，SSID/密码/信道/频宽/功率/隐藏/漫游/双频同名，只写 UCI+apply，真机未真改验 |
| 网络设置 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/network-settings/`，DHCP 池/LAN IP/IPv6/DMZ/UPnP/AP 模式，只写 UCI 不自动重启，真机未真改验 |
| 家长控制 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/parental-control/`，时段断网（自有链）/限速转交 device-control，真机待验 |
| MAC 过滤 | 实验&nbsp;&nbsp;<br>默认关 | `tools/mac-filter/`，黑/白名单只拦无线转发，白名单须主人 MAC，真机待验 |
| QoS 总限速 | 实验&nbsp;&nbsp;<br>默认关 | `tools/qos/`，tc HTB 总封顶非智能 QoS，与每设备限速二选一，真机待验 |
| USB/Samba/FTP | 已实装&nbsp;&nbsp;<br>默认关 | `tools/usb-share/`，挂载容量只读，Samba/FTP 只启停已装服务不装包 |
| VPN 客户端 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/vpn-client/`，已有 WG/OpenVPN 接口启停，凭证不经网页 |
| 固件版本检查 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/firmware-update/`，自备 https 检查源，不接厂商云不自动升级 |
| Clash 卡片 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/clash-card/`，精简内核管理，订阅不入仓，精简内核 Extras 按需拉取（/data/clash-bin） |
| Extras 组件 | 已实装&nbsp;&nbsp;<br>默认关 | `tools/extras/`，可选附加组件按需拉取/删除（镜像优先、sha256 校验），成品在 RuiNyanRouter-Extras Releases |

原则：纯 shell 优先、不通过智能体也能用；官方固件接口优先
（UCI/ubus 等），没有/受限再自研脚本，状态里标明走哪条路；
默认关、私有配置、例子占位；统一安装/卸载/更新与自检
（架构、busybox 命令、/data 空间、固件版本、硬件加速状态）；
日志写 /tmp 轮转护闪存，/data 只存状态。
