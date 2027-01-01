# 扩展空间

探测未挂载的真闪存分区，按需挂载给软件包/备份/日志/大文件用。
很多路由器分区表划了大块空间给原厂没在用的分区（比如小米
AX3000T 的 overlay 32MiB、data 12MiB 都没挂载），能用的 /data
反而很紧。挂上闲置分区，闪存就不那么寸土寸金了。

- 探测扫 `/proc/mtd`：RAM 的 tmpfs/ramfs 不在 mtd 表里天然排除；
  引导/校准/固件/内核/根文件系统等系统分区按名字排除，太小
  （<2MiB）和已挂载的也不算候选。不写死某台机器的分区表。
- 首页闪存区点「扩展空间」列候选分区（名字/大小/状态/内容），
  行内挂载/卸载，开机自动挂逐分区开关，默认不自动挂。
- 挂载路径：持久目录下 `extra/<分区名>`。空分区（全擦除态）
  格式化前确认；有数据的分区明说，确认挂载保留数据，清空重来
  要单独确认格式化。UBI 分区走 ubiattach+UBIFS，没 UBI 工具
  退 jffs2。
- 软件包安装三档：装 /data、装扩展分区、装 RAM，都保留，
  按空间推荐（包比 /data 剩余大且扩展分区已挂时推荐扩展分区）；
  安装处只选装哪，没挂提示去首页挂。
- 备份/日志/大文件可设存扩展分区（首页扩展空间里选），没挂时
  回退 /data 不丢。

命令行：`extra-storage.sh probe|mount <分区> --confirm [--confirm-data|--confirm-format]|unmount <分区> --confirm|autostart <分区> on|off|set-target backup|log|files <data|分区>`
