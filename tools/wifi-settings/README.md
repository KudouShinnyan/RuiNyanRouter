# wifi-settings WiFi 设置

手动可用，定时/自动默认关，改设置须 enable + `--confirm`（网页弹确认）。只写 UCI、
不自动生效，`apply --confirm` 才重载 WiFi。status 只读列段
（主网+访客），密码永不回显。

覆盖：SSID/密码（访客段也在这里改）、信道、频宽 htmode、
发射功率、隐藏 SSID、802.11r/k/v 漫游开关、双频同名
（伪双频合一：同 SSID，选频靠设备，不是厂商智能引导）。
MAC 过滤在 `mac-filter`，定时开关在 `wifi-schedule`/`guest-ssid`。

```sh
sh tools/wifi-settings/wifi-settings.sh status
sh tools/wifi-settings/wifi-settings.sh enable
sh tools/wifi-settings/wifi-settings.sh set-ssid <段> ExampleWiFi --confirm
sh tools/wifi-settings/wifi-settings.sh apply --confirm
```
