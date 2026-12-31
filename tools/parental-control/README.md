# parental-control 家长控制

手动可用，定时/自动默认关。按设备（MAC/IP）设时段断网或限速，支持跨午夜与星期，
tick 每分钟按时段落规则。断网走自有 iptables 链
`RUINYAN_PARENT`（只拦转发上网，局域网互访不受影响）；
限速转交 `device-control`（须它也 enable，没开明说）。
硬件加速可能绕过 iptables，实测为准。

```sh
sh tools/parental-control/parental-control.sh add aa:bb:cc:dd:ee:ff 22:00 07:00 daily block
sh tools/parental-control/parental-control.sh enable
```
