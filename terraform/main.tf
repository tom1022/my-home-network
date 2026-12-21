module "containers" {
  source   = "./modules/container"
  for_each = local.containers

  name                       = lookup(each.value, "hostname", each.key)
  node_name                  = each.value.node
  vm_id                      = each.value.vmid
  template_file_id           = var.container_template_file_id
  cores                      = each.value.cores
  memory                     = each.value.mem
  disk_size                  = each.value.disk
  datastore_id               = var.container_datastore
  ssh_public_key             = lookup(each.value, "ssh_public_key", var.ssh_public_key)
  ip0                        = each.value.ip0
  ip1                        = each.value.ip1
  gateway                    = var.gateway
  nameservers                = var.nameservers
  bridge0                    = var.bridge_primary
  bridge1                    = var.bridge_secondary
  bridge_secondary_mtu       = lookup(each.value, "bridge_secondary_mtu", var.bridge_secondary_mtu)
  swap                       = var.container_swap
  os_type                    = "debian"
  start                      = true
  zfs_pools                  = lookup(each.value, "zfs_pools", null)
  bind_mounts                = try(var.container_bind_mounts[each.key], [])
  protection                 = lookup(each.value, "protection", false)
  network_interface_firewall = lookup(each.value, "firewall", false)
  nesting                    = lookup(each.value, "nesting", null)
}

module "virtual_machines" {
  source   = "./modules/vm"
  for_each = local.vms

  name                     = each.key
  node_name                = each.value.node
  vm_id                    = each.value.vmid
  template_vm_id           = local.template_ids[each.value.node]
  template_node_name       = each.value.node
  cores                    = each.value.cores
  memory                   = each.value.mem
  disk_size                = each.value.disk
  disk_datastore           = lookup(each.value, "disk_datastore", var.vm_disk_datastore)
  zfs_pool_datastore       = var.vm_zfs_pool_datastore
  ssh_public_key           = var.ssh_public_key
  gateway                  = var.gateway
  nameservers              = var.nameservers
  bridge0                  = var.bridge_primary
  bridge1                  = var.bridge_secondary
  bridge_secondary_mtu     = var.bridge_secondary_mtu
  ip0                      = each.value.ip0
  enable_qemu_agent        = var.vm_enable_qemu_agent
  qemu_agent_wait_for_ipv4 = var.vm_qemu_agent_wait_for_ipv4
  qemu_agent_wait_for_ipv6 = var.vm_qemu_agent_wait_for_ipv6
  ip1                      = each.value.ip1
  ci_user                  = local.ci_user
  zfs_pools                = lookup(each.value, "zfs_pools", {})
  lvm_disks                = lookup(each.value, "lvm_disks", {})
  datastore_disks          = lookup(each.value, "datastore_disks", {})
}

# プール自体は ansible の play が hp-z440 に作る。ここは Proxmox 側のストレージ登録だけ。
resource "proxmox_storage_zfspool" "zfs_backup" {
  id       = "zfs-backup"
  zfs_pool = "zfs-backup"
  nodes    = ["hp-z440"]
  content  = ["images"]
}

# VG / thin pool 自体は ansible の play が akishima に作る。ここは Proxmox 側のストレージ登録だけ。
resource "proxmox_storage_lvmthin" "nvme_thin" {
  id           = "nvme-thin"
  volume_group = "nvme"
  thin_pool    = "data"
  nodes        = ["akishima"]
  content      = ["images"]
}
