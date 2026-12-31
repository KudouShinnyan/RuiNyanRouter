# udp-relay UDP 中继

默认关。UDP-over-TCP 中继：客户端 TCP 连中继、发一行
`AUTH <token> <目标IP> <目标端口>`，之后双向长度前缀帧，
中继代发 UDP 数据报。给 UDP 出不去的环境用（只剩 TCP/代理出口）。

## 场景

- **Discord / 游戏语音**：语音走 UDP、环境 UDP 被禁时，客户端经
  TCP 连路由器中继代发（现有 `/data/voice-udp-relay/` 就是这个，
  本卡自动认领、不打断正在跑的进程）。
- **WireGuard UDP 受限**：WG 本身是 UDP，被封时需客户端侧
  配合本协议封装（不是透明代理，普通 WG 客户端不能直连）。
- **DNS**：UDP 53 被拦时，客户端 stub 经中继转发查询；
  固定目标设 `8.8.8.8:53` 之类即可。
- 其他任意 UDP 协议：客户端要会说上面的 AUTH+帧协议。

## 配置

```sh
sh tools/udp-relay/udp-relay.sh status
sh tools/udp-relay/udp-relay.sh set addr 127.0.0.1:1056   # 监听，只许回环/局域网/tailnet
sh tools/udp-relay/udp-relay.sh set port 1056             # 只改端口
sh tools/udp-relay/udp-relay.sh set target 8.8.8.8:53     # 固定目标（off=每连接指定，语音模式）
sh tools/udp-relay/udp-relay.sh set allow 8.8.8.,1.1.1.   # 目标白名单前缀（off=不限）
sh tools/udp-relay/udp-relay.sh enable                    # 开机自启+守护拉起
sh tools/udp-relay/udp-relay.sh autostart on --confirm    # 单独管自启
sh tools/udp-relay/udp-relay.sh token-rotate --confirm    # 换 token，客户端同步换
sh tools/udp-relay/udp-relay.sh start|stop|restart
```

token 只存文件 600、不回显；只绑回环/局域网/tailnet，拒绝
0.0.0.0 与公网监听。源码 `main.go` 在本目录，二进制自己编译
放好，不自动下载：

```sh
GOOS=linux GOARCH=arm64 go build -o udp-relay main.go
sh tools/udp-relay/udp-relay.sh set bin /data/ruinyan-router/udp-relay/udp-relay
```

固定目标/白名单需新版二进制（环境变量 `RELAY_TARGET`/`RELAY_ALLOW`）；
旧二进制忽略这两项，仍按每连接指定目标，语音不受影响。
stop 后守护 tick 不自动拉回，start 恢复。
