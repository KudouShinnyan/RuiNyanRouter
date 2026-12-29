# 远程唤醒电脑（Wake-on-LAN）

纯 shell 拼 102 字节魔术包经 nc UDP 广播。无常驻/定时，
默认不自动运行。目标电脑需在 BIOS/网卡里开 Wake-on-LAN，
关机状态下网卡要保持供电。

```sh
sh tools/wol/wol.sh add desktop aa:bb:cc:dd:ee:ff
sh tools/wol/wol.sh list
sh tools/wol/wol.sh wake desktop
sh tools/wol/wol.sh wake aa:bb:cc:dd:ee:ff 192.168.1.255 9
```
