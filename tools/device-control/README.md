# device-control 设备管控（禁网/限速）

手动可用，定时/自动默认关。禁网走 iptables 自有链 `RUINYAN_CONTROL`（按 MAC 或 IPv4，
可带分钟数到期自动解除）；限速走 tc HTB 下行（没 tc 明说跳过）。
名单存配置目录 600，`disable`/`clear` 一键撤规则、名单保留。

```sh
sh tools/device-control/device-control.sh block aa:bb:cc:dd:ee:ff 60
sh tools/device-control/device-control.sh limit 192.168.1.50 2048
sh tools/device-control/device-control.sh apply --dry-run
sh tools/device-control/device-control.sh enable
```

弊端明说：硬件加速可能绕过 iptables/tc，禁了还通先关硬件加速；
随机 MAC 设备按 MAC 禁不住，改按 IP。主人设备别禁，禁错 SSH `clear`。
真机待验（禁网实测/限速实测/到期解除）。
