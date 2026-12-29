# RuiNyanRouter

能 SSH 的路由器的轻量工具全家桶：纯 shell 优先、小闪存小内存友好，
工具按需装卸。配套仓库：

- [router-tailscale](https://github.com/KudouShinnyan/router-tailscale)：
  Tailscale 精简版与自管理脚本 `tailscale-start.sh`（下载、校验、
  回滚、锁定、改名、持久化的逻辑只有这一份）。
- [RuiNyanBot](https://github.com/KudouShinnyan/RuiNyanBot)：群机器人，
  专属菜单里的路由器入口调本仓工具。

本仓本体跑在路由器上（要摸 UCI/ubus/iptables/DHCP/WiFi/hosts 等
固件接口），以路由器原生形态交付。router-tailscale 的 Docker 版
给 NAS/服务器/软路由，见该仓说明。

## 工具列表

| 工具 | 状态 | 说明 |
|---|---|---|
| Tailscale 卡片 | 已实装（包装层） | `tools/tailscale-card/`，状态展示/动作转发/首次引导/异机提示，逻辑全在 tailscale-start.sh |
| SSH 自动恢复 | 已实装，开机时序未重启验证 | `tools/router-ssh/`，/etc 重启不持久的机型开机恢复公钥与主机密钥 |
| 管理器入口 | 已实装（最小版） | `ruinyan-router.sh`，工具列表与转发 |
| 网页管理界面 | 已实装，默认关 | `tools/web-ui/`，静态页+CGI，只绑局域网+tailnet、要登录、端口 18080；工具页全部工具露面（未启用显示启用、已启用显示状态与操作，网页启停同步挂/摘 cron tick）；配置页含改端口/改密码/hosts 编辑/提醒通道，显示局域网与 Tailscale 两种打开地址 |
| 断网监测/设备检测/唤醒/备份/来电/温度/暴露审计/固件SSH检测/WiFi二维码（2.4G/5G双频切换）/信道扫描/流量统计 | 已实装，默认关 | `tools/` 下同名目录，纯 shell，管理器 `net/devices/wol/backup/power/temp/audit/fw-ssh/wifi-qr/channel/traffic` 转发，真机待验 |
| 设备管控/DDNS/DNS过滤/测速/拓扑/快传/访客portal/MQTT/PXE/访客SSID定时/自定义脚本 | 已实装或实验，默认关 | `tools/` 下同名目录，管理器 `control/ddns/dns-filter/speed/topology/share/guest/mqtt/pxe/guest-ssid/custom` 转发；访客portal/PXE 标实验，MQTT 需自备 mosquitto，自定义脚本主人专属二次确认+审计，真机待验 |
| UDP中继卡片/端口转发/定时重启/日志查看/固件API兼容 | 已实装，默认关 | `tools/udp-relay/`（源码 main.go 自编译、已有部署认领、只绑私网 token 鉴权）、`tools/port-forward/`（UCI redirect、敏感端口确认）、`tools/scheduled-reboot/`（防连环护栏）、`tools/log-viewer/`（只读白名单+打码），管理器 `udp-relay/forward/reboot/logs/fw-api` 转发，真机待验 |

## 快速开始

### 1. 开 SSH 并固化（小米实测例子）

本仓工具都跑在路由器 SSH 里，先得有 root SSH。通用条件：路由器
能开 SSH（原厂或类 OpenWrt 底子，不是所有原厂固件都行）、有
`/data` 之类持久目录。下面是实测例子：小米 AX3000T（RD03）
原厂固件，保留米家、不刷 OpenWrt。

1. 电脑连路由器 Wi-Fi/网线，下载 XMiR-Patcher
   （GitHub 搜 `openwrt-xiaomi/xmir-patcher`），运行 `run.bat`。
2. 选 2「连接设备」（`2 - Connect to device (install exploit)`），
   输入路由器后台密码开启 SSH。IP 非默认先选 1（`1 - Set IP-address`）。
3. 选 6「固化 SSH」（`6 - Install permanent SSH`），重启后 SSH 还在。
   完事选 0 退出（`0 - Exit`）。
4. 验证：`ssh root@<路由器IP>`，密码默认 `root` 或后台改过的；
   WinSCP 选 SCP 也能连（dropbear 无 sftp-server，SFTP 连不上正常）。

不刷机、不影响原厂功能（实测机米家照常）；只是多一个 root SSH，
不要把 22 端口映射到公网。其他设备按各自开 SSH 的方法来，
拿到 root SSH 后本仓步骤通用。这类机型 `/etc` 重启常不持久
（authorized_keys、主机密钥会被冲），公钥登录配本仓
`tools/router-ssh/` 开机恢复。开 SSH 的风险自担。

### 2. curl 拉脚本（路由器 SSH 里）

路由器自带 `wget` 不支持 https，用 `curl`。SSH 登录后整段跑
（经 gh-proxy 镜像，国内一般通）：

```sh
curl -L -o /data/ruinyan-router.sh https://gh-proxy.com/https://raw.githubusercontent.com/KudouShinnyan/RuiNyanRouter/main/ruinyan-router.sh && chmod +x /data/ruinyan-router.sh && /data/ruinyan-router.sh help
```

镜像不通换直连（或把 `gh-proxy.com` 换其他镜像前缀如
`mirror.ghproxy.com`）：

```sh
curl -L -o /data/ruinyan-router.sh https://raw.githubusercontent.com/KudouShinnyan/RuiNyanRouter/main/ruinyan-router.sh && chmod +x /data/ruinyan-router.sh && /data/ruinyan-router.sh help
```

也可以电脑下载脚本用 WinSCP 传到 `/data/` 再 `chmod +x` 手动跑。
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

### 4. 网页管理界面（默认关）

```sh
sh tools/web-ui/web-ui.sh enable
sh tools/web-ui/web-ui.sh start
sh tools/web-ui/web-ui.sh status
```

enable/start 时自动把 `ruinyan.home` 写进我们自己的增量 hosts
指向路由器局域网 IP 并挂 dnsmasq，脚本输出局域网 IP、
`http://ruinyan.home:<实际端口>/`、MagicDNS 与 tailnet IP
完整地址（端口被顺延按实际端口）。浏览器打开任一地址，
默认密码 `ruinyan`，
登录后在配置页改密码（验旧密码）；端口被占用时启动自动顺延并明说实际端口，配置页可改端口。忘了密码 SSH 里一键重置回默认：
`sh tools/web-ui/web-ui.sh reset-password`。配置页还能编辑 hosts
（预览差异确认、备份回滚、关键域名保护，挂 dnsmasq addn-hosts）
和提醒通道（Webhook/Telegram/PushPlus，默认关、带测试发送）。
只绑局域网与 tailnet，与官方界面不同端口。细节见
`tools/web-ui/README.md`。

### 5. SSH 自动恢复（先看 `tools/router-ssh/README.md`，含未验证项）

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
能力的两个入口。细节见 `docs/ruinyancq-ssh.md`。

## 目录

路由器端统一 `/data/ruinyan-router/`（bin/tools/config/state/backup/
custom），日志走 `/tmp/ruinyan-router/` 轮转护闪存；SSH 自动恢复
独立 `/data/router-ssh/`，一件事一个目录不混放。仓库目录与
路由器端结构镜像对应。

## 许可证

Apache-2.0，见 LICENSE。署名 Copyright © KudouShinnyan (RuiNyan / 锐喵)；
锐喵 / RuiNyan 名字与品牌不随代码授权，代码可抄、品牌不可冒充，见 NOTICE。

爱发电：afdian.com/a/RuiNyan

卸载本体：`sh ruinyan-router.sh uninstall --dry-run` 先看计划，`--confirm` 执行（默认保留配置，`--purge --confirm --confirm-delete-config` 卸干净）；网页配置页底部也有卸载入口。Tailscale 本体与 SSH 自动恢复保留不动。
