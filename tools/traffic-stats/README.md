# 流量统计基础

接口层：/proc/net/dev 计数，sample 算增量/速率并记日统计
（留 30 天）。每设备层：可选 iptables 记账链
RUINYAN_TRAFFIC 按 DHCP 设备 IP 计数，手动采样可用、定时默认关，setup 先
dry-run 看命令、enable 后 --confirm 才建链。

```sh
sh tools/traffic-stats/traffic-stats.sh sample
sh tools/traffic-stats/traffic-stats.sh daily
sh tools/traffic-stats/traffic-stats.sh setup --dry-run
sh tools/traffic-stats/traffic-stats.sh devices
# cron 每 5 分钟: sh tools/traffic-stats/traffic-stats.sh tick
```

接口计数重启清零（增量按重置处理）。原厂硬件加速可能
绕过 iptables，每设备计数一直 0 是加速绕过不是没流量。
