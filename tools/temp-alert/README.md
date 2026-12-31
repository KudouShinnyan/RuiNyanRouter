# 温度过热告警

读 thermal_zone 温度，超阈告警、降到阈下 5 度才报恢复
（滞回防抖）。手动检查可用，定时告警默认关。没传感器的机型报 unknown 不编数。

```sh
sh tools/temp-alert/temp-alert.sh check
sh tools/temp-alert/temp-alert.sh set threshold_c 85
sh tools/temp-alert/temp-alert.sh enable
# cron 每 5 分钟: sh tools/temp-alert/temp-alert.sh tick
```
