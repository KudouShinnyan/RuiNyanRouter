# wos-redeem / wjdr-redeem（寒霜/无尽自动兑换）

两张卡：寒霜启示录、无尽冬日，分开管开关/渠道/登记/手动兑/最近结果，
共用 Extras 组件 `wos-redeem` 一个二进制（去「软件包」按需装，
手动可用，定时/自动默认关、不用可删）。包装脚本 `wos-redeem.sh`（寒霜）与
[`tools/wjdr-redeem/wjdr-redeem.sh`](wjdr-redeem.sh)（无尽，转调同一脚本）。

- 渠道列表可增减，自定义源 URL 加时试拉判支持/不支持；
  寒霜默认五家（WoSTools/buffbuff/GamesRadar/WhiteoutRedeem/WosTime），
  无尽默认 TapTap 官方帖。
- 登记（昵称/玩家ID/区号或王国）增删，手动兑一次，最近结果；
  启用后 cron 每 10 分钟巡查新码自动兑换，通知走 `notify.conf` 通道。
- 邮件登记：主题「自动兑换登记」、正文写游戏/玩家ID/区号王国，
  定时短连 IMAP 只扫未读新邮件自动登记，结果回发件人，
  之后兑换结果也邮件回。扫信开关/间隔/最近扫信结果在卡里；
  收信账号可单独配，不填复用通知邮件通道账号。
- 玩家ID/签名密钥/收信密码只存本机
  `config/extras/wos-redeem/`（600），不入仓、不回显；
  签名密钥卡里自己填，不填只巡查报码不兑。
