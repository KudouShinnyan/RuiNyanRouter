# firmware-plus（固件交互地基，shell）

借鉴 OpenWrt 未保存变更+回滚确认、Padavan 手动 commit、梅林钩子/Addons 槽、
TP-Link Basic/Advanced 与家长档案、华为访客时长、 小米安全中心。纯 shell、
手动可用，定时/自动默认关、无常驻，闪存几十 KB，RAM 平时 0。

命令：enable/disable/status、stage/diff/apply/confirm/revert（90 秒确认超时
tick 自动回滚）、registry、hook-list/hook-run、slot-list/slot-set/slot-remove、
frag-preview、profile-add/profile-list/profile-pause/profile-bonus、health、
guest-check、policy、backup-preview、intercept-stats、catalog、logs。
钩子放 config/hooks/<event>.d/*.sh（boot/wan-up/wan-down/firewall/service/usb/ddns）。
