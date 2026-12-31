# 终端快捷命令（shell-shortcuts）

不用再打全路径：`opkg search htop`、`ruinyan-router tools`、`rr-opkg status`。

路由器是 busybox ash，没有 `.bash_alias`。登录 shell 读 `/etc/profile`
（并循环 `/etc/profile.d/*.sh`），交互非登录 shell 读 `$ENV` 文件，
本工具按这套机制注入，默认关，启用后：

- 安装目录 `bin/` 生成短命令包装：`opkg`、`ruinyan-router`、`rr`、
  `extras`、`clash`、`web-ui`、`tailscale-card`、`ssh-client`、
  `firmware-plus`，以及每个工具一份 `rr-<工具名>`（不与系统命令撞名）。
  有 `/data/tailscale-start.sh` 时顺手带 `tailscale-start` 入口（没有不强加、不做 alias）。包装指向各工具脚本，如 `opkg` 走 opkg 包装脚本（独立目录、库路径、
  https 垫片都在里面），不是裸跑二进制。
- 写 `/etc/profile.d/ruinyan-router.sh`：PATH 带上 `bin/`、ENV 指向
  alias 文件。新开 SSH 登录即生效；已开着的会话跑一次
  `. /etc/profile.d/ruinyan-router.sh`。
- alias 文件在 `config/shell-shortcuts/aliases.sh`（生成），
  自加 alias 写同目录 `aliases.local.sh`，不会被覆盖。
- `/etc` 重启不持久的机型走 UCI firewall include 开机恢复
  （`firewall.ruinyan_shell_shortcuts`），与网页界面、SSH 自动恢复同机制。
- 网页终端的 PATH 也带 `bin/`，启用后直接打短命令。

```sh
ruinyan-router.sh shortcuts enable    # 或 tools/shell-shortcuts/shell-shortcuts.sh enable
opkg search htop
rr tools
ruinyan-router.sh shortcuts list      # 看全部短命令
ruinyan-router.sh shortcuts disable   # 摘注入与 bin，保留 config 与自加 alias
```

opkg 独立目录（`config/extras/opkg/root`）的 `usr/bin`、`usr/sbin`、`bin`、
`sbin` 也进 PATH，装的包终端直接敲；`bin/` 里另生成 shim 带
`LD_LIBRARY_PATH` 指独立目录库（不全局导出，不污染系统命令），
装/卸/升级包后自动刷新 shim。撞系统命令名的包不生成 shim。

与 OpenWrt 的差异：包只能装独立目录，内核模块（kmod）用不了、
LuCI 界面没有、包的开机服务不会自动注册（要用网页卡手动启停），
这是独立目录模式的固有限制，opkg 卡兼容性判定会提前拦/明说。

自定义 alias 也可在工具页卡片增删（校验防注入），或命令行
`shell-shortcuts.sh alias-add <名> <命令>` / `alias-remove <名>` / `alias-list`。

卸载本体与恢复出厂都会同步摘掉 profile 注入、开机恢复与 bin 短命令。
注意：原生带 opkg 的 OpenWrt 上，启用后 `opkg` 指的是本工具的独立目录版。
