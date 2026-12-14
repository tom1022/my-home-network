resource "truenas_network_interface" "lan" {
  name = "enp2s0f0"
  type = "PHYSICAL"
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
