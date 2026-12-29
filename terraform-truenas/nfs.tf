resource "truenas_nfs_config" "this" {
  bindip = ["172.16.0.10"]
}

# PBS のデータストアの移行の間だけ、旧 dataset を hp-z440 へ読み取り専用で出す。
resource "truenas_nfs_share" "pbs_old" {
  path         = "/mnt/zfs-pool/subvol-202-disk-0"
  networks     = ["172.16.0.2/32"]
  ro           = true
  maproot_user = "root"
}
