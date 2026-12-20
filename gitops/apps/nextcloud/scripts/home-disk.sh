# 宅内の退避先ディスクが /backup にマウントされているか確かめる (source して使う)。
# 未マウントでも /var/lib/nextcloud-backup はマウントポイントとして rootfs に残るため、
# hostPath の Directory 検査も PVC の束縛も通り、書き込みが rootfs に溜まる。
# 退避先のファイルシステムをそのまま渡した場合だけ、マウント元の root が "/" になる。
home_disk_ok() {
  awk '$5 == "/backup" { found = 1; ok = ($4 == "/") } END { exit !(found && ok) }' /proc/self/mountinfo
}
