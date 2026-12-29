resource "truenas_pool" "zfs_pool" {
  name = "zfs-pool"
  topology = {
    data = [{ type = "STRIPE", disks = ["WW68TWTP"] }]
  }
}

resource "truenas_pool" "zfs_backup" {
  name = "zfs-backup"
  topology = {
    data = [{ type = "STRIPE", disks = ["Z52C4M6N"] }]
  }
}

# 名前は変えない: iSCSI の extent が参照している間は rename が拒否される。
resource "truenas_zvol" "garage_data" {
  name    = "zfs-pool/vm-152-disk-0"
  volsize = 214748364800
}

resource "truenas_zvol" "nextcloud" {
  name    = "zfs-pool/vm-152-disk-1"
  volsize = 1073741824000
}

resource "truenas_zvol" "nas_data" {
  name    = "zfs-pool/vm-201-disk-0"
  volsize = 1073741824000
}

resource "truenas_zvol" "pbs_datastore" {
  name    = "zfs-pool/pbs-datastore"
  volsize = 644245094400
}

resource "truenas_zvol" "nextcloud_backup" {
  name    = "zfs-backup/vm-152-disk-0"
  volsize = 1717986918400
}

# プールの import で作られる週次の scrub を取り込み、月次に直す。
resource "truenas_scrub_task" "zfs_pool" {
  pool = tonumber(truenas_pool.zfs_pool.id)
  schedule = {
    minute = "00", hour = "03", dom = "1", month = "*", dow = "*"
  }
}

resource "truenas_scrub_task" "zfs_backup" {
  pool = tonumber(truenas_pool.zfs_backup.id)
  schedule = {
    minute = "00", hour = "04", dom = "1", month = "*", dow = "*"
  }
}

resource "truenas_periodic_snapshot_task" "garage_data" {
  dataset        = truenas_zvol.garage_data.name
  lifetime_value = 7
  lifetime_unit  = "DAY"
  naming_schema  = "auto-%Y-%m-%d_%H-%M"
  schedule = {
    minute = "00", hour = "02", dom = "*", month = "*", dow = "*"
  }
}
