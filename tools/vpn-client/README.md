# vpn-client VPN 客户端

手动可用，定时/自动默认关。只管已配好的 WireGuard/OpenVPN 客户端启停与状态，
密钥/配置走 SSH/UCI 自备，网页不收凭证。Tailscale 见
`tailscale-card`。

```sh
sh tools/vpn-client/vpn-client.sh status
sh tools/vpn-client/vpn-client.sh enable
sh tools/vpn-client/vpn-client.sh up wgclient --confirm
```
