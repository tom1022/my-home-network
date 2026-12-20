#!/bin/sh
# 段 5。1〜4 のどれかが失敗していれば、ここで非 0 で終える (通知は共通の仕組み)。
PATH=/tools:$PATH
export RCLONE_CONFIG=/etc/rclone/rclone.conf
# 既定が false で、無いと 750GB/日の上限に当たっても再試行し続ける。
export RCLONE_DRIVE_STOP_ON_UPLOAD_LIMIT=true

OFFSITE=rclone:gdrive:backup/nextcloud
fail=0
run() { "$@" || { echo "step5: failed: $*" >&2; fail=1; }; }
# 宅外の鍵は宅内の --insecure-no-password と同時に環境変数へ置けないため、宅外のコマンドにだけ与える。
offsite() { RESTIC_PASSWORD=$OFFSITE_RESTIC_PASSWORD restic -r "$OFFSITE" "$@"; }
home() { restic -r /backup/restic --insecure-no-password "$@"; }
. /scripts/home-disk.sh

if [ -e /state/maintenance_was_on ]; then
  cat /state/failed >&2
  exit 1
fi

if [ "$HOME_REPO_READY" = true ] && ! home_disk_ok; then
  echo "step5: home backup disk is not mounted" >&2
  fail=1
elif [ "$HOME_REPO_READY" = true ]; then
  run offsite copy --from-repo /backup/restic --from-insecure-no-password
  # prune は宅内が週 1 回 (日曜)、宅外が月 1 回 (1 日)。
  if [ "$(date +%u)" = 7 ]; then prune=--prune; else prune=; fi
  # shellcheck disable=SC2086
  run home forget --host nextcloud --keep-daily 14 --keep-weekly 8 --keep-monthly 12 $prune
else
  echo "step5: copy and home forget skipped (HOME_REPO_READY=$HOME_REPO_READY)"
fi

if [ "$(date +%d)" = 01 ]; then prune=--prune; else prune=; fi
# shellcheck disable=SC2086
run offsite forget --host nextcloud --keep-daily 7 --keep-weekly 4 --keep-monthly 6 $prune

bytes=$(rclone size gdrive:backup --json | sed -n 's/.*"bytes":\([0-9]*\).*/\1/p')
if [ -z "$bytes" ]; then
  echo "step5: rclone size failed" >&2
  fail=1
else
  echo "step5: offsite bytes=$bytes limit=$OFFSITE_LIMIT_BYTES"
  if [ "$bytes" -gt "$OFFSITE_LIMIT_BYTES" ]; then
    echo "step5: offsite usage exceeds the threshold" >&2
    fail=1
  fi
fi

[ -e /state/failed ] && { cat /state/failed >&2; fail=1; }
exit "$fail"
