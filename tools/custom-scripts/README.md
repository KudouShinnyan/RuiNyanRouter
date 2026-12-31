# custom-scripts 自定义脚本/二进制（主人专属）

手动可用，定时/自动默认关。把自己的脚本收进 `/data/ruinyan-router/custom/`
（700）或登记已有二进制（原地不动），可每天定时跑、
可手动跑；每次运行记审计（时间/名字/来源/退出码/用时/
sha256 前缀），单次超时默认 60 秒上限 600。

护栏：总开关默认关、运行必须 `--confirm` 二次确认、名字
白名单、网页只能列/跑（带确认）/设定时/删，添加脚本走
SSH（网页不收脚本内容）。脚本以 root 跑，等于把路由器
交给它——只放自己信得过的，来源不明的别放。

```sh
sh tools/custom-scripts/custom-scripts.sh add hello /tmp/hello.sh
sh tools/custom-scripts/custom-scripts.sh schedule hello 07:30
sh tools/custom-scripts/custom-scripts.sh enable
sh tools/custom-scripts/custom-scripts.sh run hello --confirm
sh tools/custom-scripts/custom-scripts.sh audit
```

真机待验（真脚本定时跑）。
