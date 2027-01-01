#!/bin/sh
# 备份管理：列 backup-pre-* 部署备份与 backup/ 配置备份包（大小/时间/总占用），
# 逐份删除确认、按需恢复确认、保留最新 N 份（手动 prune 或可选自动 tick）。
# 与 config-backup（定时打 tar 包）/storage-clean（一键清候选）互补：
# 这里管逐份看、逐份删、逐份恢复。默认关；删除/恢复/prune 须 --confirm。
# 恢复目录备份：相对路径按安装根映射（有 manifest.tsv 时按清单原路径），
# 恢复前把将被覆盖的现文件快照到 backup-pre-restore-<时间>，敏感文件跳过。
set -u
TOOL="backup-manager"
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="${RUINYAN_INSTALL_DIR:-$(cd "$SELF_DIR/../.." && pwd)}"
CONFIG_DIR="${RUINYAN_ROUTER_CONFIG:-$ROOT/config}"
CONF="$CONFIG_DIR/$TOOL.conf"
DATA_ROOT="${BACKUP_MANAGER_DATA_ROOT:-$ROOT}"
kv_get() { if [ -f "$1" ]; then v="$(sed -n "s/^$2=//p" "$1" | tail -n 1)"; [ -n "$v" ] && { printf '%s\n' "$v"; return; }; fi; printf '%s\n' "$3"; }
kv_set() { mkdir -p "$(dirname "$1")"; tmp="$1.tmp.$$"; if [ -f "$1" ]; then grep -v "^$2=" "$1" > "$tmp" || true; else : > "$tmp"; fi; printf '%s=%s\n' "$2" "$3" >> "$tmp"; chmod 600 "$tmp"; mv "$tmp" "$1"; chmod 600 "$1"; }
is_enabled() { [ "$(kv_get "$CONF" enabled 0)" = "1" ]; }
# 手动工具无启用门卫：点按钮当场执行，危险操作靠 --confirm
keep_n() { k="$(kv_get "$CONF" keep 5)"; case "$k" in ''|*[!0-9]*|0) k=5;; esac; echo "$k"; }

# 全部备份条目（新到旧）：backup-pre-* 目录 + backup/*.tar.gz
extra_backup_dir() { # 扩展分区备份目录（设了且已挂才有，没挂回退 /data）
  es="$SELF_DIR/../extra-storage/extra-storage.sh"
  [ -f "$es" ] && RUINYAN_INSTALL_DIR="$ROOT" sh "$es" target-dir backup 2>/dev/null
}
entries() {
  eb="$(extra_backup_dir)"
  ls -dt "$DATA_ROOT"/backup-pre-* "$DATA_ROOT"/backup/*.tar.gz ${eb:+"$eb"/*.tar.gz} 2>/dev/null
}
entry_name() { # 对外名字：目录用 basename，tar 包用 backup/<名> 区分
  case "$1" in "$DATA_ROOT"/backup/*) echo "backup/${1##*/}";; */extra/*/backup/*) echo "extra-backup/${1##*/}";; *) echo "${1##*/}";; esac
}
resolve() { # resolve <名字> -> 路径；只认白名单形态，防穿越
  case "$1" in
    backup-pre-*[!A-Za-z0-9._-]*|backup-pre-..*|backup/*[!A-Za-z0-9._/-]*|*..*) return 1;;
    backup-pre-*) p="$DATA_ROOT/$1";;
    backup/*.tar.gz) p="$DATA_ROOT/$1";;
    extra-backup/*.tar.gz) eb="$(extra_backup_dir)"; [ -n "$eb" ] || return 1; p="$eb/${1#extra-backup/}";;
    *) return 1;;
  esac
  [ -e "$p" ] || return 1
  printf '%s\n' "$p"
}
size_kb() { du -sk "$1" 2>/dev/null | cut -f1; }
mtime_str() { # busybox/GNU ls 都行：取 ls -ld 的月日时分年列近似展示
  ls -ld "$1" 2>/dev/null | awk '{print $6, $7, $8}'
}
sensitive() { # 恢复时跳过凭证类，避免旧凭证覆盖现凭证
  case "$1" in
    *token*|*password*|*passwd*|*cookie*|*secret*|*notify.conf|*web-ui.conf|*ssh-client-keys*|*authorized_keys|*.pass|*credential*) return 0;;
  esac; return 1
}

cmd_list() {
  total=0; n=0
  echo "名称	大小KB	时间	类型"
  entries | while read -r p; do
    sz="$(size_kb "$p")"; sz="${sz:-0}"
    if [ -d "$p" ]; then t="部署备份目录"; else t="配置备份包"; fi
    printf '%s\t%s\t%s\t%s\n' "$(entry_name "$p")" "$sz" "$(mtime_str "$p")" "$t"
  done
  entries | while read -r p; do size_kb "$p"; done | awk '{s+=$1;n++} END{printf "共 %d 份，总占用 %dKB；保留最新 %s 份（prune 清超出部分）。\n", n, s, "'$(keep_n)'"}'
}

cmd_delete() { # delete <名字> --confirm
  [ "${2:-}" = "--confirm" ] || { echo "删除要确认：delete <名字> --confirm（先 list 看）" >&2; exit 1; }
  p="$(resolve "${1:-}")" || { echo "没这份备份或名字不对：${1:-}（只认 backup-pre-* / backup/*.tar.gz）" >&2; exit 1; }
  sz="$(size_kb "$p")"
  rm -rf "$p" && rm -f "$p.sha256"
  echo "已删除 $(entry_name "$p")（${sz:-0}KB）。"
}

cmd_prune() { # prune [--confirm]：只留最新 keep 份，其余删
  k="$(keep_n)"
  old="$(entries | tail -n "+$((k+1))")"
  if [ -z "$old" ]; then echo "共 $(entries | wc -l) 份，没超过保留 $k 份，不用清。"; return 0; fi
  echo "保留最新 $k 份，以下将被清理："
  printf '%s\n' "$old" | while read -r p; do echo "  $(entry_name "$p")（$(size_kb "$p")KB）"; done
  [ "${1:-}" = "--confirm" ] || { echo "确认清理：prune --confirm"; return 0; }
  printf '%s\n' "$old" | while read -r p; do rm -rf "$p"; rm -f "$p.sha256"; echo "已清 $(entry_name "$p")"; done
  echo "清理完成。"
}

cmd_restore() { # restore <名字> [--dry-run|--confirm]
  name="${1:-}"; mode="${2:---dry-run}"
  p="$(resolve "$name")" || { echo "没这份备份或名字不对：$name" >&2; exit 1; }
  case "$mode" in --dry-run|--confirm) ;; *) echo "restore 只认 --dry-run / --confirm" >&2; exit 2;; esac
  if [ -f "$p" ]; then # tar.gz 配置包：校验+防穿越后解到安装根的上一层语义同 config-backup
    if [ -f "$p.sha256" ] && command -v sha256sum >/dev/null 2>&1; then
      [ "$(cat "$p.sha256")" = "$(sha256sum "$p" | awk '{print $1}')" ] || { echo "sha256 对不上，不恢复" >&2; exit 1; }
      echo "sha256 校验通过。"
    fi
    if tar -tzf "$p" 2>/dev/null | grep -Eq '(^|/)\.\.(/|$)|^/'; then echo "包里有可疑路径，拒绝恢复" >&2; exit 1; fi
    if [ "$mode" = "--dry-run" ]; then
      echo "[dry-run] $name 将恢复（没动文件），内容前 50 条："; tar -tzf "$p" | head -n 50
    else
      root="${RUINYAN_RESTORE_ROOT:-/}"; mkdir -p "$root"
      tar -xzf "$p" -C "$root" || { echo "解开失败" >&2; exit 1; }
      echo "已恢复 $name 到 $root（uci 导出需手动 uci import）。"
    fi
    return 0
  fi
  # 目录备份：manifest.tsv（相对路径<TAB>原绝对路径）优先，否则相对安装根
  plan="$(mktemp 2>/dev/null || echo /tmp/bm-plan.$$)"; : > "$plan"
  if [ -f "$p/manifest.tsv" ]; then
    while IFS="$(printf '\t')" read -r rel orig; do
      [ -n "$rel" ] && [ -f "$p/$rel" ] || continue
      case "$orig" in /*) ;; *) continue;; esac
      case "$rel" in *..*) continue;; esac
      printf '%s\t%s\n' "$rel" "$orig" >> "$plan"
    done < "$p/manifest.tsv"
  else
    ( cd "$p" && find . -type f | sed 's#^\./##' ) | while read -r rel; do
      case "$rel" in manifest.tsv) continue;; esac
      printf '%s\t%s/%s\n' "$rel" "$DATA_ROOT" "$rel" >> "$plan"
    done
  fi
  if [ ! -s "$plan" ]; then rm -f "$plan"; echo "$name 里没有可恢复的文件。" >&2; exit 1; fi
  echo "$name 恢复计划（敏感凭证类跳过）："
  while IFS="$(printf '\t')" read -r rel orig; do
    if sensitive "$rel"; then echo "  跳过（敏感） $rel"; else echo "  $rel -> $orig"; fi
  done < "$plan"
  if [ "$mode" = "--dry-run" ]; then rm -f "$plan"; echo "[dry-run] 没动任何文件。确认恢复：restore $name --confirm"; return 0; fi
  snap="$DATA_ROOT/backup-pre-restore-$(date '+%Y%m%d-%H%M%S')"
  mkdir -p "$snap" || { rm -f "$plan"; echo "快照目录建不了，不恢复" >&2; exit 1; }
  done_n=0; skip_n=0
  while IFS="$(printf '\t')" read -r rel orig; do
    if sensitive "$rel"; then skip_n=$((skip_n+1)); continue; fi
    if [ -f "$orig" ]; then mkdir -p "$snap/$(dirname "$rel")" 2>/dev/null; cp -a "$orig" "$snap/$rel" 2>/dev/null; fi
    mkdir -p "$(dirname "$orig")" 2>/dev/null
    if cp -a "$p/$rel" "$orig" 2>/dev/null; then done_n=$((done_n+1)); else echo "恢复失败：$rel -> $orig" >&2; fi
  done < "$plan"
  rm -f "$plan"
  echo "已恢复 $done_n 个文件（跳过敏感 $skip_n 个）；覆盖前现文件快照在 $(basename "$snap")，不对可再恢复回来。重启相关服务/网页后生效。"
}

cmd_create() { # create [名字]：手动备份，复用 config-backup 打包（不重复实现）
  cb="$SELF_DIR/../config-backup/config-backup.sh"
  [ -f "$cb" ] || { echo "找不到 config-backup，手动备份不可用" >&2; exit 1; }
  eb="$(extra_backup_dir)"
  RUINYAN_BACKUP_DIR="${eb:-$DATA_ROOT/backup}" sh "$cb" backup "${1:-}"
}

cmd="${1:-status}"; shift 2>/dev/null || true
case "$cmd" in
  status)
    echo "tool=$TOOL"; echo "enabled=$(kv_get "$CONF" enabled 0)"
    echo "keep=$(keep_n)"; echo "auto_clean=$(kv_get "$CONF" auto_clean 0)"
    echo "backups=$(entries | wc -l)"
    echo "total_kb=$(entries | while read -r p; do size_kb "$p"; done | awk '{s+=$1} END{print s+0}')"
    df -h /data 2>/dev/null | tail -1 ;;
  enable) kv_set "$CONF" enabled 1; echo "备份管理已启用。自动清理默认关，auto-on 才开。" ;;
  disable) kv_set "$CONF" enabled 0; echo "备份管理已关闭。" ;;
  list) cmd_list ;;
  create) cmd_create "${1:-}" ;;
  delete) cmd_delete "$@" ;;
  restore) cmd_restore "$@" ;;
  prune) cmd_prune "$@" ;;
  set-keep)
    case "${1:-}" in ''|*[!0-9]*|0) echo "保留份数要正整数" >&2; exit 2;; esac
    kv_set "$CONF" keep "$1"; echo "保留最新 $1 份（prune/自动清理按此）。" ;;
  auto-on) kv_set "$CONF" auto_clean 1; echo "自动清理已开：tick 时超出保留份数的旧备份自动删。" ;;
  auto-off) kv_set "$CONF" auto_clean 0; echo "自动清理已关。" ;;
  tick) # cron：启用且 auto_clean 才自动 prune
    is_enabled || exit 0
    [ "$(kv_get "$CONF" auto_clean 0)" = "1" ] || exit 0
    cmd_prune --confirm ;;
  *) echo "用法: backup-manager.sh status|enable|disable|list|create [名字]|delete <名字> --confirm|restore <名字> [--dry-run|--confirm]|prune [--confirm]|set-keep <N>|auto-on|auto-off|tick" >&2; exit 2 ;;
esac
