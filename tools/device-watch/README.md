# 设备在线检测

DHCP 租约 + ARP 判在线，对比上次快照报新上线/离线。默认关，
enable 后 tick 才通知；首次只建快照不通知。手机随机 MAC 会
被当新设备，这是随机 MAC 的固有限制。

```sh
sh tools/device-watch/device-watch.sh list
sh tools/device-watch/device-watch.sh check
sh tools/device-watch/device-watch.sh enable
# cron 每 5 分钟: sh tools/device-watch/device-watch.sh tick
```
