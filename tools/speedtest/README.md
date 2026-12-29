# speedtest 定时宽带测速

手动测速直接可用。纯 shell 下载测速（curl 计字节/时长）+ ping 延迟，历史留
200 条；自备 iperf3 时 `set url iperf3://服务器`。只测下载不测上传，
源站限速会影响结果，定时别太密（吃带宽）。

```sh
sh tools/speedtest/speedtest.sh set url https://example.com/bigfile.bin
sh tools/speedtest/speedtest.sh run
sh tools/speedtest/speedtest.sh history
```

真机待验（真测一轮数值合理性）。
