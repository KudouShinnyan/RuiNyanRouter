# mqtt MQTT 小服务器（mosquitto 管理层）

默认关。纯 shell 做不了正经 broker，本工具管 mosquitto：生成配置
（绑局域网+回环、匿名关、自设连接账号密码文件 600，不是小米账号）、
启停、pub/sub 测试。没装 mosquitto 明说，不装假。

mosquitto 不做 Extras 组件：没装走 opkg 装 mosquitto-nossl
（卡片「opkg 装 mosquitto-nossl」或软件包页 opkg 卡），装进 opkg
账本可卸可升级，工具优先用 opkg 版。固件自带本体只兜底——小米
AX3000T 自带 mosquitto 被改过只认自家 auth，通用客户端连它另起的
实例会被拒（真机实测）。启停和状态只认自己拉起的实例（按配置文件
路径匹配进程），不碰固件自己的实例。回环 listener 给 Tailscale
userspace 转发进来的异地客户端用。密码文件明文条目 600：nossl
精简 broker 不支持哈希密码文件，明文只存本机。

```sh
sh tools/mqtt/mqtt.sh status
sh tools/mqtt/mqtt.sh set user example
sh tools/mqtt/mqtt.sh set pass example-password
sh tools/mqtt/mqtt.sh enable
sh tools/mqtt/mqtt.sh start
```

## RuiNyanBot 调度联动三件套

mosquitto 本身通用；给 RuiNyanBot 多账号调度备了一键预设，默认关：

1. 本卡开「调度预设」：建调度账号 `ruinyan-dispatch`、密码 `ruinyan`（通用预设可编辑，照抄能用）、
   主题前缀 `ruinyan/dispatch`（可编辑），生成配置片段，主题 `ruinyan/dispatch/#`。例子是通用命名，抄作业照抄能用，不用改名。1883 只绑局域网+回环；把 1883 转发到公网时卡上会警告，务必改调度密码
   `config/mqtt-dispatch-preset.json`（密码在账号列表看，不写明文）。
   关掉预设不删账号和配置。
2. 主号 RuiNyanBot `data/dispatch_bridge.json` 按片段填 `relay:"mqtt"`
   与 `mqtt` 段（host 填 broker 地址、password 填账号密码）。
3. 生成侧各号跑 `relay_worker.py`，`relay_worker.json` 填同一套
   `mqtt` 段和自己的 peer 名。

协议主题：`<prefix>/task/<peer>`、`<prefix>/result/<task_id>/meta`
与分块、`<prefix>/heartbeat/<peer>`、`<prefix>/fail/<task_id>`。
不用调度就不用开预设，broker 照常给别的设备/程序用。
