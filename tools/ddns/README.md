# ddns DDNS（IPv4/IPv6）

手动可用，定时/自动默认关。通用更新地址模板 `{ip}/{ipv6}/{host}`，DuckDNS/自建 webhook
都能套；IP 没变不重复更新，token 只存配置 600 不回显。
`check` 会明说私网/CGNAT（没公网 IP 更新了外面也连不进来，
那种情况走 Tailscale）。

```sh
sh tools/ddns/ddns.sh set host example
sh tools/ddns/ddns.sh set url 'https://www.duckdns.org/update?domains={host}&token=你的token&ip={ip}'
sh tools/ddns/ddns.sh check
sh tools/ddns/ddns.sh enable
```

真机待验（真更新一家服务商）。
