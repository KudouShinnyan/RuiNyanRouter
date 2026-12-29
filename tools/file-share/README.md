# file-share 局域网临时文件快传（牵线直传）

默认关。只牵线不存文件：`start` 后两台设备都打开链接，
路由器只中转 WebRTC 信令（offer/answer/ICE 小文本），
文件在两台设备间直传，不占路由器闪存/内存，大小不受
路由器空间限制。同局域网、浏览器要支持 WebRTC；
不支持的浏览器传不了（没有暂存兜底，旧暂存机制已移除）。
只绑局域网 IP、随机令牌路径、到期自动停并清信令。

```sh
sh tools/file-share/file-share.sh enable
sh tools/file-share/file-share.sh start 30
# 两台设备打开输出的链接：一台选文件发起直传，
# 把带 #room= 的链接发给另一台打开接收
sh tools/file-share/file-share.sh stop
```

同局域网拿到链接的人都能接，别分享敏感文件。
真机待验（两台真设备直传大文件）。
