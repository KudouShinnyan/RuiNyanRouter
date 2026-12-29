# file-share 局域网临时文件快传

默认关。临时 HTTP 分享：只绑局域网 IP、随机令牌路径、到期自动停
并清目录；网页可上传/看列表，`put` 从 SSH 放文件。

```sh
sh tools/file-share/file-share.sh enable
sh tools/file-share/file-share.sh start 30
sh tools/file-share/file-share.sh put /data/example.txt
sh tools/file-share/file-share.sh stop
```

同局域网拿到链接的人都能下，别分享敏感文件；大文件走 SCP。
真机待验（上传/下载/到期自停）。
