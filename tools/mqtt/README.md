# mqtt MQTT 小服务器（mosquitto 管理层）

默认关。纯 shell 做不了正经 broker，本工具管 mosquitto：生成配置
（只绑局域网、匿名关、账号密码文件 600）、启停、pub/sub 测试。
没装 mosquitto 明说，不装假。

```sh
sh tools/mqtt/mqtt.sh status
sh tools/mqtt/mqtt.sh set user example
sh tools/mqtt/mqtt.sh set pass example-password
sh tools/mqtt/mqtt.sh enable
sh tools/mqtt/mqtt.sh start
```

真机待验（装 mosquitto 后 pub/sub 往返）。
