# udp-relay UDP 中继卡片

默认关。UDP-over-TCP 中继的管理层：给 UDP 出不去的环境代发 UDP
（如 Discord 语音）。源码 `main.go` 在本目录，二进制自己编译放好，
不自动下载：

```sh
GOOS=linux GOARCH=arm64 go build -o udp-relay main.go
sh tools/udp-relay/udp-relay.sh set bin /data/ruinyan-router/udp-relay/udp-relay
sh tools/udp-relay/udp-relay.sh enable
```

已有部署（`/data/voice-udp-relay/`）自动认领，不打断正在跑的进程。
只绑回环/局域网/tailnet，token 鉴权（文件 600，不回显）。
enable=开机自启（UCI firewall include）+守护 tick 拉起；
stop 后 tick 不自动拉回，start 恢复。真机待验（已有部署认领+启停）。
