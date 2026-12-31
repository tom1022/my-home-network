# Research & Design Decisions

## Summary
- **Feature**: `keycloak-oidc`
- **Discovery Scope**: Complex Integration(Keycloak の構築と、Kanidm の OIDC の連携の移し替え、Home Assistant のローカルアカウントの結び付け、Proxmox VE の認証の整理)
- **要件番号**: 2026-12-09 の調査の「要件 N.M」は、commit e7b40f7 時点の `unified-identity-directory` の requirements.md の番号を指す。見出しに 2026-12-31 とある節は、現在の `keycloak-oidc` の番号を指す。
- **読み方**: 2026-12-09 の調査と 2026-12-31 の調査が食い違うときは、後者が現在の事実。版、ホスト名(`id` → `idp`)、`gitops-apps` の配置(→ 本リポジトリの `gitops/`)、PVE のノード数、NAS とメールの認証の移行が変わっている。
- **Key Findings**:
  - 実験したフローの初版では、Passkey だけを登録した利用者のパスワードが漏れると、第三者が OTP を新規登録して入れた。パスワードの後に Passkey も受け付ける手順を足すと塞がる(2026-12-31)
  - Keycloak の既定では、利用者が自分の `email` を任意の値に変えられ、連携先に検証済みとして渡る。ユーザープロファイルの宣言で塞がる(2026-12-31)
  - OPNsense 26.7(CE)は LDAP で Samba AD に照合でき、既存の role の宣言の追加で表せる(2026-12-31)
  - k3s-agent-akishima の検索ドメインが原因で、トンネル経由の公開名が 403 になっている。Keycloak の公開の前提になる(2026-12-31)
  - Keycloak 26.8.2 の LDAP federation(vendor AD、WRITABLE)は、Samba AD(4.17.12 と 4.22.11 の両方)へパスワードを書き戻せる。管理者によるリセットと、利用者自身による変更(required action 経由)の両方で、書き戻し後に LDAPS bind・SMB(NTLM)・Kerberos・OIDC のすべてが新しいパスワードだけを受け付けた。ただし bind に使うサービスアカウントに「Reset Password」の拡張権と、利用者オブジェクトの全属性への書き込み権が要る。また Samba 既定の `old password allowed period = 60` のままでは、変更後 60 分間は旧パスワードでも NTLM と LDAP bind が通る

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
- **Implications**: グループで絞っている 2 箇所は、要件 4.5 によりグループを外す。MFA はアカウント単位の現状に合わせる。

### 実機の読み取り調査(2026-12-09)
- **Context**: 初版の前提を実機で確かめた。稼働中の構成を読んだだけで、変更はしていない。
- **Findings**:
  - Nextcloud 35.0.2、`user_oidc` 8.13.0: 利用者は `tochi`(backend `Database`、admin)だけで、`oc_user_oidc` は 0 行。`mappingUid=preferred_username`、`uniqueUid=0`、`soft_auto_provision` は既定(有効)。gitops-apps の `configure.sh` の `KEEP_APPS` は `user_oidc:8.11.0` で、稼働中の 8.13.0 とずれている。
  - Home Assistant 2026.3.2(chart `pajikos/home-assistant` 0.3.49、`apps/home-assistant`): ローカルアカウントは owner(ユーザー名はメールアドレス形式)、`kiosk`(system-users)、システム生成の `Home Assistant Content`。`/` は forward-auth の後ろで、HA 自身のログインも求める(二重)。`/api` は `local-whitelist` だけ。Service が LoadBalancer で `172.16.0.150`〜`152:8080` に直接公開され、forward-auth を通らない経路がある。
  - garage-webui 1.1.0: ローカルアカウントは無い(forward-auth だけ)。
- **Implications**:
  - Nextcloud の `tochi` が同じ利用者になる根拠は soft auto provision であり、`uniqueUid` ではない(下の「Nextcloud user_oidc 8.13.0」)。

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

### Keycloak の Passkey と MFA
- **Context**: 要件 4.3・4.6。
- **Sources Consulted**: Keycloak Server Administration Guide(latest、26.x)の Passkeys / Conditions in conditional flows / Using Client Policies to Select an Authentication Flow の節。terraform-provider-keycloak v5.11.0 の `docs/resources/{realm,openid_client,ldap_user_federation}.md`
- **Findings**:
  - Passkey は Realm Settings → Login の「Enable Passkeys」で有効にする(既定は無効)。有効にすると Username Password Form 等に conditional UI と modal UI が組み込まれる。provider では `web_authn_passwordless_policy { passwordless_passkeys_enabled = true }`。
  - 既定の browser flow は、Passkey でログインしたときに `Browser - Conditional 2FA` を飛ばす(`Condition - credential`)。2FA の発火条件は既定では `Condition - user configured`(OTP 等を登録済みのとき)だけ。
  - クライアント単位のフロー差し替えは `authentication_flow_binding_overrides { browser_id }` で宣言できる。
  - LDAP federation の Import Users を有効にすると、OTP・WebAuthn 等の LDAP が持たない資格情報は Keycloak の DB に保存される。
- **Implications**: Kanidm の現状(アカウント単位の MFA)に合わせ、realm の browser flow を「Passkey、またはパスワード + 第 2 要素」に限る。クライアント単位の差し替えは使わない。

### Keycloak 26.8.2 の第 2 要素の強制(ソースと実験)
- **Context**: 移行直後は Kanidm の Passkey・OTP を移せず、全利用者が第 2 要素を持たない。その状態で要件 4.6 を守りつつログインできるか。
- **Sources Consulted**:
  - Keycloak 26.8.2 のソース `services/.../authentication/DefaultAuthenticationFlow.java`、`authenticators/conditional/ConditionalCredentialAuthenticator.java`、`server-spi-private/.../DefaultAuthenticationFlows.java`(タグ `26.8.2`)
  - 実験: `quay.io/keycloak/keycloak:26.8.2`(`start-dev`)、Passkey 有効の realm。パスワード経路は HTTP でフォームを辿り、Passkey 経路は Playwright の Chromium に CDP の仮想認証器(ctap2、resident key、UV あり)を付けて確認
- **Findings**:
  - 利用者が未登録の手順で required action(`CONFIGURE_TOTP` 等)を出すのは REQUIRED の手順だけ。ALTERNATIVE の手順は `CREDENTIAL_SETUP_REQUIRED` 例外になり、全滅するとサブフローは失敗する。第 2 要素のサブフローに WebAuthn と OTP を ALTERNATIVE で並べただけのフローでは、未登録の利用者はパスワードの後に `Invalid username or password.`(HTTP 400)で止まり、登録画面に進まなかった。
  - `Condition - credential` の `credentials` は `##` 区切りで読まれる。既定の browser flow は `webauthn-passwordless` の単一値。JSON 配列の文字列(`["webauthn-passwordless"]`)にすると一致せず、Passkey でログインしても OTP を求められた。
  - 第 2 要素のサブフロー(CONDITIONAL、`Condition - credential` = `credentials: webauthn-passwordless`、`included: false`)の中を、次の 2 つの CONDITIONAL のサブフローに分けた:
    - 登録済み: `Condition - user configured`(REQUIRED)、WebAuthn Authenticator(ALTERNATIVE)、OTP Form(ALTERNATIVE)
    - 未登録: `Condition - sub-flow executed`(REQUIRED、`flow_to_check` = 登録済みのサブフローの alias、`check_result = not-executed`)、OTP Form(REQUIRED)
  - この形で次のとおりになった:
    - 未登録の利用者: パスワードの後に `CONFIGURE_TOTP`(Mobile Authenticator Setup)が出て、登録すると認可コードが得られた
    - OTP 登録済み: パスワードの後に OTP を求められ、誤ったコードは `Invalid authenticator code.` で拒否された
    - Passkey(`webauthn-passwordless`)登録済み: conditional UI の Passkey でログインすると、第 2 要素を求められずにアカウントコンソールへ到達した。同じ利用者がパスワードでログインすると OTP を求められた
    - 第 2 要素用の `webauthn` だけを登録済み: パスワードの後に WebAuthn を求められ、それで通った
    - どの利用者も、パスワードだけで認可コードが得られる経路は無かった
  - アカウントコンソールの signing-in ページでは、「Passwordless」側の Set up Passkey が `webauthn-passwordless`、「Two-factor authentication」側が `webauthn` を登録する。
- **Implications**: browser flow の第 2 要素のサブフローは、登録済み・未登録の 2 つの条件付きサブフローに分ける。

### Samba AD の継承 ACE が届く範囲(実験)
- **Context**: bind 用アカウントの権限が、組み込みの特権アカウントに及ぶか。
- **Sources Consulted**: 実験: `debian:bookworm`(Samba 4.17.12)の DC。sysvol の xattr を Docker で書けないため、provision に `xattr_tdb` を使う 2 つの `--option` を付けた(sysvol の ACL の保存先だけが変わり、LDAP の ACL 判定には関係しない)
- **Findings**:
  - `CN=Users` に下の「書き戻しのための権限」の 2 つの継承専用 ACE を付けると、既存の `Administrator` と `krbtgt` にも `OA;CIID` として即座に伝搬した。どちらも `adminCount = 1` だが DACL は `D:AI`(protected でない)で、Samba は AdminSDHolder による保護を行わない。
  - bind 用アカウント(特権グループに属さない)で、`Administrator` と `krbtgt` の `unicodePwd` の置換と `description` の書き換えが成功した。`Administrator` は新しいパスワードで `smbclient -L` に入れ、旧パスワードは `NT_STATUS_LOGON_FAILURE` になった。
  - 対照として、ACE を持たない一般利用者による `Administrator` の書き換えは `00002098: ... has no write property access` で失敗した。
- **Implications**: `CN=Users` に権限を付けると、bind 用アカウントの漏洩がドメインの乗っ取り(krbtgt を含む)に直結する。権限は人間の利用者だけを置く場所に限る必要がある。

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

### ArgoCD v2.12.1 の `admin.enabled`
- **Sources Consulted**: argo-cd v2.12.1 の `docs/operator-manual/user-management/index.md`、`docs/operator-manual/argocd-cm.yaml`、`docs/faq.md`、`util/settings/accounts.go`、`util/settings/settings.go`、`util/session/sessionmanager.go`。argo-helm `argo-cd-7.4.4` の `charts/argo-cd/values.yaml`。稼働中の `argocd-cm`・`argocd-secret` のキー名。
- **Findings**: `argocd-cm` の `admin.enabled: "false"` で `admin` が無効になり、パスワードのログインは `Account admin is disabled` で拒否され、`admin` のトークンも検証で拒否される。無効な間は `argocd-initial-admin-secret` を作らない。chart 7.4.4 は `configs.cm."admin.enabled"`(既定 `true`)で値を描画する。稼働中の `argocd-cm` は Helm(k3s の HelmChart `argocd`)の管理で、`argocd-secret` に `admin.tokens` は無い。
- **Implications**: `ansible/roles/argocd/templates/argocd-helmchart.yaml.j2` の `configs.cm` に足す。Keycloak が止まったときの操作は kubeconfig と `kubectl` になる。

### Keycloak 26.8.4 と provider 5.12.0 の宣言(2026-12-31、実験)
- **Context**: 要件 1、2、9、11.5。設計の宣言が 1 回の適用で成り立ち、2 回目に差分が出ないか。
- **環境**: ローカルの Keycloak 26.8.4、provider `keycloak/keycloak` 5.12.0、Samba AD DC、前段のプロキシ(nginx)。Passkey は Chromium の仮想認証器。
- **版の選定**: 26.8.3・26.8.4 には MFA の登録の回避と Passkey の認証の回避の修正が入る。イメージは `sha256:d6fa62cdbf02f731d58ecc23d26dc90d3696a7bd839d6452189ad19b454bb165`。
- **Findings**:
  - まっさらな realm への 1 回の適用で全リソースができ、2 回目の plan は差分 0。登録やパスワードの変更をした後の plan も差分 0。
  - フローの手順は `priority` の昇順。bindings は全手順への `depends_on` が要る。
  - **漏れたパスワードによる第 2 要素の登録**: 「登録済み」のサブフローが WebAuthn と OTP だけだと、Passkey だけの利用者は「未登録」と判定され、パスワードだけで OTP を登録できた。`webauthn-authenticator-passwordless` を ALTERNATIVE で足すと、Passkey を求められて止まる。`kc_action`、`login-actions` の直接指定、execution ID の偽装、direct grant でも登録できなかった。
  - 第 2 要素を 1 つも持たない利用者は、パスワードだけで最初の OTP を登録できる(要件 2.3 のとおり)。
  - **属性の書き換え**: 既定では、本人がアカウントコンソールで `email` を変えられ、AD の `mail` も変わり、次から `email_verified = true` になる。`keycloak_realm_user_profile` で `edit = ["admin"]` にすると、画面でも Account REST API でも拒否される。AD 側で変えた値は、次のログインで反映される。
  - **direct grant**: 組み込みの `admin-cli` は、パスワード単体でトークンを返す。realm の `direct_grant_flow` に `deny-access-authenticator` だけのフローを結ぶと、全クライアントで拒否される。
  - **総当たりの検知**: 一時的な拒否は AD のアカウントに影響せず、拒否中も Passkey では入れる。永久ロックは AD のアカウントを無効にする。
  - **パスワードの変更**: アカウントコンソールから変えられ、AD に反映され、古い値は LDAPS・SMB・Kerberos で拒否される。5 分を超えたセッションでは再認証を求める。`keycloak-ldap` は `CN=Users` のアカウントを変更できない。
  - **PKCE**: S256 を必須にしたクライアントは、PKCE なしと `plain` の要求を拒否する。
  - **公開範囲の限定**: `/realms/fickledev/` と `/resources/` だけを通す前段で、ログイン、登録、アカウントコンソール、発見、トークン、userinfo、ログアウトがすべて動いた。`/admin/`・`/realms/master/`・`/metrics` は 404。パスの迂回も 404 か 400。
  - **Terraform の接続**: `KC_HOSTNAME` が公開 URL のままでも、`http://localhost:8080` から master のトークンの取得と適用ができた。
  - **ブートストラップのクライアント**: 期限は無い。環境変数の秘密を変えても、作成済みのクライアントの秘密は変わらない。
- **未検証**: Traefik と `kubectl port-forward` を通した動作(実験では nginx と、同じ network namespace の localhost)。実機のテストで確かめる。

### 実機の読み取り調査(2026-12-31)
- **Samba AD**: Debian 13。旧パスワードの猶予 0 は適用済み。`OU=People` の利用者は必要な属性が揃う。方針は複雑性あり、最短 7 文字、履歴 24、最短の変更間隔 1 日、期限なし、ロックアウトなし。
- **Kanidm の利用**: LDAPS と POSIX の利用は無い。残るのは OIDC だけ。
- **Proxmox VE**: 3 ノード、9.3.1(access-control 9.2.6)。realm は `pam` と `pve` だけで、グループは無い。`OpenId.pm` の項目は 2026-12-09 の調査と同じ。`terraform@pve` の ACL は `/`(`TerraformProvisioner`)、`/sdn/zones/localnetwork/vmbr0` と `vmbr1`(`PVESDNUser`)。
- **Home Assistant**: 2026.3.2(chart 0.3.49)。長期アクセストークンは無いため、要件 5.6 は検証用のトークンを発行して確かめる。更新先は 2026.12.4(chart 0.3.99)で、根拠にした認証と `http` のコードは 2026.12.1 と同じ。hass-oidc-auth は v1.4.0 が最新。
- **CNPG**: operator 1.30.0。`Database` と `managed.roles` を使える。
- **Infisical**: 新設するキーと同名のものは無い。Kanidm 専用のキーは design.md の KanidmRemoval に列挙した。
- **OPNsense の host override**: role の `stage_unbound.yml` は宣言にあるものを書くだけで、宣言から消した項目を実機から消さない。

### OPNsense 26.7 の LDAP 認証(2026-12-31)
- **Context**: 要件 12。製品の機能だけで Samba AD のログインと管理者権限が成り立つか。
- **Sources Consulted**: 実機と同じ 26.7.11 のソース(`auth.inc`、`OPNsense/Auth/LDAP.php`、`authgui.inc`、`system_authservers.php`)、`ansible/roles/opnsense/`
- **Findings**:
  - CE は OIDC に対応しない(Business Edition の機能)。LDAP は、検索用アカウントで利用者を引き、その DN で bind する。
  - `ldap_extended_query` は外側の括弧を付けずに書く。`ldap_sync_create_local_users` と `ldap_sync_default_groups` で、初回のログイン時に `admins` のローカル利用者ができる。
  - `webgui.authmode` は並び順に評価する。`Local Database` を先にすると、`root` は AD の停止中も待たない。AD の利用者は約 2 秒遅くなる。
  - `authmode` は console と SSH のパスワード認証にも効く。SSH 鍵と API キーには効かない。
  - `opnsense_system.php` は差分の値を出力するため、`ldap_bindpw` を伏せる改修が要る。
- **未検証**: 実アカウントのログインと、DC を止めたときの `root` のログイン。実機のテストで確かめる。

### 設計の独立レビューで確定した事実(2026-12-31)
- **ArgoCD の UI**(v2.12.1 `ui/src/app/login/components/utils.ts`): ブラウザがトークンを要求し、ID トークンを `argocd.token` の Cookie に入れ、更新しない。provider 5.12.0 は未指定の `web_origins` を空の配列で送り、Keycloak は空の配列を「指定あり」と扱う(`RepresentationToModel.java`)。許可の無い origin は `Invalid origin` で拒否される。ID トークンの期限はアクセストークンと同じで、SSO セッションの上限を超えない(`TokenManager.java`)。
- **Hermes**(v2026.8.31 `plugins/dashboard_auth/self_hosted`): リフレッシュトークンで更新するため、5 分の期限の影響を受けない。
- **`kanidm-data`**: PV の reclaim policy は `Delete`。Application には `resources-finalizer` が付いている。保護の注釈は PVC だけにあり、namespace の削除には効かない。
- **OPNsense の名前解決**: `resolv.conf` は tailnet の DNS を指し、`dc1.ad.fickledev.com` は内部アドレスに解決する。AdGuard Home のプラグインは `primarydns = 1`。
- **Nextcloud**: Pod の reloader の注釈は ConfigMap だけが対象で、Secret の変更では再起動しない。

### トンネル経由の公開名の 403(2026-12-31)
- **Findings**: `kubernetes` トンネル経由の公開名が Cloudflare の error 1000 で 403 になる。k3s-agent-akishima の netplan に検索ドメイン `fickledev.com` があり、このノードの cloudflared が `*.svc.cluster.local` を公開ワイルドカード `*.fickledev.com` へ解決してループする。検索ドメインは、PVE ホストの `/etc/resolv.conf` から cloud-init が引き継いだもの。`terraform/modules/vm` は DNS サーバーだけを宣言し、検索ドメインを宣言しない。
- **Implications**: Terraform で検索ドメインを明示し、VM の現行の設定から外し、Pod を作り直す。Keycloak の公開より先に済ませる。

## Architecture Pattern Evaluation

| Option | Description | Strengths | Risks / Limitations | Notes |
|--------|-------------|-----------|---------------------|-------|
| Keycloak を k3s に置く | gitops-apps に `apps/keycloak` | 既存の Traefik・cloudflared・CNPG・Infisical Operator に乗る。Kanidm と同じ置き場 | k3s の障害で OIDC が止まる(Kanidm と同じ) | 採用 |
| Keycloak の宣言を Terraform で | `terraform-keycloak/`(公式 provider) | `terraform-kanidm/` と同じ形。冪等 | provider の追従 | 採用 |
| Keycloak の宣言を Ansible(community.general の keycloak_* )で | collection 同梱 | 追加の provider 不要 | 認証フローの宣言が弱い。既存の IdP 宣言の形から外れる | 不採用 |

## Design Decisions

### Decision: MFA は realm 全体
- **Context**: 要件 4.6 は forward-auth と console に MFA を求める。
- **Alternatives Considered**:
  1. 2 クライアントだけ browser flow を差し替える
  2. realm の browser flow を MFA 必須にする
- **Selected Approach**: 2。Passkey か、パスワード + 第 2 要素(WebAuthn か OTP)。
- **Rationale**: Kanidm の現状は `idm_all_persons` の既定が `mfa` で、MFA はアカウント単位にかかっている。クライアント単位の差し替えは、別のクライアントで先にパスワードだけで作った SSO セッションを、フローの Cookie 判定が引き継ぐ形になり、差し替えの意味が薄れる。
- **Trade-offs**: Nextcloud・ArgoCD・hermes の Web ログインでも第 2 要素が要る(Kanidm と同じ)。

### Decision: 書き戻しのための権限は `OU=People` の user オブジェクトに限る
- **Context**: Keycloak の bind 用アカウントは、パスワードの置換と、その後の `pwdLastSet` / `userAccountControl` を含む属性の書き込みを行う。
- **Selected Approach**: 人間の利用者を `OU=People`(spec `unified-identity-directory` の SambaAdDc が作る)に置き、その OU に継承専用で、user クラスのオブジェクトに対する Reset Password(拡張権)と Write Property(全属性)を与える。`CN=Users` には与えない。Domain Admins には入れない。
- **Rationale**: 実験で、これより狭い権限では書き戻しが失敗した。`CN=Users` に付けると `Administrator` と `krbtgt` にも効く(「Samba AD の継承 ACE が届く範囲」)。OU に限れば、組み込みのアカウントとサービスアカウントには及ばない。
- **Trade-offs**: bind 用アカウントのパスワードが漏れると、全利用者のパスワードを書き換えられる。値は Infisical だけに置き、Keycloak の Pod と DC の Ansible 実行時にしか渡さない。

### Decision: 旧パスワードの猶予を 0 にする
- **Context**: 要件 6.2。
- **Selected Approach**: DC の `smb.conf` に `old password allowed period = 0`。
- **Rationale**: 既定の 60 分では、変更後も旧パスワードで NTLM と LDAP bind が通ることを実験で確認した。

### Decision: Keycloak に人の管理者を置かない
- **Context**: 要件 1.3。
- **Selected Approach**: 起動時のブートストラップで、master realm に管理用のサービスクライアントだけを作る。Terraform と `kcadm.sh` は、`kubectl port-forward` の localhost からこのクライアントで接続する。管理コンソールと管理 API は公開しない。
- **Alternatives Considered**: `fickledev` realm の利用者に `realm-admin` を与え、管理コンソールを公開する案。日常の操作は Terraform とアカウントコンソールで足り、公開する面が増えるため採らない。
- **Trade-offs**: 利用者が Passkey と OTP の両方を失ったときの取り消しは、`kubectl` を使える環境が要る。

### Decision: ホスト名は `idp.fickledev.com`
- **Context**: ユーザーの決定。
- **Trade-offs**: issuer と Passkey の RP ID がこの名前に固定される。変えると、登録済みの Passkey は使えなくなる。

### Decision: OPNsense の検索用アカウントを分ける
- **Alternatives Considered**: メール用の `mail-ldap-search` を共用する案。
- **Rationale**: OPNsense は bind のパスワードを `config.xml` に平文で持ち、設定の控えにも残る。漏洩と更新の影響をメールに広げない。

### Decision: Keycloak の DB は既存の `postgres-cluster`
- **Selected Approach**: CNPG の `Database` リソースで `keycloak` を作り、所有ロールは `postgres-cluster` の `managed.roles` で Infisical の値から宣言する。
- **Rationale**: `postgres-cluster` は Garage への継続的な退避を既に持つ。Keycloak の DB には、AD から取り込んだ利用者の写しのほかに、Passkey・OTP の資格情報とセッションが入る。新しい CNPG クラスタを作ると、退避も別に組む必要がある。

## Risks & Mitigations
- bind 用アカウントの権限が広い — 権限の継承先を `OU=People` の user オブジェクトに限る。値は Infisical だけに置く。

### Infisical の `prod` のキー(2026-12-09、キー名だけを取得。全 102 キー)
- 本 spec に関係する実在のキー: `KANIDM_ADMIN_PASSWORD`、`KANIDM_OIDC_DEV_PLATFORM_SERVICES_CLIENT_SECRET`、`KANIDM_OIDC_DEV_PLATFORM_WORKSPACE_CLIENT_SECRET`、`KANIDM_OIDC_FORWARD_AUTH_CLIENT_SECRET`、`NEXTCLOUD_OIDC_CLIENT_SECRET`、`TF_VAR_kanidm_oidc_guacamole_client_secret`、`TF_VAR_kanidm_token`、`TF_VAR_proxmox_api_token_id`、`PROXMOX_API_TOKEN_ID`。
- e7b40f7 時点の design の Data Contracts の新設のキー(`TF_VAR_keycloak_ldap_bind_password`、`TF_VAR_keycloak_client_secret`、`KEYCLOAK_DB_PASSWORD`、`TF_VAR_oidc_*_client_secret`)は未登録。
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
- [Keycloak 26.8.4](https://github.com/keycloak/keycloak/releases/tag/26.8.4)、[terraform-provider-keycloak v5.12.0](https://github.com/keycloak/terraform-provider-keycloak/tree/v5.12.0/docs/resources)
- [OPNsense: LDAP](https://docs.opnsense.org/manual/how-tos/user-ldap.html)
- [Proxmox VE User Management](https://pve.proxmox.com/pve-docs/chapter-pveum.html) — OpenID Connect realm、Groups mapping
- [bpg/terraform-provider-proxmox v0.111.1 docs/resources](https://github.com/bpg/terraform-provider-proxmox/tree/v0.111.1/docs/resources)
- [Home Assistant core 2026.12.1 proxmoxve](https://github.com/home-assistant/core/tree/2026.12.1/homeassistant/components/proxmoxve)
- [Argo CD v2.12.1 user management](https://github.com/argoproj/argo-cd/blob/v2.12.1/docs/operator-manual/user-management/index.md)、[accounts.go](https://github.com/argoproj/argo-cd/blob/v2.12.1/util/settings/accounts.go)、[sessionmanager.go](https://github.com/argoproj/argo-cd/blob/v2.12.1/util/session/sessionmanager.go)
- [argo-helm argo-cd-7.4.4 values.yaml](https://github.com/argoproj/argo-helm/blob/argo-cd-7.4.4/charts/argo-cd/values.yaml)
- [Keycloak downloads](https://www.keycloak.org/downloads) — 26.8.2
- [Keycloak Server Administration Guide](https://www.keycloak.org/docs/latest/server_admin/index.html) — Passkeys、Conditional flows、LDAP の Import Users
- [MSADUserAccountControlStorageMapper.java @26.8.2](https://github.com/keycloak/keycloak/blob/26.8.2/federation/ldap/src/main/java/org/keycloak/storage/ldap/mappers/msad/MSADUserAccountControlStorageMapper.java) — パスワード更新後の `pwdLastSet` / `userAccountControl` の書き込み
- [terraform-provider-keycloak v5.11.0 docs](https://github.com/keycloak/terraform-provider-keycloak/tree/v5.11.0/docs/resources) — `realm` / `openid_client` / `ldap_user_federation`
- [hass-oidc-auth v1.4.0](https://github.com/christiaangoossens/hass-oidc-auth/tree/v1.4.0)、[faq.md](https://github.com/christiaangoossens/hass-oidc-auth/blob/v1.4.0/docs/faq.md)、[configuration.md](https://github.com/christiaangoossens/hass-oidc-auth/blob/v1.4.0/docs/configuration.md)、[Discussion #67](https://github.com/christiaangoossens/hass-oidc-auth/discussions/67)
- [Home Assistant core 2026.12.1 auth providers](https://github.com/home-assistant/core/tree/2026.12.1/homeassistant/auth/providers)、[auth_provider_homeassistant.py](https://github.com/home-assistant/core/blob/2026.12.1/homeassistant/components/config/auth_provider_homeassistant.py)、[http/config.py](https://github.com/home-assistant/core/blob/2026.12.1/homeassistant/components/http/config.py)
- [pajikos/home-assistant-helm-chart 0.3.95](https://github.com/pajikos/home-assistant-helm-chart/tree/home-assistant-0.3.95/charts/home-assistant)、[0.3.49](https://github.com/pajikos/home-assistant-helm-chart/tree/home-assistant-0.3.49/charts/home-assistant)
- [user_oidc v8.13.0](https://github.com/nextcloud/user_oidc/tree/v8.13.0) — `LoginController`、`ProvisioningService`
- [terraform-provider-cloudflare v5.19.0 zero_trust_access_policy](https://github.com/cloudflare/terraform-provider-cloudflare/blob/v5.19.0/docs/resources/zero_trust_access_policy.md)
