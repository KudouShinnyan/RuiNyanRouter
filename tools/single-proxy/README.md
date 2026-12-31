# single-proxy（其它代理，默认关）

代理页第二张卡，与[mihomo/sing-box代理](../clash-card/README.md)（mihomo / sing-box）
分工：这张只管**一个节点**，内核四选一，装卸在「软件包」页，
这里只存节点、生成配置、启停。SOCKS 口默认 `127.0.0.1:10808`
只绑回环，绑局域网要显式开并明说风险。

| 内核 | 兼容节点 |
|---|---|
| xray | ss / vmess / vless / trojan（含 ws / grpc / tls / reality 常用参数） |
| hysteria | hysteria2（含 obfs） |
| shadowsocks-rust | ss（sslocal） |
| gost | ss / trojan |

不兼容的组合启动时明说换哪个内核，不裸跑、不假装。
订阅多节点、策略组切换用 mihomo/sing-box代理卡。

```sh
ruinyan single-proxy enable
ruinyan single-proxy set core xray
ruinyan single-proxy add-link '<分享链接>'   # 或 add-node 手动填
ruinyan single-proxy start --confirm
ruinyan single-proxy status   # 节点密钥掩码
ruinyan single-proxy stop
```

节点密钥只存本地 `single-proxy.conf`（600），生成配置在
`state/single-proxy/`（600），不入仓、不回显。示例一律占位。

分流模式下拉只露两档（按轻量排序）：**全代理**（默认）/
**ipset轻量分流**（chnroute 国内直连、gfwlist+国外走代理，
规则与 mihomo 卡共用 RAM 缓存、redir 口 7892）；没有订阅
规则档（那是 mihomo/sing-box 卡的）。没装内核时整卡只提示
去软件包装、不露下拉。透明入口目前 xray 用 dokodemo-door
真接，hysteria/shadowsocks-rust/gost 没接时启用会明说、
不假装能跑。切回全代理/stop/disable 时撤干净自有规则。
