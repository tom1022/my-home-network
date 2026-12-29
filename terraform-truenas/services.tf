resource "truenas_ssh_config" "this" {
  passwordauth = true
  # sshd の Match Group は大文字小文字を区別し、winbind は名前を小文字で返す。
  password_login_groups = ["FICKLEDEV\\domain users"]
  kerberosauth          = false

  depends_on = [truenas_directoryservices.ad]
}

resource "truenas_service" "ssh" {
  name    = "ssh"
  enabled = true
  running = true
}

resource "truenas_service" "nfs" {
  name    = "nfs"
  enabled = true
  running = true
}

resource "truenas_service" "iscsitarget" {
  name    = "iscsitarget"
  enabled = true
  running = true
}

# password は宣言しない: 管理するとパスワードの変更・無効化の経路になり、
# GUI ログインの手段を失いうる。
resource "truenas_user" "truenas_admin" {
  username  = "truenas_admin"
  full_name = "Local Administrator"
  sshpubkey = var.ssh_public_key
}

resource "truenas_service" "cifs" {
  name    = "cifs"
  enabled = true
  running = true

  depends_on = [truenas_directoryservices.ad]
}
