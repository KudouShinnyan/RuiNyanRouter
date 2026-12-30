# 官方管理界面配置对照

口径：官方页面已有的设置（宽带/WiFi/DHCP 等）网页不复刻一份，
避免写错 UCI 翻车、也不跟固件版本对齐维护；网络页放「官方管理
界面」跳转，按当前访问地址去端口拼（局域网/ruinyan.home/tailnet
自适应）。只复刻米家有官方没有的、和我们自己的工具；现状在首页
只读展示。wifi-settings/network-settings 保留为命令行工具（默认关）。

| 官方配置 | 我们 | 状态 |
|---|---|---|
| WAN 上网方式 DHCP/PPPoE/静态 IP | 网页跳官方界面；命令行 network-settings `set-wan` | 网页不复刻 |
| LAN IP | 网页跳官方界面；命令行 `set-lan-ip` | 网页不复刻 |
| DHCP 地址池/租约 | 网页跳官方界面；命令行 `set-dhcp` | 网页不复刻 |
| 静态 IP 绑定 | 首页设备表绑 IP | 已有 |
| WiFi SSID/密码/信道/频宽/功率/隐藏/漫游/双频同名 | 网页跳官方界面；命令行 wifi-settings | 网页不复刻 |
| WiFi 定时开关 | wifi-schedule | 已有 |
| 访客 WiFi | guest-ssid + guest-portal | 已有 |
| 端口转发 | port-forward | 已有，只动 ruinyan_ 段 |
| DMZ / UPnP | 网页跳官方界面；命令行 network-settings | 网页不复刻 |
| DDNS | ddns | 已有 |
| IPv6 开关 | 网页跳官方界面；命令行 `set-ipv6` | 网页不复刻 |
| 防火墙/安全 | mac-filter、parental-control、exposure-audit；WAN ping 命令行 network-settings | 网页只留自有工具 |
| 管理员密码 | 网页配置页改密码 + SSH reset-password | 已有（我们自己的网页密码；官方后台密码不代改） |
| 固件升级检查 | firmware-update | 部分：报版本+自备检查源，不接厂商云、不自动升级 |
| 重启 / 定时重启 | scheduled-reboot（含立即重启确认） | 已有 |
| 恢复出厂 | 跳官方界面 / Reset 键 / firstboot 手动 | 不自研擦除 |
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
