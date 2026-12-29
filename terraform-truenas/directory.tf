resource "truenas_directoryservices" "ad" {
  service_type = "ACTIVEDIRECTORY"
  enable       = true
  # 有効だと 172.16 側のアドレスも AD の DNS に載り、そこへ届かない利用者の名前解決が壊れる。
  # A レコードは Ansible の samba_ad_dc role が持つ。
  enable_dns_updates = false

  # Samba の DC は一般のアカウントでの参加を拒否する。
  credential = {
    credential_type = "KERBEROS_USER"
    username        = "Administrator"
    password        = var.samba_ad_admin_password
  }

  configuration_activedirectory = {
    hostname = "truenas"
    # middleware は大文字に正規化して返す。小文字で書くと apply が provider の不整合エラーになる。
    domain = "AD.FICKLEDEV.COM"
    idmap = {
      idmap_domain = {
        name               = "FICKLEDEV"
        idmap_backend      = "AD"
        schema_mode        = "RFC2307"
        unix_primary_group = true
        unix_nss_info      = false
        range_low          = 10000
        range_high         = 99999
      }
    }
  }
}
