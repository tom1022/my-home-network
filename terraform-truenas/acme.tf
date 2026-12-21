resource "truenas_acme_dns_authenticator" "cloudflare" {
  name = "cloudflare"
  # トークンは write-only 側に分け、state に残さない。
  attributes                    = jsonencode({ authenticator = "cloudflare" })
  attributes_secrets_wo         = jsonencode({ api_token = var.cloudflare_mgmt_dns01_api_token })
  attributes_secrets_wo_version = 1
}

# ACME 証明書の秘密鍵は TrueNAS 内に留め、state に載せない。
resource "truenas_certificate" "mgmt_csr" {
  name             = "mgmt-csr"
  create_type      = "CERTIFICATE_CREATE_CSR"
  common           = "truenas.mgmt.fickledev.com"
  san              = ["truenas.mgmt.fickledev.com"]
  key_length       = 2048
  store_privatekey = false
}

resource "truenas_certificate" "mgmt_le" {
  name               = "mgmt-le"
  create_type        = "CERTIFICATE_CREATE_ACME"
  csr_id             = truenas_certificate.mgmt_csr.id
  acme_directory_uri = "https://acme-v02.api.letsencrypt.org/directory"
  tos                = true
  renew_days         = 30
  dns_mapping = {
    "truenas.mgmt.fickledev.com" = truenas_acme_dns_authenticator.cloudflare.id
  }
}

resource "truenas_system_general" "this" {
  ui_certificate = truenas_certificate.mgmt_le.id
}
