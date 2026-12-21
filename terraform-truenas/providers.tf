provider "truenas" {
  endpoint = "wss://truenas.mgmt.fickledev.com/api/current"
  api_key  = var.truenas_api_key
}
