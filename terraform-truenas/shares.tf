resource "truenas_dataset" "nas" {
  name = "zfs-pool/nas"
}

# MULTIPROTOCOL は NFSv4 ACL と aclmode PASSTHROUGH になる。SMB の RESTRICTED では、
# 継承 ACL の付いたファイルへの chmod が拒否される。
resource "truenas_dataset" "nas_smb" {
  name       = "${truenas_dataset.nas.name}/smb"
  share_type = "MULTIPROTOCOL"
}

# NFS で書くファイルの所有者の番号を合わせるためだけのユーザーで、ログインも SMB の認証もしない。
resource "truenas_group" "nextcloud_nfs" {
  name = "nextcloud-nfs"
  gid  = 992
  smb  = false
}

resource "truenas_user" "nextcloud_nfs" {
  username          = "nextcloud-nfs"
  full_name         = "nextcloud-nfs"
  uid               = 994
  group             = truenas_group.nextcloud_nfs.id
  home              = "/var/empty"
  shell             = "/usr/sbin/nologin"
  password_disabled = true
  smb               = false
}

resource "truenas_filesystem_acl" "nas_smb" {
  path = truenas_dataset.nas_smb.mountpoint
  entries = jsonencode([
    {
      tag   = "GROUP"
      who   = "FICKLEDEV\\domain users"
      type  = "ALLOW"
      perms = { BASIC = "MODIFY" }
      flags = { BASIC = "INHERIT" }
    },
    {
      tag   = "USER"
      id    = truenas_user.nextcloud_nfs.uid
      type  = "ALLOW"
      perms = { BASIC = "MODIFY" }
      flags = { BASIC = "INHERIT" }
    },
  ])

  # AD に参加するまで、TrueNAS はドメインのグループを解決できない。
  depends_on = [truenas_directoryservices.ad]
}

resource "truenas_smb_share" "smb" {
  name    = "smb"
  path    = truenas_dataset.nas_smb.mountpoint
  purpose = "MULTIPROTOCOL_SHARE"
  # purpose を指定すると options が必須。
  options = { aapl_name_mangling = false }
}

resource "truenas_nfs_share" "nas_smb" {
  path         = truenas_dataset.nas_smb.mountpoint
  hosts        = ["172.16.0.152"]
  mapall_user  = truenas_user.nextcloud_nfs.username
  mapall_group = truenas_group.nextcloud_nfs.name
}

# データを写す間だけ置く。所有者の番号を保って書くため root を写像しない。
resource "truenas_nfs_share" "nas_smb_migration" {
  path          = truenas_dataset.nas_smb.mountpoint
  hosts         = ["172.16.0.201"]
  maproot_user  = "root"
  maproot_group = "root"
}
