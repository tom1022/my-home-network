#!/bin/sh
# 宅内のリポジトリを GDrive のリポジトリからチャンカーのパラメータを写して作る。
# 既にあれば何もしない。パスワードは宅内側が空で、GDrive 側は RESTIC_FROM_PASSWORD で与える。
set -eu
PATH=/tools:$PATH
export RCLONE_CONFIG=/etc/rclone/rclone.conf
. /scripts/home-disk.sh

if ! home_disk_ok; then
  echo "home backup disk is not mounted at /var/lib/nextcloud-backup" >&2
  exit 1
fi

if restic -r /backup/restic --insecure-no-password cat config >/dev/null; then
  echo "home repository already exists"
  exit 0
fi
restic -r /backup/restic --insecure-no-password init \
  --from-repo rclone:gdrive:backup/nextcloud --copy-chunker-params
