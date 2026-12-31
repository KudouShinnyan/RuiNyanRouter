# RuiNyanRouter

能 SSH 的路由器的轻量工具全家桶：纯 shell 优先、小闪存小内存友好，
工具按需装卸。默认负载轻：能缓存不重复算、能降频不每分钟跑
（非实时工具 tick 默认 5 分钟起）、卡片懒加载、状态先渲染后刷新、
备份自动清理；轻不等于砍功能，够用优先。配套仓库：

- [router-tailscale](https://github.com/KudouShinnyan/router-tailscale)：
  Tailscale 精简版与自管理脚本 `tailscale-start.sh`（下载、校验、
  回滚、锁定、改名、持久化的逻辑只有这一份）。
- [RuiNyanBot](https://github.com/KudouShinnyan/RuiNyanBot)：群机器人，
  专属菜单里的路由器入口调本仓工具。

本仓本体跑在路由器上（要摸 UCI/ubus/iptables/DHCP/WiFi/hosts 等
固件接口），以路由器原生形态交付。router-tailscale 的 Docker 版
给 NAS/服务器/软路由，见该仓说明。

## 工具列表

| 工具 | 状⁠态&#8195;&#8195; | 说明 |
|---|---|---|
| Tailscale 卡片 | 已⁠实⁠装 | [`tools/tailscale-card/`](tools/tailscale-card/) 轻量包装层：状态展示（解析 --json）、动作转发、首次引导下载、本机原生/本机 Docker/外部节点三形态识别与异机提示，下载校验回滚锁定逻辑全在 tailscale-start.sh 一份 |
| SSH 自动恢复 | 已⁠实⁠装 | [`tools/router-ssh/`](tools/router-ssh/)，/etc 重启不持久的机型开机自动恢复公钥与主机密钥，UCI include 挂载，dry-run 可先看（开机时序未重启验证） |
| 管理器入口 | 已⁠实⁠装 | `ruinyan-router.sh`，工具列表、各工具命令转发、本体卸载（保留配置可选）、恢复出厂（清配置，Tailscale/SSH 不动） |
| 网页管理界面 | 已⁠实⁠装<br>默⁠认⁠开 | [`tools/web-ui/`](tools/web-ui/)，静态页+uhttpd CGI，只绑局域网+tailnet、要登录；顶层八分类（首页/设备/网络/代理/软件包/下载文件/工具/配置）单层导航+搜索筛选，代理/软件包 整宽表单；官方页面已有的宽带/WiFi/DHCP 设置不复刻，网络页一键跳官方管理界面（按当前访问地址去端口），WiFi 工具并入网络页，现状首页只读展示，日志框可拖动兼终端，配置页端口/密码/hosts/提醒（无重复的网页界面卡片）；配置表单打开读入现有 UCI/配置值，密码留空不改 |
| 断网监测 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/net-monitor/`](tools/net-monitor/)，ping 多目标判断网/延迟变差/恢复，边沿通知不刷屏，管理器 `net` |
| 设备上下线提醒 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/device-watch/`](tools/device-watch/)，DHCP 租约+ARP 判上下线，提醒带主机名/IP 不只 MAC，走统一提醒通道（Telegram/QQ 官方 Bot/Discord/微信龙虾 ClawBot/企业微信/钉钉/飞书/Bark/邮件/PushPlus/Webhook），管理器 `devices` |
| 网络唤醒 | 已⁠实⁠装 | [`tools/wol/`](tools/wol/)，Wake-on-LAN 唤醒局域网设备，管理器 `wol` |
| 配置备份 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/config-backup/`](tools/config-backup/)，备份路由器配置与工具配置，管理器 `backup` |
| 来电提醒 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/power-notify/`](tools/power-notify/)，路由器开机/来电后发提醒，管理器 `power` |
| 温度提醒 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/temp-alert/`](tools/temp-alert/)，温度超阈值提醒，管理器 `temp` |
| 暴露审计 | 已⁠实⁠装 | [`tools/exposure-audit/`](tools/exposure-audit/)，查哪些端口/服务暴露在外，管理器 `audit` |
| 固件 SSH 检测 | 已⁠实⁠装 | [`tools/firmware-ssh-check/`](tools/firmware-ssh-check/)，检测固件 SSH 状态与固化情况，管理器 `fw-ssh` |
| WiFi 二维码 | 已⁠实⁠装 | [`tools/wifi-qr/`](tools/wifi-qr/)，纯 shell 生成二维码，2.4G/5G 双频切换，卡片内显示+带令牌分享页，密码不出路由器，管理器 `wifi-qr` |
| 信道扫描 | 已⁠实⁠装 | [`tools/channel-scan/`](tools/channel-scan/)，扫周边 WiFi 信道占用帮选信道，管理器 `channel` |
| 流量统计 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/traffic-stats/`](tools/traffic-stats/)，接口/设备流量统计，管理器 `traffic` |
| 设备管控 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/device-control/`](tools/device-control/)，按设备禁网/限速（iptables+tc），到期自动解除，管理器 `control` |
| DDNS | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/ddns/`](tools/ddns/)，动态域名解析更新，管理器 `ddns` |
| DNS 过滤 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/dns-filter/`](tools/dns-filter/)，域名黑名单过滤，管理器 `dns-filter` |
| 测速 | 已⁠实⁠装 | [`tools/speedtest/`](tools/speedtest/)，路由器侧测速，管理器 `speed` |
| 拓扑 | 已⁠实⁠装 | [`tools/topology/`](tools/topology/)，局域网设备拓扑展示，管理器 `topology` |
| 快传 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/file-share/`](tools/file-share/)，两台设备打开同一条带令牌链接牵线直传（WebRTC），文件不经路由器中转，管理器 `share` |
| 访客 portal | 实⁠验<br>默⁠认⁠关 | [`tools/guest-portal/`](tools/guest-portal/)，访客认证放行页，管理器 `guest` |
| MQTT | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/mqtt/`](tools/mqtt/)，MQTT 发布/订阅，需自备 mosquitto，管理器 `mqtt` |
| PXE | 实⁠验<br>默⁠认⁠关 | [`tools/pxe/`](tools/pxe/)，PXE 网络启动服务，管理器 `pxe` |
| 访客 SSID 定时 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/guest-ssid/`](tools/guest-ssid/)，访客 SSID 按时段开关，管理器 `guest-ssid` |
| 自定义脚本 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/custom-scripts/`](tools/custom-scripts/)，主人专属，二次确认+审计+超时，网页不收脚本内容，管理器 `custom` |
| UDP 中继卡片 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/udp-relay/`](tools/udp-relay/)，UDP-over-TCP 中继（语音/WireGuard 受限/DNS），监听/目标/端口/token/自启可配，已有语音部署认领不打断，只绑回环/局域网/tailnet，管理器 `udp-relay` |
| 端口转发 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/port-forward/`](tools/port-forward/)，UCI firewall redirect 只动自有前缀段，敏感端口须确认，没公网 IP 时明说外网连不进来，管理器 `forward` |
| 定时重启 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/scheduled-reboot/`](tools/scheduled-reboot/)，按时段/星期重启，开机不满 10 分钟跳过、同日只重启一次，管理器 `reboot` |
| 日志查看 | 已⁠实⁠装 | [`tools/log-viewer/`](tools/log-viewer/)，只读白名单来源（系统/内核/工具/中继），行数上限、敏感串打码，管理器 `logs` |
| 固件API/兼容模式 | 已⁠实⁠装 | [`tools/firmware-api/`](tools/firmware-api/)，六项功能逐项探固件 API 路（ubus/UCI）与兼容路（/proc/租约/iptables），模式 auto 默认跟固件自动选、api/compat 可强制切换，管理器 `fw-api` |
| WiFi 定时开关 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/wifi-schedule/`](tools/wifi-schedule/)，主 WiFi 按时段/星期开关，手动覆盖，关后有线/tailnet 仍可进，管理器 `wifi-sched` |
| 指示灯 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/led-control/`](tools/led-control/)，夜间关灯通用 sysfs，没 LED 明说，管理器 `led` |
| WiFi 设置 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/wifi-settings/`](tools/wifi-settings/)，命令行工具：SSID/密码/信道/频宽/功率/隐藏/漫游/双频同名，只写 UCI、apply 生效，管理器 `wifi-set`；网页不复刻，改这些跳官方管理界面 |
| 网络设置 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/network-settings/`](tools/network-settings/)，命令行工具：WAN/DHCP 池/LAN IP/IPv6/DMZ/UPnP/AP 模式，只写 UCI 不自动重启，管理器 `net-set`；网页不复刻，改这些跳官方管理界面 |
| 家长控制 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/parental-control/`](tools/parental-control/)，按设备时段断网/限速，管理器 `parental` |
| MAC 过滤 | 实⁠验<br>默⁠认⁠关 | [`tools/mac-filter/`](tools/mac-filter/)，黑/白名单防蹭网，白名单先设主人 MAC，管理器 `mac-filter` |
| QoS 总限速 | 实⁠验<br>默⁠认⁠关 | [`tools/qos/`](tools/qos/)，总带宽封顶不是智能 QoS，管理器 `qos` |
| USB/Samba/FTP | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/usb-share/`](tools/usb-share/)，外置存储只读信息+Samba/FTP 启停（只管已装服务），管理器 `usb` |
| VPN 客户端 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/vpn-client/`](tools/vpn-client/)，已有 WireGuard/OpenVPN 配置启停，管理器 `vpn` |
| 固件版本检查 | 已⁠实⁠装 | [`tools/firmware-update/`](tools/firmware-update/)，自备检查源比对，不接厂商云不自动升级，管理器 `fw-update` |
| Git 同步+12 点子 | 已实装<br>默认关 | [`tools/router-plus/`](tools/router-plus/) 一份 shell 共用：Git 同步/云同步/证书/ACME 签发/fail2ban/DNS 记录/更新哨兵/通知中心/配置回滚/服务看门狗（按需勾选）/局域网哨兵/在家离家/家庭首页/流量洞察/一键迁移，通知走提醒通道，无常驻 |
| SSH 客户端 | 已实装<br>默认关 | [`tools/ssh-client/`](tools/ssh-client/)，自带 dbclient 连其他 SSH 主机：主机列表、密钥/密码登录、终端式远程执行记当前路径和历史，启用须确认、命令审计 |
| 终端快捷命令 | 已实装<br>默认关 | [`tools/shell-shortcuts/`](tools/shell-shortcuts/) ruinyan 入口、opkg 保留 PATH，bin+profile.d 注入 PATH 与 alias，SSH/网页终端生效，重启自动恢复 |
| OpenWrt 包管理器 | 已实装<br>默认关 | [`tools/opkg/`](tools/opkg/) opkg 精简版装 OpenWrt 生态包到独立目录，搜索/装卸/兼容性自动判、包服务开机自启适配（procd/uci垫片），启用须确认 |
| 统一自启管理 | 已实装<br>默认关 | [`tools/autostart/`](tools/autostart/) 工具/opkg服务/自定义脚本逐项启用停用排顺序，网页/Tailscale/SSH恢复特殊只看不动 |
| 任务管理器 | 已实装<br>默认关 | [`tools/task-manager/`](tools/task-manager/) 进程列表搜索排序，结束进程确认、关键进程拦下，与自启互链 |
| 文件管理器 | 已实装<br>默认关 | [`tools/file-manager/`](tools/file-manager/) 浏览/上传下载/改名删除确认/占用，白名单目录，敏感文件拦下 |
| 日志中心 | 已实装<br>默认关 | [`tools/log-center/`](tools/log-center/) 各工具与系统日志汇总筛选导出，敏感串打码；启用后每5分钟落持久日志 `state/persist.log`（128KB轮转），重启后可查重启前最后动作 |
| 连接查看 | 已实装<br>默认关 | [`tools/connections/`](tools/connections/) 连接数/源目的/排行，只读 |
| 定时任务管理 | 已实装<br>默认关 | [`tools/cron-manager/`](tools/cron-manager/) cron 增删，工具与用户条目分开，工具条目只看不删 |
| 备份管理 | 已实装<br>默认关 | [`tools/backup-manager/`](tools/backup-manager/) 逐份列部署/配置备份大小时间，手动备份可命名，逐份删除/恢复确认，保留最新N份可自动清理 |
| 存储清理 | 已实装<br>默认关 | [`tools/storage-clean/`](tools/storage-clean/) 闪存排行，清旧备份缓存确认，配置/状态/Tailscale/SSH 不碰 |
| 一键加速 | 已实装<br>默认关 | [`tools/boost/`](tools/boost/) 指定设备限时优先带宽超时恢复，tc HTB，确认后落 |
| 旧路由迁移 | 已实装<br>默认关 | [`tools/wan-import/`](tools/wan-import/) 接法引导/探测/手动填 PPPoE 确认写入，密码不回显不承诺自动找回 |
| 应用商店加速 | 已实装<br>默认关 | [`tools/store-accel/`](tools/store-accel/) 商店域名 DNS 优选钉 hosts 每日刷新，收益不打包票 |
| 代理（mihomo / sing-box） | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/clash-card/`](tools/clash-card/)，精简内核管理：软件包按需拉取、订阅本地600掩码、模式/节点切换、日志，控制器回环+secret，管理器 `clash` |
| 软件包 | 已⁠实⁠装<br>默⁠认⁠关 | [`tools/extras/`](tools/extras/)，可选附加组件按需拉取/删除：闪存模式装 /data 重启还在，RAM 模式装 /tmp 开机重新下载校验（配置存闪存）；镜像优先、sha256 校验，成品在 RuiNyanRouter-Extras Releases |
| 米哈游助手（自动兑换+签到） | 已实装<br>默认关 | [`tools/genshin-helper/`](tools/genshin-helper/) 等四张卡（原神/星铁/绝区零/崩坏三，排寒霜/无尽前面）共用 Extras 组件 mihoyo-helper 二进制：巡查内置官方源、自定义渠道试拉判支持、cookie 登记/邮件登记（主题「自动兑换登记」，卡里一键 mailto 模板/复制模板）、手动兑/每日签到（共用登记cookie，默认关）/最近结果、定时巡查新码自动兑，通知走提醒通道；cookie 本机600不入仓 |
| 寒霜/无尽自动兑换 | 已实装<br>默认关 | [`tools/wos-redeem/`](tools/wos-redeem/) + [`tools/wjdr-redeem/`](tools/wjdr-redeem/) 两张卡共用 Extras 组件 wos-redeem 二进制：渠道增减（自定义源试拉判支持）、登记/手动兑/每日签到（共用登记cookie，默认关）/最近结果、定时巡查新码自动兑、邮件登记扫信（主题「自动兑换登记」，卡里一键 mailto 模板/复制模板），通知走 notify.conf；凭证本机600不入仓 |

## 快速开始

### 1. 开 SSH 流程

拿到 root SSH 后后面的步骤通用。

<details>
<summary><b>小米 / Padavan / OpenWrt / 极路由 / K2P / 梅林 / 通用 Linux（点开看）</b></summary>

<details>
<summary>小米 AX3000T 原厂固件（XMiR-Patcher，实测）</summary>

1. 电脑连路由器，下载 XMiR-Patcher（GitHub 搜 `openwrt-xiaomi/xmir-patcher`），Windows 运行 `run.bat`，macOS/Linux 运行 `./run.sh`（需 Python 3.8+）。
2. IP 非默认 `192.168.31.1` 先选 `1 - Set IP-address` 改 IP。
3. 选 `2 - Connect to device (install exploit)`，输入路由器后台管理密码，临时开启 SSH。
4. 选 `0` 退出。固化（`6 - Install permanent SSH`）可选，装完再回来做也行，不固化重启后 SSH 可能没了要重开。
5. 验证 `ssh root@192.168.31.1`，密码默认 `root`。WinSCP 选 SCP（dropbear 无 sftp-server）。
</details>

<details>
<summary>Padavan（老毛子，如 K2P）</summary>

1. 登录后台（常见默认 `192.168.123.1`，账号密码常见 `admin/admin`，以固件为准）。
2. 系统管理 → 服务 → 启用 SSH 服务，端口默认 22，保存应用。
3. 验证 `ssh root@192.168.123.1`，密码为后台管理员密码（改过后台密码就用新密码；部分固件需先在管理员设置改一次密码才生效）。
4. 持久目录常用 `/etc/storage`，脚本与状态放那里重启不丢。
</details>

<details>
<summary>OpenWrt</summary>

1. 官方 OpenWrt 默认已开 dropbear SSH（LAN 侧 22 端口），首次先在 LuCI（`192.168.1.1`）或 telnet/串口给 root 设密码：LuCI 系统 → 管理权 → 设置密码，或命令行 `passwd`。
2. 没开时 LuCI 系统 → 管理权 → SSH 访问确认启用、端口 22、接口选 LAN；或命令行 `/etc/init.d/dropbear enable && /etc/init.d/dropbear start`。
3. 验证 `ssh root@192.168.1.1`。公钥在 LuCI 系统 → 管理权 → SSH 密钥添加。
4. 不要把 22 端口开放到 WAN/公网。
</details>

<details>
<summary>极路由（HiWiFi，如极路由2 HC5761）</summary>

1. 原厂固件 SSH 默认关，用社区工具 hiwifi-ssh-launcher（GitHub 搜 `imcdd/hiwifi-ssh-launcher`）在局域网电脑运行，按提示填路由器 IP（默认 `192.168.199.1`）回车临时打开 22 端口。固件太旧开不了时先升级官方固件到 1.4.x 再试。
2. 打开后有时间限制（约 5 分钟自动关），马上连接：`ssh root@192.168.199.1`，密码为后台管理密码。老 dropbear 算法兼容参数：`ssh -oKexAlgorithms=+diffie-hellman-group14-sha1 -oHostKeyAlgorithms=+ssh-rsa -oPubkeyAcceptedAlgorithms=+ssh-rsa root@192.168.199.1`。
3. 要长期用：连上后往 `/etc/rc.local` 加一行 `/usr/sbin/dropbear -P /var/run/dropbear.1.pid -p 1022`，重启后用 1022 端口连；或刷 OpenWrt/Padavan 后按上面对应流程。
</details>

<details>
<summary>斐讯 K2P 官方固件</summary>

官方固件没有 SSH 开关，常见路子是先开 telnet 再装 dropbear，分版本：

1. 官改固件：高级设置里直接打开 telnet/SSH，SSH 用户名 `admin`，密码为后台密码，连 `192.168.2.1`。
2. 官方固件 V22.5.7.85 及以前：配置文件恢复法开 telnet（按 WAN 口 MAC 生成配置文件，后台恢复配置，重启后 telnet 连 `192.168.2.1`）；之后版本加密方式变了，此法失效，改刷官改或 Breed 后再开。
3. telnet 进去后装 SSH：`opkg install` 对应 mt7621 的 dropbear 包，`/etc/init.d/dropbear enable`，`passwd root` 设密码，`/etc/init.d/dropbear start`，之后 `ssh root@192.168.2.1`。装好 SSH 建议关 telnet（无密码风险）。
4. 金色博通版（B1/B2）与银色版（A1/A2）固件不通用，刷官改/Breed 前先分清版本。
</details>

<details>
<summary>梅林（Asuswrt-Merlin，华硕等）</summary>

1. 后台（常见 `192.168.50.1` 或 `router.asus.com`）系统管理 → 系统设置 → 启用 SSH 选 `LAN only`，端口默认 22，应用本页面设置。
2. 同页 Enable JFFS custom scripts and configs 选「是」（脚本自启用）。
3. 验证 `ssh admin@192.168.50.1`（用户名为后台登录名），密码为后台密码。持久目录 `/jffs`。
</details>

<details>
<summary>小米老机型开发版固件（mini / 3G / Pro 等）</summary>

1. 先刷对应机型开发版 ROM（稳定版不支持开 SSH）。
2. 米家/MiWiFi App 绑定路由器后，打开 `d.miwifi.com/rom/ssh` 下载 SSH 工具包，记下页面给的 root 密码。
3. 工具包 bin 改名 `miwifi_ssh.bin` 放 FAT32 U 盘根目录（删掉其他 bin），断电插 U 盘，按住 reset 通电，黄灯闪烁松手，自动重启后蓝灯。
4. 验证 `ssh root@192.168.31.1`，密码为下载页给的那串；老 dropbear 可能要加 `-oKexAlgorithms=+diffie-hellman-group1-sha1`。
</details>

<details>
<summary>通用 Linux（NAS / 软路由 / 服务器）</summary>

1. Debian/Ubuntu：`sudo apt install openssh-server && sudo systemctl enable --now ssh`。
2. 其他发行版装 openssh-server 后启用 sshd 服务；确认防火墙放行 22（或自定端口）。
3. 验证 `ssh <用户>@<IP>`；公钥加到 `~/.ssh/authorized_keys`（目录 700、文件 600）。
</details>

开 SSH 风险自担，不要把 22 端口映射到公网。
</details>


拉脚本统一先放 `/tmp`（所有固件都有，不用管持久目录在哪）；`install` 自己探测持久目录（小米/OpenWrt `/data`、Padavan `/etc/storage`、梅林 `/jffs`、Entware `/opt`，逐个试写、tmpfs/ramfs 不算持久），把整包装过去，安装日志会写清位置；都没有就不装到 `/tmp`，明说装外置存储后再跑。

### 2. curl 拉脚本整包安装（路由器 SSH 里）

路由器自带 `wget` 不支持 https，用 `curl`。SSH 登录后整段跑
（经 gh-proxy 镜像，国内一般通）：

```sh
curl -L -o /tmp/ruinyan-router.sh https://gh-proxy.com/https://raw.githubusercontent.com/KudouShinnyan/RuiNyanRouter/main/ruinyan-router.sh && chmod +x /tmp/ruinyan-router.sh && /tmp/ruinyan-router.sh install
```

镜像不通换直连（或把 `gh-proxy.com` 换其他镜像前缀如
`mirror.ghproxy.com`）：

```sh
curl -L -o /tmp/ruinyan-router.sh https://raw.githubusercontent.com/KudouShinnyan/RuiNyanRouter/main/ruinyan-router.sh && chmod +x /tmp/ruinyan-router.sh && /tmp/ruinyan-router.sh install
```

也可以电脑下载脚本用 WinSCP 传到 `/tmp/` 再 `chmod +x` 跑 `install`。
`install` 拉整包（镜像优先、直连兜底）解压到探测到的持久目录
（如 `/data/ruinyan-router/`），保留已有 config/state/custom/备份，
日志写清安装位置与下一步命令；之后日常用持久目录那份管理器，
`/tmp` 那份重启会没。下面命令以安装目录为当前目录。
卡片首次引导下载 tailscale-start.sh、脚本下载架构包时都先直连
GitHub，不通逐个换镜像（mirror.ghproxy.com、gh-proxy.com、
ghfast.top、ghproxy.net），校验不过换下一个源；镜像列表
`MIRRORS` 可环境变量覆盖。

### 3. Tailscale 卡片（首次运行、授权、开机自启）

脚本不在时首次引导下载 tailscale-start.sh 并无参运行；首次
授权两次（路由器加入、使用方机器加入，是两个不同链接），
装完先验稳至少 10 分钟，再配开机自启：卡片转发
`persist`（自动检测 systemd/UCI/钩子/cron、推荐排第一、
开机短命启动连续 3 次自动撤销防重启循环），
`persist status` 查、`persist remove` 撤销。设备名新装默认
`ruinyan-tailscale-router-xxxx`（Docker 版
`ruinyan-tailscale-docker-xxxx`），老安装升级不改名，
想改用 `rename`。

```sh
sh tools/tailscale-card/tailscale-card.sh status
sh tools/tailscale-card/tailscale-card.sh status --json
sh tools/tailscale-card/tailscale-card.sh install
sh tools/tailscale-card/tailscale-card.sh update
```

### 4. 网页管理界面（安装后默认开，仅此项例外；其他工具仍默认关）

```sh
sh tools/web-ui/web-ui.sh start   # 默认开，可手动 disable 关闭
sh tools/web-ui/web-ui.sh status
```

启动后脚本会输出完整地址，浏览器打开任一地址即可：

- 局域网 IP 地址
- `http://ruinyan.home:<实际端口>/`（`ruinyan.home` 自动写进
  自有增量 hosts 指向路由器局域网 IP，并挂 dnsmasq）
- MagicDNS 与 tailnet IP 地址

默认密码 `ruinyan`，新装登录后有首次向导（改密码、只读账号、
端口），也可在配置页改密码（验旧密码）和端口。端口被占用时
启动自动顺延，输出的地址按实际端口。忘了密码可在 SSH 里重置
回默认：`ruinyan reset-password`。

只绑局域网与 tailnet，与官方界面不同端口。可设只读密码给
家人看状态（服务端拦写操作）。

配置页还能编辑 hosts（预览差异确认、备份回滚、关键域名保护，
挂 dnsmasq addn-hosts）和提醒通道（Telegram/QQ 官方 Bot/
Discord/微信龙虾 ClawBot/企业微信/钉钉/飞书/Bark/邮件/
PushPlus/Webhook，默认关、带测试发送）。

表单带统一 datatype 校验；接口统一走
`action=api&v=1&resource=…`（旧 action 兼容），见
[`docs/api.md`](docs/api.md)。四语语言包全内置本地、直接本地加载，不从仓库
拉取，断网也能切语言。细节见 [`tools/web-ui/README.md`](tools/web-ui/README.md)。

### 5. 可选：SSH 密钥持久化（输密码也行）

装完后再考虑。这类机型 `/etc` 重启常不持久（authorized_keys、主机密钥会被冲），想免密公钥登录才配本仓 [`tools/router-ssh/`](tools/router-ssh/) 开机恢复（先看 [`tools/router-ssh/README.md`](tools/router-ssh/README.md)，含未验证项）：

```sh
sh tools/router-ssh/install-router-ssh.sh --dry-run
sh tools/router-ssh/install-router-ssh.sh
```

## Tailscale 三种形态

卡片检测后按形态显示，不重复装：

- **本机原生**：路由器上跑 tailscale-start.sh，卡片转发其子命令
  （`status/versions/check-update/update/install/rename/persist/stop/restart`，
  解析 `--json` 输出，不抠人看文本）。
- **本机 Docker**（软路由/NAS 同机有 Docker）：检测认自有标签
  `ruinyan.managed=true`，显示「Docker 版已安装」，不另装原生版；
  更新拉新镜像重建容器、登录状态卷保留；卸载默认保留登录卷，
  连状态一起删须二次确认。非自有标签的同名容器只报告不动手，
  确认导入后才接管。
- **外部节点**（异机，如 Docker 版在 NAS）：卡片自动读
  `tailscale status --json` 的 peers 线索（主机名/系统/版本/出口
  广播/子网路由/SOCKS5 可选探测），只能标「疑似外部节点」，
  形态分不清不写死。卡片只做状态提示、手动标注
  （Docker/直接跑/官方客户端/不用管，按节点记住）、
  一键复制更新/卸载命令贴到异机执行，不做异机远程接管。
  疑似提示可「知道了，不用管」，节点消失或换新才再提示。

## 锐喵CQ 联动

锐喵CQ 内置 SSH 的系统选择含「路由器」一档，常用命令直接调
tailscale-start.sh 子命令（安装 router-tailscale、status、
check-update、update、persist 等一键菜单），与本仓卡片是同一套
能力的两个入口。细节见 [`docs/ruinyancq-ssh.md`](docs/ruinyancq-ssh.md)。

## 目录

路由器端装在探测到的持久目录下 `ruinyan-router/`（AX3000T 实测
`/data/ruinyan-router/`，bin/tools/config/state/backup/custom），
日志走 `/tmp/ruinyan-router/` 轮转护闪存；SSH 自动恢复独立
`router-ssh/`（同在持久目录下），一件事一个目录不混放。
仓库目录与路由器端结构镜像对应。

爱发电：afdian.com/a/RuiNyan

更新本体：`ruinyan update --confirm`（或 `sh ruinyan-router.sh update --confirm`）拉仓库最新整包覆盖程序文件，保留 config/state/custom/备份与已装软件包，网页界面更新后自动重启；网页配置页底部也有「更新 RuiNyanRouter」按钮，确认后执行。

卸载本体：`sh ruinyan-router.sh uninstall --dry-run` 先看计划，`--confirm` 执行（默认保留配置，`--purge --confirm --confirm-delete-config` 卸干净）；网页配置页底部也有卸载入口。Tailscale 本体与 SSH 自动恢复保留不动。

恢复出厂设置：`sh ruinyan-router.sh factory-reset --dry-run` 先看计划，`--confirm --confirm-delete-config` 执行：停全部工具、摘定时、卸 hosts 挂载，清空 config/state/custom/备份，程序与已装软件包保留，网页回默认开/默认密码 `ruinyan`/端口 18080 并重启；网页配置页底部也有入口。Tailscale 与 SSH 自动恢复不动。
