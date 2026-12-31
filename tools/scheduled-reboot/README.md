# scheduled-reboot 定时重启

手动可用，定时/自动默认关。enable 后 cron 每分钟 tick，到点重启。护栏：开机不满
10 分钟不重启、同一天只重启一次，防时钟错乱连环重启。

```sh
sh tools/scheduled-reboot/scheduled-reboot.sh set time 04:30
sh tools/scheduled-reboot/scheduled-reboot.sh set days 1,4
sh tools/scheduled-reboot/scheduled-reboot.sh enable
```

手动立刻重启：`reboot-now --confirm`。真机待验（到点真重启）。
