# clash-card（Clash 卡片，默认关）

Clash/mihomo 的轻量管理层，参考 Tailscale 卡片的包装模式：状态
（已装/运行/版本/模式）、启用/停用、订阅、更新订阅、分流模式（全代理/订阅规则/ipset轻量分流）、节点/策略组列表与切换、日志尾。

## 硬规矩

- **默认关**：`enable` 只是允许启动与定时更新订阅，内核要
  `start --confirm` 才跑；`disable` 同时停内核。
- **订阅不入仓**：订阅链接只存路由器本地配置（600），网页编辑框
  明文回填（登录后局域网/tailnet 页面，与其它字段一致），清空
  保存即删订阅；`set` 回显仍掩码、不写日志、示例一律占位。生成的 `config.yaml` 也在本地 state（600），含节点
  凭证，同样不入仓。
- **内核不打包、精简优先**（类 tailscale-small 思路，小闪存
  小内存友好）：二进制不入仓、不自动下载不明来源。优先认本地
  已有精简二进制 `/data/clash-bin/mihomo|clash`，其次 PATH 与
  `/data/ruinyan-router/clash/`，或 `set bin <路径>` 指定。
  精简版获取：mihomo 官方 Release 选对应架构（AX3000T 一类
  aarch64 选 arm64）的小体积构建，嫌大可用 UPX 压缩
  （`upx --best mihomo`，压完先在机器上 `-v` 验能跑）；无论
  哪种都核官方 sha256 再放。状态里标 `form=slim/full` 与
  `size_kb` 体积（clash-bin 路径或 <10MB 记精简）。
  没装时卡片明说未安装并给指引。
- **配置精简**：生成头关 TUN/sniffer/geo 自动更新/IPv6/并发
  测速等重功能，日志 warning 级+256KB 轮转护闪存，
  external-controller 只绑回环。
- **不开公网代理口**：external-controller 只绑 `127.0.0.1`，
  secret 本地随机生成存配置 600；订阅配置里自带的端口/控制器/
  secret/bind 设置在生成时剥掉，tun/dns/listeners/sniffer/
  profile 等整段也剥（dns 会抢 53、listeners 会另开入站口），
  只留节点/策略组/规则段，换成我们管的头。代理口默认只绑
  回环，`set allow-lan on` 才绑局域网（明说靠防火墙挡公网、
  别做端口转发暴露它）。

## 用法

```sh
ruinyan-router.sh clash status
ruinyan-router.sh clash enable
ruinyan-router.sh clash set subscription https://example.com/sub?token=<占位>
ruinyan-router.sh clash update-subscription
ruinyan-router.sh clash start --confirm
ruinyan-router.sh clash set split-mode global  # 全代理（默认）
ruinyan-router.sh clash set split-mode rule    # 订阅规则
ruinyan-router.sh clash set split-mode ipset   # ipset轻量分流（见下）
ruinyan-router.sh clash proxies           # 策略组/节点（控制器 API）
ruinyan-router.sh clash switch <策略组> <节点>
ruinyan-router.sh clash add-link 'ss://<占位>@example.com:8388#节点名'
ruinyan-router.sh clash add-node 节点名 ss example.com 8388 '<占位密码>' 'cipher=aes-128-gcm'
ruinyan-router.sh clash list-nodes        # 密钥掩码
ruinyan-router.sh clash delay 节点名
ruinyan-router.sh clash logs 50
ruinyan-router.sh clash stop
```

节点列表/切换走本地 external-controller API（回环+secret）；
API 不可达（内核没运行/没装）明说，不假装切成功。模式切换
API 可达即时生效，否则改配置、重启内核生效并明说。

单节点：分享链接解析 ss/vmess/vless/trojan/hysteria2/tuic，
或手动填字段；存本地 `clash-card-nodes.conf`（600），不入仓、
列表密钥掩码，可删/改名/测延迟（API 可达时）。手动节点与
订阅节点合并进同一策略组（flow 风格组自动并入名字；没订阅
时自建 PROXY 组）。解析失败明说哪项不对。

## 分流模式

代理卡下拉三选一，默认**全代理**；没装内核时整卡只提示去软件包
装，不露分流选项。

- **全代理**（global）：内核 global，进内核的流量全走代理。
- **订阅规则**（rule）：内核 rule，按订阅 rules 分流。
- **ipset轻量分流**（ipset）：内核只开 redir 入口（默认 7892，
  mode=global 只做出口），分流判断交 dnsmasq+ipset/nft——
  chnroute 国内段直连，gfwlist 域名与国外 IP 的 TCP 被防火墙
  REDIRECT 进内核。规则（chnroute/gfwlist）只缓存 RAM
  `/tmp/ruinyan-router/clash-split/`，启用开关（hybrid 定时）
  管 tick 定时更新（默认 24 小时，`split_update_hours` 可改），
  规则源是 GitHub 仓（chnroutes2/gfwlist），每次启用/定时更新拉取、
  只缓存 RAM；拉取走镜像口径（gh-proxy.com/ghproxy.net/
  mirror.ghproxy.com 优先、GitHub 直连兜底，与内核获取一致），
  拉不到用 RAM 旧缓存并明说。源可在配置改
  `split_chnroute_url`/`split_gfwlist_url`。
  `split-gen` 只生成配置不改现网；`split-apply --confirm` 或
  内核 start 时真启用（装 dnsmasq 片段+自有防火墙链/表）；
  切回全代理/订阅规则、stop、disable 时干净撤掉自有规则。
  没 ipset 命令也没有 nft 时明说跑不了、不改现网；只有
  iptables 没 ipset 同样明说。UDP 不走分流。sing-box 没接
  redir 入口，ipset 分流只认 mihomo。
