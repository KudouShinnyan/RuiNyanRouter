# dns-filter DNS 广告过滤

手动可用，定时/自动默认关，谨慎用。拉 hosts/域名规则源生成 `0.0.0.0 域名` 增量文件，
挂 dnsmasq addn-hosts（与米家/自有 hosts 并列不覆盖）；白名单优先、
条数上限 30000 防小内存爆、拉取失败保留旧文件、`disable` 卸挂载。

```sh
sh tools/dns-filter/dns-filter.sh set urls https://example.com/hosts.txt
sh tools/dns-filter/dns-filter.sh allow example.com
sh tools/dns-filter/dns-filter.sh update
sh tools/dns-filter/dns-filter.sh enable
sh tools/dns-filter/dns-filter.sh apply
```

误杀靠白名单兜；真机待验（挂载后解析拦截/卸挂恢复）。
