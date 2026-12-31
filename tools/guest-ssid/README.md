# guest-ssid 访客 SSID 定时开关

手动可用，定时/自动默认关。自动认 UCI 里 `network=guest` 的 wifi-iface 段
（小米实测 `guest_2G`/`guest_5G`），按每天时段开/关访客 WiFi：
到点 `uci set wireless.<段>.disabled` + commit + 重载 WiFi，
只在状态要变时才改和重载（重载时已连设备可能短暂断开）。
跨午夜时段支持（如 18:00 开、02:00 关），可限星期几；
手动 `on/off [分钟]` 临时覆盖定时，`auto` 回到定时。

段里没 SSID 又没 `set ssid` 时拒绝硬开——先在米家/官方后台
把访客 WiFi 名称密码设好（密码本工具不碰），或 `set ssid`
只设名。找不到 guest 段明说，可 `set sections` 指定。

```sh
sh tools/guest-ssid/guest-ssid.sh status
sh tools/guest-ssid/guest-ssid.sh set on 18:00
sh tools/guest-ssid/guest-ssid.sh set off 23:00
sh tools/guest-ssid/guest-ssid.sh apply --dry-run
sh tools/guest-ssid/guest-ssid.sh enable
```

网页工具页可启用/设定时/手动开关（危险操作弹确认），启用时
自动挂每分钟 tick。真机待验（真开真关访客 SSID）。
