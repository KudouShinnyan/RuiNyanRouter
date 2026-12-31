# guest-portal 访客兑换码 portal（实验）

手动可用，定时/自动默认关。生成兑换码，访客兑换后按 MAC 放行 N 小时（iptables 自有链），
过期 tick 清理；主人 MAC 豁免。码靠手动发/自动发卡。

```sh
sh tools/guest-portal/guest-portal.sh set owner_mac aa:bb:cc:dd:ee:ff
sh tools/guest-portal/guest-portal.sh gen 5 24
sh tools/guest-portal/guest-portal.sh apply --dry-run
```

实验：DROP 链应只挂访客网段，挂全网会断未兑换设备，先 dry-run
看清再 enable；硬件加速可能绕过。真机待验。
