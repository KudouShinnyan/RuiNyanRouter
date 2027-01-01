# opkg 工具卡

OpenWrt 官方包管理器精简版（Extras 组件 opkg），包全装独立目录
`config/extras/opkg/root`，不碰系统根目录。在软件包页使用。手动可用；底部「包服务开机拉起」开关默认关、启用须确认，关掉会停已登记服务。

源默认 OpenWrt 24.10.2 官方源（core/base/packages/luci/routing/
telephony），架构按本机自动映射，可改 release/arch/target。
镜像源可选官方/清华 TUNA/北外 BFSU/中科大 USTC/阿里云/南大 NJU/
上交大 SJTU（卡片下拉切换并更新源，或 `opkg.sh set-mirror <名>`），
路径与官方一致，默认官方。
兼容性自动判：kmod/kernel 依赖拦下、luci-* 明说界面用不了、
其余可装；运行走系统 musl + 独立目录库（LD_LIBRARY_PATH）。
已装包有 init 脚本的能通用启停，命令行程序直接跑独立目录里的。

已装列表对话框每行卸载/升级，服务包另有启动/停止单按钮与开机自启勾选（勾选实时登记、不改变当前运行状态）。命令行：`opkg.sh service list|enable|disable|boot-on|boot-off|start|stop|restart <名>`。
解析独立目录 `etc/init.d`，rc.common/procd/uci 用垫片跑（无 procd 守护自动重启），
enable 登记 UCI include 开机按 START 顺序拉起，disable/卸载包停。
依赖 ubus/netifd/内核模块/systemd 的明说兼容不了。默认不自启。
