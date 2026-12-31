# ssh-client（SSH 客户端）

用路由器自带 `dbclient`（dropbear，没有时用 `ssh`）连其他 SSH 主机，
网页工具页卡片操作，命令行同套。手动可用，自动/开机恢复默认关、启用须确认。

- 主机列表：名字 / 主机 / 端口 / 用户，存 `config/ssh-client.hosts`（600）。
- 密钥：每台主机一把，路由器上生成（dropbearkey/ssh-keygen）后把公钥
  加到对方 `~/.ssh/authorized_keys`，也可导入已有私钥（`\n` 表示换行）。
  私钥只存本机 `config/ssh-client-keys/`（600），不回显、不入仓。
- 密码登录：每台主机可保存密码（`config/ssh-client-keys/<名字>.pass`，
  600，不回显、不入仓），dbclient 用官方 `DROPBEAR_PASSWORD` 环境变量
  喂密码、不进命令行参数；`ssh` 兜底走临时 askpass。有密钥优先密钥，
  密钥失败不自动降级到密码。
- 终端：终端式单条命令执行（网页 CGI 没法常驻全屏 PTY，`vim`/`top`
  这类全屏程序用不了），30 秒超时，输出截断，审计落
  `state/ssh-client-audit.log`。按主机记住远程当前路径和命令历史
  （最近 100 条），输出带 `用户@主机:路径$ 命令` 提示符，`cd` 下一条
  还接着；`connect` 看连接信息，`history`/`clear`/`exit` 按终端习惯
  处理；本机日志框终端同样记住并在提示符显示当前路径。

```sh
sh ssh-client.sh enable
sh ssh-client.sh add nas 192.168.31.10 22 root
sh ssh-client.sh keygen nas        # 公钥加到对方 authorized_keys
sh ssh-client.sh password-set nas '密码'  # 或用密钥，二选一
sh ssh-client.sh connect nas
sh ssh-client.sh run nas 'cd /data && ls'
sh ssh-client.sh run nas pwd       # 还在 /data
```
