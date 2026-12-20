#!/bin/sh
# 段 4。段 1 で自分が有効にした場合だけ、前段の失敗にかかわらず解除する。
[ -e /state/we_enabled ] || exit 0
occ() { php /var/www/html/occ "$@"; }

if occ maintenance:mode --off; then
  echo "step4: maintenance seconds: $(( $(date +%s) - $(cat /state/maintenance_start) ))"
else
  echo "step4: maintenance:mode --off failed" >> /state/failed
fi
exit 0
