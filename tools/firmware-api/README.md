# firmware-api 固件 API / 兼容模式

手动可用，定时/自动默认关。两种路子逐项探测并可切换：

- **固件 API 路**：ubus/UCI/iwinfo 等官方固件接口。
- **兼容模式路**：/proc、DHCP 租约文件、iptables 等通用 shell 路子，
  固件接口缺失/受限时兜底。

模式 `auto`（默认，跟固件探测自动选：有固件 API 走 API、没有走
兼容）/ `api`（强制固件 API）/ `compat`（强制兼容）。
网页工具页里是三个按钮点选即切（跟固件（自动）/固件API/兼容模式，
当前模式高亮），切完自动跑一遍 check 看每项走哪条路；相关工具卡片
只给走固件 API 的挂徽标，走兼容的不标。命令行同效：

```sh
sh tools/firmware-api/firmware-api.sh check
sh tools/firmware-api/firmware-api.sh set mode auto
sh tools/firmware-api/firmware-api.sh route wifi
```

查 devices/wifi/network/firewall/system/logs 六项各自两条路
可用性与当前模式下实际走哪条。真机待验。
