#!/bin/sh
# 段 3。失敗しても 0 で終える。
[ -e /state/failed ] && exit 0
if [ "$HOME_REPO_READY" != true ]; then
  echo "step3: skipped (HOME_REPO_READY=$HOME_REPO_READY)"
  exit 0
fi

. /scripts/home-disk.sh
if ! home_disk_ok; then
  echo "step3: home backup disk is not mounted" >> /state/failed
  exit 0
fi

# 中断しても保守モードを解除できるよう、上限 2 時間 (仮) で打ち切る。
if timeout 7200 restic -r /backup/restic --insecure-no-password backup \
  --host nextcloud \
  --exclude '/media/hdd0/appdata_*/preview' \
  /media/hdd0 /var/www/html/config /var/www/html/custom_apps /var/www/html/themes /dump; then
  echo "step3: restic backup ok"
else
  echo "step3: restic backup failed or timed out" >> /state/failed
fi
exit 0
