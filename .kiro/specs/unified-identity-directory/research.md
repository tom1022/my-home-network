# Research & Design Decisions

## Summary
- **Feature**: `unified-identity-directory`
- **Discovery Scope**: Complex Integration(新しい認証基盤 2 つの構築と、既存の連携の移し替え、Home Assistant のローカルアカウントの結び付け)
- **Key Findings**:
  - Keycloak 26.8.2 の LDAP federation(vendor AD、WRITABLE)は、Samba AD(4.17.12 と 4.22.11 の両方)へパスワードを書き戻せる。管理者によるリセットと、利用者自身による変更(required action 経由)の両方で、書き戻し後に LDAPS bind・SMB(NTLM)・Kerberos・OIDC のすべてが新しいパスワードだけを受け付けた。ただし bind に使うサービスアカウントに「Reset Password」の拡張権と、利用者オブジェクトの全属性への書き込み権が要る。また Samba 既定の `old password allowed period = 60` のままでは、変更後 60 分間は旧パスワードでも NTLM と LDAP bind が通る
  - docker-mailserver v16.0.0 は Samba AD を相手にしても、既定の `auth-ldap.conf.ext` を空にする `user-patches.sh` が要らない。公式の上書き経路 `dovecot.cf`(→ `local.conf`)で、既定の `passdb ldap` に `bind = yes` を足し、`fields` の `user` と `password` の 2 値を上書きすれば、認証が成立し、エラーも出ない
  - 「利用者」と「サービスアカウント」の区別は、グループではなく RFC2307 の `uidNumber` 属性の有無で付けられる。Keycloak の `customUserSearchFilter`、Dovecot / Postfix のフィルタ、NAS の winbind(`idmap_ad`)のすべてで同じ規則が効くことを実験で確かめた

## Research Log

### 現行構成(コードベース上で確認できる範囲)
- **Context**: 初版は、origin/main より 60 コミット以上古い作業ツリーを前提に書かれていた。改訂では、本リポジトリの origin/main と gitops-apps の `main`(`5cf1feb`)を読み直し、実機の読み取り調査(2026-12-09)の結果を加えた。
- **Sources Consulted**: `terraform-kanidm/*.tf`、`terraform/cloudflare_zero_trust.tf`、`terraform/cloudflare_dns.tf`、`ansible/roles/{mailserver,kanidm_unixd,nas,argocd,console_proxy,vps_proxy}`、`ansible/inventory/{group_vars/console,host_vars/{nas,vps}}`、`gitops-apps/apps/{kanidm,mailbox,oauth2-proxy,nextcloud,hermes-agent,coredns-custom,common,postgres}`
- **Findings**:
  - Kanidm に依存する連携は、OIDC 5 件(argocd、nextcloud、hermes-dashboard、forward-auth、Cloudflare Access 用の `guacamole`)、LDAPS 2 件(VPS の docker-mailserver、k3s の `mailbox` の Dovecot)、POSIX 1 件(NAS の `kanidm_unixd`)。dev-platform 系の 3 クライアントは対象外。
  - すべての OIDC クライアントの `scope_map` は `idm_all_persons` に結ばれ、グループで絞っているのは ArgoCD の RBAC(`argocd_admins` → `role:admin`)と Cloudflare Access のポリシー(`console_access` / `guacamole_access` の groups claim)だけ。
  - `terraform-kanidm/mail.tf` のコメントによると、Kanidm ドメインの既定(`idm_all_persons` 経由)は `credential_type_minimum = mfa`。forward-auth・console の MFA はアカウントポリシーで、クライアント単位ではなくアカウント単位にかかっている。
  - oauth2-proxy は `--oidc-email-claim=preferred_username` と `--insecure-oidc-allow-unverified-email` を、Kanidm の利用者が `mail` 属性を持たないことへの回避として使っている。Cloudflare Access の IdP も同じ理由で `email_claim_name = "preferred_username"`。
  - Nextcloud は `user_oidc` で `--mapping-uid=preferred_username --unique-uid=0`、`disable_account_creation=true`。uid は `preferred_username` の値そのもの。
  - k3s の Dovecot は `userdb static` で、メールボックスの位置を `%{user | username | lower}`(宛先アドレスのローカル部またはログイン名)から作っている。アドレスと利用者の対応は「ローカル部 = アカウント名」という運用上の約束に依っている。
  - NAS の SMB は spec `nas-smb-kanidm-auth` の実装済み(NAS に適用済み): `ansible/roles/nas/tasks/smb_kanidm_sync.yml`、`files/nas-smb-sync.py`、`nas-smb-sync` の service と timer(15 分ごと、`OnFailure=notify-failure@%n.service`。そのために `nas.yml` が `systemd_failure_notify` を置く)、`terraform-kanidm/nas.tf` の `nas_smb_sync`(`idm_radius_servers` 所属)、Infisical の `NAS_SMB_SYNC_KANIDM_TOKEN`、`vault.yml.example` の `vault_nas_smb_sync_kanidm_token`、CI の ruff の対象と `scripts/test_nas_smb_sync.py`。`smb.conf` は `force user` / `force group = nextcloud` で `valid users` を持たない。tdbsam の登録は `nextcloud` と `tochi`(同期ジョブが登録)。NFS は `all_squash` で同じ `nextcloud` に潰す。
  - Cloudflare の `*.fickledev.com` はトンネル経由で Traefik へ向いているが、このワイルドカードは dev-platform のワークスペース用として宣言されている。
- **Implications**(続く「実機の読み取り調査」も参照): グループで絞っている 2 箇所は、要件 4.5 によりグループを外す。MFA はアカウント単位の現状に合わせる。メールのアドレス解決は Samba AD の `mail` 属性で引くようにして、ローカル部の約束に依らない形にする。

### 実機の読み取り調査(2026-12-09)
- **Context**: 初版の前提を実機で確かめた。稼働中の構成を読んだだけで、変更はしていない。
- **Findings**:
  - NAS: Kanidm の人間の利用者のファイル・ホームは無い。ローカル管理者 `tochi`(uid 1001、`sudo` 所属、Ansible の接続ユーザー)があり、AD に作る `tochi` と同名になる。`nextcloud` の SMB 資格情報の消費者は無い(k3s の Nextcloud は NFS 経由で SMB を使わない。`smbstatus` は 0 件)。
  - Nextcloud 35.0.2、`user_oidc` 8.13.0: 利用者は `tochi`(backend `Database`、admin)だけで、`oc_user_oidc` は 0 行。`mappingUid=preferred_username`、`uniqueUid=0`、`soft_auto_provision` は既定(有効)。gitops-apps の `configure.sh` の `KEEP_APPS` は `user_oidc:8.11.0` で、稼働中の 8.13.0 とずれている。
  - Home Assistant 2026.3.2(chart `pajikos/home-assistant` 0.3.49、`apps/home-assistant`): ローカルアカウントは owner(ユーザー名はメールアドレス形式)、`kiosk`(system-users)、システム生成の `Home Assistant Content`。`/` は forward-auth の後ろで、HA 自身のログインも求める(二重)。`/api` は `local-whitelist` だけ。Service が LoadBalancer で `172.16.0.150`〜`152:8080` に直接公開され、forward-auth を通らない経路がある。
  - garage-webui 1.1.0: ローカルアカウントは無い(forward-auth だけ)。
  - 名前解決(`192.168.1.1` への問い合わせ): `ldaps.kanidm.fickledev.com` → `192.168.1.151`(host override)。`ad.fickledev.com` の Query Forwarding は未設定で、`dc1.ad.fickledev.com` は公開 DNS の `*.fickledev.com` ワイルドカード(Cloudflare)に解決される。k3s の 3 ノードと NAS は `192.168.1.1` を参照する。53 番は AdGuard Home(upstream は `127.0.0.1:5353` だけ、rewrites と user_rules は空)、OPNsense の Unbound は 5353(再帰、転送なし、DNSSEC 有効)。CoreDNS の `coredns-custom` が `mailbox` のために `ldaps.kanidm.fickledev.com` を kanidm の Service に固定している。VPS は tailscale の DNS(`100.100.100.100`、Resolver `192.168.1.1`)と `/etc/hosts` の固定を使う。
- **Implications**:
  - NAS の同期ジョブ一式は Kanidm のためだけにある構成なので撤去する(残すと 7.4 を満たさない)。ただし現 NAS はこの同期ジョブと `kanidm_unixd` で Kanidm に依存しているので、撤去は NAS が Gen10(TrueNAS)へ移行した後になる(NAS の AD 連携は Gen10 の NAS の spec が扱う)。
  - Nextcloud の `tochi` が同じ利用者になる根拠は soft auto provision であり、`uniqueUid` ではない(下の「Nextcloud user_oidc 8.13.0」)。
  - ワイルドカードがあるため、OPNsense の転送を通らない経路では DC の名前が誤って解決される。CoreDNS と VPS の `/etc/hosts` で固定し、Gatus は応答の値で判定する。

### Keycloak → Samba AD のパスワード書き戻し(実験)
- **Context**: 要件 6 の成否を決める最重要の前提。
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

### Home Assistant の OIDC 化
- **Context**: 要件 1.3・4.4。HA の owner は Kanidm を介さないローカルアカウント。
- **Sources Consulted**: hass-oidc-auth v1.4.0 の `custom_components/auth_oidc/{config/schema.py,tools/oidc_client.py,provider.py,endpoints/callback.py}`、`docs/{configuration.md,faq.md}`、`hacs.json`、リリース資産。Discussion #67。HA core 2026.12.1 の `homeassistant/auth/providers/homeassistant.py`、`homeassistant/components/config/auth_provider_homeassistant.py`、`homeassistant/scripts/auth.py`、frontend 20260312.0 の `src/panels/config/users/dialog-user-detail.ts`。chart `home-assistant-0.3.95` と `home-assistant-0.3.49` の `values.yaml` と `templates/`。ローカル実験(結び付けとローカル認証の無効化)
- **Findings**:
  - `auth_oidc` は `client_id` と `discovery_url` が必須で、`client_secret` を省くと public client になる(上流の推奨)。PKCE は既定で有効。callback は `/auth/oidc/callback`。既定は `claims.username = preferred_username`、`claims.groups = groups`、`roles.admin = "admins"`、`features.include_groups_scope = true`、`features.automatic_user_linking = false`。ロールは利用者の初回作成時にだけ適用される。
  - `automatic_user_linking` は username claim と HA のユーザー名の完全一致(大文字小文字を区別)で結び付け、システム生成ユーザーと、既に OIDC が結び付いたユーザーは対象外。上流は一時的な有効化を推奨し、MFA を通らないことと同名による乗っ取りを注意している。
  - リリース資産 `hass-oidc-auth.zip`(103504 B、sha256 `b0d27b8128ccc9bdca9f0962fd5fa44c5c790c34fa6c01851b73a8ac4b43a0fb`。GitHub API の digest と実ファイルの一致を確認)は `custom_components/auth_oidc/` の中身そのもの。ソースの zip は `static/style.css` を含まない。`hacs.json` の最小 HA は 2025.11。
  - `features.require_existing_user` の既定は false(`provider.py` L110・L394、`config/ui_flow.py` L92)。結び付く既存ユーザーが無い OIDC の利用者がログインすると、HA は新しいユーザーを作り、ロールは `groups` の claim から決まる(`tools/oidc_client.py` L692〜700)。そのため検証用の `idtest` も HA に入れる。
  - FAQ は、リバースプロキシで認証している場合は導入後にその層を外すよう求めている。
  - `homeassistant: auth_providers: []` でローカルのログインを止められる(Discussion #67 の作者の回答。上級者向けで、全端末でログアウトしてから行う)。同じ Discussion に、HA 2026.4.2 で SSO ボタンが消えた、2026.10 で `InvalidProvider` によりログイン画面が壊れたという第三者の報告がある(作者の応答なし)。ローカル実験で、無効化後はローカルのパスワードのログインが成立せず、ローカル由来のリフレッシュトークンが無効になり、長期アクセストークンは有効なままであることを確かめた。
  - HA 2026.12.1 では owner が WebSocket `config/auth_provider/homeassistant/admin_change_username`(UI ではユーザー詳細の owner 専用の編集ボタン)で既存ユーザーのユーザー名を変えられる。条件は、新しい名前が小文字で前後に空白が無く既存と重複しないこと、owner だけが呼べること、対象が `homeassistant` の credential を持つこと(ローカル認証が有効なうちだけ)。根拠は core 2026.12.1 の `homeassistant/auth/providers/homeassistant.py` L94-96、L195-234、L336-347、`components/config/auth_provider_homeassistant.py` L205-244。CLI(`hass --script auth`)には無い。
  - chart 0.3.49 と 0.3.95 の `configuration.forceInit`(`values.yaml` の initScript L316-337、`yq` の `*d`)は同じで、起動のたびに `configuration.yaml` を退避してから、テンプレートを `yq` の `*d` で深くマージする。スカラーはテンプレートが勝つが、既存のキーと配列の要素は消えない(`auth_providers: []` は既存の `auth_providers` の要素を消さない)。
- **Implications**: `auth_oidc` を initContainer で sha256 固定で入れ、Keycloak の public + PKCE クライアント `home-assistant` に固定値の claim `groups=["admins"]` を付ける。owner のユーザー名を AD のアカウント名に変えてから `automatic_user_linking` で結び付け、`kiosk` を削除し、`automatic_user_linking` を外して `auth_providers: []` でローカル認証を止める。`/` の forward-auth は外す(ユーザーの判断)。

### Home Assistant 2026.12.1 への更新
- **Context**: HA を 2026.3.2 から 2026.12.1(chart `pajikos/home-assistant` 0.3.95 の appVersion。`image.tag` は上書きしない)へ更新する。hass-oidc-auth は v1.4.0。
- **Sources Consulted**: core 2026.12.1 の `homeassistant/components/http/config.py`、`homeassistant/auth/providers/homeassistant.py`、`components/config/auth_provider_homeassistant.py`。chart 0.3.49 と 0.3.95 の `values.yaml`(initScript L316-337)と、両版の `helm template` の差分。hass-oidc-auth の issue #293・#434・#445。本番の Pod の `configuration.yaml`、`.storage/http`、`core.config`、`core.config_entries`(キー名と非機微な値だけ)。ローカルの docker での実測(Keycloak 26.8.2)。
- **Findings**:
  - 実測(ローカル docker、Keycloak 26.8.2): `automatic_user_linking` で既存の owner に `auth_oidc` の credential が追加され、user id と `is_owner` は変わらない。日本語(ブラウザ ja、ユーザー言語 ja)での自動遷移とログインは成立する(#445 は v1.3.0 で解消)。結び付けの段階の welcome ページは英語だけ(v1.4.0 の翻訳は en と de)。デバイスコード `/auth/oidc/device` はログインの完了まで成立した(Companion app の実機は未試験。模擬)。
  - 本番の `configuration.yaml` に `homeassistant:` のブロック(`auth_providers`)は無い(読み取りで確定)。`core.config` の language は `en`。
  - #293: `auth_providers: []` の適用後、ローカル認証由来のリフレッシュトークンで `/auth/token` は 500(`InvalidProvider`)になる。そのトークンを持つブラウザは「Unable to connect to Home Assistant. Retrying…」で停止し、再起動しても解消しない。長期アクセストークンは影響を受けない。本番にはこのトークンがある。
  - #434: 再起動の直後の約 3 秒、OIDC 由来のトークンでも 500 になる。ブラウザは自動で回復し、実害は無い。
  - HACS: 2026.11 で core の Marketplace に置き換わり、`hacs` は loader でブロックされ、起動時に `custom_components/hacs` が消される。Lovelace の `/hacsfiles/` のリソースは UI に保存された設定なので継続して動く。
  - `http`(2026.8 で UI 管理の `.storage/http` に移行): 本番の PVC には v1 形式の `.storage/http` があり、`trusted_proxies` がマスク無し(`10.0.0.0` 等)。2026.12.1 は v1 を stable に移し、YAML の `http:` と「マスク欠落分だけ違う」ときはマスクを復元して pending を作らない(`components/http/config.py` の `_HTTPStore._async_migrate_func` 約 683-735、`async_load_config` 220-、`_stable_differs_only_by_lost_proxy_masks` 533-)。YAML に `http:` が残ると Repair `deprecated_yaml` が出て、2027.2.0 で YAML の `http` は廃止される予定。
  - chart 0.3.95 の initScript は、2 ファイル(`configuration.yaml`、`.storage/http`)が無いとき、templateConfig から `http:` の無い `configuration.yaml` を新規に作り(`config_created=true`)、`http-storage.json`(values の `trusted_proxies`、`yaml_migration_done: true`)をシードする。条件は `configuration.enabled: true`、ingress か httpRoute が有効、`configuration.trusted_proxies` が `10.0.0.0/8, 10.42.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 127.0.0.0/8`。本番の `configuration.yaml` は `http:` 以外が templateConfig と同一(読み取りで確定)。ローカルの実測では、2 ファイルを消して起動すると `X-Forwarded-For` が受理され、`http` の Repair は出ず、他の `.storage`(`auth`、`core.config_entries`、`core.uuid`)の md5 は変わらなかった。
  - 2026.3.2 → 2026.12.1 の破壊的変更で影響するのは HACS、`http`、`proxmoxve`、chart。chart 0.3.49 → 0.3.95 で削除・改名された values のキーは無い(両版の `helm template` の差分)。影響が無いことを確認したもの: alexa_devices、backup、go2rtc、google、google_translate、met、radio_browser、shopping_list、sun。`tuya` は単位の変更で長期統計の Repair が出る可能性があり、2026.11 のマルチチャネルの子デバイス化は名前の変更だけ。2026.11 の認証の Origin の検査は影響しない。`tuya_smart_ir_ac` 2025.10.0 は config entry に無く未使用。
- **Implications**: `install-hacs` の initContainer を外し、2026.12.1 の Pod を起動する前に本番の 2 ファイルを削除する(本番データの変更なので、実施は実装時に別途承認を取る)。実装時の確認項目は、Traefik 経由の実アクセスで `X-Forwarded-For` が受理されること。移行の手順に、OIDC でログインしたセッションから `homeassistant` 由来のリフレッシュトークンを削除する工程を足す。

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
- Keycloak: ダウンロードページの最新は 26.8.2。イメージ `quay.io/keycloak/keycloak:26.8.2`、ダイジェスト `sha256:b12c63c23040beff917078db3d32acfefae21383dc96362cd4b47dd7a9e3ec43`(マルチアーキの OCI index。2026-12-08 の pull と、2026-12-09 の quay.io の manifest の取得で一致を確認)。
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
  - DC が接続を拒否すると、k3s の Dovecot は `NO [UNAVAILABLE] Temporary authentication failure`、docker-mailserver の submission は毎回 `535 5.7.8`。DC が応答しないと submission は 10 秒後に `454 4.7.0 Connection lost to authentication server`、IMAP は約 180 秒で切断。DC が戻ると自動で再接続した。dovecot jail の `fail2ban-regex` の一致は 0 件(失敗行が出ない)。Dovecot は `code=temp_fail` を返すが、Postfix 3.10.13 の `xsasl_dovecot_server.c` L607-612 が code を読まずに 535 にする。Dovecot の設定で 454 にはできない(`result_internalfail = return-ok` は照合せずに通すので使わない)。
  - docker-mailserver は `docker restart` では `local.conf` を作り直さない。
  - fail2ban(ローカル実測、docker-mailserver v16.0.0 同梱。`jail.local` は maxretry = 6、findtime = 1w、bantime = 1w、banaction = nftables-allports、`ignoreip = 127.0.0.1/8`。jail は dovecot、postfix〔`mode = extra`〕、custom):
    - 誤パスワードは dovecot jail と postfix jail の両方が 1 回 1 件で数え、6 回目で BAN。
    - DC が接続を拒否している間の 535(`SASL PLAIN authentication failed: (reason unavailable)`)は、dovecot jail は数えず(失敗行を出さない)、postfix jail が数える。正しいパスワードでも 6 件で送信元が全ポート BAN される。postfix の行では誤パスワードと DC の停止を区別できない。
    - Nextcloud(k3s)の submission は `mail.fickledev.com` の公開 IP 宛てで、VPS からは自宅の WAN の IP に見える。自宅のメールクライアントも同じ IP。この IP は動的で `ignoreip` では除外できない。
    - `noreply` の正しいパスワードは数えられない。`<利用者>*mailmaster` の成功は失敗行を出さない。
    - 対策: `fail2ban-jail.cf`(`/tmp/docker-mailserver/` 直下。`/usr/local/bin/setup.d/security/misc.sh` L185-197 が `/etc/fail2ban/jail.d/user-jail.local` にコピーし、`jail.local` より後に読まれる)に `[postfix]`・`mode = normal` を書く。`filter.d/postfix.conf` の `extra` = `mdre-auth` + `mdre-normal`、`normal` = `mdre-normal` で、SASL 認証失敗の群 `mdre-auth` だけが外れる。反映は起動時のコピーだけ(`start-mailserver.sh` L178-192 の `/CONTAINER_START` の判定)で、`docker restart` では反映されない。
    - 上書き後の実測: DC の停止中に正しいパスワードで 10 回認証しても、どちらの jail も 0 件で BAN なし。誤パスワード(利用者・`noreply`)と存在しない利用者名では、dovecot jail が 6 回目で BAN し、BAN 後は接続できない。postfix の `mode = normal` の群(`Relay access denied` 等)は、`fail2ban-regex` と行の追記で、上書き後も postfix jail が数えることを確認した。`filter.d/postfix.conf` では `mode = extra` が `mdre-auth` と `mdre-normal`、`mode = normal` が `mdre-normal` だけなので、SASL 以外の行の数え方は上書きの前後で同じ。
- **Implications**: 両方とも AD のサービスアカウントで成立する。fail2ban は postfix jail の認証失敗の群を外し、dovecot jail だけが認証失敗を数える。VPS の既定の `passdb ldap` に否定の `username_filter` が要る。DC の停止中は通知メールと Nextcloud Mail が止まる。

### DC の停止中の Nextcloud のメール
- **Context**: 要件 5.5。`noreply` と `mailmaster` が AD の認証になるので、DC の停止中に Nextcloud が送れなかったメールの扱いを確かめた。
- **Sources Consulted**: 稼働版は Nextcloud 35.0.2、activity 8.0.0、notifications 8.0.1、mail 5.13.1、docker-mailserver v16.0.0(Dovecot 2.4.1、Postfix 3.10.13)。Nextcloud の `lib/private/Mail/Mailer.php`、activity の `MailQueueHandler`、mail の `MailTransmission.php`・`OutboxWorkerJob`。Postfix 3.10.13 の `xsasl_dovecot_server.c`。ローカルの nextcloud:35.0.2 での実測。
- **Findings**:
  - Nextcloud 本体の通知とアクティビティのメールは、送れなかった分が再送されずに失われる(`Mailer.php` L174-237 が例外を投げない。activity の `MailQueueHandler::deleteSentItems` L415 が行を消す)。ローカルの nextcloud:35.0.2 で、535 と 454 のどちらも再送は 0 回だった。
  - Mail アプリ 5.13.1 の送信は Outbox に「Mail server error」(status 13)で残り、利用者が開いて送り直すまで送られない(Horde_Smtp は 535・454 のどちらも例外 101 で、`MailTransmission.php` L57-61 の `RETRIABLE_CODES` の外)。送信済みフォルダへの保存だけが失敗した場合(status 11)は `OutboxWorkerJob` が 5 分ごとに再試行し、二重送信にはならない。1 回の送信の失敗で、submission の認証の失敗は 6 回に見える。
  - submission の応答: DC が接続を拒否すると毎回 `535 5.7.8`、DC が応答しないと 10 秒後に `454 4.7.0 Connection lost to authentication server`。Dovecot は `code=temp_fail` を返すが、Postfix 3.10.13 の `xsasl_dovecot_server.c` L607-612 が code を読まずに 535 にするので、Dovecot の設定では 454 にできない。
- **Implications**: DC の停止中は、Nextcloud 本体の通知メールが失われ、Mail アプリの送信は利用者が送り直すまで Outbox に残る。

### Proxmox VE の OIDC realm とシステム用アカウント(実機の読み取り)
- **Context**: 要件 4.7・4.8・9。
- **Sources Consulted**: n100 の PVE 9.3.1(libpve-access-control 9.2.4)の `/usr/share/perl5/PVE/Auth/OpenId.pm`、`PVE/API2/OpenId.pm`、`PVE/API2/{AccessControl,User,Domains,Group,ACL}.pm`、`PVE/Auth/PVE.pm`、`PVE/AccessControl.pm`、`PVE/RPCEnvironment.pm`、`/usr/share/pve-manager/js/pvemanagerlib.js`、`man pveum`(pve-docs の chapter-pveum と同じ文書)。両ノードの `pvecm status`・`pveum realm/user/acl/role list`・`pveum user token list`、`/etc/pve/priv/shadow.cfg` の該当行の件数(値は出していない)、`pveproxy` のアクセスログ(2026-12-02〜12-09)。bpg/terraform-provider-proxmox v0.111.1 の `docs/resources`。
- **Findings**:
  - n100 と hp-z440 は同じクラスタ `cluster0`(2 ノード)で、`/etc/pve` を共有する。realm は `pam` と `pve` だけで、`/etc/pve/domains.cfg` は無い。
  - OIDC realm の項目は `issuer-url`・`client-id`(必須)、`client-key`、`autocreate`(既定 0)、`username-claim`(既定 `sub`、作成後は変えられない)、`groups-claim`、`groups-autocreate`、`groups-overwrite`、`prompt`、`scopes`(既定 `email profile`)、`acr-values`、`audiences`、`query-userinfo`(既定 1)、`default`、`comment`。`tfa` は無い。
  - ユーザー ID は `<username-claim の値>@<realm>`。claim 名は任意で、`preferred_username` を使える。PVE の文書は、Keycloak で利用者が自分のユーザー名を変えられないようにすることを求めている。
  - autocreate で作られるユーザーに ACL は付かない。`groups-claim` の各値は `<値>-<realm>` の PVE のグループに写り、存在しないグループは無視される。`groups-overwrite = 1` はログインのたびに所属を claim の内容で置き換える。
  - OIDC のコールバックは認可コードの検証の後にそのままチケットを発行し、PVE の TFA を通らない。`acr-values` は要求に付くだけで、返された `acr` は検査されない(Perl 側の呼び出しから読んだ)。
  - PVE 9.3.1(libpve-rs-perl 0.16.8、proxmox-openid 1.0.3、oauth2 5.0.0)の OIDC は常に PKCE S256 を使う(proxmox.git `943dd704c22c` の `proxmox-openid/src/lib.rs` L131、L192、L259)。redirect URI は GUI が送る `location.origin` で、oauth2 5.0.0 は正規化しない。ローカルの Keycloak 26.8.2 で、末尾 `/`・パス付き・未登録のホストは `Invalid parameter: redirect_uri`、PKCE なしは `Missing parameter: code_challenge_method` になることを実測した。
  - 両 PVE ノードから `id.fickledev.com` へ到達できる(`resolv.conf` は `192.168.1.1` だけ、Cloudflare に解決され、システムの CA で TLS の検証が成功する。pve-firewall は無効で規則が無く、OUTPUT は ACCEPT、`http_proxy` は無い)。
  - GUI が送る redirect URL は `location.origin`(`pvemanagerlib.js`)。
  - ユーザーは `ansible@pve`(パスワードあり、トークン `ansible`、`/` に `Administrator`)、`terraform@pve`(パスワードあり、トークン `terraform` privsep=0、ACL 3 件)、`root@pam`(トークン `ansible`・`terraform`)。アクセスログに `ansible@pve`・`terraform@pve` の記録は無い。hp-z440 の `root@pam` のアクセスはすべて k3s-agent-z440(`192.168.1.152`、Home Assistant の Pod のノード)から来ている。
  - pve realm のパスワードだけを消す API・CLI は無い(`change_password` は 8〜64 文字の値が必須、`update_user` に password は無い。shadow のエントリを消すのはユーザーの削除だけ)。ユーザーを削除するとトークンとユーザー宛ての ACL も消える。
  - role `TerraformProvisioner` は `Realm.Allocate`・`Group.Allocate`・`Permissions.Modify`・`User.Modify`・`Realm.AllocateUser` を持たない。realm の作成は `/access/realm` の `Realm.Allocate`、グループは `Group.Allocate`、ACL は対象のパスの `Permissions.Modify`(か付与するロールの全特権)を要求する。`root@pam` は権限の検査を通らない。
  - bpg/proxmox 0.111.1 には `proxmox_realm_openid`・`proxmox_acl`・`proxmox_user_token`・`proxmox_virtual_environment_user`・`proxmox_virtual_environment_group` がある。リポジトリの `terraform/` は VM と LXC しか管理しておらず、`terraform@pve`・`ansible@pve` はコードのどこにも宣言されていない。
- **Implications**: realm・グループ・ACL は Terraform のトークンの権限では作れないので、ノードの root の SSH で `pveum` を使う Ansible role にする。`terraform@pve` のパスワードの撤去は、ユーザーの作り直し(トークンの秘密が変わる)になる。

### Home Assistant 2026.12.1 の `proxmoxve`
- **Sources Consulted**: home-assistant/core のタグ 2026.3.2 と 2026.12.1 の `homeassistant/components/proxmoxve/{config_flow.py,coordinator.py,button.py}`。実機の PVE 9.3.1 の `pveum role list`。稼働中の Pod の `core.config_entries`(キー名と非機微な値だけ)。
- **Findings**:
  - 2026.3.2 は config flow で `ProxmoxAPI(host, port, user=..., password=..., verify_ssl=...)` とパスワードだけを渡し、API トークンに対応していない。トークンの入力は 2026.4.0 で入った。稼働中の config entry は `host = 192.168.1.2`、`port = 8006`、`username = root`、`realm = pam`、`verify_ssl = False` と password。
  - 2026.12.1 は `access/permissions` で権限を確かめてからエンティティを作る(`button.py` L243-275、`coordinator.py` L285)。判定は対象のパスか直上の親だけなので、ロールは `/` に propagate 付きで付ける。
  - 監視(sensor・binary_sensor)は PVEAuditor で足りる。実機の PVE 9.3.1 の PVEAuditor は Datastore.Audit、Mapping.Audit、Pool.Audit、SDN.Audit、Sys.Audit、VM.Audit、VM.GuestAgent.Audit(`pveum role list`)。ボタンは VM.PowerMgmt・Sys.PowerMgmt・VM.Snapshot が無いと作られない。
  - 2026.12.1 の reconfigure で、同じ config entry のままトークンに切り替えられる。unique_id の形式は 2026.3.2 と同じで、entity_id は保たれる。2026.4 で config entry の VERSION が 2 から 3 に自動で移行する。
- **Implications**: 要件 9.1 は HA 2026.12.1 の reconfigure で満たせる。トークンは `root@pam!homeassistant`(`privsep = 1`)に PVEAuditor を `/` に propagate 付きで付ける。ボタンは作られなくなり(押された記録・オートメーション・スクリプト・ダッシュボードからの参照は無い)、そのエンティティはエンティティ登録から削除する。トークンは Ansible role `proxmox_access` が無いときだけ作り、値を Infisical に登録する。

### OPNsense の DNS の経路と `ad.fickledev.com` の転送
- **Context**: `dc1.ad.fickledev.com` を `192.168.1.203` に解決させる手段。
- **Sources Consulted**: OPNsense 25.7 の Unbound の設定(Query Forwarding、host override)、テンプレート `private_domains.conf`、AdGuard Home の設定(upstream、rewrites、user_rules)。
- **Findings**:
  - 経路は AdGuard Home(53)→ Unbound(5353)。Unbound は再帰で、転送なし、DNSSEC 有効。
  - `ad.fickledev.com` → `192.168.1.203` は、25.7 の Unbound の「Query Forwarding」(type forward)として足せる。既存の host override 7 件は個別名の local-data で、`fickledev.com` の local-zone は無いので衝突しない。
  - 25.7 のテンプレート `private_domains.conf` が forward のエントリに `domain-insecure` と `private-domain` を自動で出すので、リバインディングの保護と DNSSEC で落ちない。
  - 追加の直後は、AdGuard Home のキャッシュにワイルドカードの応答が TTL 300 秒まで残りうる。
- **Implications**: 手作業 1 は Query Forwarding の追加だけになり、private domain の別設定は要らない。

### ArgoCD v2.12.1 の `admin.enabled`
- **Sources Consulted**: argo-cd v2.12.1 の `docs/operator-manual/user-management/index.md`、`docs/operator-manual/argocd-cm.yaml`、`docs/faq.md`、`util/settings/accounts.go`、`util/settings/settings.go`、`util/session/sessionmanager.go`。argo-helm `argo-cd-7.4.4` の `charts/argo-cd/values.yaml`。稼働中の `argocd-cm`・`argocd-secret` のキー名。
- **Findings**: `argocd-cm` の `admin.enabled: "false"` で `admin` が無効になり、パスワードのログインは `Account admin is disabled` で拒否され、`admin` のトークンも検証で拒否される。無効な間は `argocd-initial-admin-secret` を作らない。chart 7.4.4 は `configs.cm."admin.enabled"`(既定 `true`)で値を描画する。稼働中の `argocd-cm` は Helm(k3s の HelmChart `argocd`)の管理で、`argocd-secret` に `admin.tokens` は無い。
- **Implications**: `ansible/roles/argocd/templates/argocd-helmchart.yaml.j2` の `configs.cm` に足す。Keycloak が止まったときの操作は kubeconfig と `kubectl` になる。

## Architecture Pattern Evaluation

| Option | Description | Strengths | Risks / Limitations | Notes |
|--------|-------------|-----------|---------------------|-------|
| Samba AD DC を Proxmox VM に置く | `terraform/locals.tf` の `vms` に 1 台足し、Ansible role で構成する | nas と同じ作り方。DC が要求する xattr・特権・固定アドレス・DNS/Kerberos のポートを素直に満たす | VM 1 台分の資源 | 採用 |
| Samba AD DC を k3s に置く | StatefulSet + hostNetwork 等 | GitOps に揃う | 特権コンテナ、固定 IP、53/88/389/445/636 等の公開、sysvol の xattr が要る。k3s の障害で認証が全滅する | 不採用 |
| Samba AD DC を LXC に置く | pbs と同じ LXC | 軽い | 非特権 LXC では `security.*` xattr を書けず、特権 LXC はホストとの分離が弱い | 不採用 |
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
- **Trade-offs**: Nextcloud・ArgoCD・hermes の Web ログインでも第 2 要素が要る(Kanidm と同じ)。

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
- OPNsense の Query Forwarding(手作業)が失われると、AD のドメインが解決できない — Gatus の DNS 監視を置き換えて検知する。

### Infisical の `prod` のキー(2026-12-09、キー名だけを取得。全 102 キー)
- 本 spec に関係する実在のキー: `KANIDM_ADMIN_PASSWORD`、`KANIDM_OIDC_DEV_PLATFORM_SERVICES_CLIENT_SECRET`、`KANIDM_OIDC_DEV_PLATFORM_WORKSPACE_CLIENT_SECRET`、`KANIDM_OIDC_FORWARD_AUTH_CLIENT_SECRET`、`MAIL_LDAP_SEARCH_PASSWORD`(Kanidm の検索用トークン。AD 用は新設の `MAIL_AD_SEARCH_PASSWORD` に置き、メールの切り替えまで上書きしない。撤去の段階で消す)、`NAS_SMB_SYNC_KANIDM_TOKEN`、`NEXTCLOUD_OIDC_CLIENT_SECRET`、`NEXTCLOUD_SMB_PASSWORD`、`NEXTCLOUD_SMB_USER`、`TF_VAR_kanidm_oidc_guacamole_client_secret`、`TF_VAR_kanidm_token`、`CLOUDFLARE_DNS01_API_TOKEN`、`NEXTCLOUD_MAIL_SMTP_SALT`、`NEXTCLOUD_MAIL_SMTP_PASSWORD`、`MAIL_MASTER_PASSWORD`、`TF_VAR_proxmox_api_token_id`、`PROXMOX_API_TOKEN_ID`。
- design の Data Contracts の新設のキー(`SAMBA_AD_ADMIN_PASSWORD`、`MAIL_AD_SEARCH_PASSWORD`、`TF_VAR_keycloak_ldap_bind_password`、`TF_VAR_keycloak_client_secret`、`KEYCLOAK_DB_PASSWORD`、`TF_VAR_oidc_*_client_secret`)は未登録。
- 確認済み(2026-12-09、Infisical の値を候補と照合し値は出力していない): Terraform の `TF_VAR_proxmox_api_token_id` は `terraform@pve!terraform`(`TF_VAR_proxmox_auth_method = token`)、Ansible の `PROXMOX_API_USER` / `PROXMOX_API_TOKEN_ID` は `root@pam` / `root@pam!ansible`。`root@pam!terraform` はどこからも使われていない。`terraform@pve` を作り直すとトークンが消えるため、作り直し後に `TF_VAR_proxmox_api_token_secret` を新しいトークンの値に更新する。
- HA の `proxmoxve` 用のトークンの値は `PROXMOX_HOMEASSISTANT_API_TOKEN_SECRET`(新設。Ansible の `PROXMOX_API_TOKEN_SECRET`、`PROXMOX_PBS_*` に `PROXMOX_` 接頭辞を揃え、Terraform は使わないので `TF_VAR_` は付けない)。
- dev-platform 系と Guacamole のキーは Out of scope なので撤去しない。`KANIDM_ADMIN_PASSWORD` は Kanidm の `admin` のパスワードで、Kanidm にだけ使うので撤去する。

### Keycloak の resources(2026-12-09、ローカル docker で実測)
- **慣習**(gitops-apps の `apps/` を読んだ結果): 「メモリは requests == limits、CPU は requests のみ」(`apps/cert-manager`・`apps/garage`・`apps/home-assistant`・`apps/kanidm`・`apps/mailbox` の `deployment.yaml`、方針は iac-hygiene-remediation の要件 10.1)。メモリの requests と limits を分けているのは、`apps/mailbox/clamav.yaml`・`apps/hermes-agent/values.yaml` のように、使用量の幅が大きいと確認したものに限る。
- **測定**: `quay.io/keycloak/keycloak:26.8.2` を `start`(`KC_DB=postgres`、DB はローカルの `postgres:16` コンテナ、`KC_HTTP_ENABLED=true`、`KC_HEALTH_ENABLED=true`、`KC_PROXY_HEADERS=xforwarded`)で起動し、realm を 1 つ、クライアントとパスワードの利用者を 1 件作って、パスワードのログイン(トークンの取得)を 20 回通した後に、`docker stats` の MEM USAGE を 10 秒おきに 3 回測った。
  - メモリの制限なし(JVM のヒープがホストのメモリを基準に決まる): 1.097GiB、1.097GiB、1.096GiB(ログインの前の起動直後は 2.0GiB を超えていた)。CPU は 0.2〜1%。
  - 参考として、メモリを 1152MiB に制限して同じ手順を 60 回のログインで行うと、定常は 607〜608MiB で OOM と再起動は無かった。
- **決定**: メモリは、制限なしの測定値の最大(1.097GiB = 1123MiB)を 128MiB 単位で切り上げた 1152Mi の requests == limits。CPU は requests のみで 100m(`apps/hermes-agent`・`apps/mailbox/clamav.yaml` の 100m と同じ値。測定では常時 1% 未満で、100m は起動時の余裕)。

## References
- [Proxmox VE User Management](https://pve.proxmox.com/pve-docs/chapter-pveum.html) — OpenID Connect realm、Groups mapping
- [bpg/terraform-provider-proxmox v0.111.1 docs/resources](https://github.com/bpg/terraform-provider-proxmox/tree/v0.111.1/docs/resources)
- [Home Assistant core 2026.12.1 proxmoxve](https://github.com/home-assistant/core/tree/2026.12.1/homeassistant/components/proxmoxve)
- [Argo CD v2.12.1 user management](https://github.com/argoproj/argo-cd/blob/v2.12.1/docs/operator-manual/user-management/index.md)、[accounts.go](https://github.com/argoproj/argo-cd/blob/v2.12.1/util/settings/accounts.go)、[sessionmanager.go](https://github.com/argoproj/argo-cd/blob/v2.12.1/util/session/sessionmanager.go)
- [argo-helm argo-cd-7.4.4 values.yaml](https://github.com/argoproj/argo-helm/blob/argo-cd-7.4.4/charts/argo-cd/values.yaml)
- [Keycloak downloads](https://www.keycloak.org/downloads) — 26.8.2
- [Keycloak Server Administration Guide](https://www.keycloak.org/docs/latest/server_admin/index.html) — Passkeys、Conditional flows、LDAP の Import Users
- [MSADUserAccountControlStorageMapper.java @26.8.2](https://github.com/keycloak/keycloak/blob/26.8.2/federation/ldap/src/main/java/org/keycloak/storage/ldap/mappers/msad/MSADUserAccountControlStorageMapper.java) — パスワード更新後の `pwdLastSet` / `userAccountControl` の書き込み
- [terraform-provider-keycloak v5.11.0 docs](https://github.com/keycloak/terraform-provider-keycloak/tree/v5.11.0/docs/resources) — `realm` / `openid_client` / `ldap_user_federation`
- [docker-mailserver v16.0.0 auth-ldap.conf.ext](https://github.com/docker-mailserver/docker-mailserver/blob/v16.0.0/target/dovecot/auth-ldap.conf.ext)、[ldap.sh](https://github.com/docker-mailserver/docker-mailserver/blob/v16.0.0/target/scripts/startup/setup.d/ldap.sh)、[LDAP provisioner docs](https://github.com/docker-mailserver/docker-mailserver/blob/v16.0.0/docs/content/config/account-management/provisioner/ldap.md)
- [hass-oidc-auth v1.4.0](https://github.com/christiaangoossens/hass-oidc-auth/tree/v1.4.0)、[faq.md](https://github.com/christiaangoossens/hass-oidc-auth/blob/v1.4.0/docs/faq.md)、[configuration.md](https://github.com/christiaangoossens/hass-oidc-auth/blob/v1.4.0/docs/configuration.md)、[Discussion #67](https://github.com/christiaangoossens/hass-oidc-auth/discussions/67)
- [Home Assistant core 2026.12.1 auth providers](https://github.com/home-assistant/core/tree/2026.12.1/homeassistant/auth/providers)、[auth_provider_homeassistant.py](https://github.com/home-assistant/core/blob/2026.12.1/homeassistant/components/config/auth_provider_homeassistant.py)、[http/config.py](https://github.com/home-assistant/core/blob/2026.12.1/homeassistant/components/http/config.py)
- [pajikos/home-assistant-helm-chart 0.3.95](https://github.com/pajikos/home-assistant-helm-chart/tree/home-assistant-0.3.95/charts/home-assistant)、[0.3.49](https://github.com/pajikos/home-assistant-helm-chart/tree/home-assistant-0.3.49/charts/home-assistant)
- [user_oidc v8.13.0](https://github.com/nextcloud/user_oidc/tree/v8.13.0) — `LoginController`、`ProvisioningService`
- [terraform-provider-cloudflare v5.19.0 zero_trust_access_policy](https://github.com/cloudflare/terraform-provider-cloudflare/blob/v5.19.0/docs/resources/zero_trust_access_policy.md)
- [Dovecot Config File Syntax (2.4)](https://doc.dovecot.org/main/core/settings/syntax.html)
