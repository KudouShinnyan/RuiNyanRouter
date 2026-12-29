# 米家路由器功能对照审计

参考米家 App 路由器插件的选项面逐项对照（只参考功能清单，
不抄代码/资源/图标）。状态：已有 = 本批之前就有；
本批新增 = 本次补齐；做不到 = 绑厂商云/硬件或风险不做，明说原因。
新工具与危险操作一律默认关 + 确认；只读展示直接上。

| 米家选项 | 状态 | 说明 |
|---|---|---|
| 首页网络信息（型号/固件/WAN/网关/DNS） | 本批新增 | 首页网络卡，只读通用来源，查不到明说未知 |
| CPU/内存/温度/运行时长 | 本批新增（负载/温度） | 内存/闪存/运行时长已有，负载与温度本批补 |
| WiFi 概览（SSID/信道/加密） | 本批新增 | 首页网络卡，密码不回显 |
| 设备列表（名字/在线/连接/信号/速率） | 已有 | 名字优先级/改名/隐藏都在 |
| 设备类型识别 | 本批新增 | 按主机名/厂商关键词分类，文字标签不用厂商图标 |
| 离线设备历史 | 本批新增 | device-watch 注册表，首页折叠显示上次在线 |
| 新设备提醒（防蹭网） | 本批新增 | 首次见新 MAC 单独通知，可关，基线不报 |
| 静态 IP 绑定 | 本批新增 | 设备表绑/解绑，只动 ruinyan_ 前缀 UCI 段，冲突拒绝 |
| 设备拉黑/限速/改名/隐藏 | 已有+本批快捷 | device-control 已有，本批设备表直达+状态徽标 |
| WiFi SSID/密码改 | 本批新增 | wifi-settings，只写 UCI，apply 生效，须确认 |
| 信道/频宽/功率 | 本批新增 | wifi-settings；信道建议看 channel-scan（已有） |
| 双频合一 | 本批新增（伪） | 双频同名，选频靠设备；厂商智能引导做不到 |
| 漫游开关 | 本批新增 | 802.11r/k/v UCI 开关，固件不支持会无效 |
| 隐藏 SSID | 本批新增 | wifi-settings set-hidden |
| MAC 过滤黑白名单 | 本批新增（实验） | mac-filter，白名单须主人 MAC |
| 访客 WiFi 设置/定时/portal | 已有 | guest-ssid 定时、guest-portal 兑换码；访客 SSID/密码在 wifi-settings 改 |
| WiFi 二维码 | 已有 | wifi-qr 双频+分享页 |
| DHCP 地址池/租约时长 | 本批新增 | network-settings set-dhcp |
| LAN IP | 本批新增 | 只写 UCI 不重启，明说断联后果 |
| 端口转发 | 已有 | port-forward |
| DMZ | 本批新增 | network-settings dmz，只动 ruinyan_dmz 段 |
| UPnP 开关 | 本批新增 | 装了 miniupnpd 才有；暴露审计已有 |
| QoS/智能限速 | 本批新增（实验，粗粒度） | qos 总封顶；智能按应用优先要 SQM 固件支持，做不到硬凑 |
| 家长控制（时段断网/限速） | 本批新增 | parental-control |
| 防蹭网白名单 | 本批新增（实验） | mac-filter whitelist + 新设备提醒 |
| 定时重启 | 已有 | scheduled-reboot |
| WiFi 定时开关 | 本批新增 | wifi-schedule |
| LED 指示灯/夜间关灯 | 本批新增 | led-control 通用 sysfs |
| 固件升级检查 | 本批新增（检查） | firmware-update 自备检查源；在线升级做不到，走官方后台 |
| 固件 SSH 固化检测 | 已有 | firmware-ssh-check |
| 备份恢复 | 已有 | config-backup，恢复默认预览 |
| 测速 | 已有 | speedtest |
| 信道扫描优化 | 已有 | channel-scan 只建议不自动改 |
| USB 存储信息 | 本批新增 | 首页只读容量 + usb-share |
| Samba/FTP | 本批新增（启停） | 只管固件已装服务，不自动装包 |
| VPN 客户端 | 本批新增（启停） | 已有 WG/OpenVPN 配置启停，凭证不经网页 |
| DDNS | 已有 | ddns |
| IPv6 开关 | 本批新增 | network-settings set-ipv6，只写 UCI |
| 桥接/AP 模式 | 本批新增 | network-settings set-mode，只写 UCI 不重启 |
| 中继模式 | 做不到（只给计划） | 驱动 STA+AP 并发差异大，硬改易锁门外；官方后台有就用官方 |
| Mesh 组网管理 | 做不到 | 绑厂商硬件/协议，通用 UCI 无对应 |
| 智能家居设备联动 | 做不到 | 绑米家云账号与设备生态，本仓不接厂商云 |
| 诊断 | 本批新增 | 首页一键诊断只读逐项报 |
| 日志 | 已有 | log-viewer + 日志框终端（默认关） |
| 管理员密码 | 已有（网页） | 网页界面改密码；系统 root 密码走 SSH passwd，网页不收 |
| 远程管理 | 做不到（公网） | 不把管理界面暴露公网；用 Tailscale/tailnet 进 |
| 流量统计/拓扑 | 已有 | traffic-stats / topology |
| 上下线通知 | 已有 | device-watch + 统一提醒通道 |
| 温度告警/断网监测/来电提醒 | 已有 | temp-alert / net-monitor / power-notify |
