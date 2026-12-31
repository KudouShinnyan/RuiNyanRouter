# firmware-update 固件版本检查

手动可用，定时/自动默认关。报型号/当前版本；可选自备 https 检查源（返回纯文本
版本号）比对提醒。不接厂商云、不自动刷固件——升级走官方
后台/App，升完用 `firmware-ssh-check` 复查 SSH 固化。

```sh
sh tools/firmware-update/firmware-update.sh status
sh tools/firmware-update/firmware-update.sh check
```
