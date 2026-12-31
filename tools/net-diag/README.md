# 网络诊断 net-diag

纯手动工具：无启用开关、无常驻、无定时，网页网络页点按钮或命令行
当场跑。纯 shell（busybox 兼容），子网计算在网页前端纯 JS 算、
不发请求。

```sh
sh tools/net-diag/net-diag.sh dns-check www.baidu.com   # DNS 劫持/泄露检查
sh tools/net-diag/net-diag.sh dns-speed                 # 多 DNS 测速选最快
sh tools/net-diag/net-diag.sh multi-egress              # 多出口对比
sh tools/net-diag/net-diag.sh set egress-urls https://api.ipify.org,https://api.ip.sb/ip
sh tools/net-diag/net-diag.sh dhcp-scan                 # DHCP 私接扫描
sh tools/net-diag/net-diag.sh ipv6-info                 # IPv6 地址与有效期
sh tools/net-diag/net-diag.sh wifi-scan                 # WiFi 热点扫描+信道拥堵
sh tools/net-diag/net-diag.sh nat                       # NAT 类型（Extras 二进制）
sh tools/net-diag/net-diag.sh pppoe                     # PPPoE 探测（Extras 二进制）
```

- **dns-check**：系统 DNS 与公共 DNS（223.5.5.5 / 119.29.29.29 /
  8.8.8.8）解析同一域名对比；再查一个不存在的 `.invalid` 域名，
  被返回 IP 就是劫持（或代理 fake-ip 接管）。CDN 就近调度会让
  结果不同，所以只报疑似、给换域名复测的提示。出口 DNS 只报
  本机能看到的：系统 DNS 是私网地址时说明经路由器/光猫转发，
  代理远程解析的上游本机看不到。
- **dns-speed**：系统 DNS + 公共 DNS + 114.114.114.114 +
  1.1.1.1 顺序 nslookup 计时，报最快；也可自带 DNS 列表参数。
- **multi-egress**：默认 ipify / ip.sb / ifconfig.me / ipinfo
  四个接口对比出口 IP，接口可用 `set egress-urls` 配置
  （逗号分隔，存配置 600），失败逐个明说。
- **dhcp-scan**：shell 拼 DHCP DISCOVER 广播包 + nc 发送 +
  tcpdump 抓 OFFER，尽力实现；nc 不支持广播时退 udhcpc 发包
  （不改本机 IP）。没装 tcpdump 明说去软件包装，或装 Extras
  的 net-diag 二进制（有二进制优先用它）。抓不到 OFFER 不
  等于没有私接，输出里明说。
- **ipv6-info**：`ip -6 addr` 的地址/作用域/valid_lft/
  preferred_lft + 默认路由；没 ip 命令读 /proc/net/if_inet6
  并明说没有有效期信息。
- **wifi-scan**：iw 优先、iwinfo 兜底（探测思路同
  channel-scan），列 SSID/BSSID/信道/信号/加密，按信号排序，
  附 2.4G 1/6/11 拥堵分与 5G 最挤信道，只建议不自动改。
- **nat / pppoe**：要原始套接字，shell 做不了，转调 Extras
  的 net-diag 二进制（找 `/data/extras/net-diag`、
  `/tmp/extras/net-diag` 等已装路径），没装明说去软件包装。

灵感来源：[Yumeyo23/NetInfoCheckerX](https://github.com/Yumeyo23/NetInfoCheckerX)
（作者已允许复刻）。
