# 网页管理界面

轻量静态页 + uhttpd/busybox httpd CGI 小接口（小米原厂 busybox
常没 httpd applet，优先 uhttpd），不上重型框架，补充官方
管理界面、不替代它。默认关、没启用不启动；只绑局域网与
tailnet 地址（不绑 0.0.0.0、不映射公网）；要登录；端口默认
18080，与官方界面不同端口不打架。启动前检测占用：被占自动
顺延找空闲端口（最多 +20）并明说实际端口，配置不被改动；
配置页可改端口（1024-65535，重启网页界面生效），SSH 里
`web-ui.sh set-port <端口>` 同样可改，`status` 看配置端口与
实际端口。

## 启用（路由器 SSH 里）

```sh
sh tools/web-ui/web-ui.sh enable
sh tools/web-ui/web-ui.sh start
sh tools/web-ui/web-ui.sh status
```

enable/start 时自动把 `ruinyan.home` 写进我们自己的增量 hosts
（`/data/ruinyan-router/config/hosts`，带标记条目）指向路由器
局域网 IP 并挂 dnsmasq；脚本获取局域网 IP、tailnet IP 与实际
生效端口（被占用顺延后按实际端口），输出完整地址：局域网 IP、
`http://ruinyan.home:<实际端口>/`、MagicDNS 名、tailnet IP。
浏览器打开任一地址，默认密码 `ruinyan`。关掉：
`sh tools/web-ui/web-ui.sh disable`（默认保留映射，
`disable --remove-home` 可选同时移除我们的映射条目）。

## 密码

- 网页改密码：登录后配置页「改密码」，验旧密码、新密码至少
  6 位；改完旧会话立刻失效。还在用默认密码时配置页会提醒。
- 忘了密码（SSH 兜底）：SSH 进路由器一键重置回默认 `ruinyan`，
  不验旧密码（能 SSH 本身就是 root 权限），现有会话一并踢掉；
  登录后请马上到配置页改掉。重置不自动启用/启动网页。

```sh
ruinyan reset-password
# 路由器上已部署的路径一般是：
ruinyan reset-password
```

SSH 里也能直接设新密码：`sh tools/web-ui/web-ui.sh set-password`。

## 首次向导与只读账号

新装或还在用默认密码时，管理员登录后弹出四步向导：改管理员密码 →
只读账号（可跳过）→ 网页端口（可跳过）→ 完成，进度落配置、
中途关掉下次接着走。已改过密码的老用户不弹；配置页「重新打开首次
向导」或 SSH `web-ui.sh wizard-reset` 可重开。

只读账号：配置页「只读账号」卡或 SSH
`web-ui.sh set-readonly-password` 设只读密码（至少 6 位、不能和
管理员密码一样），用它登录只能看状态/工具/配置，写操作服务端
一律 403（前端禁用只是提示）。`web-ui.sh disable-readonly` 关闭
并踢掉只读会话。会话按角色分存，多人登录互不踢。

表单校验：端口/IP/CIDR/MAC/域名/URL/邮箱/时间等统一 datatype
规则，前端即时标红、服务端最终把关（`resource=validate`）。
接口统一入口与资源清单见 [`docs/api.md`](../../docs/api.md)。

## 有什么

- 首页状态：网络信息卡（型号/固件/WAN IP/网关/DNS/连接方式/
  CPU 负载/温度/WiFi 概览/USB 存储，只读，密码不回显）、
  Tailscale 连接/版本/节点（调卡片 `status --json`）、
  RAM/闪存、在线设备（DHCP 租约 + ARP 并入静态 IP 设备）、
  一键诊断（只读逐项报网关/DNS/互联网/WiFi/余量）。
  设备表带类型标签（手机/电脑/电视/游戏机/NAS/打印机/路由器/
  IoT/未知）、静态 IP 绑/解绑、拉黑/限速快捷操作与已拉黑/
  已限速状态；下方折叠离线设备历史（device-watch 注册表）。
  设备列表参考米家呈现自研：名字按用户别名（页面改名，落
  `config/device-names.conf` 600）> UCI 静态租约名 > /etc/ethers >
  DHCP 主机名 > hosts 对应名 > 厂商/随机 MAC/未知兜底；带在线
  状态、连接方式（WiFi 2.4G/5G/有线，iwinfo assoclist 两种
  格式都认）与信号强度。不抄厂商代码/资源。
  没报主机名的设备（多是手机随机 MAC，本地无其他名字来源：
  小米 devicelist 只有时间戳、无 mDNS）按「未知设备（随机
  MAC）」/OUI 厂商/「未知设备」兜底显示，不留空。
- 工具页：全部工具都露面，分三类。纯手动工具（远程唤醒、WiFi
  二维码、拓扑、日志查看、连接查看、文件/任务/定时任务管理、
  存储清理、迁移等）无常驻无定时，不设启用开关，卡片直接给
  操作。混合工具（监测、备份、DDNS、兑换巡查、订阅/股票盯盘
  等）手动操作直接可用，卡片底部开关只管定时 tick/自动生效/
  开机恢复。真常驻服务（代理内核、UDP 中继、MQTT、临时快传）
  未启用只显示「启用」按钮，接口层拦截未启用操作；「未启用」
  折叠区只剩这类。
  网页启用/关闭会同步挂/摘 crontab 里带
  `# RuiNyanRouter tool:<工具>` 标记的 tick 行（只动自己的行，
  系统行保留，首次改动备份 `crontab.ruinyan-bak`），定时才算真
  生效；CLI 里 enable 只开开关，定时仍需手动挂 tick。手动工具
  （远程唤醒、WiFi 二维码、拓扑）无常驻、无需启用，直接给操作；
  WiFi 二维码卡片内直接显示二维码图，生成后给带令牌的分享链接
  （24 小时有效）+ 打开按钮 + 复制链接，不只显示文件路径。
  Tailscale 卡片按安装状态显隐——未安装显示「安装 Tailscale」，
  已安装隐藏安装、显示查更新/更新/卸载（逻辑仍在
  tailscale-start.sh）。直接点更新先检查本体与脚本两者：都最新
  明说不重复更新，哪个有新版更新哪个、都有一起更新（先脚本后
  本体），确认提示与结果都分别明说本体/脚本。卸载点下去弹确认对话框，「保留配置」勾选只在对话框里
  显示、默认勾选（保留登录状态/配置，重装免授权）；取消勾选为卸干净，
  连登录状态/配置一起删。点查更新马上显示「检查中…」并禁用
  按钮防重复；查更新直连不通逐个换镜像站，全失败明说连不上/
  超时，不显示「未知」。工具操作走固定白名单（tool+op+参数作
  单独 argv），不拼自由命令。
- 工具日志框悬浮锚在被点工具上方（可拖标题栏自由移动、双击回
  到工具旁），兼终端：默认关，点「终端」弹确认（开启后可输入
  任意 root 命令、等同 SSH）才开启，开关落 `config/terminal.conf`
  （600）；单条命令非交互、30 秒超时、输出截断 16KB，命令审计
  落 `state/terminal-audit.log`（600、超限轮转）。用完关掉。
- 配置页：改端口、改密码、hosts 编辑、提醒通道（见下）；顶部
  显示局域网（ruinyan.home）与 Tailscale（MagicDNS/tailnet IP）
  两种打开地址和映射状态，可写入/移除映射。
- 多语言：骨架内置简体中文兜底断网能用，另有繁體中文
  （zh-TW）/English/日本語语言包；跟随浏览器语言（繁体地区/
  Hant 识别为繁體中文）或下拉手动切换，语言包按需拉取
  （本地 [`www/lang/`](www/lang/) → 仓库镜像）并缓存。

## hosts 编辑

配置页文本框一行一条 `IP 域名`（`#` 注释）。流程：预览差异
（校验 + 与当前版的 +/- 差异）→ 确认保存。保存时旧版自动
备份（`hosts.bak-<时间>`，只留最近 5 份），可一键回滚上一版。

- 文件在 `/data/ruinyan-router/config/hosts`（持久，重启不丢）。
- 挂载走 UCI `dhcp.@dnsmasq[0].addnhosts` 追加列表，指向上面
  的文件，再重启 dnsmasq 生效；是追加、不顶掉固件默认的
  `/tmp/hosts` 目录（小米后台域名在那里面）。UCI 配置在
  `/etc/config` 持久卷上，重启后挂载还在。
- 校验：IP/域名格式、重复域名、组播/广播地址拒绝；关键域名
  受保护不能改（localhost、miwifi.com 及子域、运营商后台名等，
  劫持了会进不了路由器后台）。
- dnsmasq 重启失败自动回滚上一版再重启，不留半成品。
- 米家/固件自带 hosts（如小米 `/data/etc/custom_hosts`）只读
  区默认折叠，展开直接看全文只读框（可滚动），不改它（米家再保存会整份覆盖、入口长度
  受限）；两份并列挂 dnsmasq 一起生效。保存我们的增量时以
  米家那份为基准去重：同域名同 IP 自动去掉不重复存，同域名
  不同 IP 提示冲突，选保留我们的或去掉用米家的。没有米家
  hosts 文件的路由器自动隐藏该区、不报错，保存照常。
- `ruinyan.home` 映射：enable/start 幂等写入，局域网 IP 变了
  只更新带标记条目；米家 hosts 同名同 IP 去重不重复写，同名
  不同 IP 报冲突不改米家那份，我们手写的同名不同 IP 也不覆盖。
  SSH 里 `web-ui.sh home-host status|ensure|remove` 看/写/移除。
  这只是局域网 DNS 映射：tailnet 设备不走路由器 DNS，那边用
  MagicDNS 名或 tailnet IP 同端口打开（配置页现查展示，不是
  映射）；想在 tailnet 里也用 `ruinyan.home`，要在 Tailscale
  后台给 `home` 域配 Split DNS 指向路由器 DNS 并批准子网
  路由（本地脚本改不了后台）。没装 Tailscale 时只展示局域网
  IP+域名，不硬凑 tailnet 地址。
- CGI 没权限挂载时（部分固件降权）文件照样保存、页面明说
  未挂载，页面上点「挂载到 dnsmasq」补挂（文件还没有会先建
  空文件），或 SSH 里补挂：`sh tools/web-ui/web-ui.sh hosts-apply`
  （`hosts-show` 看现状、`hosts-rollback` 回滚）。

## 提醒通道

配置页「提醒通道」分组，每渠道一张卡，默认全关，存
`/data/ruinyan-router/config/notify.conf`（600，不入仓）：
Telegram/QQ 官方 Bot/Discord/微信龙虾 ClawBot/企业微信/钉钉/飞书/Bark/邮件/PushPlus/Webhook。

- Telegram：Bot Token + Chat ID，走官方 Bot API。
- QQ 官方 Bot：AppID + AppSecret + 群/用户 openid，先换
  access_token 再发主动消息；机器人须已在群里（或用户已加
  机器人），主动消息受平台频次限制。
- Discord：Webhook 地址，或 Bot Token + Channel ID，二选一。
- 微信龙虾 ClawBot：Token + 目标用户 ID（只能发给绑定账号
  本人），context_token 可选（主动发常需要对方最近一条消息的）。
- 企业微信/钉钉/飞书：群机器人 Webhook 地址；钉钉可填关键词
  （自动带进内容）与加签密钥，飞书可填签名密钥（加签需 openssl）。
- Bark：Key，服务器可选（默认 api.day.app，自建填自己的）。
- 邮件：SMTP 服务器/端口/加密（自动按端口：465 SSL、587
  STARTTLS）/用户名/密码或授权码/发件/收件（多个逗号分隔），
  curl SMTP 发送；标题作主题（UTF-8 编码头）、正文分行纯文本。
- PushPlus：Token，走 pushplus.plus。
- Webhook：填地址，POST JSON `{"title","content","source"}`。
- 密钥（含带 key 的 Webhook 地址）页面只显示掩码（末 4 位），
  密钥框留空 = 不改旧值；只保存部分通道不影响其余通道。
- 每通道有「测试发送」：用已保存配置真发一条（不看开关，
  先保存、测通再打开开关保存）。发送走 curl，密钥不进进程
  参数（JSON 走 stdin，含密钥的地址/请求头走 600 临时配置
  文件用完即删）。SSH 里也能测：
  `sh tools/web-ui/web-ui.sh notify-test telegram`。
- 工具统一发送入口：`sh tools/web-ui/notify.sh <标题> <内容>`
  发到全部已开启且配好的通道（没通道开安静成功）；
  `--channel <通道>` 只发指定通道。device-watch 已优先走它，
  其余工具仍走自有 webhook/`RUINYAN_NOTIFY_CMD`，逐步接入。
