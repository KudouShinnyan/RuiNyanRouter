# 网页管理界面（第一版）

轻量静态页 + uhttpd/busybox httpd CGI 小接口（小米原厂 busybox
常没 httpd applet，优先 uhttpd），不上重型框架，补充官方
管理界面、不替代它。默认关、没启用不启动；只绑局域网与
tailnet 地址（不绑 0.0.0.0、不映射公网）；要登录；端口默认
18080，与官方界面不同端口不打架。

## 启用（路由器 SSH 里）

```sh
sh tools/web-ui/web-ui.sh enable
sh tools/web-ui/web-ui.sh start
sh tools/web-ui/web-ui.sh status
```

浏览器打开 `http://<路由器局域网IP>:18080/` 或 tailnet 地址同端口，
默认密码 `ruinyan`。按需修改：
`sh tools/web-ui/web-ui.sh set-password`。
关掉：`sh tools/web-ui/web-ui.sh disable`。

## 有什么

- 首页状态：Tailscale 连接/版本/节点（调卡片 `status --json`）、
  RAM/闪存、在线设备（DHCP 租约）。
- 工具页：Tailscale 卡片安装/查更新/更新入口（更新要确认，
  逻辑仍在 tailscale-start.sh）、router-ssh 状态。
- 配置页占位：提醒通道/hosts/设备管控后续逐个实装。
- 多语言：骨架内置中文兜底断网能用，跟随浏览器语言或手动
  切换，语言包按需拉取（本地 `www/lang/` → 仓库镜像）并缓存。

密码只存 sha256 哈希在 `/data/ruinyan-router/config/web-ui.conf`
（600，不入仓）；会话 token 在 /tmp，重启失效。接口只做固定
动作，不拼自由命令。

真机部署等确认后再上路由器；离线自测在仓根 `selftest.sh`。
