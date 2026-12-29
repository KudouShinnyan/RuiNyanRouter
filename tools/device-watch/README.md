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

提醒带主机名/IP（不只 MAC）。通知走网页配置页的统一提醒通道
（`notify.conf` 里开了的 Webhook/Telegram/PushPlus），也兼容
本工具配置里的 `webhook_url` 与 `RUINYAN_NOTIFY_CMD`。
