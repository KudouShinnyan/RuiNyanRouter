# opkg 工具卡

OpenWrt 官方包管理器精简版（Extras 组件 opkg），包全装独立目录
`config/extras/opkg/root`，不碰系统根目录。默认关，启用须确认。

源默认 OpenWrt 24.10.2 官方源（core/base/packages/luci/routing/
telephony），架构按本机自动映射，可改 release/arch/target。
兼容性自动判：kmod/kernel 依赖拦下、luci-* 明说界面用不了、
其余可装；运行走系统 musl + 独立目录库（LD_LIBRARY_PATH）。
已装包有 init 脚本的能通用启停，命令行程序直接跑独立目录里的。
