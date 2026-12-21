variable "truenas_api_key" {
  type        = string
  description = "TrueNAS のローカル管理者 truenas_admin の API キー (Infisical prod: TF_VAR_truenas_api_key)"
  sensitive   = true
}

variable "truenas_alert_webhook_url" {
  type        = string
  description = "アラートの通知先 Discord webhook の URL (Infisical prod: TF_VAR_truenas_alert_webhook_url)"
  sensitive   = true
}

variable "ssh_public_key" {
  type        = string
  description = "truenas_admin の SSH 公開鍵 (Infisical prod: TF_VAR_ssh_public_key)"
}

variable "cloudflare_mgmt_dns01_api_token" {
  type        = string
  description = "管理画面の ACME DNS-01 専用の Cloudflare トークン (Infisical prod: TF_VAR_cloudflare_mgmt_dns01_api_token)"
  sensitive   = true
}

variable "nut_monitor_password" {
  type        = string
  description = "NUT の monuser のパスワード (Infisical prod: TF_VAR_nut_monitor_password)。空白と # は TrueNAS が拒否する"
  sensitive   = true
}

# 仮の値: Proxmox の停止の最悪の実測を上回るように、閾値の確定の手順で決め直す。
variable "truenas_shutdown_delay_seconds" {
  type        = number
  description = "UPS の停止の指示から TrueNAS を止めるまでの待ち時間 (秒)"
  default     = 240
}
