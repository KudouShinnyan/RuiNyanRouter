# 备份管理

逐份管理 `backup-pre-*` 部署备份与 `backup/*.tar.gz` 配置备份包：
列表（大小/时间/总占用）、逐份删除（确认）、按需恢复（先 dry-run 看计划，
确认才覆盖；覆盖前现文件自动快照成新一份 backup-pre-restore-*，
敏感凭证类跳过）、保留最新 N 份（`prune` 手动清，或 `auto-on` 后
tick 自动清）。默认关，自动清理默认关。

与配置备份（定时打 tar 包）、存储清理（一键清候选）互补：
这里管逐份看、逐份删、逐份恢复。

目录备份恢复：有 `manifest.tsv`（相对路径<TAB>原绝对路径）按清单，
没有按相对安装根映射。tar 包恢复校验 sha256 并防路径穿越。

```sh
backup-manager.sh list
backup-manager.sh restore backup-pre-xxx            # dry-run
backup-manager.sh restore backup-pre-xxx --confirm
backup-manager.sh delete backup-pre-xxx --confirm
backup-manager.sh set-keep 5 && backup-manager.sh prune --confirm
```
