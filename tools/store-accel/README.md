# 应用商店加速 store-accel

复刻极路由「App Store 加速」思路：商店域名逐 DNS 实测解析耗时，
选最快结果钉入 dnsmasq addn-hosts，每日 tick 刷新。商店国内多有
CDN，收益主要是解析快少绕路，不承诺倍数。手动可用、定时刷新默认关，apply 须确认。
