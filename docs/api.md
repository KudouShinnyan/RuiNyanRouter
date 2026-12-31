# RuiNyanRouter 统一 API

网页界面只有一个 CGI 入口，统一走版本化资源参数：

```text
GET/POST /cgi-bin/api.sh?action=api&v=1&resource=<资源>&...
```

旧的 `action=<资源>` 直达形式继续兼容，网页前端已全部改走统一入口。
响应一律 JSON，`ok` 表示成败，失败带 `error` 说明；登录与配置响应带
`api_version: 1` 和当前会话 `role`（`admin` / `readonly`）。

## 资源

| 资源 | 方法 | 说明 |
|---|---|---|
| `login` / `logout` | POST | 登录（管理员或只读密码自动分角色）/ 退出当前会话 |
| `api-info` | GET | 版本、角色、资源清单、校验类型、只读可做操作 |
| `status` / `tools` / `config` | GET | 首页状态 / 工具清单 / 配置页数据 |
| `tool` | POST | 工具固定动作：`tool` + `op` + `arg1..arg5`，白名单 argv |
| `tailscale` | POST | Tailscale 卡动作：`cmd` 白名单 |
| `validate` | GET | 表单校验：`type` + `value`（`optional=1` 空值放行） |
| `wizard` | GET/POST | 首次向导状态 / 保存进度（`done` + `step`，管理员） |
| `readonly-password` | POST | 设置只读密码或 `disable=1` 关闭（管理员） |
| `change-password` / `set-port` | POST | 改管理员密码 / 改网页端口（管理员） |
| `hosts` / `hosts-preview` / `hosts-save` / `hosts-rollback` / `hosts-apply` | GET/POST | hosts 查看、预览差异、保存、回滚、挂载 |
| `notify` / `notify-save` / `notify-test` | GET/POST | 提醒通道查看（掩码）、保存、测试发送 |
| `terminal-state` / `terminal-set` / `terminal-run` | GET/POST | 日志框终端状态/开关/执行（默认关，管理员） |
| `device-rename` / `device-hide` / `device-static-bind` / `device-static-unbind` | POST | 设备改名、隐藏、静态 IP 绑/解绑（管理员） |
| `diagnose` | GET | 一键诊断（只读） |
| `home-host` / `uninstall-router` | POST | ruinyan.home 映射 / 卸载本体（管理员，需确认） |
| `wifi-qr` / `wifi-qr-svg` | GET | WiFi 二维码分享页 / 码图 |

未知资源、未知版本直接 400，不拼自由命令；工具动作仍是固定白名单。

## 角色

- **管理员**：全部资源可用。
- **只读**：配置页或 SSH `web-ui.sh set-readonly-password` 设置只读密码后，
  用它登录只能看。服务端只放行查看类资源（`status`、`tools`、`config`、
  `hosts`、`notify`、`diagnose`、`validate`、`api-info`、`terminal-state`），
  工具只放行查看类 op（`status`、`list`、`check`、`logs`、`diff`、
  `registry`、`catalog`、`health`、`policy` 等），Tailscale 只放行
  `check-update`；其余写操作一律 403。前端禁用按钮只是提示层。
- 会话按角色存 `web-sessions/<token>`（600），多会话并存互不踢；
  改管理员密码踢其他管理员会话，改/关只读密码踢只读会话。

## 表单校验（datatype）

`validate` 资源与前端即时校验共用同一套类型与规则，服务端是最终把关：

`port`、`web-port`（1024-65535）、`ipv4`、`ipv6`、`cidr`、`mac`、
`hostname`、`domain`、`url`、`email`、`bool`、`uint`、`uint:min:max`、
`int:min:max`、`time`（HH:MM）、`ssid`、`password`（至少 6 位）、
`text:N`、`chat-id`、`channel-id`、`select:a,b,c`。

示例：

```text
/cgi-bin/api.sh?action=api&v=1&resource=validate&type=cidr&value=192.168.31.0/24
-> {"ok":true,"valid":true,"error":""}
```

## 首次向导

新装或还在用默认密码时，管理员登录后弹出四步向导：改管理员密码 →
只读账号（可跳过）→ 网页端口（可跳过）→ 完成。进度存
`web-ui.conf` 的 `wizard_done` / `wizard_step`；配置页「重新打开首次
向导」或 SSH `web-ui.sh wizard-reset` 可重开。已改过密码的老用户
不弹，不打扰。
