variable "name" {
  type = string
}

variable "node_name" {
  type = string
}

variable "vm_id" {
  type = number
}

variable "template_file_id" {
  type = string
}

variable "cores" {
  type = number
}

variable "memory" {
  type = number
}

variable "disk_size" {
  type = number
}

variable "datastore_id" {
  type = string
}

variable "ssh_public_key" {
  type = string
}

variable "ip0" {
  type = string
}

variable "ip1" {
  type    = string
  default = ""
}

variable "gateway" {
  type = string
}

variable "nameservers" {
  type = list(string)
}

variable "bridge0" {
  type = string
}

variable "bridge1" {
  type = string
}

variable "bridge_secondary_mtu" {
  description = "MTU applied to the secondary bridge interface"
  type        = number
  default     = 9000
}

variable "swap" {
  type = number
}

variable "os_type" {
  type = string
}

variable "start" {
  type = bool
}

variable "start_on_boot" {
  type    = bool
  default = true
}

variable "zfs_pools" {
  description = "Optional single number or list of numbers describing sizes (GB) for additional ZFS pool volumes to attach."
  type        = any
  default     = null
}

variable "bind_mounts" {
  description = "Optional bind mount definitions for LXC mount_point blocks."
  type        = list(any)
  default     = []
}

variable "protection" {
  description = "Whether to set the Proxmox protection flag (blocks remove/update of the container and its disk)."
  type        = bool
  default     = false
}

variable "network_interface_firewall" {
  description = "Whether to enable the Proxmox per-interface firewall on all of this container's network interfaces."
  type        = bool
  default     = false
}

variable "nesting" {
  description = "features.nesting of the container. null leaves the block undeclared."
  type        = bool
  default     = null
}
