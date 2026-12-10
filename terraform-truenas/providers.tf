provider "truenas" {
  endpoint = "wss://192.168.1.10/api/current"
  api_key  = var.truenas_api_key
  # TrueNAS の既定の証明書は自己署名で、検証すると接続できない。
  insecure = true
}
