# port-forward 端口转发

手动可用，定时/自动默认关。规则先存本地表，`enable`/`apply` 才写 UCI firewall redirect
并重载防火墙；`disable` 撤掉我们写的段（只动 `ruinyan_` 前缀，
官方后台/UPnP 的转发不动），规则表保留。

```sh
sh tools/port-forward/port-forward.sh add web 8080 192.168.1.10 80 tcp
sh tools/port-forward/port-forward.sh apply --dry-run
sh tools/port-forward/port-forward.sh enable
```

敏感端口（22/3389 等）须 `--confirm`。没公网 IP（上级 NAT/CGNAT）
时外网连不进来，上级也得放行。真机待验。
