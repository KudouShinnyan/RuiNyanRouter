# Extras 组件管理

RuiNyanRouter-Extras 可选附加组件的按需拉取/删除入口，手动可用、定时默认关。
一个管理卡管全部组件，不给每个组件塞一张大卡。

- 组件成品在 RuiNyanRouter-Extras 仓 Releases，极限精简但够用，
  Actions 跟随上游（有新版才构建，失败保留旧版）。
- 拉取镜像站优先、直连兜底，sha256 校验通过才装到
  `/data/extras/<组件>/`；闪存不够明说，可选内存/外存。
- 本卡只管装卸，不自动启动组件、不改网络设置；
  组件各自的配置和启停按其说明来。
- 没出包的组件 install 会明说还没出包，不冒充可用；
  状态/体积/砍了什么保留什么见 Extras 仓状态表。
- Samba/Docker 这类大包不适合小闪存，不硬塞；
  文件共享优先固件已装服务（usb-share 卡），Extras 只带极小
  WebDAV/FileBrowser 类。
