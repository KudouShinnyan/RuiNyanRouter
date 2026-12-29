# WiFi 二维码分享页

纯 shell+awk 生成 QR（字节模式、纠错 M 优先装不下退 L、
版本 1-6），不依赖 qrencode、不联网拉 JS，密码不出路由器。
无常驻/定时，默认不自动运行。分享页含密码，只给客人看。
网页工具页卡片内直接显示二维码图；点「生成分享页」生成带随机
令牌的分享链接（24 小时有效，重新生成旧链接失效），卡片里
有打开按钮和复制链接，不再只显示路由器上的文件路径。

```sh
sh tools/wifi-qr/wifi-qr.sh payload --ssid ExampleWiFi --password example-password
sh tools/wifi-qr/wifi-qr.sh text --ssid ExampleWiFi --password example-password
sh tools/wifi-qr/wifi-qr.sh html --ssid ExampleWiFi --password example-password
sh tools/wifi-qr/wifi-qr.sh html
```

不给参数时读 `WIFI_SSID`/`WIFI_PASSWORD`，再不行读 uci
wireless 第一组。载荷超 134 字节报错明说（SSID/密码太长）。
