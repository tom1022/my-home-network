resource "truenas_iscsi_global" "this" {
  # Ansible の iscsi_initiator role がこの値を前提にしている。
  basename = "iqn.2005-10.org.freenas.ctl"
}

resource "truenas_iscsi_portal" "storage" {
  listen = [{ ip = "172.16.0.10" }]
}

locals {
  # 1 つの zvol を 1 つのホストだけに出す。IQN は Ansible の iscsi_initiator role の
  # `iqn.2026-12.com.fickledev:<inventory_hostname>` と、接続元は 172.16 側のアドレスと一致させる。
  iscsi_targets = {
    "nextcloud"        = { zvol = truenas_zvol.nextcloud, host = "k3s-agent-z440", addr = "172.16.0.152" }
    "garage-data"      = { zvol = truenas_zvol.garage_data, host = "k3s-agent-z440", addr = "172.16.0.152" }
    "nas-data"         = { zvol = truenas_zvol.nas_data, host = "nas", addr = "172.16.0.201" }
    "pbs-datastore"    = { zvol = truenas_zvol.pbs_datastore, host = "hp-z440", addr = "172.16.0.2" }
    "nextcloud-backup" = { zvol = truenas_zvol.nextcloud_backup, host = "k3s-agent-z440", addr = "172.16.0.152" }
  }
}

resource "truenas_iscsi_initiator" "this" {
  for_each   = local.iscsi_targets
  comment    = each.key
  initiators = ["iqn.2026-12.com.fickledev:${each.value.host}"]
}

resource "truenas_iscsi_extent" "this" {
  for_each = local.iscsi_targets
  name     = each.key
  type     = "DISK"
  disk     = "zvol/${each.value.zvol.name}"
}

resource "truenas_iscsi_target" "this" {
  for_each      = local.iscsi_targets
  name          = each.key
  auth_networks = ["${each.value.addr}/32"]
  groups = [{
    portal    = truenas_iscsi_portal.storage.id
    initiator = truenas_iscsi_initiator.this[each.key].id
  }]
}

resource "truenas_iscsi_targetextent" "this" {
  for_each = local.iscsi_targets
  target   = truenas_iscsi_target.this[each.key].id
  extent   = truenas_iscsi_extent.this[each.key].id
  lunid    = 0
}
