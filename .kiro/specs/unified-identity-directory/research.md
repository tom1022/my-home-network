# Research & Design Decisions

## Summary
- **Feature**: `unified-identity-directory`
- **Discovery Scope**: Complex Integration(新しい認証基盤 2 つの構築と、既存の連携 10 系統の移し替え)
- **Key Findings**:
  - Keycloak 26.8.2 の LDAP federation(vendor AD、WRITABLE)は、Samba AD(4.17.12 と 4.22.11 の両方)へパスワードを書き戻せる。管理者によるリセットと、利用者自身による変更(required action 経由)の両方で、書き戻し後に LDAPS bind・SMB(NTLM)・Kerberos・OIDC のすべてが新しいパスワードだけを受け付けた。ただし bind に使うサービスアカウントに「Reset Password」の拡張権と、利用者オブジェクトの全属性への書き込み権が要る。また Samba 既定の `old password allowed period = 60` のままでは、変更後 60 分間は旧パスワードでも NTLM と LDAP bind が通る
  - docker-mailserver v16.0.0 は Samba AD を相手にしても、既定の `auth-ldap.conf.ext` を空にする `user-patches.sh` が要らない。公式の上書き経路 `dovecot.cf`(→ `local.conf`)で、既定の `passdb ldap` に `bind = yes` を足し、`fields` の `user` と `password` の 2 値を上書きすれば、認証が成立し、エラーも出ない
  - 「利用者」と「サービスアカウント」の区別は、グループではなく RFC2307 の `uidNumber` 属性の有無で付けられる。Keycloak の `customUserSearchFilter`、Dovecot / Postfix のフィルタ、NAS の winbind(`idmap_ad`)のすべてで同じ規則が効くことを実験で確かめた

## Research Log

### 現行構成(コードベース上で確認できる範囲)
- **Context**: 本 spec は宅外からホームラボへ接続せずに設計する。現行構成はリポジトリと `../gitops-apps` のローカル clone(`main`、`5cf1feb`、2026-11-22)から読んだ。
- **Sources Consulted**: `terraform-kanidm/*.tf`、`terraform/cloudflare_zero_trust.tf`、`terraform/cloudflare_dns.tf`、`ansible/roles/{mailserver,kanidm_unixd,nas,gitea,argocd,console_proxy,vps_proxy}`、`ansible/inventory/{group_vars/console,host_vars/{nas,gitea,vps}}`、`gitops-apps/apps/{kanidm,mailbox,oauth2-proxy,nextcloud,hermes-agent,coredns-custom,common,postgres}`
- **Findings**:
  - Kanidm に依存する連携は、OIDC 6 件(argocd、gitea、nextcloud、hermes-dashboard、forward-auth、Cloudflare Access 用の `guacamole`)、LDAPS 2 件(VPS の docker-mailserver、k3s の `mailbox` の Dovecot)、POSIX 1 件(NAS の `kanidm_unixd`)。dev-platform 系の 3 クライアントは対象外。
  - すべての OIDC クライアントの `scope_map` は `idm_all_persons` に結ばれ、グループで絞っているのは ArgoCD の RBAC(`argocd_admins` → `role:admin`)と Cloudflare Access のポリシー(`console_access` / `guacamole_access` の groups claim)だけ。
  - `terraform-kanidm/mail.tf` のコメントによると、Kanidm ドメインの既定(`idm_all_persons` 経由)は `credential_type_minimum = mfa`。forward-auth・console の MFA はアカウントポリシーで、クライアント単位ではなくアカウント単位にかかっている。
  - oauth2-proxy は `--oidc-email-claim=preferred_username` と `--insecure-oidc-allow-unverified-email` を、Kanidm の利用者が `mail` 属性を持たないことへの回避として使っている。Cloudflare Access の IdP も同じ理由で `email_claim_name = "preferred_username"`。
  - Nextcloud は `user_oidc` で `--mapping-uid=preferred_username --unique-uid=0`、`disable_account_creation=true`。uid は `preferred_username` の値そのもの。
  - Gitea の OAuth2 認証ソース名は `kanidm`(redirect URI のパスに入る)。`[oauth2_client]` は app.ini に宣言していない(既定値)。
  - k3s の Dovecot は `userdb static` で、メールボックスの位置を `%{user | username | lower}`(宛先アドレスのローカル部またはログイン名)から作っている。アドレスと利用者の対応は「ローカル部 = アカウント名」という運用上の約束に依っている。
  - NAS の SMB 共有は、ローカルユーザー `nextcloud`(tdbsam)だけを `valid users` に持つ。NFS は `all_squash` で同じ `nextcloud` に潰す。
  - Cloudflare の `*.fickledev.com` はトンネル経由で Traefik へ向いているが、このワイルドカードは dev-platform のワークスペース用として宣言されている。
- **Implications**: グループで絞っている 2 箇所は、要件 4.5 によりグループを外す。MFA はアカウント単位の現状に合わせる。メールのアドレス解決は Samba AD の `mail` 属性で引くようにして、ローカル部の約束に依らない形にする。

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
- **Context**: 要件 2・3。NAS は Debian 12(Samba 4.17)。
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

### Gitea 1.22.6 の利用者の引き継ぎ
- **Context**: 要件 4.4。Keycloak の `sub` は Kanidm の `sub` と異なる。
- **Sources Consulted**: Gitea v1.22.6 の `custom/conf/app.example.ini`、`routers/web/auth/oauth.go`、`routers/web/auth/auth.go`、`cmd/admin_auth_oauth.go`
- **Findings**:
  - 外部 ID で利用者が見つからないとき、`ENABLE_AUTO_REGISTRATION = true` なら利用者の作成を試み、同名(または同じメール)の利用者が既にあって `ACCOUNT_LINKING = auto` なら、その利用者に外部 ID を自動で結び付ける。この分岐は `DISABLE_REGISTRATION` を見ない(`ALLOW_ONLY_INTERNAL_REGISTRATION` だけを見る)。
  - `USERNAME = preferred_username` が 1.22 で選べる。
  - `gitea admin auth update-oauth --id <id> --name <name>` で認証ソースの名前を変えられる。
- **Implications**: 認証ソースは作り直さず、名前を `keycloak` に変えて同じ ID のまま使う。既存の利用者は初回ログインで自動的に結び付く。

### Cloudflare Access と Terraform provider
- **Sources Consulted**: terraform-provider-cloudflare v5.19.0 の `docs/resources/zero_trust_access_policy.md`、`zero_trust_access_identity_provider.md`(ロックファイルの実バージョンは 5.24.0、制約 `~> 5.19`)
- **Findings**: Access Policy の include に `login_method = { id = <IdP の ID> }` を書ける。汎用 OIDC の IdP は `auth_url` / `token_url` / `certs_url` / `email_claim_name` / `pkce_enabled` を持つ。
- **Implications**: console のポリシーは groups claim ではなく「Keycloak でログインした」ことを条件にする。

### バージョン
- Keycloak: ダウンロードページの最新は 26.8.2。イメージ `quay.io/keycloak/keycloak:26.8.2`、ダイジェスト `sha256:b12c63c23040beff917078db3d32acfefae21383dc96362cd4b47dd7a9e3ec43`(2026-12-08 の pull で確認)。
- terraform-provider-keycloak: 公式(`keycloak/keycloak`)の最新は 5.11.0(2026-11-20)。
- Samba: Proxmox の VM テンプレートが Debian 12 のため 4.17.12-Debian。実験で 4.17.12 の DC を確認済み。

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

### Decision: noreply は現状維持
- **Context**: VPS の docker-mailserver は Nextcloud の通知用に `noreply` を passwd-file の passdb で持つ。Kanidm の service account がアプリケーションパスワードを持てなかったための形。
- **Selected Approach**: 本 spec では変更しない。
- **Rationale**: 要件 1.3 は「利用者の認証」を対象にしており、noreply は利用者ではない。Ansible が Infisical の値から宣言しており、手作業の運用ではない。Samba AD に移すと、`uidNumber` を持たないアカウントに SMTP 送信だけを許す別のフィルタが要り、規則が 1 つで済まなくなる。

## Risks & Mitigations
- DC の停止で SMB・SSH・メール・OIDC のすべての認証が止まる — Kanidm と同じ単一障害点。VM は PBS の退避対象に加える(`pbs_backup_targets`)。
- bind 用アカウントの権限が広い — 権限の継承先を `CN=Users` の user オブジェクトに限る。値は Infisical だけに置く。
- 利用者に `givenName` / `sn` / `mail` / `uidNumber` が欠けると、Keycloak・メール・NAS のいずれかで入れない — 利用者を作る手順で 4 属性を必須にする。
- Samba の既定の最長パスワード有効期間(42 日)で、パスワードが期限切れになる — `samba-tool domain passwordsettings set --max-pwd-age=0` で Kanidm と同じ「期限なし」にする。
- OPNsense の domain override(手作業)が失われると、AD のドメインが解決できない — Gatus の DNS 監視を置き換えて検知する。

## References
- [Keycloak downloads](https://www.keycloak.org/downloads) — 26.8.2
- [Keycloak Server Administration Guide](https://www.keycloak.org/docs/latest/server_admin/index.html) — Passkeys、Conditional flows、LDAP の Import Users
- [MSADUserAccountControlStorageMapper.java @26.8.2](https://github.com/keycloak/keycloak/blob/26.8.2/federation/ldap/src/main/java/org/keycloak/storage/ldap/mappers/msad/MSADUserAccountControlStorageMapper.java) — パスワード更新後の `pwdLastSet` / `userAccountControl` の書き込み
- [terraform-provider-keycloak v5.11.0 docs](https://github.com/keycloak/terraform-provider-keycloak/tree/v5.11.0/docs/resources) — `realm` / `openid_client` / `ldap_user_federation`
- [docker-mailserver v16.0.0 auth-ldap.conf.ext](https://github.com/docker-mailserver/docker-mailserver/blob/v16.0.0/target/dovecot/auth-ldap.conf.ext)、[ldap.sh](https://github.com/docker-mailserver/docker-mailserver/blob/v16.0.0/target/scripts/startup/setup.d/ldap.sh)、[LDAP provisioner docs](https://github.com/docker-mailserver/docker-mailserver/blob/v16.0.0/docs/content/config/account-management/provisioner/ldap.md)
- [Gitea v1.22.6 app.example.ini](https://github.com/go-gitea/gitea/blob/v1.22.6/custom/conf/app.example.ini)、[oauth.go](https://github.com/go-gitea/gitea/blob/v1.22.6/routers/web/auth/oauth.go)、[admin_auth_oauth.go](https://github.com/go-gitea/gitea/blob/v1.22.6/cmd/admin_auth_oauth.go)
- [terraform-provider-cloudflare v5.19.0 zero_trust_access_policy](https://github.com/cloudflare/terraform-provider-cloudflare/blob/v5.19.0/docs/resources/zero_trust_access_policy.md)
- [Dovecot Config File Syntax (2.4)](https://doc.dovecot.org/main/core/settings/syntax.html)
