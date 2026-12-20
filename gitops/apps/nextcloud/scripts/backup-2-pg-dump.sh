#!/bin/sh
# 段 2。失敗しても 0 で終える。PGPASSWORD は環境変数で与える。
[ -e /state/failed ] && exit 0

if pg_dump -h nextcloud-db-rw -U nextcloud -d nextcloud -Fc -f /dump/nextcloud.dump.tmp \
  && mv /dump/nextcloud.dump.tmp /dump/nextcloud.dump; then
  echo "step2: dump ok"
else
  rm -f /dump/nextcloud.dump.tmp
  echo "step2: pg_dump failed" >> /state/failed
fi
exit 0
