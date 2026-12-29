# SSH 自动恢复

有些原厂固件 `/etc` 重启不持久：`authorized_keys` 被冲掉、
dropbear 主机密钥被重新生成，重启后 SSH 登录失效、客户端还报
主机密钥变化。本工具把公钥副本与主机密钥备份在独立目录
`/data/router-ssh/`，开机经 UCI include
（`firewall.router_ssh`）跑 `restore-ssh.sh` 恢复回去。

一件事一个目录：SSH 恢复只放 `/data/router-ssh/`，不与
tailscale、RuiNyanRouter 其他工具混放。

## 安装

先确认 SSH 已能用公钥登录，再在路由器上跑：

```sh
sh tools/router-ssh/install-router-ssh.sh --dry-run
sh tools/router-ssh/install-router-ssh.sh
```

脚本会：建 `/data/router-ssh/`、备份当前
`/etc/dropbear/authorized_keys` 与 `dropbear_*_host_key`
（均 600）、放 `restore-ssh.sh`、有 UCI 时登记
`firewall.router_ssh` include。没有 UCI 的机型把
`restore-ssh.sh` 加到自己的开机钩子。

`restore-ssh.sh --dry-run` 只打印将恢复什么，不建目录、
不复制、不改权限，可先看一遍再真跑。

路径可用环境变量改：`ROUTER_SSH_DIR`、
`SSH_AUTHORIZED_KEYS_TARGET`、`SSH_HOSTKEY_TARGET_DIR`。

## 未验证项（如实标注）

- **开机时序未经重启验证**：UCI include 运行时 dropbear 是否已
  启动、恢复的主机密钥是否被 dropbear 认下，没有真机重启实测。
  装完请重启一次确认：SSH 还能连、主机密钥指纹没变。
- dropbear 无 sftp-server 的机型，SFTP 客户端连不上属正常，
  用 SCP。
- 不要把 22 端口映射到公网。
