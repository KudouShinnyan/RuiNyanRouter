# log-viewer 日志查看

只读直接可用，无开关。来源白名单：system（logread）/kernel（dmesg）/
tools（各工具日志）/relay（UDP 中继日志），不接受任意路径。
行数上限 200，token/password 等敏感串打码。

```sh
sh tools/log-viewer/log-viewer.sh enable
sh tools/log-viewer/log-viewer.sh show system 50
sh tools/log-viewer/log-viewer.sh search tools 失败
```
