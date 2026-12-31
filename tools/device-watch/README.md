# 设备在线检测

DHCP 租约 + ARP 判在线，对比上次快照报新上线/离线。手动查看可用，定时检测默认关，
enable 后 tick 才通知；首次只建快照不通知。手机随机 MAC 会
被当新设备，这是随机 MAC 的固有限制。

```sh
sh tools/device-watch/device-watch.sh list
sh tools/device-watch/device-watch.sh check
sh tools/device-watch/device-watch.sh enable
# cron 每 5 分钟: sh tools/device-watch/device-watch.sh tick
```

提醒带主机名/IP（不只 MAC）。通知走网页配置页的统一提醒通道
（`notify.conf` 里开了的全部通道：Telegram/QQ 官方 Bot/Discord/微信龙虾 ClawBot/企业微信/钉钉/飞书/Bark/邮件/PushPlus/Webhook，经 web-ui/notify.sh），也兼容
本工具配置里的 `webhook_url` 与 `RUINYAN_NOTIFY_CMD`。

已知设备注册表（`state/device-watch.registry`，600）记每台设备
首次/最近在线时间，首页离线设备历史靠它；`known` 命令可列。
首次见到的新 MAC 单独通知「新设备接入」（防蹭网，与上下线
区分），首次建表不报；`set new-device-notify off` 可关
（定时检测仍默认关，手动查看直接可用）。
