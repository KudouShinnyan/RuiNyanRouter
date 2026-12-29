# 锐喵CQ SSH 联动设计

锐喵CQ 内置 SSH 的新建/编辑界面有系统选择，选什么系统就填什么
常用命令变量。系统档位加「路由器」一档，与本仓 Tailscale 卡片
是同一套能力的两个入口：都调 `tailscale-start.sh` 子命令，
不实现第二套逻辑。

## 路由器档常用命令

一键菜单，不在小屏幕上手敲长命令（脚本路径按实际安装位置填）：

| 菜单项 | 命令 |
|---|---|
| 安装 router-tailscale | 下载 tailscale-start.sh 后无参运行（装最新版并启动） |
| 状态 | `/data/tailscale-start.sh status` |
| 查更新 | `/data/tailscale-start.sh check-update` |
| 更新 | `/data/tailscale-start.sh update` |
| 开机自启状态 | `/data/tailscale-start.sh persist status` |
| 重启 | `/data/tailscale-start.sh restart` |
| 设备在线 | DHCP 租约 + ARP（工具实装后接入） |

## 档位显隐

- 路由器档**隐藏 qsign**：Java 运行时，路由器内存闪存扛不住，
  留着只会误导。
- **go-cqhttp 可留**：单个二进制，强一点的路由器可能跑得动，
  只留启动/状态/日志；跑不跑得动用户自己试，不打包票。
- 服务器档保留 qsign + go-cqhttp 全套常用命令。

## 客户端口径

- 锐喵CQ J2ME 版独立维护，触屏 + 按键双兼容（方向键导航、
  左右软键、数字键快捷），完善定型后当规格书。
- 跨平台版（安卓等现代平台）共用核心另开仓；老安卓设备可用
  Java 模拟器装 J2ME 版兜底。
- 仓库：J2ME 版带尾巴、跨平台版不带尾巴，两仓都配 Actions
  自动出包发 Release。（仓库待开，本文只记联动设计。）
