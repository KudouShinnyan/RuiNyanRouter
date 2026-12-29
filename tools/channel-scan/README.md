# WiFi 信道扫描与优化建议

扫周边 AP（iw scan，iwinfo 格式也认），按信号强度与
2.4G 信道重叠打分，建议 1/6/11 里最空的与 5G 最空信道。
只建议不自动改：改信道会断开已连设备，主人自己改。
手动扫描直接可用；enable 后 tick 拥堵才提醒（每天至多一次）。

```sh
sh tools/channel-scan/channel-scan.sh scan
sh tools/channel-scan/channel-scan.sh enable
# cron 每天: sh tools/channel-scan/channel-scan.sh tick
```

接口不对时 `WLAN_IFACE=wlan1` 指定。
