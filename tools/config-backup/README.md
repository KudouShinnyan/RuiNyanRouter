# 配置自动备份

tar.gz 打包 RuiNyanRouter 配置、/etc/config（有才备）与
uci export，sha256  sidecar 校验，轮转保留。手动备份可用，定时默认关，
enable 后 tick 按间隔自动备。备份含私有配置，600 只存本机。

```sh
sh tools/config-backup/config-backup.sh backup
sh tools/config-backup/config-backup.sh list
sh tools/config-backup/config-backup.sh restore <备份文件> --dry-run
sh tools/config-backup/config-backup.sh enable
# cron 每小时: sh tools/config-backup/config-backup.sh tick
```

恢复默认 dry-run 只列内容，`--confirm` 才覆盖；带 ../ 路径
的包直接拒绝。uci 导出需手动 `uci import`，不自动灌。
