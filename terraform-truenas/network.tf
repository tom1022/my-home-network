# br0 のメンバー。アドレスは br0 が持つ。
resource "truenas_network_interface" "lan" {
  name    = "enp2s0f0"
  type    = "PHYSICAL"
  aliases = []
}

# VM の NIC を付けるためのブリッジ。LAN のアドレスの移し替えは provider の apply ではできない
# (lan と br0 が別々に commit され、片方で到達できなくなるか重複で拒否される)。
# 作り直すときは TrueNAS の UI で 1 回の変更にまとめて作り、import する。
resource "truenas_network_interface" "br0" {
  name           = "br0"
  type           = "BRIDGE"
  bridge_members = [truenas_network_interface.lan.name]
  aliases = [{
    address = "192.168.1.10"
    netmask = 24
    type    = "INET"
  }]
}

resource "truenas_network_interface" "storage" {
  name = "enp2s0f1"
  type = "PHYSICAL"
  mtu  = 9000
  aliases = [{
    address = "172.16.0.10"
    netmask = 24
    type    = "INET"
  }]
}

resource "truenas_network_config" "this" {
  hostname    = "truenas"
  ipv4gateway = "192.168.1.1"
  nameserver1 = "192.168.1.1"
  nameserver2 = ""
  nameserver3 = ""
}
