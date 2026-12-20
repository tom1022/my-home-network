#!/bin/sh
# 段 1。失敗しても 0 で終える: 後続の段が /state を見て飛ばし、段 4 が解除する。
occ() { php /var/www/html/occ "$@"; }

if ! cur=$(occ config:system:get maintenance 2>/dev/null); then cur=false; fi
if [ "$cur" = true ]; then
  # 切り替えや段階更新の途中を壊さないため、触らずに段 5 で失敗として終える。
  touch /state/maintenance_was_on
  echo "step1: maintenance mode is already on" >> /state/failed
  exit 0
fi

date +%s > /state/maintenance_start
# 途中で失敗しても解除を試みられるよう、先に印を置く。
touch /state/we_enabled
occ maintenance:mode --on || echo "step1: maintenance:mode --on failed" >> /state/failed
exit 0
