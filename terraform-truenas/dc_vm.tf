resource "truenas_dataset" "vm" {
  name = "zfs-pool/vm"
}

resource "truenas_zvol" "samba_ad" {
  name    = "${truenas_dataset.vm.name}/samba-ad"
  volsize = 34359738368
}

# TrueNAS の VM 名は英数字と _ しか使えない。
resource "truenas_vm" "dc1" {
  name       = "dc1"
  vcpus      = 2
  memory     = 1536
  bootloader = "UEFI"
  autostart  = true
  # 既定の LOCAL だとゲストの時計がずれ、Kerberos が失敗する。
  time = "UTC"
}

resource "truenas_vm_device" "dc1_disk" {
  vm = truenas_vm.dc1.id
  attributes = jsonencode({
    dtype = "DISK"
    path  = "/dev/zvol/${truenas_zvol.samba_ad.name}"
    type  = "VIRTIO"
  })
}

resource "truenas_vm_device" "dc1_nic" {
  vm = truenas_vm.dc1.id
  attributes = jsonencode({
    dtype      = "NIC"
    type       = "VIRTIO"
    nic_attach = truenas_network_interface.br0.name
    # 未指定だと起動のたびに変わり、ルーターの ARP が切れるまで DC に届かない。
    mac = "00:a0:98:70:6a:08"
  })
}
