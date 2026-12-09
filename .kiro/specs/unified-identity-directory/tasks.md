# Implementation Plan

## 全期間の制約

以下は全タスクの着手前の制約として扱う。

- 本番 (k3s・PVE・VPS・OPNsense・Cloudflare・HCP Terraform・Infisical) に変更を加えるタスクは、コードを書くタスクと分けてある。それらのタスクは、実施の前に対象・影響範囲・元に戻す手順を示してユーザーの承認を取り、承認を得てから実施する
- Gitea、Guacamole (Cloudflare Access の IdP の参照の付け替えを除く)、dev-platform 系、NAS の AD 連携、ホストの OS ログイン、Crafty Controller、code-server の VS Code tunnel は変えない
- 人間の利用者とその属性・Keycloak の管理者ロールをコードに書かない。シークレットの値をリポジトリ・コマンド行・会話ログに出さない (要件 8.2、8.3)
- 各連携先は向き先を切り替えた時点で Kanidm を使わなくなる。Kanidm と Keycloak を同じ連携先で並行して使う期間は設けない。Kanidm の撤去 (タスク 10) より前の切り戻しは、各連携先の変更の revert で行う
- 利用者自身が行う操作 (パスワードの設定、Passkey・OTP の登録、Home Assistant の owner のユーザー名の変更・`homeassistant` 由来のリフレッシュトークンの削除・`kiosk` の削除) は、設計のとおり利用者に委ね、実装者は行わない。それに依る後続のタスクは、利用者の操作の完了を確かめてから進める
- 利用者の資格情報が要る確認は、実装者が検証用の利用者 `idtest` でタスク 9 にまとめて行う。運用者本人のアカウント (Nextcloud の `tochi`、Home Assistant の owner) の確認は、運用者がふだんどおりログインすることに任せ、実装者は Keycloak のイベント等のログで成功を確かめる
- 要件 2 と要件 3 は本 spec では扱わない (Gen10 の NAS の spec が扱う)

## Phase 1: Samba AD DC

- [ ] 1. Samba AD DC の宣言
- [ ] 1.1 DC の VM とインベントリを宣言する
  - `terraform/locals.tf` の `vms` に `samba-ad` (VMID 203、node `n100`、2 コア、2048 MiB、32 GB、`ip0 = 192.168.1.203`、`ip1 = 172.16.0.203`、Debian 12 テンプレート) を足す
  - インベントリに `samba-ad` を `target_hosts` と専用グループで足し、`host_vars/samba-ad` を置く。`pbs_backup_targets` に `samba-ad` を足す
  - 完了時、`terraform validate` が通り、plan が `samba-ad` の追加だけを示し、`ansible-inventory --list` が `samba-ad` を含めてパースに成功する
  - _Requirements: 8.1_

- [ ] 1.2 DC のドメインと TLS を構成する role を作る
  - role `samba_ad_dc` に、Debian パッケージ (`samba`、`winbind`、`krb5-user`、`smbclient`、`ldb-tools`、`certbot`、`python3-certbot-dns-cloudflare`) の導入を置く
  - certbot の DNS-01 (`CLOUDFLARE_DNS01_API_TOKEN`、認証情報ファイルは root:root 0600) で `dc1.ad.fickledev.com` の証明書を provision より前に取得し、更新後に `samba-ad-dc` を再起動する deploy hook を置く
  - provision は `/var/lib/samba/private/sam.ldb` が無いときだけ、設計の値 (DNS ドメイン `ad.fickledev.com`、レルム `AD.FICKLEDEV.COM`、NetBIOS 名 `FICKLEDEV`、`SAMBA_INTERNAL`、`--use-rfc2307`、forwarder `192.168.1.1`、`--adminpass` は `SAMBA_AD_ADMIN_PASSWORD`) で行う
  - `smb.conf` に `old password allowed period = 0` と TLS (certbot の `live/dc1.ad.fickledev.com/`) を入れ、`ldap server require strong auth` は既定のままにする。`/etc/krb5.conf` は provision が生成したものを使う
  - `samba-ad-dc.service` を有効にし、`smbd`・`nmbd`・`winbindd` の個別ユニットを無効にする
  - certbot の更新の失敗を既存の `systemd_failure_notify` で通知する (`OnFailure=notify-failure@%n.service`)
  - 完了時、`ansible-lint` が新しい role と playbook についてエラー無く通る
  - _Requirements: 1.1, 6.2, 8.1, 8.3, 8.4_

- [ ] 1.3 パスワードの方針とサービスアカウントを宣言どおりに保つ
  - パスワードの方針は `max-pwd-age=0` だけを設定し、`passwordsettings show` の値と比べて違うときだけ変える
  - `Domain Users` に `gidNumber = 10000` を付ける
  - サービスアカウント 4 件 (`keycloak-ldap`、`mail-ldap-search`、`noreply`、`mailmaster`) を、`uidNumber` と `mail` を持たない形で、存在を確かめてから作る。パスワードは Infisical の対応するキーから渡し、LDAPS の bind が失敗したときだけ設定し直す。秘密は標準入力か環境変数で渡し `no_log: true` にする
  - `keycloak-ldap` に `CN=Users` の継承専用の Reset Password と Write Property (全属性) の ACE 2 件を、`dsacl get` の出力に同じ文字列が無いときだけ足す
  - playbook `samba_ad_dc.yml` を置き、`site.yml` から import する
  - 完了時、`ansible-lint` が通り、宣言の対象 (方針・`gidNumber`・サービスアカウント 4 件・ACE 2 件) がすべて状態の確認を経てから変える形になっている
  - _Requirements: 1.1, 5.5, 6.1, 6.2, 8.1, 8.3, 8.4_

- [ ] 1.4 (P) DC の監視を宣言する
  - Gatus の `kanidm-ldaps-dns` を `samba-ad-dns` (`192.168.10.1` に `dc1.ad.fickledev.com` の A を問い合わせ、条件は `[DNS_RCODE] == NOERROR` と `[BODY] == 192.168.1.203`) に置き換える
  - `beszel_systems` に `samba-ad` (`192.168.1.203`) を足す
  - 完了時、`ansible-lint` が通り、Gatus の条件がワイルドカードに吸われた応答で失敗する形になっている
  - _Requirements: 8.1_
  - _Boundary: ConsoleMonitoring_

- [ ] 1.5 (P) k3s の CoreDNS に DC の名前の固定を宣言する
  - gitops-apps の `apps/coredns-custom/configmap.yaml` に `samba-ad.server` を追加する。`dc1.ad.fickledev.com:53` の独立した Server Block で、`hosts` が `192.168.1.203` に固定し (`fallthrough`)、`forward . /etc/resolv.conf` を置く。既存の `mailbox.server` (`ldaps.kanidm.fickledev.com` の上書き) は残す
  - 完了時、`kustomize build` が `apps/coredns-custom` について通り、描画した ConfigMap に `mailbox.server` と `samba-ad.server` の両方がある
  - _Requirements: 8.1_

- [ ] 2. Samba AD DC の本番構築
- [ ] 2.1 DC と Keycloak が使うシークレットを Infisical に登録する
  - 実施の前にユーザーの承認を取る
  - 設計の Data Contracts の新しいキー (`SAMBA_AD_ADMIN_PASSWORD`、`MAIL_AD_SEARCH_PASSWORD`、`TF_VAR_keycloak_ldap_bind_password`、`TF_VAR_keycloak_client_secret`、`KEYCLOAK_DB_PASSWORD`、`TF_VAR_oidc_forward_auth_client_secret`、`TF_VAR_oidc_nextcloud_client_secret`、`TF_VAR_oidc_cloudflare_access_client_secret`、`TF_VAR_oidc_proxmox_client_secret`) を、値を表示せずに乱数で登録する
  - 既存の `MAIL_LDAP_SEARCH_PASSWORD` は上書きしない (メールの切り替えまで VPS と k3s が使う)。`NEXTCLOUD_MAIL_SMTP_PASSWORD` と `MAIL_MASTER_PASSWORD` は既存の値をそのまま使う
  - 完了時、Infisical の `prod` に上記のキーが揃っていることを、キー名だけの照会で確かめられる
  - _Requirements: 8.3_

- [ ] 2.2 DC の VM を作り、role を適用する
  - 実施の前にユーザーの承認を取る
  - `terraform/` を apply して `samba-ad` を作り、`samba_ad_dc.yml` を適用する
  - LDAPS (636) が公開 CA の証明書で検証でき、平文の 389 での simple bind が拒否され、サービスアカウント 4 件がそれぞれのパスワードで LDAPS の bind に成功することを確かめる
  - 完了時、`samba_ad_dc.yml` の 2 回目の適用で changed が 0 になる
  - _Requirements: 1.1, 5.5, 6.2, 8.1, 8.3, 8.4_

- [ ] 2.3 OPNsense に `ad.fickledev.com` の転送を足す
  - 実施の前にユーザーの承認を取る
  - OPNsense 25.7 の Unbound に、`ad.fickledev.com` を `192.168.1.203` へ転送する Query Forwarding (type forward) を足す
  - 完了時、k3s のノードと VPS のホスト (tailscale の DNS 経由) から `dc1.ad.fickledev.com` が `192.168.1.203` に解決される (AdGuard Home のキャッシュが TTL 300 秒まで残りうるので、期限を待って確かめる)
  - _Requirements: 8.1_

- [ ] 2.4 DC の監視を適用する
  - 実施の前にユーザーの承認を取る
  - console の playbook と `host_health.yml` (Beszel agent) を適用する
  - 完了時、Gatus の `samba-ad-dns` が成功し、Beszel に `samba-ad` が現れる
  - _Requirements: 8.1_
  - _Depends: 1.4_

- [ ] 2.5 人間の利用者を AD に作る
  - 実施の前にユーザーの承認を取る
  - DC 上で `samba-tool user create` を、`--given-name`・`--surname`・`--mail-address=<名前>@fickledev.com`・`--uid-number` (10001 以降の未使用の値)・`--gid-number=10000`・`--login-shell=/bin/bash`・`--unix-home=/home/<名前>` 付きで実行する。利用者の値はコードと記録に書かない
  - パスワードは利用者自身が設定する
  - 完了時、利用者が `uidNumber`・`givenName`・`sn`・`mail` を持ち、サービスアカウントと `Administrator` が `uidNumber` を持たないことを `ldapsearch` で確かめられる
  - _Requirements: 1.1, 8.2_

- [ ] 2.6 k3s の CoreDNS に DC の名前の固定を適用する
  - 実施の前にユーザーの承認を取る
  - gitops-apps を push して ArgoCD で同期する
  - 完了時、k3s の Pod から `dc1.ad.fickledev.com` が CoreDNS の固定で `192.168.1.203` に解決され、`ldaps.kanidm.fickledev.com` の解決は変わらない
  - _Requirements: 8.1_
  - _Depends: 1.5_

- [ ] 2.7 検証用の利用者 `idtest` を作る
  - 実施の前にユーザーの承認を取る (AD と Infisical の本番の変更を含む)
  - 実装者が DC 上で `idtest` を作る (`uidNumber` 10001 以降の未使用の値、`givenName`・`sn`、`mail` は `idtest@fickledev.com`、パスワードは乱数)。パスワードは表示せずに Infisical の `IDTEST_PASSWORD` に登録する
  - 完了時、`idtest` が `uidNumber`・`givenName`・`sn`・`mail` を持ち、`IDTEST_PASSWORD` がキー名の照会で確かめられる
  - _Requirements: 1.1, 8.2_
  - _Depends: 2.2_

## Phase 2: Keycloak

- [ ] 3. Keycloak の稼働
- [ ] 3.1 (P) Keycloak のマニフェストと DB を宣言する
  - gitops-apps の `apps/keycloak` に、namespace、Deployment (1 レプリカ、resources は `requests` が cpu 100m・memory 1152Mi、`limits` が memory 1152Mi、`start`、`KC_DB=postgres`、`KC_DB_URL` は `postgres-cluster-rw.postgres.svc` の DB `keycloak`、`KC_HOSTNAME=https://id.fickledev.com`、`KC_PROXY_HEADERS=xforwarded`、`KC_HTTP_ENABLED=true`、`KC_HEALTH_ENABLED=true`、probe は管理ポート 9000、`KC_BOOTSTRAP_ADMIN_CLIENT_ID=terraform`)、Service、IngressRoute (`id.fickledev.com`、`tls-fickledev-com`)、InfisicalStaticSecret (DB パスワード、ブートストラップの管理クライアントの秘密) を置く。イメージは `quay.io/keycloak/keycloak` 26.8.2 のダイジェストで固定する。truststore は設定しない
  - `apps/postgres` に CNPG の `Database` `keycloak` を足し、`postgres-cluster.yaml` の `spec.managed.roles` に `keycloak` (`passwordSecret` は `KEYCLOAK_DB_PASSWORD` から同期した Secret) を足す
  - 完了時、`kustomize build` が `apps/keycloak` と `apps/postgres` について通り、マニフェストにシークレットの値が含まれない
  - _Requirements: 1.5, 4.1, 8.1, 8.3_
  - _Boundary: KeycloakDeploy_

- [ ] 3.2 (P) `id.fickledev.com` の公開経路を宣言する
  - `terraform/cloudflare_dns.tf` の `tunnel_cnames` に `id` を足し、`terraform/cloudflare_zero_trust.tf` のトンネルの ingress に `id.fickledev.com` → Traefik を明示する。`kanidm` のエントリは撤去 (タスク 10) まで残す
  - 完了時、`terraform validate` が通り、plan が `id` の CNAME とトンネルの ingress の追加だけを示す
  - _Requirements: 4.1_
  - _Boundary: CloudflareEdge_

- [ ] 3.3 Keycloak を起動し公開する
  - 実施の前にユーザーの承認を取る
  - gitops-apps を push して ArgoCD で同期し、`terraform/` を apply する
  - 完了時、Keycloak の Pod が Ready になり、`https://id.fickledev.com/realms/master/.well-known/openid-configuration` がトンネル経由で応答し、master realm に人のアカウントが無い
  - _Requirements: 1.5, 4.1, 8.1_
  - _Depends: 2.6_

- [ ] 4. Keycloak の宣言
- [ ] 4.1 `terraform-keycloak` のルートモジュールを作る
  - `terraform-kanidm/` と同じ形で、backend (HCP ワークスペース `keycloak-identity`)、provider `keycloak/keycloak` 5.11.0 の完全一致の固定、ブートストラップのサービスクライアント `terraform` による client_credentials、変数 (URL、管理クライアントの秘密、bind パスワード、各クライアントの秘密) と、ブートストラップと適用の手順の README を置く
  - CI の Terraform の matrix に `terraform-keycloak` を足す
  - 完了時、`terraform validate` が `terraform-keycloak/` について通り、CI の matrix に含まれる
  - _Requirements: 8.1, 8.3_

- [ ] 4.2 realm・LDAP federation・browser flow を宣言する
  - realm `fickledev` を、利用者の登録・パスワードのリセット・ユーザー名の変更を許さず、Passkey (`passwordless_passkeys_enabled = true`) を有効にして宣言する。ユーザープロファイルは変えない
  - LDAP federation を設計の値 (vendor AD、WRITABLE、import 有効、`sync_registrations = false`、`ldaps://dc1.ad.fickledev.com`、truststore SPI `ALWAYS`、bind DN `keycloak-ldap`、`CN=Users`、`sAMAccountName`・`cn`・`objectGUID`、`(uidNumber=*)`、`trust_email = true`、定期同期なし) で宣言する。MSAD のアカウント制御マッパーは別に宣言しない
  - browser flow を、Cookie か、Username Password Form (Passkey の conditional UI を含む) の後に `Condition - credential` 付きの第 2 要素 (WebAuthn Authenticator か OTP Form) という形で宣言し、realm の browser flow に結ぶ
  - 完了時、`terraform validate` が通り、provider が正規化する値を正規化後の形で書いてある
  - _Requirements: 1.1, 1.5, 4.2, 4.3, 4.6, 6.1_

- [ ] 4.3 OIDC クライアント 7 件を宣言する
  - `argocd`、`forward-auth`、`nextcloud`、`hermes-dashboard`、`cloudflare-access`、`home-assistant`、`proxmox` を、設計の表の種別・redirect URI・PKCE で宣言する。confidential クライアントの秘密は Infisical の `TF_VAR_oidc_*` の値を与え、Terraform で生成しない
  - `home-assistant` と `proxmox` に、claim `groups` に固定値 `["admins"]` (JSON、ID トークンに載せる) を載せるマッパーを付ける
  - direct grant を全クライアントで無効にし、グループやロールでログインを絞らない
  - 完了時、`terraform validate` が通り、plan に 7 件のクライアントと 2 件のマッパーが現れる
  - _Requirements: 4.1, 4.5, 4.7_

- [ ] 4.4 Keycloak の宣言を適用し、Web ログインを確かめる
  - 実施の前にユーザーの承認を取る
  - HCP Terraform に `keycloak-identity` ワークスペースを作り、`terraform-keycloak` を apply する。利用者に `realm-management` の `realm-admin` を与える
  - 利用者の資格情報が要るログインの確認は、タスク 9 で行う
  - 完了時、`terraform-keycloak` の 2 回目の plan で差分が 0 になる
  - _Requirements: 1.3, 1.5, 4.2, 4.3, 4.6, 8.4_

## Phase 3: 連携先の切り替え

- [ ] 5. Web 連携先の切り替え
- [ ] 5.1 (P) oauth2-proxy の向き先を Keycloak にする
  - gitops-apps の `apps/oauth2-proxy` で、issuer を `https://id.fickledev.com/realms/fickledev`、client-id を `forward-auth` にし、`--oidc-email-claim=preferred_username`、`--insecure-oidc-allow-unverified-email`、`--extra-jwt-issuers` の Kanidm の `devplatform-gateway` を削る。秘密は `TF_VAR_oidc_forward_auth_client_secret` から供給する
  - 完了時、`kustomize build` が通り、`apps/oauth2-proxy` の Deployment と InfisicalStaticSecret が Kanidm を参照しない
  - _Requirements: 4.1_
  - _Boundary: OAuth2Proxy_
  - _Depends: 4.3_

- [ ] 5.2 (P) ArgoCD の OIDC と RBAC を Keycloak に合わせる
  - `argocd_oidc_issuer` を Keycloak に、`oidc.config` の `name` を `Keycloak` にし、`requestedScopes` の `groups` と `requestedIDTokenClaims` を削る
  - `policy.default: role:admin` にし、`policy.csv` の `g` 行を削る。ローカルの `admin` はこのタスクでは無効にしない
  - 完了時、`ansible-lint` が通り、描画した HelmChart がグループを参照しない
  - _Requirements: 4.1, 4.5_
  - _Boundary: ArgoCdOidc_
  - _Depends: 4.3_

- [ ] 5.3 (P) Nextcloud の OIDC を Keycloak にする
  - `configure.sh` の `OIDC_DISCOVERY` を Keycloak にし、プロバイダの識別子 `nextcloud` と `--mapping-uid=preferred_username --unique-uid=0` は変えない。`soft_auto_provision` は設定しない (既定のまま)
  - 秘密を `TF_VAR_oidc_nextcloud_client_secret` から供給する
  - 完了時、`kustomize build` が通り、`apps/nextcloud` が `NEXTCLOUD_OIDC_CLIENT_SECRET` を参照しない
  - _Requirements: 4.1, 4.4_
  - _Boundary: NextcloudOidc_
  - _Depends: 4.3_

- [ ] 5.4 (P) hermes ダッシュボードの issuer を Keycloak にする
  - `apps/hermes-agent/values.yaml` の `admin.dashboard.oidc.issuer` を Keycloak にする
  - 完了時、`kustomize build` (または helm の描画) が通り、issuer が `https://id.fickledev.com/realms/fickledev` になっている
  - _Requirements: 4.1_
  - _Boundary: HermesOidc_
  - _Depends: 4.3_

- [ ] 5.5 (P) Cloudflare Access の IdP と Beszel の照合メールを Keycloak に合わせる
  - `cloudflare_zero_trust_access_identity_provider` を `keycloak` (`type = "oidc"`、`client_id = "cloudflare-access"`、auth・token・certs の URL、`scopes = ["openid", "profile", "email"]`、`claims` と `email_claim_name` は既定、`pkce_enabled = true`) にする
  - console のポリシーを `login_method` (Keycloak の IdP) による include にし、名前を `Keycloak` にする。guacamole のアプリの `allowed_idps` とポリシーは IdP の参照だけを付け替える
  - `kanidm_oidc_guacamole_client_secret` を `oidc_cloudflare_access_client_secret` に置き換える
  - `beszel_hub_trusted_user_email` を運用者の AD の `mail` にする
  - 完了時、`terraform validate` と `ansible-lint` が通り、plan が IdP の置き換えとポリシーの変更だけを示す
  - _Requirements: 4.1, 4.5_
  - _Boundary: CfAccess_
  - _Depends: 4.3_

- [ ] 5.6 oauth2-proxy・ArgoCD・Nextcloud・hermes の切り替えを適用する
  - 実施の前にユーザーの承認を取る
  - gitops-apps を push して ArgoCD で同期し、`argocd.yml` を適用する
  - 運用者がふだんどおり Nextcloud にログインし、実装者が Keycloak のイベントとログで成功を確かめる。既存の `tochi` と同じ利用者になること (`oc_user_oidc` に新しい利用者が作られず既存の利用者に結び付くこと) を確かめる。それ以外の利用者のログインの確認は、タスク 9 で行う
  - 完了時、4 つの連携先の未認証アクセスのリダイレクト先が Keycloak で、Kanidm へのリダイレクトが起きず、`tochi` のログインが既存の利用者として成立している
  - _Requirements: 1.2, 4.1, 4.2, 4.4, 4.5_

- [ ] 5.7 Cloudflare Access と Beszel の切り替えを適用する
  - 実施の前にユーザーの承認を取る
  - `terraform/` を apply し、console の playbook を適用する
  - 完了時、Cloudflare Access の console の管理画面の未認証アクセスのリダイレクト先が Keycloak になり、運用者がふだんどおりログインして Beszel がログイン済みの画面を出す (実装者は Keycloak のイベントとログで確かめる)。`idtest` での確認は、タスク 9 で行う
  - _Requirements: 4.1, 4.2, 4.5_

- [ ] 5.8 ArgoCD のローカル `admin` を無効にする宣言を書く
  - `argocd-helmchart.yaml.j2` の `configs.cm` に `admin.enabled: false` を足し、`helmcharts.cattle.io/force-upgrade` の値を更新する
  - 完了時、`ansible-lint` が通り、描画した HelmChart の `configs.cm` に `admin.enabled: "false"` がある
  - _Requirements: 1.6_

- [ ] 5.9 ArgoCD のローカル `admin` の無効化を適用する
  - 実施の前にユーザーの承認を取る。Keycloak でのログインが admin として成立すること (5.6) を確かめてから適用する
  - `argocd.yml` を適用する
  - 完了時、`admin` のパスワードでのログインが拒否され、Keycloak でのログインは引き続き admin として成立する
  - _Requirements: 1.3, 1.6_

- [ ] 6. Home Assistant の OIDC 化
- [ ] 6.1 (P) Home Assistant の更新と `auth_oidc` の導入を宣言する
  - gitops-apps の `apps/home-assistant/values.yaml` で、chart を `pajikos/home-assistant` 0.3.95 にし (`image.tag` は上書きしない)、initContainer `install-hacs` を外す
  - `auth_oidc` v1.4.0 を置く initContainer (ダイジェスト固定の `alpine`、リリース資産の `hass-oidc-auth.zip` を取得、設計の sha256 を `sha256sum -c` で確かめて `/config/custom_components/auth_oidc/` へ展開、`manifest.json` の `version` が 1.4.0 なら何もしない) を足す
  - `configuration.templateConfig` に `auth_oidc:` (`client_id: home-assistant`、Keycloak の `discovery_url`、`client_secret` なし、`features.include_groups_scope: false`、`features.automatic_user_linking: true`) を足し、`configuration.forceInit: true` にする。`configuration.enabled: true`、ingress の有効、`configuration.trusted_proxies` が設計の値であることを保つ
  - 完了時、chart 0.3.95 で `helm template` が通り、描画した `configuration.yaml` に `http:` が無く `auth_oidc:` がある
  - _Requirements: 1.3, 4.1, 4.4_
  - _Boundary: HomeAssistant_
  - _Depends: 4.3_

- [ ] 6.2 Home Assistant 2026.12.1 へ更新し、owner を統合アカウントに結び付ける
  - 実施の前にユーザーの承認を取る (本番の PVC からのファイル削除を含む)
  - owner が UI で、owner のユーザー名を AD のアカウント名 (小文字) に変えたことを確かめる
  - HA の Pod を止め、PVC の `/config/configuration.yaml` と `/config/.storage/http` の 2 ファイルだけを削除してから、gitops-apps を push して 2026.12.1 の Pod を起動する
  - Traefik 経由の実アクセスで `X-Forwarded-For` が受理され、`http` の Repair が出ないことを確かめる
  - owner が OIDC でログインし、既存の owner に結び付く (user id と `is_owner` が変わらない) ことを確かめる
  - 完了時、HA が 2026.12.1 で稼働し、owner の OIDC ログインが既存の owner として成立する
  - _Requirements: 4.1, 4.2, 4.4_

- [ ] 6.3 Home Assistant のローカルのパスワード認証を止める宣言を書く
  - `features.automatic_user_linking: false` と `homeassistant: auth_providers: []` を templateConfig に書く (forceInit の深いマージのため、キーを消さずに明示の値を書く)
  - `/` の Ingress から `argocd-forward-auth-chain@kubernetescrd` の middleware を外す。`/api` (`local-whitelist`) は変えない
  - 完了時、`helm template` が通り、描画した `configuration.yaml` に `automatic_user_linking: false` と `auth_providers: []` があり、`/` の Ingress に forward-auth の middleware が無い
  - _Requirements: 1.3_

- [ ] 6.4 Home Assistant のローカルのパスワード認証の停止を適用する
  - 実施の前にユーザーの承認を取る
  - owner が、OIDC でログインしたセッションから `homeassistant` 由来のリフレッシュトークンを削除し、`kiosk` を削除したことを確かめる
  - gitops-apps を push して同期する
  - ローカルのパスワードでのログインが成立しないこと、OIDC でログインできること、長期アクセストークンが有効のままであること、リフレッシュトークンを削除したブラウザが「Unable to connect to Home Assistant. Retrying…」で止まらないことを確かめる
  - 完了時、HA の `/` の認証が HA の OIDC だけになり、ローカルの利用者のパスワードでは入れない
  - _Requirements: 1.3, 4.2, 4.4_

- [ ] 7. Proxmox VE の OIDC realm とシステム用アカウント
- [ ] 7.1 (P) PVE のアクセスを宣言する role を作る
  - role `proxmox_access` と playbook `proxmox_access.yml` を作り、`site.yml` から import する。`proxmox_nodes` の 1 台で `run_once` で適用する
  - OIDC realm `fickledev` を設計の値 (`issuer-url`、`client-id = proxmox`、`username-claim = preferred_username`、`scopes = openid email profile`、`autocreate = 1`、`groups-claim = groups`、`groups-autocreate = 0`、`groups-overwrite = 1`、`default = 1`) で、`pveum realm list` を見て無ければ作り、値の異なる項目だけを直す。`client-key` (`TF_VAR_oidc_proxmox_client_secret`) は作成時にだけ `no_log: true` で渡す
  - グループ `admins-fickledev` と、`/` の `Administrator` (propagate) の ACL を、無いときだけ足す
  - `ansible@pve` を、存在するときだけ削除する
  - `/etc/pve/priv/shadow.cfg` に `terraform:` の行が無いことを値を出さずに数え、あれば失敗させる
  - トークン `root@pam!homeassistant` (`privsep 1`) を無いときだけ作り、作成時の値を Infisical の `PROXMOX_HOMEASSISTANT_API_TOKEN_SECRET` に登録する (`no_log: true`)。PVEAuditor を `/` に propagate 付きで、無いときだけ付ける
  - 完了時、`ansible-lint` が新しい role と playbook についてエラー無く通る
  - _Requirements: 4.5, 4.7, 4.8, 8.1, 8.4, 9.1, 9.2, 9.3_
  - _Boundary: PveAccess_
  - _Depends: 4.3_

- [ ] 7.2 `terraform@pve` をパスワード無しで作り直す
  - 実施の前にユーザーの承認を取る
  - ノードの root で `terraform@pve` を削除し、パスワードを付けずに作り直し、トークン `terraform` (`privsep 0`) を作り、ACL 3 件 (`/` の `TerraformProvisioner`、`/sdn/zones/localnetwork/vmbr0` と `vmbr1` の `PVESDNUser`) を付け直す
  - 新しいトークンの値を、表示せずに Infisical の `TF_VAR_proxmox_api_token_secret` に登録する
  - 完了時、`shadow.cfg` に `terraform:` の行が無く、`terraform/` の plan が新しいトークンで差分なく通る
  - _Requirements: 9.2_

- [ ] 7.3 PVE のアクセスの宣言を適用する
  - 実施の前にユーザーの承認を取る (`ansible@pve` の削除を含む)
  - `proxmox_access.yml` を適用する
  - `ansible@pve` が無いことを確かめる。n100 と hp-z440 の Web UI (IP の origin) に realm `fickledev` で入れることの確認は、タスク 9 で行う
  - 完了時、`proxmox_access.yml` の 2 回目の適用で changed が 0 になる
  - _Requirements: 1.2, 4.6, 4.7, 4.8, 8.4, 9.2, 9.3_

- [ ] 7.4 Home Assistant の `proxmoxve` を API トークンへ切り替える
  - 実施の前にユーザーの承認を取る
  - HA の `proxmoxve` の config entry を reconfigure し、同じ config entry のまま認証を `root@pam!homeassistant` と Infisical の値に切り替える
  - 提供されなくなったボタンのエンティティをエンティティ登録から削除する
  - 完了時、config entry に `root@pam` のパスワードが残らず、監視のエンティティ (sensor・binary_sensor) が更新され、`pveum acl list` に PVEAuditor が `/` の propagate で付いている
  - _Requirements: 9.1_
  - _Depends: 6.2_

- [ ] 8. メールの認証の切り替え
- [ ] 8.1 (P) VPS の docker-mailserver を Samba AD に向ける
  - compose の LDAP の接続先・検索の基点・bind DN (`mail-ldap-search`)・宛先照合とエイリアス・グループのフィルタ・`DOVECOT_PASSDB_LDAP_FILTER` を設計の値にし、検索のパスワードの参照キーを `MAIL_LDAP_SEARCH_PASSWORD` から `MAIL_AD_SEARCH_PASSWORD` に変える (`mailserver_ldap_search_*`)
  - `dovecot.cf` で、既定の `passdb ldap` に `bind = yes` と `username_filter = !<noreply のアドレス>` を足して `fields` の `user` と `password` を上書きし、Kanidm 用の記述を削る。`passdb noreply` を `passdb noreply-ldap` に、`passdb master-static` と `import_environment` を `passdb master-ldap` に置き換える
  - `user-patches.sh.j2` とその配置、`noreply.passwd` の配置と bind mount、`mailserver_noreply_salt`、`mailserver_dovecot_gid`、`mailserver_master_password`、compose の `MASTER_PASSWORD`、`--force-recreate` の条件の `mailserver_noreply_passwd_file` を削る
  - `fail2ban-jail.cf` (`[postfix]` と `mode = normal`) を既存の設定ファイルの配布の loop に足す
  - `vps_proxy_static_dns_overrides` を `dc1.ad.fickledev.com` → `192.168.1.203` に置き換える。`ldap.conf` はコメントだけを変える
  - 完了時、`ansible-lint` が通り、描画した設定が `spn=%{user},app=mail` と Kanidm の接続先を含まない
  - _Requirements: 1.3, 1.4, 5.1, 5.2, 5.3, 5.4, 5.5_
  - _Boundary: MailAuth (VPS)_
  - _Depends: 2.2_

- [ ] 8.2 (P) k3s の `mailbox` の Dovecot を Samba AD に向ける
  - gitops-apps の `apps/mailbox` で、`passdb ldap` を設計の値 (`ldaps://dc1.ad.fickledev.com`、`bind = yes`、VPS と同じフィルタ) にし、`userdb static` を `userdb ldap` (`sAMAccountName` と `mail` のどちらでも引き、`sAMAccountName` の小文字を利用者名と home にする) に置き換える
  - 検索用の資格情報を、InfisicalStaticSecret のテンプレートで描画した設定ファイルとして `conf.d` へ projected volume で置く。参照するキーを `MAIL_LDAP_SEARCH_PASSWORD` から `MAIL_AD_SEARCH_PASSWORD` に変える
  - `passdb master_static` と `import_environment`、Deployment の `MASTER_PASSWORD`、`infisical-mailbox-master-secret.yaml` を削り、`passdb master-ldap` に置き換える。`passdb static { password = {CRYPT}* }` と `auth_master_user_separator = *` は残す。quota と特別用途フォルダは変えない
  - 完了時、`kustomize build` が通り、`apps/mailbox` が `mailbox-master-secret` と Kanidm の接続先を参照しない
  - _Requirements: 1.3, 1.4, 5.1, 5.2, 5.3, 5.4, 5.5_
  - _Boundary: MailAuth (k3s)_
  - _Depends: 2.2_

- [ ] 8.3 VPS のメールの切り替えを適用する
  - 実施の前にユーザーの承認を取る
  - `vps.yml` を適用し、docker-mailserver のコンテナを作り直す。参照するキーが `MAIL_AD_SEARCH_PASSWORD` に変わる
  - `noreply@fickledev.com` が AD のパスワードで submission (465) に認証して送信でき、誤パスワードが拒否され、成功した送信で fail2ban の失敗行が出ないことを確かめる。利用者の資格情報での submission の確認は、タスク 9 で行う
  - 完了時、`vps.yml` の 2 回目の適用で changed が 0 になる
  - _Requirements: 1.2, 5.1, 5.2, 5.3, 5.5, 8.4_

- [ ] 8.4 k3s のメールの切り替えを適用する
  - 実施の前にユーザーの承認を取る
  - gitops-apps を push して同期する。参照するキーが `MAIL_AD_SEARCH_PASSWORD` に変わる
  - `mailmaster`・`noreply` 単独では IMAP に入れないことを確かめる。利用者の資格情報での IMAP (993) の確認は、タスク 9 で行う
  - 完了時、Dovecot の Pod が Ready になり、AD への検索の bind が成功している
  - _Requirements: 1.2, 1.3, 5.1, 5.2, 5.3, 5.5_

- [ ] 8.5 DC の停止中の fail2ban の挙動を確かめる
  - 実施の前にユーザーの承認を取る (DC の停止の間、全経路の認証が止まる)
  - `idtest` (2.7) の資格情報を使う
  - DC を止めた状態で、正しいパスワードで submission に繰り返し認証し、dovecot jail・postfix jail のどちらも数えず送信元が BAN されないことを確かめてから、DC を起動する
  - DC の稼働中に、誤パスワードを繰り返して dovecot jail が 6 回目で BAN し、BAN 後に接続できないことを確かめ、試験の送信元の BAN を解く
  - 完了時、上の 2 つの挙動が確かめられ、DC が稼働に戻り、試験による BAN が残っていない
  - _Requirements: 5.2_
  - _Depends: 2.7_

## Phase 4: 検証と撤去

- [ ] 9. 全経路のパスワードの一元性を確かめる
- [ ] 9.1 統合テストを実行する
  - 実施の前にユーザーの承認を取る (`idtest` のパスワードの変更を伴う)
  - Keycloak の MFA 用に、`idtest` に OTP を登録する (Playwright 等で TOTP を計算する)
  - 設計の Integration Tests のうち、利用者の資格情報が要る項目を `idtest` で行う。同じアカウント名とパスワードで、IMAP (993)・submission (465)・各 Web 連携先 (forward-auth の後ろのサービス、ArgoCD、Nextcloud、hermes ダッシュボード、Cloudflare Access の console、PVE の Web UI) に入れる。Home Assistant にも `idtest` で入れ、`idtest` の利用者が HA に作られる (`require_existing_user` が既定の false のため)。誤ったパスワードと `mail-ldap-search` のパスワードが IMAP・SMTP・Keycloak のすべてで拒否される。パスワードの後に第 2 要素が求められる。Passkey は Chromium の仮想認証器 (CDP の WebAuthn) で、同じブラウザのセッション内で登録し、Passkey だけでログインできる。ArgoCD にグループを持たない利用者が admin として入れる。PVE に realm `fickledev` で入れ、`admins-fickledev` の権限を持つ
  - `<idtest>*mailmaster` で IMAP と submission に入れ、存在しない利用者と誤パスワードが拒否される。`<アカウント名>@fickledev.com` 宛てのメールが、IMAP で同じ利用者のメールボックスに見える
  - Keycloak のアカウントコンソールで `idtest` のパスワードを変えた直後に、新しいパスワードが IMAP・submission・Keycloak (各 Web 連携先と PVE の Web UI) のすべてで通り、旧パスワードがすべてで拒否される
  - 運用者本人のアカウントは、運用者がふだんどおりログインし、実装者が Keycloak のイベント等のログで成功を確かめる
  - 完了時、パスワードの変更が全経路に同時に効き、旧パスワードが全経路で拒否されたことが記録されている
  - _Requirements: 1.2, 1.3, 4.2, 4.3, 4.4, 4.5, 4.6, 4.7, 5.1, 5.2, 5.3, 5.5, 6.1, 6.2_
  - _Depends: 2.7, 4.4, 5.6, 5.7, 6.2, 7.3, 8.3, 8.4_

- [ ] 9.2 `idtest` を後片付けする
  - 実施の前にユーザーの承認を取る (元に戻せない)
  - `idtest` を AD から消し、Infisical の `IDTEST_PASSWORD` を消し、各連携先に作られた `idtest` の利用者 (Nextcloud・Home Assistant・ArgoCD・PVE 等の自動作成分、メールボックス。HA は作られた `idtest` のユーザーを削除する) も消す
  - 完了時、AD・Infisical (キー名だけの照会)・各連携先に `idtest` が無い
  - _Requirements: 8.2_
  - _Depends: 9.1_

- [ ] 10. Kanidm の撤去
- [ ] 10.1 Kanidm のための構成を本リポジトリから削除する
  - 着手の条件: タスク 5〜9 の完了と、NAS の Gen10 (TrueNAS) への移行 (別 spec) の完了。満たしていなければ止まって報告する
  - `terraform-kanidm/` (`nas.tf` を含む)、`ansible/roles/kanidm_unixd/`、NAS の同期ジョブ一式 (`smb_kanidm_sync.yml`、`nas-smb-sync.py`、service と timer のテンプレート、`scripts/test_nas_smb_sync.py`) を削除し、NAS の playbook・host_vars・role から `kanidm_unixd` の適用、同期ジョブの import、`kanidm_unixd_*`・`nas_smb_sync_*` の変数、同期ジョブだけが使う handler を外す
  - CI の Terraform の matrix から `terraform-kanidm` を外し、ruff の対象から `nas-smb-sync.py` を外す。`vault.yml.example` から `vault_nas_smb_sync_kanidm_token` を削る
  - `terraform/` から `kanidm` の CNAME とトンネルの ingress を削り、`ldaps.kanidm` のコメントを削る。console_proxy などのコメントの Kanidm を Keycloak にする
  - 完了時、`terraform validate`・`ansible-lint`・ruff・pytest が通り、`terraform/` の plan が `kanidm` の CNAME と ingress の削除だけを示す
  - _Requirements: 7.2, 7.4_

- [ ] 10.2 (P) Kanidm のための構成を gitops-apps から削除する
  - 着手の条件は 10.1 と同じ
  - `apps/kanidm/` を削除する。`apps/coredns-custom/configmap.yaml` の `mailbox.server` (`ldaps.kanidm.fickledev.com` の上書き) を削除する (`samba-ad.server` はタスク 1.5 で追加済み)
  - `apps/oauth2-proxy`・`apps/common`・`apps/code-server`・`apps/hermes-agent`・`apps/nextcloud`・`apps/mailbox` に残る Kanidm を指す記述とコメントを書き換え、`.kiro/steering/product.md` の認証基盤の記述を Samba AD + Keycloak にする
  - 完了時、`kustomize build` が変更した app について通り、`git grep -i kanidm` が dev-platform 系と過去の spec 以外で 0 件になる
  - _Requirements: 7.1, 7.4_
  - _Boundary: GitopsApps_

- [ ] 10.3 (P) 本リポジトリの文書を Samba AD + Keycloak に合わせる
  - 着手の条件は 10.1 と同じ
  - `docs/mail-client-setup.md` を、アプリケーションパスワードの手順からログインパスワードでの設定に書き換える
  - `.kiro/steering/{product,tech,structure}.md` の認証基盤の記述を Samba AD + Keycloak にする
  - 完了時、本リポジトリの `git grep -i kanidm` が、Guacamole・dev-platform 系の構成と過去の spec 文書以外で 0 件になる
  - _Requirements: 7.4_
  - _Boundary: RepoDocs_

- [ ] 10.4 Kanidm を稼働中の構成から撤去する
  - 実施の前にユーザーの承認を取る (Kanidm のデータの削除を含み、元に戻せない)
  - gitops-apps を push し、ArgoCD の prune で `kanidm` namespace と PVC を削除する。CoreDNS の `mailbox.server` の削除を同期する
  - `terraform/` を apply して `kanidm.fickledev.com` の CNAME とトンネルの ingress を削除する
  - OPNsense の `ldaps.kanidm.fickledev.com` の host override を削除する
  - 完了時、k3s に `kanidm` namespace が無く、`kanidm.fickledev.com` と `ldaps.kanidm.fickledev.com` が解決されず、k3s の Pod から `dc1.ad.fickledev.com` が CoreDNS の固定で `192.168.1.203` に解決される
  - _Requirements: 7.1_
  - _Depends: 10.1, 10.2_

- [ ] 10.5 Kanidm のワークスペースとシークレットを削除する
  - 実施の前にユーザーの承認を取る (元に戻せない)
  - HCP Terraform の `kanidm-identity` ワークスペースを削除する
  - Infisical の `prod` から `TF_VAR_kanidm_token`、`KANIDM_OIDC_FORWARD_AUTH_CLIENT_SECRET`、`KANIDM_ADMIN_PASSWORD`、`NEXTCLOUD_OIDC_CLIENT_SECRET`、`NAS_SMB_SYNC_KANIDM_TOKEN`、`NEXTCLOUD_MAIL_SMTP_SALT`、`MAIL_LDAP_SEARCH_PASSWORD` を削除する。Guacamole と dev-platform 系のキーは残す
  - 完了時、キー名だけの照会で上の 7 キーが無く、残すキーがあることを確かめられ、HCP に `kanidm-identity` が無い
  - _Requirements: 7.2, 7.3_

- [ ] 10.6 撤去後に Kanidm への参照が残らないことを確かめる
  - 両リポジトリの `git grep -i kanidm` が、設計の「残る参照」(過去の spec、dev-platform 系) と Out of scope の構成 (Guacamole) 以外で 0 件であることを確かめる
  - 全連携先 (Web 連携先、PVE、メール) のログインが撤去後も成立することを確かめる
  - 完了時、Kanidm への参照が許された範囲にしか残らず、全連携先のログインが成立したことが記録されている
  - _Requirements: 7.4_
