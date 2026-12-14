resource "truenas_alert_service" "discord" {
  name       = "discord"
  enabled    = false
  level      = "WARNING"
  attributes = jsonencode({ type = "Slack" })
  # Discord の webhook は末尾に /slack を付けると Slack 形式で受ける。
  attributes_secrets_wo = jsonencode({
    url = "${var.truenas_alert_webhook_url}/slack"
  })
  attributes_secrets_wo_version = 1
}
