# opkg 工具卡

OpenWrt 官方包管理器精简版（Extras 组件 opkg），包全装独立目录
`config/extras/opkg/root`，不碰系统根目录。在软件包页使用。手动可用；底部「包服务开机拉起」开关默认关、启用须确认，关掉会停已登记服务。

源默认 OpenWrt 24.10.2 官方源（core/base/packages/luci/routing/
telephony），架构按本机自动映射，可改 release/arch/target。
镜像源可选官方/清华 TUNA/北外 BFSU/中科大 USTC/阿里云/南大 NJU/
上交大 SJTU，路径与官方一致，默认官方。卡片源一行常驻：镜像源下拉 +
OpenWrt 版本 + 更新源 + 上次更新时间；镜像源/版本改动自动保存（无保存
按钮），安装前若索引超过 24 小时、从没更新过或刚换镜像/版本，自动先
更新源再装并明说，手动更新源按钮保留；更新源右边「更新包」弹窗列全部分区可更新包（当前→新版本、所在根），行内单个更新、底部全部更新（确认后才全量），索引过旧先自动更新源，RAM 包更新后同步恢复清单版本。搜索复用包名框，结果弹窗行内
安装/看包信息；装到下拉只选新装的根（探测到的根带可用空间，记住上次
选择）。
装前撞系统自带同名命令不无脑拦（自带不等于能用）：网页弹窗中性确认「系统里已有 {包名}（{版本}，{路径}），再装一份到所选位置会和系统版并存，确定装吗？」，确认才装；命令行返回需确认状态、加 `--force-builtin` 才装。已在账本里的不重复确认。
兼容性自动判：kmod/kernel 依赖拦下、luci-* 明说界面用不了、
其余可装；运行走系统 musl + 独立目录库（LD_LIBRARY_PATH）。
已装包有 init 脚本的能通用启停，命令行程序直接跑独立目录里的。

已装列表对话框每行「使用」打开通用使用界面：探测 init 服务（启停单按钮、自启勾选实时生效）、二进制命令（`--help`/`-h` 解析子命令，常见包大白话选项，没映射显示原命令）、配置文件（UCI/conf 文本编辑，保存前备份、重启服务生效）、网页（监听/配置端口给打开链接、www 目录）、cron 与日志，按探测结果显隐，没探测到明说不冒充；危险动作确认，交互式程序明说走终端。每行另有卸载/升级。命令行：`opkg.sh use-probe|use-conf-get|use-conf-set|use-run|use-log <包> …`、`opkg.sh service list|enable|disable|boot-on|boot-off|start|stop|restart <名>`。
解析独立目录 `etc/init.d`，rc.common/procd/uci 用垫片跑（无 procd 守护自动重启），
enable 登记 UCI include 开机按 START 顺序拉起，disable/卸载包停。
依赖 ubus/netifd/内核模块/systemd 的明说兼容不了。默认不自启。

孤儿依赖（自动装的、没包依赖的；没标自动装的当手动包、libc 等系统包保护，不误删）只留一个入口：网页「孤儿依赖」弹窗列全部根的孤儿（包名/大小/所在根），行内删单个、底部删全部，删前复核仍是孤儿；命令行 `opkg.sh orphans-detail` / `opkg.sh orphan-remove <包> <根> --confirm` / `opkg.sh orphans-clean --confirm`。已装列表同样管全部根、每行标根可按根筛选，卸载/升级/启停/自启/使用按该包所在根执行。
卸载弹窗两个勾选：同时清理孤儿依赖（`--autoremove`）、清空配置（conffiles，默认保留配置勾了才清）；命令行 `opkg.sh remove <包> [--autoremove] [--purge-conffiles]`。
已装对话框可按名字/大小/有更新优先排序，行内显大小与新版本；使用弹窗显大小、更新、依赖与文件清单（前 100），不挤主卡。

多分区多根：每包选根（data / extra-<分区名> / ram），依赖跨根复用只认各根 status 账本；同包已在别的根装时网页弹冲突确认。opkg 本体 patch 在 Extras 仓 `components/opkg/patches/`，Actions 拉上游编译时打。

RAM 重启重新下载：装到选 RAM 时显示开关（默认关，全局一份）。开启后
RAM 已装包清单记到持久配置 `config/opkg-ram-restore.list`
（包名+版本+服务自启状态，已装列表勾选自启时同步登记），持久目录
`config/opkg-ram-etc/` 整体 bind mount 到 RAM 根 `etc/` 一个挂载：
配置和 init 脚本都在 etc 里自然持久，编辑直接落持久目录；挂载失败
明说且开关不启用。关开关 umount 后 etc 迁回 RAM（重启丢）、删持久
份不分叉。开机流程：更新源索引→挂 etc→按清单重新下载安装到 RAM
（重装覆盖）→按登记顺序 enable 并拉起自启服务；装失败的包明说且
不拉起。卸载包正常删 etc 文件；清单外残留 etc 文件体积小可接受，
`opkg.sh ram-etc-prune [--confirm]`（网页 RAM 行「清理 etc 残留」）
可清理。失败记 `config/opkg-ram-restore.log` 不阻塞开机；关掉不卸载
当前 RAM 包。已装列表 RAM 包标「重启清/已登记恢复」，自启勾选照常
可勾。与软件包页 Extras 的 RAM 开机恢复是两份清单，不互串。
命令行 `opkg.sh ram-restore-on|ram-restore-off|ram-restore-status`。
