# 固件更新与 SSH 固化失效检测

核对固件版本基线、SSH 是否在听 22、公钥在不在、开机
恢复件装没装。固件变了第一时间提醒复查固化。手动检查可用，定时默认关。

```sh
sh tools/firmware-ssh-check/firmware-ssh-check.sh record
sh tools/firmware-ssh-check/firmware-ssh-check.sh check
sh tools/firmware-ssh-check/firmware-ssh-check.sh enable
# cron 每天: sh tools/firmware-ssh-check/firmware-ssh-check.sh tick
```

检测通过不等于重启后 SSH 必在，固化真生效只能重启验证。
