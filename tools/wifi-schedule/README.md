# wifi-schedule 主 WiFi 定时开关

手动可用，定时/自动默认关。自动认 UCI 里 `network=lan` 的 wifi-iface 段（访客段归
`guest-ssid` 管，互不干扰），按时段/星期开关主 WiFi，支持跨午夜
与手动覆盖（on/off/auto）。只在状态要变时改 UCI 并重载 WiFi。

护栏：关 WiFi 后无线设备全断，有线和 tailnet 仍可进管理界面；
启用前确认有有线/远程入口。网页启用须确认，tick 每分钟。

```sh
sh tools/wifi-schedule/wifi-schedule.sh set on 07:00
sh tools/wifi-schedule/wifi-schedule.sh set off 23:00
sh tools/wifi-schedule/wifi-schedule.sh enable
sh tools/wifi-schedule/wifi-schedule.sh apply --dry-run
```
