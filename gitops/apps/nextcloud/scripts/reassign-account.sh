#!/bin/bash
# shellcheck disable=SC2016  # php -r のコードを単一引用符で渡す
# 運用者の移行元アカウント (OLD_UID) を、Kanidm の人のアカウント名と同じ uid (NEW_UID) へ付け替える。
# 各手順は済んでいれば飛ばす。OLD_UID が無ければ全体を飛ばす。www-data で実行する:
#   kubectl --context default -n nextcloud exec deploy/nextcloud -c app -- \
#     env OLD_UID=<旧 uid> NEW_UID=<新 uid> runuser -u www-data -- bash /opt/nextcloud-scripts/reassign-account.sh
# ログはすべて標準エラー出力。
set -euo pipefail

: "${OLD_UID:?}"
: "${NEW_UID:?}"

log() { echo "reassign: $*" >&2; }
occ() { php /var/www/html/occ "$@" >&2; }
occ_out() { php /var/www/html/occ "$@"; }
jphp() { php -r '$d = json_decode(stream_get_contents(STDIN), true); '"$1"; }

[ "$(id -u)" -ne 0 ] || { log "www-data で実行すること"; exit 1; }

user_exists() { php /var/www/html/occ user:info "$1" >/dev/null 2>&1; }

user_exists "$OLD_UID" || { log "移行元アカウントが無いため全体を飛ばす"; exit 0; }

DATA_DIR=$(occ_out config:system:get datadirectory)
DATA_DIR=${DATA_DIR%/}
count_files() { find "$DATA_DIR/$1/$2" -type f 2>/dev/null | wc -l; }

# 共有は occ に一覧が無いため Share マネージャから数える。削除済みファイルを指す共有は移らず
# user:delete で消えるため、共有先のファイルが存在するものだけを数える。
count_shares() {
  php -r 'define("OC_CONSOLE", 1); require "/var/www/html/lib/base.php";
    $m = \OC::$server->get(\OCP\Share\IManager::class); $n = 0;
    foreach ([0, 1, 3, 4, 6, 7, 10] as $t) {
      try {
        foreach ($m->getSharesBy($argv[1], $t, null, true, -1, 0) as $s) {
          try { $s->getNode(); $n++; } catch (\OCP\Files\NotFoundException $e) {}
        }
      } catch (\Throwable $e) {}
    }
    echo $n;' "$1" 2>/dev/null
}

# 移す前の件数。--move の後は旧 uid 側が空になり数え直せないため、最初に 1 度だけ記録して再実行でも使う。
STATE=/tmp/reassign-before-$OLD_UID
if [ ! -f "$STATE" ]; then
  echo "$(count_files "$OLD_UID" files) $(count_shares "$OLD_UID")" > "$STATE"
fi
read -r files_before shares_before < "$STATE"
log "移す前: files=$files_before shares=$shares_before"

# 1. 新 uid のアカウントとユーザー設定
if ! user_exists "$NEW_UID"; then
  info=$(occ_out user:info "$OLD_UID" --output=json)
  display=$(printf '%s' "$info" | jphp 'echo $d["display_name"] ?? "";')
  email=$(printf '%s' "$info" | jphp 'echo $d["email"] ?? "";')
  OC_PASS=$(php -r 'echo bin2hex(random_bytes(24));') occ user:add --password-from-env \
    --display-name="${display:-$NEW_UID}" "$NEW_UID"
  [ -z "$email" ] || occ user:setting "$NEW_UID" settings email "$email"
fi
# 旧アカウント固有の識別子・状態と、移さない Mail アカウントのメールボックスは移さない。
occ_out user:setting "$OLD_UID" --output=json | jphp '
  $skip = ["avatar" => ["generated", "version"], "circles" => ["userSingleId"],
    "login" => ["firstLogin", "lastLogin"], "password_policy" => ["failedLoginAttempts"],
    "mail" => ["start-mailbox-id"], "settings" => ["display_name", "email"]];
  foreach ($d as $app => $kv) foreach ($kv as $k => $v) {
    if (in_array($k, $skip[$app] ?? [], true)) continue;
    echo $app, "\0", $k, "\0", $v, "\0";
  }' | {
  # occ に標準入力を読ませないよう fd 3 で受ける。
  while IFS= read -r -d '' app <&3 && IFS= read -r -d '' key <&3 && IFS= read -r -d '' val <&3; do
    occ user:setting "$NEW_UID" "$app" "$key" "$val"
  done
} 3<&0 </dev/null

# 2. カレンダー。occ user:add の時点で新 uid に既定のカレンダー (personal、例のイベント入り) が作られ、
# 同じ uri の移動が衝突する。旧 uid に残るカレンダーと同じ uri が新 uid にあれば先に消す。
# 旧 uid が存在する間 (付け替え前) だけここに来るので、消えるのは自動生成か試用の中身だけ。
list_calendars() { php /var/www/html/occ dav:list-calendars "$1" | awk -F'|' 'NF > 2 { gsub(/^ +| +$/, "", $2); if ($2 != "URI" && $2 != "contact_birthdays") print $2 }'; }
list_calendars "$OLD_UID" | while read -r uri; do
  if list_calendars "$NEW_UID" | grep -qxF "$uri"; then
    occ dav:delete-calendar --force "$NEW_UID" "$uri" </dev/null
  fi
  occ dav:move-calendar "$uri" "$OLD_UID" "$NEW_UID" </dev/null
done

# 3. Deck
printf 'y\n' | occ deck:transfer-ownership "$OLD_UID" "$NEW_UID" --remap

# 4. ファイル。新 uid のホームが空でないと失敗する。/SMB は全員向けなので外部ストレージは含めない。
if [ "$(count_files "$OLD_UID" files)" -gt 0 ]; then
  # /SMB のマウントが新 uid のホームに見えると「空でない」として失敗する。設定だけ外し、Configure (c) が作り直す。
  occ_out files_external:list --output=json | jphp '
    foreach ($d as $m) if ($m["mount_point"] === "/SMB") echo $m["mount_id"], "\n";' | while read -r id; do
    occ files_external:delete -y "$id" </dev/null
  done
  occ files:transfer-ownership "$OLD_UID" "$NEW_UID" --move </dev/null
fi

# 5. admin グループ
occ_out group:list --output=json | NEW="$NEW_UID" jphp 'exit(in_array(getenv("NEW"), $d["admin"] ?? [], true) ? 0 : 1);' ||
  occ group:adduser admin "$NEW_UID"

# 6. 検証。通らなければ旧アカウントを消さない。バージョン履歴は引き継がず user:delete で消える。
fail=0
check() { log "検証 NG: $*"; fail=1; }
[ "$(count_files "$OLD_UID" files)" -eq 0 ] || check "旧 uid の files が残っている"
[ "$(count_files "$NEW_UID" files)" -eq "$files_before" ] || check "新 uid の files が移す前の旧 uid ($files_before) と一致しない: $(count_files "$NEW_UID" files)"
[ "$(count_shares "$OLD_UID")" -eq 0 ] || check "旧 uid の共有が残っている"
[ "$(count_shares "$NEW_UID")" -eq "$shares_before" ] || check "新 uid の共有が移す前の旧 uid ($shares_before) と一致しない: $(count_shares "$NEW_UID")"
[ -z "$(list_calendars "$OLD_UID")" ] || check "旧 uid のカレンダーが残っている"
occ_out deck:export "$OLD_UID" | OLD="$OLD_UID" jphp '
  foreach ($d["boards"] ?? [] as $b) if (($b["owner"]["uid"] ?? "") === getenv("OLD")) exit(1);' || check "旧 uid が owner の Deck ボードが残っている"
occ_out deck:export "$NEW_UID" | NEW="$NEW_UID" jphp '
  foreach ($d["boards"] ?? [] as $b) if (($b["owner"]["uid"] ?? "") !== getenv("NEW")) exit(1);' || check "新 uid が owner でない Deck ボードがある"
[ "$fail" -eq 0 ] || exit 1

occ user:delete "$OLD_UID"
rm -f "$STATE"
log "完了"
