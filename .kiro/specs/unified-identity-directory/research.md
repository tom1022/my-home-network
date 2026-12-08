# Research & Design Decisions

## Summary
- **Feature**: `unified-identity-directory`
- **Discovery Scope**: Complex Integration(新しい認証基盤 2 つの構築と、既存の連携の移し替え、Home Assistant・Gitea のローカルアカウントの結び付け)
- **Key Findings**:
  - Keycloak 26.8.2 の LDAP federation(vendor AD、WRITABLE)は、Samba AD(4.17.12 と 4.22.11 の両方)へパスワードを書き戻せる。管理者によるリセットと、利用者自身による変更(required action 経由)の両方で、書き戻し後に LDAPS bind・SMB(NTLM)・Kerberos・OIDC のすべてが新しいパスワードだけを受け付けた。ただし bind に使うサービスアカウントに「Reset Password」の拡張権と、利用者オブジェクトの全属性への書き込み権が要る。また Samba 既定の `old password allowed period = 60` のままでは、変更後 60 分間は旧パスワードでも NTLM と LDAP bind が通る
  - docker-mailserver v16.0.0 は Samba AD を相手にしても、既定の `auth-ldap.conf.ext` を空にする `user-patches.sh` が要らない。公式の上書き経路 `dovecot.cf`(→ `local.conf`)で、既定の `passdb ldap` に `bind = yes` を足し、`fields` の `user` と `password` の 2 値を上書きすれば、認証が成立し、エラーも出ない
  - 「利用者」と「サービスアカウント」の区別は、グループではなく RFC2307 の `uidNumber` 属性の有無で付けられる。Keycloak の `customUserSearchFilter`、Dovecot / Postfix のフィルタ、NAS の winbind(`idmap_ad`)のすべてで同じ規則が効くことを実験で確かめた

## Research Log

### 現行構成(コードベース上で確認できる範囲)
- **Context**: 初版は、origin/main より 60 コミット以上古い作業ツリーを前提に書かれていた。改訂では、本リポジトリの origin/main と gitops-apps の `main`(`5cf1feb`)を読み直し、実機の読み取り調査(2026-12-09)の結果を加えた。
- **Sources Consulted**: `terraform-kanidm/*.tf`、`terraform/cloudflare_zero_trust.tf`、`terraform/cloudflare_dns.tf`、`ansible/roles/{mailserver,kanidm_unixd,nas,gitea,argocd,console_proxy,vps_proxy}`、`ansible/inventory/{group_vars/console,host_vars/{nas,gitea,vps}}`、`gitops-apps/apps/{kanidm,mailbox,oauth2-proxy,nextcloud,hermes-agent,coredns-custom,common,postgres}`
- **Findings**:
  - Kanidm に依存する連携は、OIDC 6 件(argocd、gitea、nextcloud、hermes-dashboard、forward-auth、Cloudflare Access 用の `guacamole`)、LDAPS 2 件(VPS の docker-mailserver、k3s の `mailbox` の Dovecot)、POSIX 1 件(NAS の `kanidm_unixd`)。dev-platform 系の 3 クライアントは対象外。
  - すべての OIDC クライアントの `scope_map` は `idm_all_persons` に結ばれ、グループで絞っているのは ArgoCD の RBAC(`argocd_admins` → `role:admin`)と Cloudflare Access のポリシー(`console_access` / `guacamole_access` の groups claim)だけ。
  - `terraform-kanidm/mail.tf` のコメントによると、Kanidm ドメインの既定(`idm_all_persons` 経由)は `credential_type_minimum = mfa`。forward-auth・console の MFA はアカウントポリシーで、クライアント単位ではなくアカウント単位にかかっている。
  - oauth2-proxy は `--oidc-email-claim=preferred_username` と `--insecure-oidc-allow-unverified-email` を、Kanidm の利用者が `mail` 属性を持たないことへの回避として使っている。Cloudflare Access の IdP も同じ理由で `email_claim_name = "preferred_username"`。
  - Nextcloud は `user_oidc` で `--mapping-uid=preferred_username --unique-uid=0`、`disable_account_creation=true`。uid は `preferred_username` の値そのもの。
  - Gitea の OAuth2 認証ソース名は `kanidm`(redirect URI のパスに入る)。`[oauth2_client]` は app.ini に宣言していない(既定値)。
  - k3s の Dovecot は `userdb static` で、メールボックスの位置を `%{user | username | lower}`(宛先アドレスのローカル部またはログイン名)から作っている。アドレスと利用者の対応は「ローカル部 = アカウント名」という運用上の約束に依っている。
  - NAS の SMB は spec `nas-smb-kanidm-auth` の実装済み(NAS に適用済み): `ansible/roles/nas/tasks/smb_kanidm_sync.yml`、`files/nas-smb-sync.py`、`nas-smb-sync` の service と timer(15 分ごと、`OnFailure=notify-failure@%n.service`。そのために `nas.yml` が `systemd_failure_notify` を置く)、`terraform-kanidm/nas.tf` の `nas_smb_sync`(`idm_radius_servers` 所属)、Infisical の `NAS_SMB_SYNC_KANIDM_TOKEN`、`vault.yml.example` の `vault_nas_smb_sync_kanidm_token`、CI の ruff の対象と `scripts/test_nas_smb_sync.py`。`smb.conf` は `force user` / `force group = nextcloud` で `valid users` を持たない。tdbsam の登録は `nextcloud` と `tochi`(同期ジョブが登録)。NFS は `all_squash` で同じ `nextcloud` に潰す。
  - Cloudflare の `*.fickledev.com` はトンネル経由で Traefik へ向いているが、このワイルドカードは dev-platform のワークスペース用として宣言されている。
- **Implications**(続く「実機の読み取り調査」も参照): グループで絞っている 2 箇所は、要件 4.5 によりグループを外す。MFA はアカウント単位の現状に合わせる。メールのアドレス解決は Samba AD の `mail` 属性で引くようにして、ローカル部の約束に依らない形にする。

### 実機の読み取り調査(2026-12-09)
- **Context**: 初版の前提を実機で確かめた。稼働中の構成を読んだだけで、変更はしていない。
- **Findings**:
  - NAS: Kanidm の人間の利用者のファイル・ホームは無い。ローカル管理者 `tochi`(uid 1001、`sudo` 所属、Ansible の接続ユーザー)があり、AD に作る `tochi` と同名になる。`nextcloud` の SMB 資格情報の消費者は無い(k3s の Nextcloud は NFS 経由で SMB を使わない。`smbstatus` は 0 件)。
  - Gitea 1.22.6: 認証ソースは id 3 の `kanidm`(OAuth2)。利用者は `giteaadmin`(ローカル、管理者)1 人だけで、OAuth2 で入った利用者は 0。`gitea_admin` という利用者は無い(role の既定値で、host_vars が `giteaadmin` で上書きしている)。
  - Nextcloud 35.0.2、`user_oidc` 8.13.0: 利用者は `tochi`(backend `Database`、admin)だけで、`oc_user_oidc` は 0 行。`mappingUid=preferred_username`、`uniqueUid=0`、`soft_auto_provision` は既定(有効)。gitops-apps の `configure.sh` の `KEEP_APPS` は `user_oidc:8.11.0` で、稼働中の 8.13.0 とずれている。
  - Home Assistant 2026.3.2(chart `pajikos/home-assistant` 0.3.49、`apps/home-assistant`): ローカルアカウントは owner(ユーザー名はメールアドレス形式)、`kiosk`(system-users)、システム生成の `Home Assistant Content`。`/` は forward-auth の後ろで、HA 自身のログインも求める(二重)。`/api` は `local-whitelist` だけ。Service が LoadBalancer で `172.16.0.150`〜`152:8080` に直接公開され、forward-auth を通らない経路がある。
  - garage-webui 1.1.0: ローカルアカウントは無い(forward-auth だけ)。
  - 名前解決(`192.168.1.1` への問い合わせ): `ldaps.kanidm.fickledev.com` → `192.168.1.151`(host override)。`ad.fickledev.com` の domain override は未設定で、`dc1.ad.fickledev.com` は公開 DNS の `*.fickledev.com` ワイルドカード(Cloudflare)に解決される。k3s の 3 ノードと NAS は `192.168.1.1` を参照する。CoreDNS の `coredns-custom` が `mailbox` のために `ldaps.kanidm.fickledev.com` を kanidm の Service に固定している。VPS は tailscale の DNS(`100.100.100.100`、Resolver `192.168.1.1`)と `/etc/hosts` の固定を使う。
- **Implications**:
  - NAS の同期ジョブ一式は Kanidm のためだけにある構成なので撤去する(残すと 7.4 を満たさない)。ただし現 NAS はこの同期ジョブと `kanidm_unixd` で Kanidm に依存しているので、撤去は NAS が Gen10(TrueNAS)へ移行した後になる(NAS の AD 連携は Gen10 の NAS の spec が扱う)。
  - Nextcloud の `tochi` が同じ利用者になる根拠は soft auto provision であり、`uniqueUid` ではない(下の「Nextcloud user_oidc 8.13.0」)。
  - ワイルドカードがあるため、OPNsense の転送を通らない経路では DC の名前が誤って解決される。CoreDNS と VPS の `/etc/hosts` で固定し、Gatus は応答の値で判定する。

### Keycloak → Samba AD のパスワード書き戻し(実験)
- **Context**: 要件 6 の成否を決める最重要の未確認事項。
- **Sources Consulted**:
  - Keycloak 26.8.2 のソース `federation/ldap/src/main/java/org/keycloak/storage/ldap/mappers/msad/MSADUserAccountControlStorageMapper.java`(タグ `26.8.2`)
  - 実験(作業機のローカル docker。終了後に全コンテナ・ネットワーク・自作イメージを削除済み)
- **手順**:
  1. Debian trixie(Samba 4.22.11)と Debian bookworm(Samba 4.17.12)のそれぞれで `samba-tool domain provision --use-rfc2307` により AD DC を作り、`samba -i` で起動した。
  2. 利用者(`uidNumber` あり、`givenName` / `sn` / `mail` あり)と、bind 用のサービスアカウント(`uidNumber` なし)を `samba-tool user create` で作った。
  3. `quay.io/keycloak/keycloak:26.8.2`(`start-dev`、`--truststore-paths` に Samba の自己署名 CA)で realm を作り、LDAP federation を `vendor=ad`、`editMode=WRITABLE`、`usernameLDAPAttribute=sAMAccountName`、`uuidLDAPAttribute=objectGUID`、`customUserSearchFilter=(uidNumber=*)`、`ldaps://` で登録した。
  4. パスワードを変更し、旧・新のパスワードで LDAPS simple bind、`smbclient`(NTLM)、`kinit`(Kerberos)、Keycloak の password grant を試した。
- **Findings**:
  - bind 用アカウントが一般利用者の権限だけのとき、`kcadm.sh set-password` は `LDAP: error code 50 - insufficient access rights` で失敗する。
  - `CN=Users` に、bind 用アカウントへ継承専用 ACE `(OA;CIIO;CR;00299570-246d-11d0-a768-00aa006e0529;bf967aba-0de6-11d0-a285-00aa003049e2;<SID>)`(user オブジェクトへの Reset Password)を足すと、`unicodePwd` の置換は通るが、続く書き込みが `00002098: ... has no write property access` で失敗する。`MSADUserAccountControlStorageMapper.passwordUpdated` がパスワード変更の後に `pwdLastSet = -1` と `userAccountControl` を書き、その際に LDAPObject の書き込み可能な属性をまとめて更新するためである。`pwdLastSet` と `userAccountControl` だけの WP では足りなかった。
  - `(OA;CIIO;WP;;bf967aba-0de6-11d0-a285-00aa003049e2;<SID>)`(user オブジェクトの全属性への書き込み)を足すと、`set-password` が成功した。
  - Samba 既定(`old password allowed period = 60`)では、変更後も旧パスワードで LDAPS bind と SMB が通った。`old password allowed period = 0` にすると、旧パスワードは LDAPS・SMB・Kerberos・OIDC のすべてで拒否された。
  - 利用者自身による変更: `UPDATE_PASSWORD` の required action を付け(MSAD マッパーが AD 側の `pwdLastSet = 0` に反映する)、認可コードフローでログインしてパスワード更新フォームを送ると、AD のパスワードが置き換わり、`pwdLastSet` が現在時刻に戻った。この経路は `isAdminRequest() == false` で、`LDAP_PASSWORD_POLICY_HINTS_ENABLED`(既定 false)が無効なので、LDAP 操作は管理者のリセットと同じ(bind 用アカウントによる `unicodePwd` の置換)になる。
  - 4.17.12 の DC でも、管理者のリセットで同じ結果(旧パスワードは全経路で拒否、新パスワードは全経路で成功)になった。
  - `customUserSearchFilter=(uidNumber=*)` により、`uidNumber` を持たないサービスアカウントは Keycloak で `user_not_found` になった。
  - `givenName` / `sn` が無い利用者は、Keycloak 既定のユーザープロファイル(firstName / lastName 必須)により `Account is not fully set up` で止まった。
- **Implications**: 書き戻しは成立する。bind 用アカウントへの権限 2 つと、DC の `old password allowed period = 0` を設計に入れる。利用者のアカウントには `givenName` / `sn` / `mail` / `uidNumber` を必ず持たせる。

### docker-mailserver v16.0.0 の LDAP 認証と Samba AD(実験)
- **Context**: Kanidm 向けに入れた `user-patches.sh`(既定の `auth-ldap.conf.ext` を空にする)が、Samba AD 相手なら不要になるか。
- **Sources Consulted**:
  - docker-mailserver v16.0.0 の `target/dovecot/auth-ldap.conf.ext`、`target/scripts/startup/setup.d/ldap.sh`、`docs/content/config/account-management/provisioner/ldap.md`(タグ `v16.0.0`)
  - 実験: `mailserver/docker-mailserver@sha256:5961d794...`(`ansible/roles/mailserver/defaults/main.yml` の固定値と同じダイジェスト)を Samba 4.22 の DC と同じ docker ネットワークで起動
- **Findings**:
  - v16.0.0 の既定の `passdb ldap` は `fields { user = %{ldap:uniqueIdentifier}; password = %{ldap:userPassword} }` を持つパスワード比較方式で、`ldap.sh` は `LDAP_SERVER_HOST` 等を `ldap_uris` / `ldap_base` / `ldap_auth_dn` / `ldap_auth_dn_password`(グローバル)と、`DOVECOT_PASSDB_LDAP_FILTER` / `DOVECOT_USERDB_LDAP_FILTER` に流し込むだけ。ドキュメントにある `DOVECOT_AUTH_BIND` は `ldap.sh` に処理が無く、v16 では効かない。
  - `dovecot.cf` に `passdb ldap { bind = yes; fields { user = %{ldap:sAMAccountName} } }` だけを置くと、認証は成功するが、毎回 `Failed to expand passdb_fields/password setting variables: ldap: No such attribute userPassword` がエラーとして出る。
  - `fields` の `password` も `%{ldap:userPassword | default}` で上書きすると、エラーが消え、正しいパスワードは成功、誤ったパスワードは `Password mismatch (for LDAP bind)` で失敗した。コンテナを再起動した後(`dovecot.cf` が起動処理で `local.conf` になる経路)でも同じで、`service=smtp` / `service=imap` の両方で成立した。
  - `uidNumber` の無いアカウントは `DOVECOT_PASSDB_LDAP_FILTER` の `(uidNumber=*)` で `unknown user` になった。
  - Postfix の `virtual_mailbox_maps`(`LDAP_QUERY_FILTER_USER=(&(objectClass=user)(mail=%s)(uidNumber=*))`)は、利用者のアドレスで 1 件、サービスアカウントで 0 件を返した。
- **Implications**: `user-patches.sh` は撤去する。`dovecot.cf` で既定ブロックの 2 値を上書きする形は、ファイルの打ち消しではなく上流の公式の上書き経路の範囲なので、要件 5.4 を満たす。

### k3s の Dovecot 2.4.0 の LDAP 認証とアドレス解決(実験)
- **Context**: `mailbox` は docker-mailserver ではなく素の Dovecot。要件 5.3 のアドレス解決を Samba AD で行えるか。
- **Sources Consulted**: 実験: `docker.io/dovecot/dovecot@sha256:d37fe58e...`(`gitops-apps/apps/mailbox/deployment.yaml` の固定値と同じダイジェスト、2.4.0)
- **Findings**:
  - `passdb ldap { ldap_auth_dn; ldap_auth_dn_password; bind = yes; passdb_ldap_filter = (&(objectClass=user)(sAMAccountName=%{user})(uidNumber=*)) }` で、検索してから bind する方式が成立した(誤パスワードは拒否、サービスアカウントは拒否)。
  - `userdb ldap` を `userdb_ldap_filter = (&(objectClass=user)(uidNumber=*)(|(sAMAccountName=%{user | username})(mail=%{user})))`、`fields { user = %{ldap:sAMAccountName | lower}; home = /srv/vmail/%{ldap:sAMAccountName | lower} }` にすると、`bob`・`bob@exp.test`・`BOB` のいずれも利用者 `bob` と同じ home に解決し、存在しないアドレスとサービスアカウントは `doesn't exist` になった。
  - docker-mailserver の実験では `ldap_auth_dn_password` をグローバル(トップレベル)に置いて `passdb ldap` の検索に使われたので、グローバルの値はブロックへ継承される。
- **Implications**: k3s 側は、LMTP の宛先アドレスと IMAP のログイン名の両方を、Samba AD の `sAMAccountName` に正規化してから home を決める。「ローカル部 = アカウント名」の約束は不要になる。検索用の資格情報は、Secret から描画した設定ファイルとして `conf.d` に置く。

### NAS の AD メンバー化(実験)
- **Context**: NAS の AD 連携は本 spec の対象外で、Gen10 の NAS の spec が扱う。この実験は、`uidNumber` を利用者の印にする規則が winbind でも効くことの確認として残す。
- **Sources Consulted**: 実験: `debian:bookworm-slim` に samba / winbind / libnss-winbind / libpam-winbind(4.17.12)を入れ、`security = ADS`、`idmap config <DOMAIN> : backend = ad`、`schema_mode = rfc2307`、`unix_nss_info = yes` で `net ads join` した
- **Findings**:
  - `Domain Users` に `gidNumber` を付けると(`samba-tool group addunixattrs`)、`uidNumber` を持つ利用者だけが `getent passwd` で解決し、持たないサービスアカウントは解決しなかった。
  - 共有への `smbclient` 接続は、現在のパスワードで成功し、旧パスワードとサービスアカウントで拒否された。`wbinfo -a` は NTLM の両方式で成功した。
  - `pamtester`(pam-auth-update が winbind を組み込んだ `common-*`)で、現在のパスワードは authenticate と acct_mgmt が成功し、旧パスワードとサービスアカウントは失敗した。
  - 管理者でない一般のアカウントで `net ads join` すると、`ms-DS-MachineAccountQuota` が既定の 10 のままでも、4.17.12 の DC は `User specified does not have administrator privileges` で拒否した。
- **Implications**: NAS への SSH と SMB の許可は、グループを条件にせず、「NAS で解決できる = `uidNumber` を持つ利用者」で決まる。

### Keycloak の Passkey と MFA
- **Context**: 要件 4.3・4.6。
- **Sources Consulted**: Keycloak Server Administration Guide(latest、26.x)の Passkeys / Conditions in conditional flows / Using Client Policies to Select an Authentication Flow の節。terraform-provider-keycloak v5.11.0 の `docs/resources/{realm,openid_client,ldap_user_federation}.md`
- **Findings**:
  - Passkey は Realm Settings → Login の「Enable Passkeys」で有効にする(既定は無効)。有効にすると Username Password Form 等に conditional UI と modal UI が組み込まれる。provider では `web_authn_passwordless_policy { passwordless_passkeys_enabled = true }`。
  - 既定の browser flow は、Passkey でログインしたときに `Browser - Conditional 2FA` を飛ばす(`Condition - credential`)。2FA の発火条件は既定では `Condition - user configured`(OTP 等を登録済みのとき)だけ。
  - クライアント単位のフロー差し替えは `authentication_flow_binding_overrides { browser_id }` で宣言できる。
  - LDAP federation の Import Users を有効にすると、OTP・WebAuthn 等の LDAP が持たない資格情報は Keycloak の DB に保存される。
- **Implications**: Kanidm の現状(アカウント単位の MFA)に合わせ、realm の browser flow を「Passkey、またはパスワード + 第 2 要素」に限る。クライアント単位の差し替えは使わない。

### Gitea の利用者の引き継ぎとパスワード認証の停止
- **Context**: 要件 1.3・4.4。Keycloak の `sub` は Kanidm の `sub` と異なる。利用者はローカルの `giteaadmin` だけで、OAuth2 で入った利用者は無いので、「既存の OAuth2 利用者が同名で結び付く」という初版の前提は成り立たない。`giteaadmin` 自体を統合アカウントに結び付け、パスワード認証を止める必要がある。
- **Sources Consulted**: Gitea v1.22.6 の `routers/web/auth/oauth.go`、`services/auth/basic.go`、`cmd/admin_auth_oauth.go`。v1.23.0 と v28.4.0 の `modules/setting/service.go`。v28.4.0 の `routers/web/auth/{oauth.go,auth.go}`、`services/auth/basic.go`、`models/db/collation.go`、`modelmigration/migrations.go`。GitHub Releases の v1.23.0〜v28.4.0、`blog.gitea.com/release-of-28.0.0/`、`docs.gitea.com` の更新手順と DB の準備。ローカル実験(OIDC の初回ログインでのメール一致の結び付け)
- **Findings**:
  - 最新安定版は 28.4.0(2026-11-15)。1.27 の次から番号の `1.` が外れた。公式の更新手順に中間版の経由の要求は無く、28.4.0 の `minDBVersion` は 70(1.5.3)。1.22.6 の DB 版 299 から 357 までが起動時に順に適用される。
  - `ENABLE_PASSWORD_SIGNIN_FORM` は 1.23.0 で入った(#32687)。1.22.6 には無い。28.4.0 でも `[service]` に同名で、既定は `true`。`false` でパスワードのフォームの POST は 403 になる。
  - `ENABLE_BASIC_AUTHENTICATION`(既定 `true`)を `false` にしても、`basic.go` はトークン(個人アクセストークン、OAuth2 アクセストークン、Actions のトークン)を先に確かめるので、トークンでの API と git over HTTP は通る。止まるのはユーザー名とパスワードの認証だけ(1.22.6 も同じ順序)。
  - 28.4.0 には `[service] ENABLE_PASSKEY_AUTHENTICATION`(既定 `true`)がある。OAuth2 の認証ソースが 1 つで、パスワードのフォーム・OpenID・Passkey・SSPI がすべて無効なら、ログイン画面はそのプロバイダへ自動で転送される(1.26.0、#36901)。
  - `ACCOUNT_LINKING = auto`(28.4.0): 自動登録の作成がユーザー名かメールの重複で失敗すると、名前、次に主メールで個人ユーザーを探し、メールの一致(大文字小文字を無視)か `USERNAME` から導いた名前の一致で、その利用者に外部 ID を結び付ける(`createUserInContext`、28.3.0 で照合が加わった)。自動登録の分岐は `DISABLE_REGISTRATION` を見ない。ローカル実験で、`giteaadmin` のメールを IdP のメールに合わせると、初回の OIDC ログインで新しい利用者を作らずに管理者のまま結び付くことを確かめた。
  - OAuth2 の認証ソースの `--admin-group` を空にしておくと、既存の管理者権限は変わらない。
  - `USERNAME` の選択肢(`userid`、`nickname`、`email`、`preferred_username`)と `ACCOUNT_LINKING` の選択肢は 1.22.6 と 28.4.0 で同じ。
  - `/user/link_account_signin` は `ENABLE_PASSWORD_SIGNIN_FORM` を見ず、既存の利用者のパスワードを受け付ける(コードを読んだだけで、実動作は未確認)。
  - 1.22 → 28.4 の注意: MySQL / MariaDB の最低版は 8.0 / 10.4 のまま。28.1.0 でトランザクションが READ COMMITTED になった(MariaDB 11.6.2 以上の error 1020 への対処)。起動時に照合順序を大文字小文字を区別するものへ変えようとする。1.25.0 のマイグレーション 321 が MySQL 系で 3 列を LONGTEXT に変える。1.24.0 で `/etc/gitconfig` を無視する。28.0.0 で `DISABLE_REGISTRATION` の既定が `true`、`[server] DOMAIN` の無視、Git 2.25 以上の必須化、`[security] EGRESS_MODE` の新設(OAuth2 のアバター取得と OpenID 2.0 にだけ効く)、通知の WebSocket 化。マイグレーションの所要時間は公式に記載が無い。
- **Implications**: 認証ソースは作り直さず、id 3 の名前を `keycloak` に変えて使う。`giteaadmin` のメールを運用者の AD の `mail` に合わせ、初回の OIDC ログインでメール一致により結び付ける。Gitea を 28.4.0 に上げ、`ENABLE_PASSWORD_SIGNIN_FORM`・`ENABLE_BASIC_AUTHENTICATION`・`ENABLE_PASSKEY_AUTHENTICATION` を `false` にする。`GITEA_ADMIN_PASSWORD` は不要になる。

### Home Assistant の OIDC 化
- **Context**: 要件 1.3・4.4。HA の owner は Kanidm を介さないローカルアカウント。
- **Sources Consulted**: hass-oidc-auth v1.4.0 の `custom_components/auth_oidc/{config/schema.py,tools/oidc_client.py,provider.py,endpoints/callback.py}`、`docs/{configuration.md,faq.md}`、`hacs.json`、リリース資産。Discussion #67。HA core 2026.3.2 の `homeassistant/auth/providers/homeassistant.py`、`homeassistant/components/config/auth_provider_homeassistant.py`、`homeassistant/scripts/auth.py`、frontend 20260312.0 の `src/panels/config/users/dialog-user-detail.ts`。chart `home-assistant-0.3.49` の `values.yaml` と `templates/`。ローカル実験(結び付けとローカル認証の無効化)
- **Findings**:
  - `auth_oidc` は `client_id` と `discovery_url` が必須で、`client_secret` を省くと public client になる(上流の推奨)。PKCE は既定で有効。callback は `/auth/oidc/callback`。既定は `claims.username = preferred_username`、`claims.groups = groups`、`roles.admin = "admins"`、`features.include_groups_scope = true`、`features.automatic_user_linking = false`。ロールは利用者の初回作成時にだけ適用される。
  - `automatic_user_linking` は username claim と HA のユーザー名の完全一致(大文字小文字を区別)で結び付け、システム生成ユーザーと、既に OIDC が結び付いたユーザーは対象外。上流は一時的な有効化を推奨し、MFA を通らないことと同名による乗っ取りを注意している。
  - リリース資産 `hass-oidc-auth.zip`(103504 B、sha256 `b0d27b8128ccc9bdca9f0962fd5fa44c5c790c34fa6c01851b73a8ac4b43a0fb`。GitHub API の digest と実ファイルの一致を確認)は `custom_components/auth_oidc/` の中身そのもの。ソースの zip は `static/style.css` を含まない。`hacs.json` の最小 HA は 2025.11。
  - FAQ は、リバースプロキシで認証している場合は導入後にその層を外すよう求めている。
  - `homeassistant: auth_providers: []` でローカルのログインを止められる(Discussion #67 の作者の回答。上級者向けで、全端末でログアウトしてから行う)。同じ Discussion に、HA 2026.4.2 で SSO ボタンが消えた、2026.10 で `InvalidProvider` によりログイン画面が壊れたという第三者の報告がある(作者の応答なし)。ローカル実験で、無効化後はローカルのパスワードのログインが成立せず、ローカル由来のリフレッシュトークンが無効になり、長期アクセストークンは有効なままであることを確かめた。
  - HA 2026.3.2 では owner が既存ユーザーのユーザー名を変えられる(UI のユーザー詳細の編集、WebSocket `config/auth_provider/homeassistant/admin_change_username`。owner 以外の管理者は拒否される)。新しい名前は小文字に正規化済みで既存と重複しないことだけが条件。CLI(`hass --script auth`)には無い。`homeassistant` provider が無効だと使えない。
  - chart 0.3.49 の `configuration.forceInit` は、起動のたびに `configuration.yaml` を退避してから、テンプレートを `yq` の `*d` で深くマージする。スカラーはテンプレートが勝つが、既存のキーと配列の要素は消えない(`auth_providers: []` は既存の `auth_providers` の要素を消さない)。
- **Implications**: `auth_oidc` を initContainer で sha256 固定で入れ、Keycloak の public + PKCE クライアント `home-assistant` に固定値の claim `groups=["admins"]` を付ける。owner のユーザー名を AD のアカウント名に変えてから `automatic_user_linking` で結び付け、`kiosk` を削除し、`automatic_user_linking` を外して `auth_providers: []` でローカル認証を止める。`/` の forward-auth は外す(ユーザーの判断)。

### Nextcloud user_oidc 8.13.0 の利用者の引き当て
- **Context**: 要件 4.4。発見 URL を Keycloak に差し替えたあと、既存の `tochi` が同じ利用者になるか。
- **Sources Consulted**: `user_oidc` v8.13.0 の `LoginController`、`ProvisioningService`
- **Findings**: `oc_user_oidc` に行が無い状態で、`mappingUid` から得た uid と同じ uid の既存の利用者(backend `Database`)があると、soft auto provision(既定で有効)がその利用者を引き当てる。`uniqueUid=0` は uid をハッシュしないという設定で、既存の利用者の引き当ての根拠ではない。
- **Implications**: `soft_auto_provision` を無効にしなければ、`preferred_username` = `tochi` で既存の `tochi` になる。

### Cloudflare Access と Terraform provider
- **Sources Consulted**: terraform-provider-cloudflare v5.19.0 の `docs/resources/zero_trust_access_policy.md`、`zero_trust_access_identity_provider.md`(ロックファイルの実バージョンは 5.24.0、制約 `~> 5.19`)
- **Findings**: Access Policy の include に `login_method = { id = <IdP の ID> }` を書ける。汎用 OIDC の IdP は `auth_url` / `token_url` / `certs_url` / `email_claim_name` / `pkce_enabled` を持つ。
- **Implications**: console のポリシーは groups claim ではなく「Keycloak でログインした」ことを条件にする。

### バージョン
- Keycloak: ダウンロードページの最新は 26.8.2。イメージ `quay.io/keycloak/keycloak:26.8.2`、ダイジェスト `sha256:b12c63c23040beff917078db3d32acfefae21383dc96362cd4b47dd7a9e3ec43`(2026-12-08 の pull で確認)。
- terraform-provider-keycloak: 公式(`keycloak/keycloak`)の最新は 5.11.0(2026-11-20)。
- Samba: Proxmox の VM テンプレートが Debian 12 のため 4.17.12-Debian。実験で 4.17.12 の DC を確認済み。

### メールのシステム用アカウントを AD で認証する(実験)
- **Context**: 要件 5.5。`noreply`(VPS の docker-mailserver の通知送信用、現在は passwd-file)と master user `mailmaster`(Nextcloud Mail の代理接続用、現在は `passdb static` + 環境変数 `MASTER_PASSWORD`。k3s の `mailbox` と VPS の両方)を、`uidNumber` を持たない AD のサービスアカウントにする。
- **Sources Consulted**: Dovecot 2.4.2 の文書 [Master users](https://doc.dovecot.org/2.4.2/core/config/auth/master_users.html)・[LDAP](https://doc.dovecot.org/2.4.2/core/config/auth/databases/ldap.html)。docker-mailserver v16.0.0 の `master.cf` と `spoofing.sh`。実験: debian:12 の Samba 4.17.12 の DC(`--use-rfc2307`、LDAPS は Samba の CA を `TLS_REQCERT demand` で検証)、`dovecot/dovecot@sha256:6b9904b2...`(2.4.5、k3s と同じ)、`mailserver/docker-mailserver@sha256:5961d794...`(v16.0.0、同梱の Dovecot 2.4.1、Postfix 3.10.13)。終了後にコンテナ・ネットワーク・自作イメージ・匿名ボリュームを削除済み。
- **Findings**:
  - master 用の passdb を `driver = ldap; master = yes; username_filter = mailmaster; passdb_ldap_bind = yes; passdb_ldap_filter = (&(objectClass=user)(sAMAccountName=%{user})); result_success = continue` にすると、`alice*mailmaster` は mailmaster の AD のパスワードで alice として入れた(`doveadm auth login` と IMAPS)。誤パスワードは `AUTHENTICATIONFAILED`、存在しない利用者と `noreply*mailmaster` は `AUTHORIZATIONFAILED`、`mailmaster`・`noreply`・`mail-ldap-search` 単独のログインは `uidNumber` の条件で拒否された。利用者の通常ログインは変わらず成立した。
  - `result_success = continue` の続きの `passdb ldap`(bind 方式)は、代理先の利用者を検索するだけで bind しない。2.4 の文書は、LDAP で continue が働くのは `passdb_ldap_bind = yes` のときだけとしている。
  - 名前付きの ldap passdb で短い名前の `bind` を書くと `Unknown setting: bind ... Did you mean passdb_ldap_bind?` で起動に失敗する。
  - k3s の `passdb static { password = {CRYPT}* }` を残すと、master の continue 先で static が照合を省いて成功するが、`userdb ldap` が `user not found from any userdbs` で拒否する。
  - docker-mailserver で passwd-file の `passdb noreply` を `passdb noreply-ldap`(`passdb_ldap_bind = yes`、`passdb_ldap_filter = (&(objectClass=user)(sAMAccountName=%{user | username}))`、`username_filter = noreply@fickledev.com`、`result_failure = return-fail`)にすると、465 と 587 で `noreply@fickledev.com` の AUTH から送信(`250 2.0.0 queued`)まで通った。`alice*mailmaster` と `alice` の AUTH も通り、誤パスワードは `535 5.7.8`。
  - `user-patches.sh` を撤去した構成では、既定の `passdb ldap` が先に並ぶ。否定の `username_filter = !noreply@fickledev.com` を付けないと、`noreply` の成功で 1 件、誤パスワードで 2 件が `fail2ban-regex` の失敗に一致した。付けると成功で 0 件、誤パスワードで 1 件。
  - `SPOOF_PROTECTION` は未設定(既定 0)で、`spoofing.sh` が送信者とログイン名の照合を外す。`noreply@fickledev.com*mailmaster` の AUTH も成功するが、照合が無いので master にとって新しい権限ではない。
  - DC が接続を拒否すると、k3s の Dovecot は `NO [UNAVAILABLE] Temporary authentication failure`、docker-mailserver の submission は `535 5.7.8`(直後の 1 回だけ `454 4.7.0`)。DC が応答しないと submission は 10 秒で `454 4.7.0`、IMAP は約 180 秒で切断。DC が戻ると自動で再接続した。`fail2ban-regex` の一致は 0 件。
  - docker-mailserver は `docker restart` では `local.conf` を作り直さない。
- **Implications**: 両方とも AD のサービスアカウントで成立する。VPS の既定の `passdb ldap` に否定の `username_filter` が要る。DC の停止中は通知メールと Nextcloud Mail が止まる。

### Proxmox VE の OIDC realm とシステム用アカウント(実機の読み取り)
- **Context**: 要件 4.7・4.8・9。
- **Sources Consulted**: n100 の PVE 9.3.1(libpve-access-control 9.2.4)の `/usr/share/perl5/PVE/Auth/OpenId.pm`、`PVE/API2/OpenId.pm`、`PVE/API2/{AccessControl,User,Domains,Group,ACL}.pm`、`PVE/Auth/PVE.pm`、`PVE/AccessControl.pm`、`PVE/RPCEnvironment.pm`、`/usr/share/pve-manager/js/pvemanagerlib.js`、`man pveum`(pve-docs の chapter-pveum と同じ文書)。両ノードの `pvecm status`・`pveum realm/user/acl/role list`・`pveum user token list`、`/etc/pve/priv/shadow.cfg` の該当行の件数(値は出していない)、`pveproxy` のアクセスログ(2026-12-02〜12-09)。bpg/terraform-provider-proxmox v0.111.1 の `docs/resources`。
- **Findings**:
  - n100 と hp-z440 は同じクラスタ `cluster0`(2 ノード)で、`/etc/pve` を共有する。realm は `pam` と `pve` だけで、`/etc/pve/domains.cfg` は無い。
  - OIDC realm の項目は `issuer-url`・`client-id`(必須)、`client-key`、`autocreate`(既定 0)、`username-claim`(既定 `sub`、作成後は変えられない)、`groups-claim`、`groups-autocreate`、`groups-overwrite`、`prompt`、`scopes`(既定 `email profile`)、`acr-values`、`audiences`、`query-userinfo`(既定 1)、`default`、`comment`。`tfa` は無い。
  - ユーザー ID は `<username-claim の値>@<realm>`。claim 名は任意で、`preferred_username` を使える。PVE の文書は、Keycloak で利用者が自分のユーザー名を変えられないようにすることを求めている。
  - autocreate で作られるユーザーに ACL は付かない。`groups-claim` の各値は `<値>-<realm>` の PVE のグループに写り、存在しないグループは無視される。`groups-overwrite = 1` はログインのたびに所属を claim の内容で置き換える。
  - OIDC のコールバックは認可コードの検証の後にそのままチケットを発行し、PVE の TFA を通らない。`acr-values` は要求に付くだけで、返された `acr` は検査されない(Perl 側の呼び出しから読んだ。Rust 実装 `PVE::RS::OpenId` は読んでいない)。
  - GUI が送る redirect URL は `location.origin`(`pvemanagerlib.js`)。
  - ユーザーは `ansible@pve`(パスワードあり、トークン `ansible`、`/` に `Administrator`)、`terraform@pve`(パスワードあり、トークン `terraform` privsep=0、ACL 3 件)、`root@pam`(トークン `ansible`・`terraform`)。アクセスログに `ansible@pve`・`terraform@pve` の記録は無い。hp-z440 の `root@pam` のアクセスはすべて k3s-agent-z440(`192.168.1.152`、Home Assistant の Pod のノード)から来ている。
  - pve realm のパスワードだけを消す API・CLI は無い(`change_password` は 8〜64 文字の値が必須、`update_user` に password は無い。shadow のエントリを消すのはユーザーの削除だけ)。ユーザーを削除するとトークンとユーザー宛ての ACL も消える。
  - role `TerraformProvisioner` は `Realm.Allocate`・`Group.Allocate`・`Permissions.Modify`・`User.Modify`・`Realm.AllocateUser` を持たない。realm の作成は `/access/realm` の `Realm.Allocate`、グループは `Group.Allocate`、ACL は対象のパスの `Permissions.Modify`(か付与するロールの全特権)を要求する。`root@pam` は権限の検査を通らない。
  - bpg/proxmox 0.111.1 には `proxmox_realm_openid`・`proxmox_acl`・`proxmox_user_token`・`proxmox_virtual_environment_user`・`proxmox_virtual_environment_group` がある。リポジトリの `terraform/` は VM と LXC しか管理しておらず、`terraform@pve`・`ansible@pve` はコードのどこにも宣言されていない。
- **Implications**: realm・グループ・ACL は Terraform のトークンの権限では作れないので、ノードの root の SSH で `pveum` を使う Ansible role にする。`terraform@pve` のパスワードの撤去は、ユーザーの作り直し(トークンの秘密が変わる)になる。

### Home Assistant 2026.3.2 の `proxmoxve`
- **Sources Consulted**: home-assistant/core のタグ 2026.3.2 の `homeassistant/components/proxmoxve/{manifest.json,config_flow.py,coordinator.py,__init__.py}`、タグ 2026.3.4〜2026.12.0 の `config_flow.py`、home-assistant.io の `source/_integrations/proxmoxve.markdown`。稼働中の Pod の `core.config_entries`(キー名と非機微な値だけ)。
- **Findings**: 2026.3.2 は config flow で、`ProxmoxAPI(host, port, user=..., password=..., verify_ssl=...)` とパスワードだけを渡し、API トークンに対応していない。トークンの入力は 2026.4.0 で入った(2026.3.4 には無い)。稼働中の config entry は `host = 192.168.1.2`、`port = 8006`、`username = root`、`realm = pam`、`verify_ssl = False` と password。
- **Implications**: 要件 9.1 は HA 2026.3.2 のままでは満たせない。

### ArgoCD v2.12.1 の `admin.enabled`
- **Sources Consulted**: argo-cd v2.12.1 の `docs/operator-manual/user-management/index.md`、`docs/operator-manual/argocd-cm.yaml`、`docs/faq.md`、`util/settings/accounts.go`、`util/settings/settings.go`、`util/session/sessionmanager.go`。argo-helm `argo-cd-7.4.4` の `charts/argo-cd/values.yaml`。稼働中の `argocd-cm`・`argocd-secret` のキー名。
- **Findings**: `argocd-cm` の `admin.enabled: "false"` で `admin` が無効になり、パスワードのログインは `Account admin is disabled` で拒否され、`admin` のトークンも検証で拒否される。無効な間は `argocd-initial-admin-secret` を作らない。chart 7.4.4 は `configs.cm."admin.enabled"`(既定 `true`)で値を描画する。稼働中の `argocd-cm` は Helm(k3s の HelmChart `argocd`)の管理で、`argocd-secret` に `admin.tokens` は無い。
- **Implications**: `ansible/roles/argocd/templates/argocd-helmchart.yaml.j2` の `configs.cm` に足す。Keycloak が止まったときの操作は kubeconfig と `kubectl` になる。

## Architecture Pattern Evaluation

| Option | Description | Strengths | Risks / Limitations | Notes |
|--------|-------------|-----------|---------------------|-------|
| Samba AD DC を Proxmox VM に置く | `terraform/locals.tf` の `vms` に 1 台足し、Ansible role で構成する | nas・gitea と同じ作り方。DC が要求する xattr・特権・固定アドレス・DNS/Kerberos のポートを素直に満たす | VM 1 台分の資源 | 採用 |
| Samba AD DC を k3s に置く | StatefulSet + hostNetwork 等 | GitOps に揃う | 特権コンテナ、固定 IP、53/88/389/445/636 等の公開、sysvol の xattr が要る。k3s の障害で認証が全滅する | 不採用 |
| Samba AD DC を LXC に置く | gitea・pbs と同じ LXC | 軽い | 非特権 LXC では `security.*` xattr を書けず、特権 LXC はホストとの分離が弱い | 不採用 |
| Keycloak を k3s に置く | gitops-apps に `apps/keycloak` | 既存の Traefik・cloudflared・CNPG・Infisical Operator に乗る。Kanidm と同じ置き場 | k3s の障害で OIDC が止まる(Kanidm と同じ) | 採用 |
| Keycloak の宣言を Terraform で | `terraform-keycloak/`(公式 provider) | `terraform-kanidm/` と同じ形。冪等 | provider の追従 | 採用 |
| Keycloak の宣言を Ansible(community.general の keycloak_* )で | collection 同梱 | 追加の provider 不要 | 認証フローの宣言が弱い。既存の IdP 宣言の形から外れる | 不採用 |

## Design Decisions

### Decision: 利用者の印は `uidNumber`
- **Context**: Samba AD には利用者とサービスアカウント(Keycloak の bind 用、メールの検索用)が同居する。要件 4.5 によりグループで連携先ごとの認可は持たない。
- **Alternatives Considered**:
  1. グループ(例: 利用者グループ)で区別する
  2. OU で区別する(検索ベースを分ける)
  3. 属性 `uidNumber` の有無で区別する
- **Selected Approach**: 3。利用者は必ず `uidNumber` を持ち、サービスアカウントは持たない。
- **Rationale**: winbind はグループか属性でしか利用者を絞れず、OU では絞れない。`idmap_ad` は `uidNumber` の無いアカウントを解決しないので、NAS では設定なしで効く。Keycloak・Dovecot・Postfix はフィルタに同じ条件を書くだけで済む。
- **Trade-offs**: 利用者を作るときに `uidNumber` を付け忘れると、その利用者はどこにも入れない(安全側に倒れる)。

### Decision: MFA は realm 全体
- **Context**: 要件 4.6 は forward-auth と console に MFA を求める。
- **Alternatives Considered**:
  1. 2 クライアントだけ browser flow を差し替える
  2. realm の browser flow を MFA 必須にする
- **Selected Approach**: 2。Passkey か、パスワード + 第 2 要素(WebAuthn か OTP)。
- **Rationale**: Kanidm の現状は `idm_all_persons` の既定が `mfa` で、MFA はアカウント単位にかかっている。クライアント単位の差し替えは、別のクライアントで先にパスワードだけで作った SSO セッションを、フローの Cookie 判定が引き継ぐ形になり、差し替えの意味が薄れる。
- **Trade-offs**: Nextcloud・Gitea・ArgoCD・hermes の Web ログインでも第 2 要素が要る(Kanidm と同じ)。

### Decision: 書き戻しのための権限は `CN=Users` の user オブジェクトに限る
- **Context**: Keycloak の bind 用アカウントは、パスワードの置換と、その後の `pwdLastSet` / `userAccountControl` を含む属性の書き込みを行う。
- **Selected Approach**: `CN=Users` に継承専用で、user クラスのオブジェクトに対する Reset Password(拡張権)と Write Property(全属性)を与える。Domain Admins には入れない。
- **Rationale**: 実験で、これより狭い権限では書き戻しが失敗した。継承先を user クラスに限ることで、グループや DC 自身のオブジェクトには及ばない。
- **Trade-offs**: bind 用アカウントのパスワードが漏れると、全利用者のパスワードを書き換えられる。値は Infisical だけに置き、Keycloak の Pod と DC の Ansible 実行時にしか渡さない。

### Decision: DC の LDAPS 証明書は Let's Encrypt(DNS-01)
- **Context**: Keycloak(k3s)、VPS の docker-mailserver、k3s の Dovecot が LDAPS で DC に接続する。既存の `ldap.conf`(両メール基盤)はシステムの CA バンドルを使う。
- **Alternatives Considered**:
  1. Samba の自己署名 CA を各クライアントへ配る
  2. 公開 CA の証明書を DC で取得する
- **Selected Approach**: 2。DC 上の certbot(Debian パッケージ、`python3-certbot-dns-cloudflare`)で `dc1.ad.fickledev.com` の証明書を取り、Cloudflare の DNS-01 は既存の `CLOUDFLARE_DNS01_API_TOKEN` を使う。
- **Rationale**: 自己署名 CA は DC を作り直すたびに変わり、gitops-apps と VPS に手で配り直す必要がある(要件 8.4 の再現性に反する)。公開 CA なら既存の `ldap.conf` をそのまま使え、Keycloak にも truststore が要らない。
- **Trade-offs**: DC が Cloudflare の DNS を書き換えられるトークンを持つ(VPS と同じトークン)。

### Decision: 旧パスワードの猶予を 0 にする
- **Context**: 要件 6.2。
- **Selected Approach**: DC の `smb.conf` に `old password allowed period = 0`。
- **Rationale**: 既定の 60 分では、変更後も旧パスワードで NTLM と LDAP bind が通ることを実験で確認した。

### Decision: Keycloak の管理主体はサービスクライアント
- **Context**: 要件 1.3・1.5。Keycloak の master realm に人のアカウントを置かない。
- **Selected Approach**: Keycloak の起動時ブートストラップで、master realm に管理用のサービスクライアント(client credentials)だけを作る(`KC_BOOTSTRAP_ADMIN_CLIENT_ID` / `KC_BOOTSTRAP_ADMIN_CLIENT_SECRET`)。Terraform はこのクライアントで認証する。人の管理者は、`fickledev` realm の利用者(Samba AD から federation)に `realm-management` の `realm-admin` を与えて、`/admin/fickledev/console` を使う。
- **Rationale**: `terraform-kanidm` のブートストラップ用サービスアカウントと同じ位置づけ。人のアカウントは AD だけに持つ。

### Decision: Keycloak の DB は既存の `postgres-cluster`
- **Selected Approach**: CNPG の `Database` リソースで `keycloak` を作り、所有ロールは `postgres-cluster` の `managed.roles` で Infisical の値から宣言する。
- **Rationale**: `postgres-cluster` は Garage への継続的な退避を既に持つ。Keycloak の DB には、AD から取り込んだ利用者の写しのほかに、Passkey・OTP の資格情報とセッションが入る。新しい CNPG クラスタを作ると、退避も別に組む必要がある。

## Risks & Mitigations
- DC の停止でメールと OIDC の認証が止まる — Kanidm と同じ単一障害点。VM は PBS の退避対象に加える(`pbs_backup_targets`)。
- bind 用アカウントの権限が広い — 権限の継承先を `CN=Users` の user オブジェクトに限る。値は Infisical だけに置く。
- 利用者に `givenName` / `sn` / `mail` / `uidNumber` が欠けると、Keycloak・メールのいずれかで入れない — 利用者を作る手順で 4 属性を必須にする。
- Samba の既定の最長パスワード有効期間(42 日)で、パスワードが期限切れになる — `samba-tool domain passwordsettings set --max-pwd-age=0` で Kanidm と同じ「期限なし」にする。
- OPNsense の domain override(手作業)が失われると、AD のドメインが解決できない — Gatus の DNS 監視を置き換えて検知する。

### Infisical の `prod` のキー(2026-12-09、キー名だけを取得。全 102 キー)
- 本 spec に関係する実在のキー: `GITEA_ADMIN_PASSWORD`、`KANIDM_ADMIN_PASSWORD`、`KANIDM_OIDC_DEV_PLATFORM_SERVICES_CLIENT_SECRET`、`KANIDM_OIDC_DEV_PLATFORM_WORKSPACE_CLIENT_SECRET`、`KANIDM_OIDC_FORWARD_AUTH_CLIENT_SECRET`、`KANIDM_OIDC_GITEA_CLIENT_SECRET`、`MAIL_LDAP_SEARCH_PASSWORD`、`NAS_SMB_SYNC_KANIDM_TOKEN`、`NEXTCLOUD_OIDC_CLIENT_SECRET`、`NEXTCLOUD_SMB_PASSWORD`、`NEXTCLOUD_SMB_USER`、`TF_VAR_kanidm_oidc_guacamole_client_secret`、`TF_VAR_kanidm_token`、`CLOUDFLARE_DNS01_API_TOKEN`、`NEXTCLOUD_MAIL_SMTP_SALT`、`NEXTCLOUD_MAIL_SMTP_PASSWORD`、`MAIL_MASTER_PASSWORD`、`TF_VAR_proxmox_api_token_id`、`PROXMOX_API_TOKEN_ID`。
- design の Data Contracts の新設のキー(`SAMBA_AD_ADMIN_PASSWORD`、`TF_VAR_keycloak_ldap_bind_password`、`TF_VAR_keycloak_client_secret`、`KEYCLOAK_DB_PASSWORD`、`TF_VAR_oidc_*_client_secret`)は未登録。
- dev-platform 系と Guacamole のキーは Out of scope なので撤去しない。`KANIDM_ADMIN_PASSWORD` は Kanidm の `admin` のパスワードで、Kanidm にだけ使うので撤去する。

## 未確認事項
- Kanidm の `tochi` の `uidnumber`・`mail`・所属。
- OPNsense の Unbound の設定本体(override の一覧は名前解決の結果から読んだだけ)。
- ArgoCD の `repo-gitops-apps` が使う `giteaadmin` の資格情報がトークンか。 値の形式は Gitea のアクセストークンと同じ 40 桁の 16 進数。トークンとして `GET /api/v1/user` に渡すと 403(無効なトークンなら 401)で、スコープ付きの有効なトークンである可能性が高いが確定していない。
- gitea の LXC の MariaDB と git の版。28.4.0 へのマイグレーションの所要時間。
- `gitea.fickledev.com` の経路のリバースプロキシが WebSocket(`/-/ws`)の Upgrade を中継するか。
- HA の PVC 上の `configuration.yaml` に `homeassistant.auth_providers` があるか。
- Gitea の `/user/link_account_signin` がパスワードを受け付けるかの実動作。
- 確認済み(2026-12-09、Infisical の値を候補と照合し値は出力していない): Terraform の `TF_VAR_proxmox_api_token_id` は `terraform@pve!terraform`(`TF_VAR_proxmox_auth_method = token`)、Ansible の `PROXMOX_API_USER` / `PROXMOX_API_TOKEN_ID` は `root@pam` / `root@pam!ansible`。`root@pam!terraform` はどこからも使われていない。`terraform@pve` を作り直すとトークンが消えるため、作り直し後に `TF_VAR_proxmox_api_token_secret` を新しいトークンの値に更新する。
- PVE のノードから `https://id.fickledev.com` への到達。
- 要件 9.1 の切り替えの方法(未決): HA 2026.3.2 は API トークンに非対応で、トークンは 2026.4.0 以上で使える。HA の更新の要否と、トークンを持たせる PVE のユーザーと権限。
- PVE の OIDC 実装が PKCE を使うか(Rust 実装を読んでいない)。
- Nextcloud が、DC の停止中に送れなかった通知メールを再送するか。
- fail2ban の実際の BAN の動作(`noreply` の構成は `fail2ban-regex` で数え方を確かめただけ)。

## References
- [Proxmox VE User Management](https://pve.proxmox.com/pve-docs/chapter-pveum.html) — OpenID Connect realm、Groups mapping
- [bpg/terraform-provider-proxmox v0.111.1 docs/resources](https://github.com/bpg/terraform-provider-proxmox/tree/v0.111.1/docs/resources)
- [Home Assistant core 2026.3.2 proxmoxve](https://github.com/home-assistant/core/tree/2026.3.2/homeassistant/components/proxmoxve)
- [Argo CD v2.12.1 user management](https://github.com/argoproj/argo-cd/blob/v2.12.1/docs/operator-manual/user-management/index.md)、[accounts.go](https://github.com/argoproj/argo-cd/blob/v2.12.1/util/settings/accounts.go)、[sessionmanager.go](https://github.com/argoproj/argo-cd/blob/v2.12.1/util/session/sessionmanager.go)
- [argo-helm argo-cd-7.4.4 values.yaml](https://github.com/argoproj/argo-helm/blob/argo-cd-7.4.4/charts/argo-cd/values.yaml)
- [Keycloak downloads](https://www.keycloak.org/downloads) — 26.8.2
- [Keycloak Server Administration Guide](https://www.keycloak.org/docs/latest/server_admin/index.html) — Passkeys、Conditional flows、LDAP の Import Users
- [MSADUserAccountControlStorageMapper.java @26.8.2](https://github.com/keycloak/keycloak/blob/26.8.2/federation/ldap/src/main/java/org/keycloak/storage/ldap/mappers/msad/MSADUserAccountControlStorageMapper.java) — パスワード更新後の `pwdLastSet` / `userAccountControl` の書き込み
- [terraform-provider-keycloak v5.11.0 docs](https://github.com/keycloak/terraform-provider-keycloak/tree/v5.11.0/docs/resources) — `realm` / `openid_client` / `ldap_user_federation`
- [docker-mailserver v16.0.0 auth-ldap.conf.ext](https://github.com/docker-mailserver/docker-mailserver/blob/v16.0.0/target/dovecot/auth-ldap.conf.ext)、[ldap.sh](https://github.com/docker-mailserver/docker-mailserver/blob/v16.0.0/target/scripts/startup/setup.d/ldap.sh)、[LDAP provisioner docs](https://github.com/docker-mailserver/docker-mailserver/blob/v16.0.0/docs/content/config/account-management/provisioner/ldap.md)
- [Gitea v1.22.6 app.example.ini](https://github.com/go-gitea/gitea/blob/v1.22.6/custom/conf/app.example.ini)、[oauth.go](https://github.com/go-gitea/gitea/blob/v1.22.6/routers/web/auth/oauth.go)、[basic.go](https://github.com/go-gitea/gitea/blob/v1.22.6/services/auth/basic.go)、[admin_auth_oauth.go](https://github.com/go-gitea/gitea/blob/v1.22.6/cmd/admin_auth_oauth.go)
- [Gitea v1.23.0 service.go](https://github.com/go-gitea/gitea/blob/v1.23.0/modules/setting/service.go) — `ENABLE_PASSWORD_SIGNIN_FORM`
- [Gitea v28.4.0](https://github.com/go-gitea/gitea/releases/tag/v28.4.0)、[service.go](https://github.com/go-gitea/gitea/blob/v28.4.0/modules/setting/service.go)、[auth.go](https://github.com/go-gitea/gitea/blob/v28.4.0/routers/web/auth/auth.go)、[basic.go](https://github.com/go-gitea/gitea/blob/v28.4.0/services/auth/basic.go)、[Release of 28.0.0](https://blog.gitea.com/release-of-28.0.0/)、[Upgrade from an old Gitea](https://docs.gitea.com/installation/upgrade-from-gitea)、[Database preparation](https://docs.gitea.com/installation/database-prep)
- [hass-oidc-auth v1.4.0](https://github.com/christiaangoossens/hass-oidc-auth/tree/v1.4.0)、[faq.md](https://github.com/christiaangoossens/hass-oidc-auth/blob/v1.4.0/docs/faq.md)、[configuration.md](https://github.com/christiaangoossens/hass-oidc-auth/blob/v1.4.0/docs/configuration.md)、[Discussion #67](https://github.com/christiaangoossens/hass-oidc-auth/discussions/67)
- [Home Assistant core 2026.3.2 auth providers](https://github.com/home-assistant/core/tree/2026.3.2/homeassistant/auth/providers)、[auth_provider_homeassistant.py](https://github.com/home-assistant/core/blob/2026.3.2/homeassistant/components/config/auth_provider_homeassistant.py)
- [pajikos/home-assistant-helm-chart 0.3.49](https://github.com/pajikos/home-assistant-helm-chart/tree/home-assistant-0.3.49/charts/home-assistant)
- [user_oidc v8.13.0](https://github.com/nextcloud/user_oidc/tree/v8.13.0) — `LoginController`、`ProvisioningService`
- [terraform-provider-cloudflare v5.19.0 zero_trust_access_policy](https://github.com/cloudflare/terraform-provider-cloudflare/blob/v5.19.0/docs/resources/zero_trust_access_policy.md)
- [Dovecot Config File Syntax (2.4)](https://doc.dovecot.org/main/core/settings/syntax.html)
