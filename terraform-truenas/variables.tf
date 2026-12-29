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

# Proxmox の停止の上限 (試算 210 秒) を上回る値。根拠は .kiro/specs/ups-graceful-shutdown/manual-operations.md の「閾値と待ち時間」。
variable "truenas_shutdown_delay_seconds" {
  type        = number
  description = "UPS の停止の指示から TrueNAS を止めるまでの待ち時間 (秒)"
  default     = 240
}

variable "samba_ad_admin_password" {
  type        = string
  description = "AD の Administrator のパスワード。ドメインへの参加に使う (Infisical prod: TF_VAR_samba_ad_admin_password)"
  sensitive   = true
}
