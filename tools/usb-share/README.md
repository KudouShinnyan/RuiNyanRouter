# usb-share USB 存储 / Samba / FTP

手动可用，定时/自动默认关。只读列外置存储挂载与容量（没插明说不报错）；
Samba/FTP 只启停固件已装的服务，没装明说、不自动装包。
分享目录/账号走固件后台或 UCI 配置。别把 Samba/FTP 映射公网。

```sh
sh tools/usb-share/usb-share.sh status
sh tools/usb-share/usb-share.sh enable
sh tools/usb-share/usb-share.sh samba on --confirm
```
