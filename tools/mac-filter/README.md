# mac-filter MAC 过滤（防蹭网）

手动可用，定时/自动默认关，实验。黑名单=名单内无线设备断网；白名单=只许名单内
+主人 MAC 无线上网。走自有 iptables 链，只拦无线转发。
白名单必须先设主人 MAC 防锁门外。MAC 可伪造、随机 MAC 会
误伤，真防蹭网靠强密码，本工具是辅助。新设备提醒在
`device-watch`（新设备接入单独通知）。

```sh
sh tools/mac-filter/mac-filter.sh set owner aa:bb:cc:dd:ee:ff
sh tools/mac-filter/mac-filter.sh set mode whitelist
sh tools/mac-filter/mac-filter.sh add 11:22:33:44:55:66
sh tools/mac-filter/mac-filter.sh enable
```
