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
