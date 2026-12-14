resource "truenas_iscsi_global" "this" {
  # Ansible の iscsi_initiator role がこの値を前提にしている。
  basename = "iqn.2005-10.org.freenas.ctl"
}

resource "truenas_iscsi_portal" "storage" {
  listen = [{ ip = "172.16.0.10" }]
}
