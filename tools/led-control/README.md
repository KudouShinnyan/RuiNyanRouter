# led-control 指示灯控制

手动可用，定时/自动默认关。通用 sysfs（`/sys/class/leds`）列 LED、手动全亮/全灭、
夜间时段自动关灯（跨午夜、星期），关灯前记原亮度/触发器、
亮灯恢复。没有 LED 的机型明说。tick 每分钟，只在定时状态
变化时写 sysfs，不跟系统触发器抢。

```sh
sh tools/led-control/led-control.sh list
sh tools/led-control/led-control.sh set off 23:00
sh tools/led-control/led-control.sh set on 07:00
sh tools/led-control/led-control.sh enable
```
