# 非機密の構成値はこのファイルで管理します。

# 接続先は秘密ではないため Infisical ではなくここで宣言する。
proxmox_api_url = "https://hp-z440.mgmt.fickledev.com:8006/"

gateway     = "192.168.1.1"
nameservers = ["192.168.1.1"]
ci_user     = "tochi"

managed_domain = "fickledev.com"
vps_ipv4       = "163.44.119.79"
vps_ipv6       = "2400:8500:2002:3320:163:44:119:79"
vm_template_ids = {
  n100      = 9000
  "hp-z440" = 9001
  akishima  = 9002
}

container_bind_mounts = {
  pbs = [
    {
      volume    = "/mnt/pbs-datastore"
      path      = "/mnt/zfs-pool-0"
      backup    = false
      shared    = false
      read_only = false
    }
  ]
}
