# network-settings 网络设置

手动可用，定时/自动默认关，改设置须 enable + `--confirm`。只写 UCI 不自动重启：
DHCP 地址池/租约、LAN IP（只许私网）、IPv6 开关、DMZ
（只动 `ruinyan_dmz` 段）、UPnP（装了 miniupnpd 才有）、
路由/AP 模式。`apply --confirm` 重启 dnsmasq/firewall；
LAN IP/模式/IPv6 重启路由器才稳，输出里明说断联后果。

中继模式只给计划不自动改（驱动支持与否差异大，硬改易锁门外）；
公网远程管理不做，用 Tailscale/tailnet 进管理界面。

```sh
sh tools/network-settings/network-settings.sh status
sh tools/network-settings/network-settings.sh enable
sh tools/network-settings/network-settings.sh set-dhcp 100 150 12h --confirm
sh tools/network-settings/network-settings.sh apply --confirm
```
