# 官方管理界面配置对照

小米官方网页管理界面能改的常用配置，在 RuiNyanRouter 里同分类
合并复刻，不用再开两个界面。逐项固件 API（ubus/UCI）优先、
兼容兜底，工具卡挂 API/兼容徽标（firmware-api 卡）。

| 官方配置 | 我们 | 状态 |
|---|---|---|
| WAN 上网方式 DHCP/PPPoE/静态 IP | network-settings `set-wan` | 已有，改前备份 UCI、只写不重启、密码不回显 |
| LAN IP | network-settings `set-lan-ip` | 已有，私网校验+改前备份 |
| DHCP 地址池/租约 | network-settings `set-dhcp` | 已有 |
| 静态 IP 绑定 | 首页设备表绑 IP | 已有 |
| WiFi SSID/密码/信道/频宽/功率/隐藏/漫游/双频同名 | wifi-settings | 已有，只写 UCI，apply 生效 |
| WiFi 定时开关 | wifi-schedule | 已有 |
| 访客 WiFi | guest-ssid + guest-portal | 已有 |
| 端口转发 | port-forward | 已有，只动 ruinyan_ 段 |
| DMZ / UPnP | network-settings | 已有 |
| DDNS | ddns | 已有 |
| IPv6 开关 | network-settings `set-ipv6` | 已有 |
| 防火墙/安全 | network-settings `firewall` 状态 + WAN ping 开关、mac-filter、parental-control、exposure-audit | 已有 |
| 管理员密码 | 网页配置页改密码 + SSH reset-password | 已有（我们自己的网页密码；官方后台密码不代改） |
| 固件升级检查 | firmware-update | 部分：报版本+自备检查源，不接厂商云、不自动升级 |
| 重启 / 定时重启 | scheduled-reboot（含立即重启确认） | 已有 |
| 恢复出厂 | network-settings `factory-reset` 入口说明 | 只做说明，不自研擦除；官方后台/Reset 键/firstboot 手动 |
| 备份恢复 | config-backup | 已有 |
| 指示灯 | led-control | 已有 |
| 设备禁网/限速 | device-control + 首页快捷 | 已有 |
| 测速/流量/拓扑 | speedtest / traffic-stats / topology | 已有 |
| USB 存储/Samba/FTP | usb-share | 已有，只启停固件已装服务 |
| 米家云绑定/智能家居联动/官方 App 远程 | — | 不复刻：绑厂商账号云生态，明说 |
| Mesh 组网管理 | — | 做不到：绑厂商硬件 |

危险项（改 LAN IP/WAN/模式/恢复出厂）口径：强确认、
改前自动备份 UCI 到 config/uci-backup、只写 UCI 不自动重启、
输出写清回滚办法。真机只读核查，不真改现网配置。

参考方式：经 SSH 只读核对官方页面文件结构（LuCI controller
目录）与 UCI/ubus 落点，只学功能清单与配置落点，不抄小米
代码/资源入仓；未登录官方管理界面看（不索要管理员密码）。
