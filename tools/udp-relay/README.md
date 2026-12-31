# udp-relay UDP 中继

默认关。UDP-over-TCP 中继：客户端 TCP 连中继、发一行
`AUTH <token> <目标IP> <目标端口>`，之后双向长度前缀帧，
中继代发 UDP 数据报。给 UDP 出不去的环境用（只剩 TCP/代理出口）。

多条中继规则列表管理：每条规则（名称/监听 ip:端口/目标/协议）
一个二进制实例，逐条启用/停用/编辑/删除、互不干扰；
预置 **Discord 语音**一条并标明用途。网页在网络页「UDP 中继」
卡点「中继规则」打开列表，添加/编辑弹表单对话框。
旧单条配置（addr/target/allow/enabled）首次运行自动迁移成
列表第一条，参数与正在跑的进程都不动。token 全规则共用一份。

协议两种：`per-connection` 客户端每连接 AUTH 指定目标（语音模式）；
`fixed` 固定目标 host:port（DNS 等，客户端指定被覆盖）。

## 场景

- **Discord / 游戏语音**：语音走 UDP、环境 UDP 被禁时，客户端经
  TCP 连路由器中继代发（现有 `/data/voice-udp-relay/` 就是这个，
  本卡自动认领、不打断正在跑的进程；列表里就是预置那条）。
- **WireGuard UDP 受限**：WG 本身是 UDP，被封时需客户端侧
  配合本协议封装（不是透明代理，普通 WG 客户端不能直连）。
- **DNS**：UDP 53 被拦时加一条 fixed 规则，目标 `8.8.8.8:53` 之类。
- 其他任意 UDP 协议：客户端要会说上面的 AUTH+帧协议。

## 配置

```sh
sh tools/udp-relay/udp-relay.sh status
sh tools/udp-relay/udp-relay.sh rules                     # 规则列表（机读行）
sh tools/udp-relay/udp-relay.sh rule-add DNS 127.0.0.1:1057 8.8.8.8:53 off fixed 1
sh tools/udp-relay/udp-relay.sh rule-edit r1 DNS 127.0.0.1:1057 1.1.1.1:53 off fixed
sh tools/udp-relay/udp-relay.sh rule-enable dc-voice      # 启用并启动这条
sh tools/udp-relay/udp-relay.sh rule-disable r1           # 停用并停止这条
sh tools/udp-relay/udp-relay.sh rule-remove r1
sh tools/udp-relay/udp-relay.sh enable                    # 开机自启+守护拉起已启用规则
sh tools/udp-relay/udp-relay.sh autostart on --confirm    # 单独管自启
sh tools/udp-relay/udp-relay.sh token-rotate --confirm    # 换 token，客户端同步换
sh tools/udp-relay/udp-relay.sh start|stop|restart        # 全部已启用规则
# 兼容旧单条命令（作用于第一条规则）：
sh tools/udp-relay/udp-relay.sh set addr 127.0.0.1:1056
sh tools/udp-relay/udp-relay.sh set target off            # off=每连接指定（语音模式）
```

规则存 `config/udp-relay.rules`（600），一行一条
`id|名称|监听|目标|白名单|协议|启用|用途`；监听只许
回环/局域网/tailnet，拒绝 0.0.0.0 与公网，多条规则监听不能撞。
token 只存文件 600、不回显。

二进制：软件包页装 `udp-relay`（C 版约 0.07MB，协议与旧 Go 版
一致；旧 Go 源码已删、不保留双份，旧版 Release 保留可回退，
仓内只留 C 版），或把现成二进制放好后指定，不自动下载：

```sh
sh tools/udp-relay/udp-relay.sh set bin /data/ruinyan-router/udp-relay/udp-relay
```

固定目标/白名单走环境变量 `RELAY_TARGET`/`RELAY_ALLOW`；
很旧的二进制忽略这两项，仍按每连接指定目标，语音不受影响。
stop 后守护 tick 不自动拉回，start 恢复；单条规则手动停同理。
