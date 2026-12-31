# pxe PXE 网络启动（实验）

手动可用，定时/自动默认关。dnsmasq TFTP + DHCP option 66/67，启动文件自己备
（UEFI `ipxe.efi` / BIOS `pxelinux.0` 放 TFTP 目录），本工具不分发。

```sh
sh tools/pxe/pxe.sh set boot_file ipxe.efi
sh tools/pxe/pxe.sh check
sh tools/pxe/pxe.sh apply --dry-run
```

改 DHCP 选项影响全网 PXE 客户端，先 dry-run。真机待验（真机 PXE 启动）。
