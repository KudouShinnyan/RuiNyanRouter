# qos 总带宽封顶（实验）

手动可用，定时/自动默认关。tc HTB 粗粒度下行/上行总限速。不是智能 QoS：
按应用/游戏优先要 SQM（fq_codel），固件装了 sqm 时 status
会标出，建议用 SQM。与 `device-control` 每设备限速共用
tc 根队列，二选一。没 tc 的固件明说用不了。

```sh
sh tools/qos/qos.sh set down 50000
sh tools/qos/qos.sh enable
```
