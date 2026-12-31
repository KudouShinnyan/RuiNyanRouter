# UPnP/端口暴露审计

只查不改：敏感端口全网监听（0.0.0.0/[::]/WAN IP）、
UPnP 自动转发规则、miniupnpd 在跑。手动可用，定时默认关、enable 后
tick 有新发现才通知（同批不重复）。

```sh
sh tools/exposure-audit/exposure-audit.sh check
sh tools/exposure-audit/exposure-audit.sh enable
# cron 每天: sh tools/exposure-audit/exposure-audit.sh tick
```

发现问题给清单，关不关由主人在官方界面/对应服务里决定。
WAN IP 已知时 `WAN_IP=<公网IP>` 一并核对绑 WAN 的监听。
