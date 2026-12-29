# Tailscale 卡片（轻量包装层）

逻辑只有 [router-tailscale](https://github.com/KudouShinnyan/router-tailscale)
的 `tailscale-start.sh` 一份：下载镜像源、架构检测、sha256 校验、
回滚、版本锁定、改名、持久化都在脚本里。卡片只留四件事：

1. **状态展示**：调脚本 `status --json` 摆卡片，解析 JSON 不抠文本。
   脚本子命令是对外接口，参数与 JSON 字段只增不改名。
2. **动作转发**：版本选择器调 `versions`，更新/降级/改名/停启/
   持久化调对应子命令，确认弹窗在界面做、确认后传 `--yes`，
   日志流式显示。
3. **首次引导**：脚本不在时下载脚本并无参运行，这是卡片唯一保留
   的安装逻辑。
4. **异机那套**：疑似提示、手动标注、复制命令，脚本管不了异机。

## 三形态

- **本机原生**：转发脚本子命令。`status --json` 带 `installed`
  供界面显隐（已安装隐藏安装、换卸载）。更新兼顾本体与脚本：先检查两者，哪个有新版更新哪个、都有
  一起更新（先脚本后本体），结果分别明说；都最新不重复更新。卸载转发脚本 `uninstall`：
  默认保留登录状态/配置（`--keep-config`），卸干净
  `--with-state --confirm-delete-state` 连状态一起删。
- **本机 Docker**：检测认自有标签 `ruinyan.managed=true`，不认名字。
  显示「Docker 版已安装」不另装原生（明确要第二节点才放行）；
  更新拉镜像重建、登录卷保留、可回滚旧标签；卸载默认保留卷，
  卸干净连卷与镜像一起删、二次确认。非自有同镜像容器只报告，确认导入
  （核对镜像/卷/环境变量）后才接管。
- **外部节点**：卡片自动读 `tailscale status --json` 的 Peer 表
  （主机名/系统/版本/出口广播/子网路由/tailnet IP；SOCKS5 线索
  设 `TAILSCALE_SOCKS_PROBE=1` 才对 peer IP:1055 探测，默认不探）。
  精简版 CLI 不在 PATH 里，卡片自己找：先问 `tailscale-start.sh
  status --json` 的 `bin_dir`，再找 `/data/tailscale-bin/tailscale`、
  `/tmp/tailscale-bin/tailscale`，socket 自动认 `/tmp/tailscaled.sock`
  （官方版 `/var/run/tailscale/tailscaled.sock` 兜底）。节点不报
  系统/版本（字段缺失或空串）时线索显示 `os=unknown`，不猜。
  离线节点与本机不提示。这些线索只能标
  「疑似外部节点」，证明不了形态，不写死 Docker 版，不拦装原生。
  只提示状态与更新、给一键复制命令，不做异机接管
  （不配对代理、不登记 SSH/Docker 接口）。可手动标注
  Docker/直接跑/官方客户端/不用管，按节点记住；「知道了，不用管」
  后节点消失或换新才再提示。未标注只给通用指引。

## 示例（原样可跑，见 selftest）

```sh
sh tools/tailscale-card/tailscale-card.sh status
sh tools/tailscale-card/tailscale-card.sh status --json
sh tools/tailscale-card/tailscale-card.sh copy-commands docker
sh tools/tailscale-card/tailscale-card.sh help
```

环境变量：`TAILSCALE_START_SCRIPT`（默认 `/data/tailscale-start.sh`）、
`DOCKER_BIN`、`TAILSCALE_BIN`（显式指定 CLI 路径；不设则自动找
脚本 `bin_dir`、精简版目录、PATH）、
`TAILSCALE_SEARCH_DIRS`（CLI 搜索目录，冒号分隔）、
`TAILSCALE_SOCKET` / `TAILSCALE_SOCKET_CANDIDATES`（守护 socket）、
`TAILSCALE_STATUS_JSON_FILE`（离线 status 样本，优先于自动探测）、
`TAILSCALE_PEERS_FILE`（外部节点名单，每行一个，显式给时以名单为准）、
`TAILSCALE_SOCKS_PROBE=1`（探测 peer 的 SOCKS5 1055，默认关）、
`RUINYAN_ROUTER_STATE`（标注存放）、`RUINYAN_ROUTER_COMPOSE`
（同机 Docker 更新重建用的 compose 文件）。
