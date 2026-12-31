# ssh-client（SSH 客户端）

用路由器自带 `dbclient`（dropbear，没有时用 `ssh`）连其他 SSH 主机，
网页工具页卡片操作，命令行同套。默认关，启用须确认。

- 主机列表：名字 / 主机 / 端口 / 用户，存 `config/ssh-client.hosts`（600）。
- 密钥：每台主机一把，路由器上生成（dropbearkey/ssh-keygen）后把公钥
  加到对方 `~/.ssh/authorized_keys`，也可导入已有私钥（`\n` 表示换行）。
  私钥只存本机 `config/ssh-client-keys/`（600），不回显、不入仓。
- 终端：单条命令非交互执行，30 秒超时，输出截断，审计落
  `state/ssh-client-audit.log`。按主机记住远程当前路径，输出末尾显示
  `[名字 路径=... 退出码=...]`，`cd` 下一条还接着；本机日志框终端
  同样记住并在提示符显示当前路径。
- 只认密钥登录，不收密码（密码进网页/配置不安全）。

```sh
sh ssh-client.sh enable
sh ssh-client.sh add nas 192.168.31.10 22 root
sh ssh-client.sh keygen nas        # 公钥加到对方 authorized_keys
sh ssh-client.sh test nas
sh ssh-client.sh run nas 'cd /data && ls'
sh ssh-client.sh run nas pwd       # 还在 /data
```
