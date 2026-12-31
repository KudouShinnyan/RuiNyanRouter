# 断网/延迟监测

纯 shell ping 监测：全部不通=断网，延迟超阈或部分不通=变差，
状态变化才通知（边沿触发不刷屏）。手动可用，定时默认关、enable 后挂 cron tick。

```sh
sh tools/net-monitor/net-monitor.sh status
sh tools/net-monitor/net-monitor.sh check
sh tools/net-monitor/net-monitor.sh enable
sh tools/net-monitor/net-monitor.sh set targets 223.5.5.5 119.29.29.29
sh tools/net-monitor/net-monitor.sh set webhook https://example.com/hook
# cron 每5分钟: sh tools/net-monitor/net-monitor.sh tick
```

通知走 webhook 通用 JSON POST `{"tool":"net-monitor","text":"..."}`，
或 `RUINYAN_NOTIFY_CMD` 自备脚本接 PushPlus/Telegram。配置 600。
