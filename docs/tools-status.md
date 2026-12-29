# 工具状态表

状态分三档：已实装 / 实验 / 规划中。做完一个改一个，不贪多。

| 工具 | 状态 | 备注 |
|---|---|---|
| Tailscale 卡片（包装层） | 已实装 | 逻辑在 router-tailscale 的 tailscale-start.sh |
| SSH 自动恢复 | 已实装 | 开机时序未重启验证 |
| 管理器入口 | 已实装（最小版） | 工具列表与转发 |
| 断网/延迟监测 | 已实装，默认关 | `tools/net-monitor/`，ping 多目标，断网/变差/恢复边沿通知，真机待验 |
| 设备在线检测 | 已实装，默认关 | `tools/device-watch/`，DHCP 租约 + ARP，上下线通知，真机待验 |
| 设备管控（禁网/限速） | 规划中 | 硬件加速可能绕过，须真机实测 |
| 远程唤醒电脑 | 已实装 | `tools/wol/`，纯 shell 魔术包，无常驻，真机待验 |
| 配置自动备份 | 已实装，定时默认关 | `tools/config-backup/`，tar.gz+sha256+轮转，恢复默认 dry-run，真机待验 |
| 网页管理界面/状态面板 | 已实装，默认关 | 静态页+CGI，只绑局域网+tailnet、要登录、端口 18080；配置页含改密码（验旧密码，SSH reset-password 兜底）/hosts/提醒通道；enable/start 写 ruinyan.home 映射并按实际端口显示局域网+MagicDNS/tailnet IP 地址 |
| hosts 编辑 | 已实装 | 网页配置页编辑，/data 持久 hosts 挂 dnsmasq addn-hosts（UCI 追加列表），保存前差异确认、校验+备份+回滚、关键域名保护；真机挂载重启待验 |
| 提醒通道配置 | 已实装基础版，默认关 | 网页配置页 Webhook/Telegram/PushPlus，配置 600、掩码回显、测试发送；真机真发待验 |
| WiFi 信道扫描/优化建议 | 已实装，默认关 | `tools/channel-scan/`，只建议不自动改，真机待验 |
| 每设备流量统计 | 已实装基础版，定时默认关 | `tools/traffic-stats/`，接口计数+日统计，可选 iptables 记账链（硬件加速可能绕过），真机待验 |
| 定时宽带测速 | 规划中 | iperf3 小二进制候选 |
| 来电/重启提醒 | 已实装，默认关 | `tools/power-notify/`，boot_id+心跳估停机时长，真机待验 |
| 温度过热告警 | 已实装，默认关 | `tools/temp-alert/`，thermal_zone，滞回防抖，没传感器报 unknown，真机待验 |
| UPnP/端口暴露审计 | 已实装，默认关 | `tools/exposure-audit/`，只查不改，真机待验 |
| 固件更新与 SSH 固化失效检测 | 已实装，默认关 | `tools/firmware-ssh-check/`，版本基线+SSH/公钥/恢复件核对，真机待验 |
| 访客网络定时开关 | 规划中 | |
| WiFi 二维码分享页 | 已实装 | `tools/wifi-qr/`，shell+awk 生成 QR 不联网，无常驻，真机待验 |
| 局域网临时文件快传 | 规划中 | |
| 网络拓扑图 | 规划中 | |
| 访客兑换码 portal | 规划中 | 码靠自动发卡/手动发 |
| MQTT 小服务器 | 规划中 | 小二进制 |
| PXE 网络启动 | 规划中 | 小二进制 |
| DNS 广告过滤 | 规划中 | 谨慎 |
| IPv6 DDNS | 规划中 | 需公网 IPv6 |
| 自定义脚本/二进制 | 规划中 | 只主人、二次确认、审计、默认关 |

原则：纯 shell 优先、不通过智能体也能用；官方固件接口优先
（UCI/ubus 等），没有/受限再自研脚本，状态里标明走哪条路；
默认关、私有配置、例子占位；统一安装/卸载/更新与自检
（架构、busybox 命令、/data 空间、固件版本、硬件加速状态）；
日志写 /tmp 轮转护闪存，/data 只存状态。
