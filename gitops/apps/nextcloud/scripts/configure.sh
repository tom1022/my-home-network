#!/bin/bash
# shellcheck disable=SC2016  # php -r のコードを単一引用符で渡す
# 移行先で足した設定は DB と config.php を作り直すたびに消えるため、毎回入れ直す (冪等)。
# www-data で実行する:
#   kubectl --context default -n nextcloud exec deploy/nextcloud -c app -- \
#     runuser -u www-data -- bash /opt/nextcloud-scripts/configure.sh > <token を受けるファイル>
# 標準出力には Basic 認証の資格情報 `<管理者の uid>:<アプリパスワード>` を 1 行だけ出す。ログはすべて標準エラー出力。
set -euo pipefail

: "${NEXTCLOUD_OIDC_CLIENT_SECRET:?}"

TOKEN_NAME=mail-provisioning
OIDC_PROVIDER=nextcloud
OIDC_DISCOVERY=https://kanidm.fickledev.com/oauth2/openid/nextcloud/.well-known/openid-configuration

# 継続するアプリの下限 (35 対応版)。files_external は同梱で本体の版に従う。
KEEP_APPS="calendar:6.6.4 contacts:8.9.3 deck:1.19.2 tasks:0.18.1 mail:5.12.6 user_oidc:8.11.0"

log() { echo "configure: $*" >&2; }
# occ の標準出力は標準エラー出力へ逃がし、資格情報だけを標準出力に残す。
occ() { php /var/www/html/occ "$@" >&2; }
occ_out() { php /var/www/html/occ "$@"; }
# $1 の JSON を標準入力から読み、$2 の PHP 式 ($d にデコード結果) を評価して出力する。
jphp() { php -r '$d = json_decode(stream_get_contents(STDIN), true); '"$1"; }

[ "$(id -u)" -ne 0 ] || { log "www-data で実行すること"; exit 1; }

set_array() { # <key> <value>: 配列の設定を値 1 つに置き換える
  occ config:system:delete "$1"
  occ config:system:set "$1" 0 --value="$2"
}

# (a) config.php
set_array trusted_domains cloud.fickledev.com
set_array trusted_proxies 10.42.0.0/16
set_array forwarded_for_headers HTTP_X_FORWARDED_FOR
occ config:system:set overwrite.cli.url --value=https://cloud.fickledev.com
occ config:system:set overwriteprotocol --value=https
occ config:system:set htaccess.RewriteBase --value=/
occ maintenance:update:htaccess
occ config:system:set maintenance_window_start --type=integer --value=13
occ config:system:set token_auth_enforced --type=boolean --value=true
occ config:system:set hide_login_form --type=boolean --value=true
occ config:system:set lost_password_link --value=disabled
occ background:cron
occ config:system:set mail_smtpmode --value=smtp
occ config:system:set mail_smtphost --value=mail.fickledev.com
occ config:system:set mail_smtpport --type=integer --value=587
occ config:system:set mail_smtpsecure --value=tls
occ config:system:set mail_smtpauth --type=boolean --value=true
occ config:system:set mail_smtpname --value=noreply@fickledev.com
occ config:system:set mail_from_address --value=noreply
occ config:system:set mail_domain --value=fickledev.com
# 空にしないと新 uid の初回ログインでスケルトンがホームに置かれ、付け替えたファイルと名前が衝突する。
occ config:system:set skeletondirectory --value=
occ config:system:set default_language --value=ja
occ config:system:set default_locale --value=ja_JP
occ config:system:set default_timezone --value=Asia/Tokyo

# (b) user_oidc。クライアントシークレットは環境変数名で渡し、コマンド行に載せない。
occ config:app:set user_oidc allow_multiple_user_backends --lazy --value=0
occ config:system:set user_oidc disable_account_creation --type=boolean --value=true
occ user_oidc:provider "$OIDC_PROVIDER" \
  --clientid="$OIDC_PROVIDER" \
  --clientsecret-env=NEXTCLOUD_OIDC_CLIENT_SECRET \
  --discoveryuri="$OIDC_DISCOVERY" \
  --scope="openid email profile" \
  --mapping-uid=preferred_username \
  --unique-uid=0 \
  --mapping-email=email

# (c) files_external の /SMB。NAS の共有を NFS でマウントした /mnt/smb を Local で見せる。
occ config:system:set files_external_allow_create_new_local --type=boolean --value=true
smb_state=$(occ_out files_external:list --output=json | jphp '
  foreach ($d as $m) {
    if ($m["mount_point"] !== "/SMB") continue;
    $ok = ($m["storage"] === "\\OC\\Files\\Storage\\Local" && ($m["configuration"]["datadir"] ?? "") === "/mnt/smb");
    echo $m["mount_id"], " ", $ok ? "ok" : "ng", "\n";
  }')
smb_ok=
while read -r id state; do
  [ -n "$id" ] || continue
  if [ "$state" = ok ] && [ -z "$smb_ok" ]; then smb_ok=1; continue; fi
  occ files_external:delete -y "$id"
done <<< "$smb_state"
[ -n "$smb_ok" ] || occ files_external:create /SMB local null::null -c datadir=/mnt/smb

# (d) アプリ。継続するアプリ以外の非同梱アプリは、継続しない分類のものも分類に無いものも無効にする。
keep_names=$(for a in $KEEP_APPS; do echo "${a%%:*}"; done | paste -sd,)
occ_out app:list --shipped=false --enabled --output=json | KEEP="$keep_names" jphp '
  foreach (array_keys($d["enabled"]) as $a) {
    if (!in_array($a, explode(",", getenv("KEEP")), true)) echo $a, "\n";
  }' | while read -r app; do
  log "無効にする: $app"
  occ app:disable "$app"
done
apps_json=$(occ_out app:list --output=json)
for spec in $KEEP_APPS; do
  app=${spec%%:*}
  min=${spec##*:}
  ver=$(printf '%s' "$apps_json" | APP="$app" jphp 'echo $d["enabled"][getenv("APP")] ?? "";')
  if [ -z "$ver" ] || [ "$ver" = 1 ] || ! php -r 'exit(version_compare($argv[1], $argv[2], ">=") ? 0 : 1);' "$ver" "$min"; then
    log "$app が無効か版が下限 $min を下回る: '${ver:-無効}'"
    exit 1
  fi
  log "$app $ver >= $min"
done

# (f) アップグレードでは自動で行われず、DB を作り直すたびに管理画面の警告に出る。
occ db:add-missing-indices
occ maintenance:repair --include-expensive

# (e) 管理者のアプリパスワード。管理者は admin グループの唯一のメンバーとする。
admin=$(occ_out group:list --output=json | jphp '
  $m = $d["admin"] ?? [];
  if (count($m) !== 1) { fwrite(STDERR, "admin グループのメンバーが1人でない: " . count($m) . "\n"); exit(1); }
  echo $m[0];')
occ_out user:auth-tokens:list "$admin" --output=json | TOKEN_NAME="$TOKEN_NAME" jphp '
  foreach ($d as $t) { if ($t["name"] === getenv("TOKEN_NAME")) echo $t["id"], "\n"; }' | while read -r id; do
  occ user:auth-tokens:delete "$admin" "$id"
done
printf '%s:%s\n' "$admin" "$(occ_out user:auth-tokens:add "$admin" --name="$TOKEN_NAME" | tail -n1)"
