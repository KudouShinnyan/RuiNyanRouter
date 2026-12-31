# 工具状态表

状态分三档：已实装 / 实验 / 规划中。做完一个改一个，不贪多。

| 工具 | 状⁠态&#8195;&#8195; | 备注 |
|---|---|---|
| Tailscale 卡片（包装层） | 已⁠实⁠装 | 逻辑在 router-tailscale 的 tailscale-start.sh |
| SSH 自动恢复 | 已⁠实⁠装 | 开机时序未重启验证 |
| 管理器入口 | 已⁠实⁠装⁠（⁠最⁠小⁠版⁠） | 工具列表与转发 |
| 断网/延迟监测 | 已实装<br>手动可用<br>定时默认关 | `tools/net-monitor/`，ping 多目标，断网/变差/恢复边沿通知，真机待验 |
| 设备在线检测 | 已实装<br>手动可用<br>定时默认关 | `tools/device-watch/`，DHCP 租约 + ARP，上下线通知带主机名/IP，接统一提醒通道（notify.conf）+自有 webhook，真机待验 |
| 设备管控（禁网/限速） | 已实装<br>手动可用<br>定时默认关 | `tools/device-control/`，iptables 链+tc HTB，到期自动解除；硬件加速可能绕过，真机待验 |
| 远程唤醒电脑 | 已⁠实⁠装 | `tools/wol/`，纯 shell 魔术包，无常驻，真机待验 |
| 配置自动备份 | 已实装<br>手动可用<br>定时默认关 | `tools/config-backup/`，tar.gz+sha256+轮转，恢复默认 dry-run，真机待验 |
| 网页管理界面/状态面板 | 已⁠实⁠装<br>默⁠认⁠开 | 静态页+CGI，只绑局域网+tailnet、要登录、端口 18080；工具页全部工具露面，手动工具直接可用、混合类定时单独开关、真常驻未启用只露启用（白名单固定动作，网页启停同步 cron tick 标记行）；配置表单打开读入现有值（宽带/DHCP/WiFi 等，密码留空不改），无重复网页界面卡片；配置页含改密码（验旧密码，SSH reset-password 兜底）/hosts/提醒通道；enable/start 写 ruinyan.home 映射并按实际端口显示局域网+MagicDNS/tailnet IP 地址 |
| hosts 编辑 | 已⁠实⁠装 | 网页配置页编辑，/data 持久 hosts 挂 dnsmasq addn-hosts（UCI 追加列表），保存前差异确认、校验+备份+回滚、关键域名保护；真机挂载重启待验 |
| 提醒通道配置 | 已⁠实⁠装⁠基⁠础⁠版⁠，⁠默⁠认⁠关 | 网页配置页分组卡片 Telegram/QQ 官方 Bot/Discord/微信龙虾 ClawBot/企业微信/钉钉/飞书/Bark/邮件/PushPlus/Webhook，配置 600、掩码回显、测试发送，统一入口 notify.sh；真机真发待验 |
| WiFi 信道扫描/优化建议 | 已⁠实⁠装 | `tools/channel-scan/`，只建议不自动改，真机待验 |
| 每设备流量统计 | 已实装<br>手动可用<br>定时默认关 | `tools/traffic-stats/`，接口计数+日统计，可选 iptables 记账链（硬件加速可能绕过），真机待验 |
| 定时宽带测速 | 已⁠实⁠装 | `tools/speedtest/`，下载+延迟，iperf3 可选，真机待验 |
| 来电/重启提醒 | 已实装<br>手动可用<br>定时默认关 | `tools/power-notify/`，boot_id+心跳估停机时长，真机待验 |
| 温度过热告警 | 已实装<br>手动可用<br>定时默认关 | `tools/temp-alert/`，thermal_zone，滞回防抖，没传感器报 unknown，真机待验 |
| UPnP/端口暴露审计 | 已⁠实⁠装 | `tools/exposure-audit/`，只查不改，真机待验 |
| 固件更新与 SSH 固化失效检测 | 已实装<br>手动可用<br>定时默认关 | `tools/firmware-ssh-check/`，版本基线+SSH/公钥/恢复件核对，真机待验 |
| 访客网络定时开关 | 已实装<br>手动可用<br>定时默认关 | `tools/guest-ssid/`，认 network=guest 段，时段/星期/跨午夜/手动覆盖，只在变化时重载 WiFi，没 SSID 拒绝硬开，真机待验 |
| WiFi 二维码分享页 | 已⁠实⁠装 | `tools/wifi-qr/`，shell+awk 生成 QR 不联网，2.4G/5G 双频认 band 映射、分享页与网页卡片可切换，无常驻，真机待验 |
| 局域网临时文件快传 | 已实装<br>默认关 | `tools/file-share/`，牵线直传：路由器只中转 WebRTC 信令不存文件，令牌路径+到期自停，真机待验 |
| 网络拓扑图 | 已⁠实⁠装 | `tools/topology/`，文本/JSON/HTML，只看局域网一层 |
| 访客兑换码 portal | 实验<br>手动可用<br>定时默认关 | `tools/guest-portal/`，码手动发/自动发卡，DROP 链先 dry-run，真机待验 |
| MQTT 小服务器 | 已实装<br>默认关 | `tools/mqtt/`，管 mosquitto，没装明说，真机待验 |
| PXE 网络启动 | 实验<br>手动可用<br>定时默认关 | `tools/pxe/`，dnsmasq TFTP+DHCP 66/67，启动文件自备，真机待验 |
| DNS 广告过滤 | 已实装<br>手动可用<br>定时默认关 | `tools/dns-filter/`，白名单+条数上限+卸挂载，真机待验 |
| DDNS（IPv4/IPv6） | 已实装<br>手动可用<br>定时默认关 | `tools/ddns/`，模板更新，私网/CGNAT 明说，真机待验 |
| 自定义脚本/二进制 | 已实装<br>手动可用<br>定时默认关 | `tools/custom-scripts/`，主人专属：运行二次确认、超时、审计、名字白名单，网页不收脚本内容，真机待验 |
| UDP 中继卡片 | 已实装<br>默认关 | `tools/udp-relay/`，UDP-over-TCP 中继（Discord/游戏语音、WireGuard 受限、DNS），监听/固定目标/白名单/token 轮换/自启可配，已有语音部署认领不打断，只绑私网+token 鉴权 |
| 端口转发 | 已实装<br>手动可用<br>定时默认关 | `tools/port-forward/`，UCI firewall redirect 只动 ruinyan_ 前缀，敏感端口确认，没公网 IP 明说，真机待验 |
| 定时重启 | 已实装<br>手动可用<br>定时默认关 | `tools/scheduled-reboot/`，星期/时刻，开机不满10分钟跳过、同日只一次，真机待验 |
| 日志查看 | 已⁠实⁠装 | `tools/log-viewer/`，只读白名单来源，行数上限+敏感串打码 |
| 固件API/兼容模式 | 已⁠实⁠装 | `tools/firmware-api/`，六项功能逐项探固件API路（ubus/UCI）与兼容路（/proc/租约/iptables），模式 auto（默认跟固件自动选）/api/compat 可切换，真机待验 |
| 首页网络信息/诊断 | 已⁠实⁠装⁠（⁠只⁠读⁠） | web-ui status 扩展 network（型号/固件/WAN/网关/DNS/负载/温度/WiFi 概览/USB 存储），一键诊断只读逐项报；设备类型标签、离线历史、绑 IP/拉黑/限速快捷操作在设备表 |
| 新设备提醒/离线历史 | 已实装<br>手动可用<br>定时默认关 | `tools/device-watch/` 注册表（首次/最近在线，600），新 MAC 单独通知（可关），首次建表不报 |
| WiFi 定时开关 | 已实装<br>手动可用<br>定时默认关 | `tools/wifi-schedule/`，主 WiFi 时段/星期/跨午夜/手动覆盖，只在变化时重载，真机未真关验 |
| 指示灯 | 已实装<br>手动可用<br>定时默认关 | `tools/led-control/`，sysfs 列/开关/夜间关灯，无 LED 明说，真机未真关验 |
| WiFi 设置 | 已实装<br>手动可用<br>定时默认关 | `tools/wifi-settings/`，命令行工具：SSID/密码/信道/频宽/功率/隐藏/漫游/双频同名，只写 UCI+apply，真机未真改验；网页不复刻，跳官方管理界面 |
| 网络设置 | 已实装<br>手动可用<br>定时默认关 | `tools/network-settings/`，命令行工具：WAN/DHCP 池/LAN IP/IPv6/DMZ/UPnP/AP 模式，只写 UCI 不自动重启，真机未真改验；网页不复刻，跳官方管理界面 |
| 家长控制 | 已实装<br>手动可用<br>定时默认关 | `tools/parental-control/`，时段断网（自有链）/限速转交 device-control，真机待验 |
| MAC 过滤 | 实验<br>手动可用<br>定时默认关 | `tools/mac-filter/`，黑/白名单只拦无线转发，白名单须主人 MAC，真机待验 |
| QoS 总限速 | 实验<br>手动可用<br>定时默认关 | `tools/qos/`，tc HTB 总封顶非智能 QoS，与每设备限速二选一，真机待验 |
| USB/Samba/FTP | 已实装<br>手动可用<br>定时默认关 | `tools/usb-share/`，挂载容量只读，Samba/FTP 只启停已装服务不装包 |
| VPN 客户端 | 已实装<br>手动可用<br>定时默认关 | `tools/vpn-client/`，已有 WG/OpenVPN 接口启停，凭证不经网页 |
| 固件版本检查 | 已⁠实⁠装 | `tools/firmware-update/`，自备 https 检查源，不接厂商云不自动升级 |
| mihomo/sing-box代理 | 已实装<br>默认关 | `tools/clash-card/`，精简内核管理，订阅不入仓，精简内核 软件包按需拉取（/data/clash-bin） |
| 其它代理（xray / hysteria / shadowsocks / gost） | 已实装<br>默认关 | `tools/single-proxy/`，一个节点、SOCKS 默认回环、密钥本地600掩码，内核软件包按需拉取 |
| 软件包 | 已实装<br>手动可用<br>定时默认关 | `tools/extras/`，可选附加组件按需拉取/删除：闪存模式装 /data 重启还在，RAM 模式装 /tmp 开机重新下载校验（配置存闪存）；镜像优先、sha256 校验，成品在 RuiNyanRouter-Extras Releases |
| 米哈游助手（自动兑换+签到） | 已实装<br>手动可用<br>定时默认关 | `tools/genshin-helper/` 等四张卡（原神/星铁/绝区零/崩坏三，排寒霜/无尽前面）共用 Extras 组件 mihoyo-helper 二进制：巡查内置官方源、自定义渠道试拉判支持、cookie 登记/邮件登记（主题「自动兑换登记」，卡里一键 mailto 模板/复制模板）、手动兑/每日签到（共用登记cookie，默认关）/最近结果、定时巡查新码自动兑，通知走提醒通道；cookie 本机600不入仓 |
| 订阅巡检 | 已实装<br>手动可用<br>定时默认关 | `tools/subscribe-watch/` 卡共用 Extras 组件 subscribe-watch 二进制：GitHub/Gitee Release、RSS/Atom、网页变化巡检，添加试拉建基线、有更新才通知，通知走提醒通道十一渠道 |
| 股票盯盘 | 已实装<br>手动可用<br>定时默认关 | `tools/stock-watch/` 卡共用 Extras 组件 stock-watch 二进制：A股/ETF 网格价位到价/接近提醒，交易时段每分钟查、同日同方向只提醒一次，只提醒不下单，价位本机600 |
| 寒霜/无尽自动兑换 | 已实装<br>手动可用<br>定时默认关 | `tools/wos-redeem/` + `tools/wjdr-redeem/` 两张卡共用 Extras 组件 wos-redeem 二进制：渠道增减（自定义源试拉判支持）、登记/手动兑/每日签到（共用登记cookie，默认关）/最近结果、定时巡查新码自动兑、邮件登记扫信（主题「自动兑换登记」，卡里一键 mailto 模板/复制模板），通知走 notify.conf；凭证本机600不入仓 |

| Git 仓库同步 | 已实装<br>手动可用<br>定时默认关 | `tools/git-sync/` 卡共用 `tools/router-plus/` 一份 shell，通知走提醒通道十一渠道 |
| 云同步 | 已实装<br>手动可用<br>定时默认关 | `tools/cloud-sync/` 卡共用 `tools/router-plus/` 一份 shell，通知走提醒通道十一渠道 |
| 证书管家 | 已实装<br>手动可用<br>定时默认关 | `tools/cert-manager/` 卡共用 `tools/router-plus/` 一份 shell，通知走提醒通道十一渠道 |
| ACME 证书 | 已实装<br>手动可用<br>定时默认关 | `tools/acme/` 卡共用 `tools/router-plus/` 一份 shell：纯 shell ACME v2 客户端（openssl+curl，不用装 acme.sh），http-01/dns-01（Cloudflare 自动 TXT/手动），私钥只存本机 600，到期自动续 |
| fail2ban 防爆破 | 已实装<br>手动可用<br>定时默认关 | `tools/fail2ban/` 卡共用 `tools/router-plus/` 一份 shell：扫认证失败日志，公网 IP 超阈值 iptables 临时封禁到期自动解，私网/白名单永不封，无 iptables 只记录明说 |
| DNS 记录管家 | 已实装<br>手动可用<br>定时默认关 | `tools/dns-record/` 卡共用 `tools/router-plus/` 一份 shell，通知走提醒通道十一渠道 |
| 更新哨兵 | 已实装<br>手动可用<br>定时默认关 | `tools/update-sentinel/` 卡共用 `tools/router-plus/` 一份 shell，通知走提醒通道十一渠道 |
| 通知中心 | 已实装<br>手动可用<br>定时默认关 | `tools/notify-center/` 卡共用 `tools/router-plus/` 一份 shell，通知走提醒通道十一渠道 |
| 配置确认/回滚 | 已实装<br>手动可用<br>定时默认关 | `tools/config-rollback/` 卡共用 `tools/router-plus/` 一份 shell，通知走提醒通道十一渠道 |
| 服务看门狗（按需勾选） | 已实装<br>手动可用<br>定时默认关 | `tools/service-watchdog/` 卡共用 `tools/router-plus/` 一份 shell，通知走提醒通道十一渠道 |
| 局域网哨兵 | 已实装<br>手动可用<br>定时默认关 | `tools/lan-sentinel/` 卡共用 `tools/router-plus/` 一份 shell，通知走提醒通道十一渠道 |
| 在家/离家 | 已实装<br>手动可用<br>定时默认关 | `tools/presence/` 卡共用 `tools/router-plus/` 一份 shell，通知走提醒通道十一渠道 |
| 家庭首页 | 已实装<br>手动可用 | `tools/family-home/` 卡共用 `tools/router-plus/` 一份 shell，通知走提醒通道十一渠道 |
| 流量洞察 | 已实装<br>手动可用<br>定时默认关 | `tools/traffic-insight/` 卡共用 `tools/router-plus/` 一份 shell，通知走提醒通道十一渠道 |
| 一键迁移 | 已实装<br>手动可用 | `tools/migrate/` 卡共用 `tools/router-plus/` 一份 shell，通知走提醒通道十一渠道 |
| SSH 客户端 | 已实装<br>手动可用<br>定时默认关 | `tools/ssh-client/` 自带 dbclient 连其他主机，主机列表/密钥/密码登录/终端式远程执行记当前路径和历史，启用须确认 |
| 终端快捷命令 | 已实装<br>手动可用<br>定时默认关 | `tools/shell-shortcuts/` ruinyan 入口、opkg 保留 PATH，bin+profile.d 注入，重启自动恢复 |
| OpenWrt 包管理器 | 已实装<br>手动可用<br>定时默认关 | `tools/opkg/` opkg 精简版装 OpenWrt 生态包到独立目录，搜索/装卸/兼容性自动判、包服务开机自启适配（procd/uci垫片），启用须确认 |
| 统一自启管理 | 已实装<br>手动可用<br>定时默认关 | `tools/autostart/` 工具/opkg服务/自定义脚本逐项启用停用排顺序，网页/Tailscale/SSH恢复特殊只看不动 |
| 任务管理器 | 已实装<br>手动可用 | `tools/task-manager/` 进程列表搜索排序，结束进程确认、关键进程拦下，与自启互链 |
| 文件管理器 | 已实装<br>手动可用 | `tools/file-manager/` 浏览/上传下载/改名删除确认/占用，白名单目录，敏感文件拦下 |
| 日志中心 | 已实装<br>手动可用<br>定时默认关 | `tools/log-center/` 各工具与系统日志汇总筛选导出，敏感串打码 |
| 连接查看 | 已实装<br>手动可用 | `tools/connections/` 连接数/源目的/排行，只读 |
| 定时任务管理 | 已实装<br>手动可用 | `tools/cron-manager/` cron 增删，工具与用户条目分开，工具条目只看不删 |
| 备份管理 | 已实装<br>手动可用<br>定时默认关 | `tools/backup-manager/` 逐份列部署/配置备份大小时间，手动备份可命名，逐份删除/恢复确认，保留最新N份可自动清理 |
| 存储清理 | 已实装<br>手动可用 | `tools/storage-clean/` 闪存排行，清旧备份缓存确认，配置/状态/Tailscale/SSH 不碰 |
| 一键加速 | 已实装<br>手动可用<br>定时默认关 | `tools/boost/` 指定设备限时优先带宽超时恢复，tc HTB，确认后落 |
| 旧路由迁移 | 已实装<br>手动可用<br>定时默认关 | `tools/wan-import/` 接法引导/探测/手动填 PPPoE 确认写入，密码不回显不承诺自动找回 |
| 应用商店加速 | 已实装<br>手动可用<br>定时默认关 | `tools/store-accel/` 商店域名 DNS 优选钉 hosts 每日刷新，收益不打包票 |

原则：纯 shell 优先、不通过智能体也能用；官方固件接口优先
（UCI/ubus 等），没有/受限再自研脚本，状态里标明走哪条路；
默认关、私有配置、例子占位；统一安装/卸载/更新与自检
（架构、busybox 命令、/data 空间、固件版本、硬件加速状态）；
日志写 /tmp 轮转护闪存，/data 只存状态。
