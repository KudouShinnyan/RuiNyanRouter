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
