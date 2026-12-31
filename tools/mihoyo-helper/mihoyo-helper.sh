#!/bin/sh
# RuiNyanRouter 米哈游四款助手四张卡（原神/星铁/绝区零/崩坏三，自动兑换+每日签到），
# 共用 Extras 组件 mihoyo-helper 一个二进制。
# 本脚本只是包装层：开关存各自 .conf（默认关），其余全调二进制
# （渠道/登记/手动兑/签到/巡查/扫信登记/结果都在二进制里）。
# cookie/收信密码只存本机 config/extras/mihoyo-helper（600）。
set -u
GAME="${MIHOYO_GAME:-genshin}"
case "$GAME" in
    starrail) TOOL="starrail-helper"; GAME_NAME="星铁" ;;
    zzz) TOOL="zzz-helper"; GAME_NAME="绝区零" ;;
    bh3) TOOL="bh3-helper"; GAME_NAME="崩坏三" ;;
    *) GAME="genshin"; TOOL="genshin-helper"; GAME_NAME="原神" ;;
esac
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-/data/ruinyan-router/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
DATA_DIR="${MIHOYO_HELPER_DIR:-$CONFIG_DIR/extras/mihoyo-helper}"
NOTIFY_CONF="${NOTIFY_CONF:-$CONFIG_DIR/notify.conf}"

kv_get() {
    if [ -f "$1" ]; then
        v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"
        [ -n "$v" ] && { printf '%s\n' "$v"; return; }
    fi
    printf '%s\n' "$3"
}
kv_set() {
    mkdir -p "$(dirname "$1")" || return 1
    tmp="$1.tmp.$$"
    if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi
    printf '%s=%s\n' "$2" "$3" >> "$tmp"
    chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"
}
cfg_get() { kv_get "$CONF" "$1" "$2"; }
cfg_set() { kv_set "$CONF" "$1" "$2"; }
is_enabled() { [ "$(cfg_get enabled 0)" = "1" ]; }

find_bin() {
    if [ -n "${MIHOYO_HELPER_BIN:-}" ] && [ -x "$MIHOYO_HELPER_BIN" ]; then
        printf '%s\n' "$MIHOYO_HELPER_BIN"; return 0
    fi
    d="$(kv_get "$CONFIG_DIR/extras.conf" dir_mihoyo-helper '')"
    for cand in ${d:+"$d/mihoyo-helper"} \
        "${EXTRAS_DIR:-/data/extras}/mihoyo-helper/mihoyo-helper" \
        "/tmp/extras/mihoyo-helper/mihoyo-helper"; do
        [ -x "$cand" ] && { printf '%s\n' "$cand"; return 0; }
    done
    return 1
}
run_bin() {
    bin="$(find_bin)" || {
        echo "mihoyo-helper 二进制还没装：去「软件包」里装 mihoyo-helper（Extras 按需拉取），装好再用这张卡。" >&2
        return 1
    }
    MIHOYO_HELPER_DIR="$DATA_DIR" NOTIFY_CONF="$NOTIFY_CONF" "$bin" "$@"
}

# 邮件配置非密钥字段给网页回填（收信密码只报已存/未存，不回显）
mail_cfg_fields() {
    cfg="$DATA_DIR/config.json"
    [ -f "$cfg" ] || return 0
    for pair in mail_imap_host:imap_host mail_user:user mail_smtp_host:smtp_host; do
        k="${pair%%:*}"; jk="${pair##*:}"
        v="$(sed -n "s/.*\"$jk\": \"\([^\"]*\)\".*/\1/p" "$cfg" | head -n 1)"
        [ -n "$v" ] && echo "$k=$v"
    done
    if grep -q '"pass": "[^"]' "$cfg"; then echo "mail_pass_set=1"; else echo "mail_pass_set=0"; fi
}
usage() { cat <<EOF
用法: $TOOL.sh <命令>
  status                 状态（开关/二进制/渠道/登记/扫信/最近结果）
  enable|disable         开关定时巡查（默认关，cron 每10分钟 tick）
  tick                   定时：巡查新码自动兑换 + 扫信登记（间隔内跳过）
  poll                   当场巡查一次
  redeem <兑换码>        手动兑一次（全部登记账号）
  signin                 米游社每日签到（全部登记账号）
  signin-enable|signin-disable  每日签到开关（默认关，tick 时同日只签一次）
  cookie-add [昵称]      从 stdin 读 cookie 登记本款（查角色带昵称/UID）
  player-remove <UID>
  source-add <名称> <URL>  加自定义渠道（加时试拉判支持/不支持）
  source-remove <名称>
  source-check [名称]    重测渠道能否解析出码
  results                最近兑换结果
  mail-enable|mail-disable  扫信登记开关（主题「自动兑换登记」）
  mail-scan [--force]    当场扫信一次
  mail-set-interval <分钟>
  mail-set <imap-host> <imap-port> <账号> <smtp-host> <smtp-port> <发件人>
                         单独收信配置（留空的项不改；不填复用通知邮件账号）
  mail-set-pass          从 stdin 读收信密码/授权码（600）
$GAME_NAME 自动兑换+每日签到；二进制在 Extras 组件 mihoyo-helper，配置存 $DATA_DIR（600）。
EOF
}

case "${1:-status}" in
    status)
        echo "tool=$TOOL"
        echo "game=$GAME $GAME_NAME"
        echo "enabled=$(cfg_get enabled 0)"
        echo "signin=$(cfg_get signin 0)"
        if bin="$(find_bin)"; then
            echo "bin=installed $bin"
            run_bin status --game "$GAME"
            mail_cfg_fields
        else
            echo "bin=missing"
            echo "二进制还没装：去「软件包」装 mihoyo-helper 后这张卡才能管渠道/登记/兑换。"
        fi
        ;;
    enable)
        cfg_set enabled 1
        run_bin enable --game "$GAME" || true
        echo "$GAME_NAME 自动兑换已启用（定时巡查开，cron 每10分钟）。"
        ;;
    disable)
        cfg_set enabled 0
        run_bin disable --game "$GAME" || true
        echo "$GAME_NAME 自动兑换已关闭。"
        ;;
    tick)
        if [ "$(cfg_get signin 0)" = "1" ]; then
            # 同日只签一次：二进制 status 的 last_signin 是今天就跳过
            today="$(date +%Y-%m-%d)"
            last="$(run_bin status --game "$GAME" 2>/dev/null | sed -n 's/.*last_signin=\([0-9-]*\).*/\1/p' | head -n 1)"
            [ "$last" = "$today" ] || run_bin signin --game "$GAME" || true
        fi
        is_enabled || { echo "$TOOL 巡查默认关/未启用，跳过 poll。"; exit 0; }
        run_bin poll --game "$GAME"
        # 扫信四张卡共用一份配置，间隔门在二进制里，重复调自动跳过
        run_bin mail-scan || true
        ;;
    poll) run_bin poll --game "$GAME" --force ;;
    poll-all) run_bin poll --game all --force ;;
    redeem-all) shift; [ -n "${1:-}" ] || { echo "要兑换码" >&2; exit 2; }
        run_bin redeem --game all --code "$1" ;;
    signin-all) run_bin signin --game all ;;
    results-all) run_bin results --game all ;;
    enable-all|disable-all)
        v=1; [ "$1" = "disable-all" ] && v=0
        for t in genshin-helper starrail-helper zzz-helper bh3-helper; do
            kv_set "$CONFIG_DIR/$t.conf" enabled "$v"
        done
        run_bin "${1%-all}" --game all || true
        echo "米哈游四款自动兑换已$([ "$v" = 1 ] && echo 启用 || echo 关闭)（定时巡查$([ "$v" = 1 ] && echo 开 || echo 关)）。" ;;
    signin) run_bin signin --game "$GAME" ;;
    signin-enable) cfg_set signin 1; run_bin signin-enable --game "$GAME" || true
        echo "$GAME_NAME 每日签到已启用（tick 时签，同日只签一次）。" ;;
    signin-disable) cfg_set signin 0; run_bin signin-disable --game "$GAME" || true
        echo "$GAME_NAME 每日签到已关闭。" ;;
    redeem) shift; [ -n "${1:-}" ] || { echo "要兑换码" >&2; exit 2; }
        run_bin redeem --game "$GAME" --code "$1" ;;
    cookie-add) shift; run_bin cookie-add --game "$GAME" --name "${1:-}" ;;
    cookie-add-stdin) shift; printf '%s' "${2:-}" | run_bin cookie-add --game "$GAME" --name "${1:-}" ;;
    player-remove) shift; run_bin player-remove --game "$GAME" --id "${1:-}" --name "${1:-}" ;;
    source-add) shift; run_bin source-add --game "$GAME" \
        --name "${1:-}" --url "${2:-}" ;;
    source-remove) shift; run_bin source-remove --game "$GAME" --name "${1:-}" ;;
    source-check) shift
        if [ -n "${1:-}" ]; then run_bin source-check --game "$GAME" --name "$1";
        else run_bin source-check --game "$GAME"; fi ;;
    results) run_bin results --game "$GAME" ;;
    mail-enable) run_bin mail-enable ;;
    mail-disable) run_bin mail-disable ;;
    mail-scan) shift; run_bin mail-scan "$@" ;;
    mail-set-interval) shift; run_bin mail-set --interval "${1:-}" ;;
    mail-set) shift
        set -- ${1:+--imap-host "$1"} ${2:+--imap-port "$2"} \
               ${3:+--user "$3"} ${4:+--smtp-host "$4"} \
               ${5:+--smtp-port "$5"} ${6:+--from "$6"}
        [ $# -gt 0 ] || { echo "收信配置全空，没改（留空不改）。"; exit 0; }
        run_bin mail-set "$@" ;;
    mail-set-pass) run_bin mail-set-pass ;;
    mail-set-pass-stdin) shift; printf '%s' "${1:-}" | run_bin mail-set-pass ;;
    help|-h|--help) usage ;;
    *) echo "未知命令：$1" >&2; usage >&2; exit 2 ;;
esac
