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
