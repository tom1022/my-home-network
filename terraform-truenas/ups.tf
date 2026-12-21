# powerdown は必ず false: secondary が UPS の出力を切ると、他の機器の停止の途中で
# 電源が落ちる。出力を切るのは primary (OPNsense) だけ。
resource "truenas_ups_config" "this" {
  mode       = "SLAVE"
  remotehost = "192.168.1.1"
  remoteport = 3493
  identifier = "ups"
  monuser    = "monuser"
  powerdown  = false
  shutdown   = "LOWBATT"

  # Proxmox ノードの停止を待ってから止まる。ストレージを使うノードより先に止まらないため。
  shutdowncmd = "sleep ${var.truenas_shutdown_delay_seconds}; /sbin/shutdown -P now"

  monpwd            = var.nut_monitor_password
  monpwd_wo_version = 1
}

resource "truenas_service" "ups" {
  name    = "ups"
  enabled = true
  running = true

  depends_on = [truenas_ups_config.this]
}
