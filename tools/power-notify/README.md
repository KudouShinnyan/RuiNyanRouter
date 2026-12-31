# 停电/重启来电提醒

boot_id 每次开机都变，tick 心跳记上次在线时刻；重启后
对比估停机时长并通知。手动可用，定时默认关、enable 后挂 cron。

```sh
sh tools/power-notify/power-notify.sh check
sh tools/power-notify/power-notify.sh enable
# cron 每 5 分钟: sh tools/power-notify/power-notify.sh tick
```

分不清停电还是手动重启，文案如实写「重启/来电恢复」。
