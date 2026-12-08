# Design Document

## Overview
**Purpose**: ホームラボの利用者のアカウントを Samba AD の 1 つに揃える。SMB・SSH・メールは Samba AD が直接認証し、Web サービスは Samba AD を LDAP federation で参照する Keycloak が OIDC で認証する。パスワードは Samba AD だけが持ち、どの経路から変更しても全経路に同時に効く。

**Users**: 利用者は、同じアカウント名とログインパスワードで、NAS の SMB 共有と SSH、メールクライアント、各 Web サービスに入る。Web サービスには Passkey でも入れる。管理者は Samba AD に利用者を作るだけで、連携先ごとの登録をしない。

**Impact**: Kanidm(k3s の `kanidm`、`terraform-kanidm/`、`kanidm_unixd`、NAS の Kanidm → tdbsam 同期ジョブ `nas-smb-sync`)を撤去する。新しく Proxmox VM の Samba AD DC と、k3s の Keycloak を置く。OIDC の 6 連携、メール基盤 2 系統、NAS の SMB と SSH の向き先を切り替え、Home Assistant を OIDC に載せる。Gitea のローカル管理者 `giteaadmin` と Home Assistant の owner を統合アカウントに結び付け、両者のローカルのパスワード認証を止める。ArgoCD と Cloudflare Access のグループによる認可を外す。

### Goals
- すべての連携先で、Samba AD の同じアカウント名とパスワードで認証が成立する(1.1〜1.5、2.1〜2.3、3.1、3.2、4.2、5.1〜5.3)
- パスワードの変更が、変更の直後から全経路に効き、旧パスワードは全経路で拒否される(6.1、6.2)
- Web サービスで Passkey を使え、パスワード単体では入れない(4.3、4.6)
- 移し替えの前と同じ利用者が、各連携先で同じ利用者として扱われる(4.4)
- Kanidm とその連携の構成が、コードと稼働中の構成から消える(7.1〜7.4)
- Samba AD と Keycloak の構成が IaC で再現でき、2 回目の適用で変更が出ない(8.1〜8.4)

### Non-Goals
- グループによる連携先ごとの認可(4.5)
- Gen10 の新 NAS、TrueNAS、Guacamole の撤去、dev-platform 系の移し替え
- Kanidm の利用者のパスワードの移行(Kanidm からはハッシュを取り出せない。利用者は Samba AD で新しいパスワードを設定する)

## Boundary Commitments

### This Spec Owns
- Samba AD DC の VM(`terraform/locals.tf` の 1 エントリ)と、その構成(Ansible role `samba_ad_dc`。ドメインの作成、TLS、パスワードの方針、サービスアカウントとその権限)
- Keycloak の稼働(gitops-apps の `apps/keycloak`)と、realm・LDAP federation・認証フロー・OIDC クライアントの宣言(`terraform-keycloak/`)
- 各連携先の IdP の向き先と、それに伴う設定(oauth2-proxy、ArgoCD、Gitea、Nextcloud、hermes-dashboard、Cloudflare Access、Beszel の照合メール)
- Home Assistant の OIDC 化(カスタム統合 `auth_oidc` の導入、owner の結び付け、`kiosk` の削除、ローカルのパスワード認証の無効化、`/` の forward-auth の撤去)
- Gitea のローカル管理者 `giteaadmin` の統合アカウントへの結び付けと、Gitea のパスワード認証の停止(1.23 以降への更新を含む)
- メール基盤 2 系統の LDAP 認証とアドレス解決
- NAS の AD メンバー化(SMB と SSH)と、spec `nas-smb-kanidm-auth` が入れた同期ジョブ一式と tdbsam の登録の撤去
- Kanidm と、Kanidm のためだけにある構成・シークレット・名前解決・監視の撤去
- steering の Kanidm に関する記述の更新

### Out of Boundary
- 人間の利用者の作成と、その属性・パスワード・Keycloak の管理者ロールの付与(Samba AD と Keycloak の上で運用者が行う。コードは宣言しない)
- OPNsense の Unbound の設定(手作業。spec `opnsense-iac` が宣言化を扱う)
- Guacamole の Access アプリ・ポリシー・トンネルの撤去(IdP の参照の付け替えだけを行う)
- dev-platform 系の OIDC クライアントと、それに依る設定の移し替え
- spec `nas-smb-kanidm-auth` の文書の変更。その spec の実装物(同期ジョブ一式、`terraform-kanidm/nas.tf`、tdbsam の登録)は Kanidm のためだけにある構成として本 spec が撤去する

### Allowed Dependencies
- Proxmox(`terraform/` の `vms`、Debian 12 テンプレート)、PBS(`pbs_backup_targets`)
- k3s の Traefik、cloudflared(`kubernetes-tunnel`)、CNPG の `postgres-cluster`、Infisical Operator、Reflector が複製する `tls-fickledev-com`
- Cloudflare の DNS-01(`CLOUDFLARE_DNS01_API_TOKEN`)
- OPNsense の Unbound による `ad.fickledev.com` の転送(手作業)
- Tailscale(VPS → DMZ の経路。OPNsense が `192.168.1.0/24` を広告済み)

### Revalidation Triggers
- Keycloak のメジャー更新。`MSADUserAccountControlStorageMapper` の書き込み対象、Passkey の設定項目、LDAP federation の設定キーが変わりうる
- terraform-provider-keycloak の更新(完全一致で固定する)
- Samba のメジャー更新。`old password allowed period`、`idmap_ad` の挙動が変わりうる
- docker-mailserver の更新。既定の `auth-ldap.conf.ext` の `fields` の形が変わると、`dovecot.cf` の上書きが合わなくなる
- 利用者の印(`uidNumber`)の規則を変える変更
- DC のホスト名・ドメイン名の変更(証明書、各クライアントの接続先、OPNsense の転送、CoreDNS と VPS の固定が連動する)
- Home Assistant の更新と `auth_oidc` の更新(`auth_providers: []` の後のログイン画面の不具合の報告がある。`automatic_user_linking` の照合の規則)
- Gitea の更新(`ENABLE_PASSWORD_SIGNIN_FORM`・`ENABLE_BASIC_AUTHENTICATION`・`ENABLE_PASSKEY_AUTHENTICATION` と `[oauth2_client]` の結び付けの規則)
- Nextcloud `user_oidc` の更新(soft auto provision による既存の利用者の引き当て)

## Architecture

### Existing Architecture Analysis
- 認証基盤は k3s の Kanidm 1.11.1 だけ。宣言は `terraform-kanidm/`(HCP ワークスペース `kanidm-identity`)。人間の利用者とその所属は宣言しない。
- OIDC は 6 クライアント。すべて `idm_all_persons` に結ばれ、グループで絞るのは ArgoCD の RBAC と Cloudflare Access のポリシーだけ。MFA は Kanidm ドメインの既定(`credential_type_minimum = mfa`)でアカウント単位にかかる。
- メールは、VPS の docker-mailserver(Postfix の宛先照合 + submission の認証)と、k3s の `mailbox`(IMAP・LMTP)が、`ldaps.kanidm.fickledev.com` にアプリケーションパスワードで bind する。名前は OPNsense の host override(`192.168.1.151`)、VPS の `/etc/hosts`(`vps_proxy_static_dns_overrides`)、k3s の CoreDNS の上書き(`coredns-custom` の `mailbox.server`。kanidm の Service に固定)で解決する。
- NAS は `kanidm_unixd` で SSH ログインを受ける。SMB は spec `nas-smb-kanidm-auth` の実装で、Kanidm の RADIUS 秘密を tdbsam へ写す同期ジョブ(`nas-smb-sync` の service と timer、`files/nas-smb-sync.py`、読み取り用のサービスアカウント `nas_smb_sync`)を通して Kanidm の利用者を受ける。共有は `force user` / `force group = nextcloud` で、`valid users` は無い。tdbsam の登録は `nextcloud` と `tochi`(同期ジョブが登録)。NAS には Kanidm の人間の利用者のファイルとホームは無い。
- `nextcloud` の SMB 資格情報の消費者は無い。k3s の Nextcloud は共有を NFS(`all_squash` で `nextcloud`)でマウントし、SMB を使わない(`smbstatus` は 0 件)。`NEXTCLOUD_SMB_USER` は `force user` と NFS の所有者の名前として使われ、`NEXTCLOUD_SMB_PASSWORD` は tdbsam の `nextcloud` の登録にだけ使われる。
- NAS にはローカル管理者 `tochi`(uid 1001、`sudo` 所属、Ansible の接続ユーザー)と `debian` がある。
- Kanidm を介さない独自アカウント:
  - Gitea 1.22.6: 利用者はローカルの管理者 `giteaadmin`(uid 1)だけ。認証ソースは id 3 の `kanidm`(OAuth2)で、OAuth2 で入った利用者は 0。role の既定値 `gitea_admin` は host_vars で `giteaadmin` に上書きされている。
  - Home Assistant 2026.3.2(chart `pajikos/home-assistant` 0.3.49、gitops-apps の `apps/home-assistant`): ローカルアカウントは owner(ユーザー名はメールアドレス形式)、`kiosk`(system-users)、システム生成の `Home Assistant Content`。`/` は forward-auth の後ろにあり、HA 自身のログインも求める(二重)。`/api` は `local-whitelist` だけ。Service が LoadBalancer で `172.16.0.150`〜`152` の `8080` に直接公開され、forward-auth を通らない経路がある。
  - garage-webui 1.1.0 はローカルアカウントを持たない(forward-auth だけ)。
  - Nextcloud 35.0.2(`user_oidc` 8.13.0): 利用者は `tochi`(backend `Database`、admin)だけで、`oc_user_oidc` は 0 行。
- 名前解決: k3s の 3 ノードと NAS は `192.168.1.1`(OPNsense の Unbound)を参照する。`ad.fickledev.com` の domain override は未設定で、`dc1.ad.fickledev.com` は公開 DNS の `*.fickledev.com` ワイルドカード(Cloudflare)に解決される。VPS は tailscale の DNS(`100.100.100.100`、Resolver `192.168.1.1`)と `/etc/hosts` の固定を使い、docker-mailserver のコンテナは `100.100.100.100` を引く。
- 詳細は `research.md` の「現行構成」。

### Architecture Pattern & Boundary Map

```mermaid
graph LR
    User --> Browser
    User --> MailClient
    User --> SmbClient
    User --> SshClient
    Browser --> CfAccess
    Browser --> Traefik
    Traefik --> OAuth2Proxy
    Traefik --> Keycloak
    Traefik --> ArgoCD
    Traefik --> Nextcloud
    Traefik --> Hermes
    Traefik --> HomeAssistant
    Browser --> Gitea
    CfAccess --> Keycloak
    OAuth2Proxy --> Keycloak
    ArgoCD --> Keycloak
    Gitea --> Keycloak
    Nextcloud --> Keycloak
    Hermes --> Keycloak
    HomeAssistant --> Keycloak
    Keycloak --> KeycloakDb
    Keycloak --> SambaAD
    MailClient --> Dms
    MailClient --> Dovecot
    Dms --> SambaAD
    Dovecot --> SambaAD
    SmbClient --> Nas
    SshClient --> Nas
    Nas --> SambaAD
```

- **Selected pattern**: ディレクトリ 1 つ(Samba AD)+ OIDC の仲介 1 つ(Keycloak)。パスワードと利用者の実体は Samba AD だけが持ち、Keycloak は検証と書き戻しを LDAP で Samba AD に委ねる。
- **Domain boundaries**: パスワードを検証するのは Samba AD だけ(LDAP bind、NTLM、Kerberos)。Keycloak が独自に持つのは、Passkey・OTP の資格情報、セッション、AD から取り込んだ利用者の写し(federation link 付き)だけ。連携先は OIDC か LDAP か winbind で Samba AD に聞き、利用者を独自に登録しない。
- **利用者の印**: 利用者は `uidNumber` を持つ。サービスアカウントは持たない。Keycloak・Postfix・Dovecot はフィルタ `(uidNumber=*)` で、NAS は `idmap_ad` が `uidNumber` の無いアカウントを解決しないことで、サービスアカウントを利用者として扱わない。グループは条件に使わない。
- **Existing patterns preserved**: VM は `terraform/locals.tf` の `vms` + Ansible role。k3s のワークロードは gitops-apps。IdP の宣言は独立した Terraform ルートモジュールと HCP ワークスペース。シークレットは Infisical(Ansible は `lookup('env')`、Terraform は `TF_VAR_`、k8s は `InfisicalStaticSecret`)。人間の利用者は宣言しない。
- **New components rationale**: Samba AD は Kerberos・NT ハッシュ・LDAP 書き込みを持つ唯一の選択肢として、Keycloak は Samba AD が持たない OIDC と Passkey のために置く。

### Technology Stack

| Layer | Choice / Version | Role in Feature | Notes |
|-------|------------------|-----------------|-------|
| ディレクトリ | Samba 4.17.12(Debian 12、AD DC) | アカウント・パスワード・LDAP・Kerberos・NTLM | VM テンプレートが Debian 12 のため。4.17.12 で書き戻しを実験済み |
| IdP | Keycloak 26.8.2(`quay.io/keycloak/keycloak@sha256:b12c63c2...`) | OIDC、Passkey、MFA、AD へのパスワードの書き戻し | k3s |
| IdP の宣言 | Terraform + `keycloak/keycloak` 5.11.0(完全一致で固定) | realm、LDAP federation、フロー、クライアント | HCP ワークスペース `keycloak-identity` |
| DB | CNPG `postgres-cluster`(既存) | Keycloak の DB | `Database` リソースで追加 |
| LDAPS の証明書 | certbot + `python3-certbot-dns-cloudflare`(Debian パッケージ) | `dc1.ad.fickledev.com` の公開 CA 証明書 | DNS-01 |
| NAS | Samba 4.17 / winbind(`idmap_ad`、rfc2307) | AD メンバー。SMB と SSH の認証 | 既存の NAS |
| メール | docker-mailserver v16.0.0(既存)、Dovecot 2.4.0(既存) | LDAP の検索 + bind で認証、`mail` 属性で宛先を解決 | ダイジェストは変えない |
| Git ホスティング | Gitea 1.22.6 → 28.4.0(2026-11-15 公開の最新安定版。1.28 から番号の `1.` が外れた) | OIDC だけでログインさせる | `ENABLE_PASSWORD_SIGNIN_FORM` は 1.23.0 で入った。中間版を経由せずに上げられる |
| Home Assistant の OIDC | `auth_oidc`(hass-oidc-auth)v1.4.0、`hass-oidc-auth.zip` の sha256 `b0d27b8128ccc9bdca9f0962fd5fa44c5c790c34fa6c01851b73a8ac4b43a0fb` | HA の OIDC ログイン | 上流の最小対応版は HA 2025.11。結び付けとローカル認証の無効化の挙動はローカル実験で確認済み |

## File Structure Plan

### Directory Structure
```
terraform-keycloak/                      # terraform-kanidm/ と同じ形の独立ルートモジュール
├── backend.tf                           # HCP ワークスペース keycloak-identity
├── versions.tf                          # keycloak/keycloak 5.11.0 を完全一致で固定
├── providers.tf                         # client_credentials(ブートストラップのサービスクライアント)
├── variables.tf                         # URL、管理クライアントの秘密、bind パスワード、各クライアントの秘密
├── realm.tf                             # realm fickledev、Passkey、パスワード方針なし、ユーザープロファイル
├── federation.tf                        # LDAP federation(AD、WRITABLE)
├── flows.tf                             # browser flow(Passkey か、パスワード + 第 2 要素)
├── clients.tf                           # OIDC クライアント 7 件
└── README.md                            # ブートストラップと適用手順
ansible/roles/samba_ad_dc/
├── defaults/main.yml                    # レルム、ドメイン、ホスト名、サービスアカウント名
├── tasks/main.yml                       # provision、smb.conf、TLS、方針、サービスアカウント、ACL
├── templates/smb.conf.j2                # DC の smb.conf
├── templates/certbot-deploy-hook.sh.j2  # 証明書の更新後に samba-ad-dc を再起動する
└── handlers/main.yml
ansible/playbooks/samba_ad_dc.yml
ansible/inventory/host_vars/samba-ad/main.yml
ansible/roles/nas/tasks/ad_member.yml    # winbind、NSS、PAM、sudoers、AD への参加
ansible/roles/nas/templates/sudoers-domain-users.j2
gitops-apps/apps/keycloak/
├── namespace.yaml
├── deployment.yaml                      # Keycloak(start、proxy-headers、hostname)
├── service.yaml
├── ingressroute.yaml                    # id.fickledev.com
├── infisical-secret.yaml                # DB パスワード、ブートストラップの管理クライアント
└── kustomization.yaml
gitops-apps/apps/postgres/keycloak-database.yaml   # CNPG Database keycloak
```

### Modified Files
- `terraform/locals.tf` — `vms` に `samba-ad` を追加する
- `terraform/cloudflare_dns.tf` — `tunnel_cnames` の `kanidm` を `id`(`id.fickledev.com`)に置き換える。`ldaps.kanidm` のコメントを削る
- `terraform/cloudflare_zero_trust.tf` — トンネルの ingress の `kanidm` を `id`(Traefik 経由)に置き換える。IdP を Keycloak に置き換え、console のポリシーを `login_method` にする。guacamole のアプリとポリシーは、IdP の参照だけを付け替える
- `terraform/variables.tf` — `kanidm_oidc_guacamole_client_secret` を `oidc_cloudflare_access_client_secret` に置き換える
- `.github/workflows/ci.yml` — Terraform の matrix の `terraform-kanidm` を `terraform-keycloak` にする。`ruff check` / `ruff format --check` の対象から `ansible/roles/nas/files/nas-smb-sync.py` を外す
- `ansible/inventory/inventory.yml` — `samba-ad` ホストを追加する(`target_hosts` と専用グループ)
- `ansible/inventory/host_vars/pbs/main.yml` — `pbs_backup_targets` に `samba-ad` を追加する
- `ansible/playbooks/site.yml` — `samba_ad_dc.yml` を `nas` より前に import する
- `ansible/playbooks/nas.yml` — `kanidm_unixd` と `systemd_failure_notify` を外す(後者は同期ジョブの `OnFailure` のためだけに置かれている。NAS への `systemd_failure_notify` の適用は `host_health.yml` に残る)
- `ansible/inventory/host_vars/nas/main.yml` — `kanidm_unixd_*` を削り、AD メンバーの変数を置く
- `ansible/roles/nas/tasks/main.yml` — `smb_kanidm_sync.yml` の import を外し、`ad_member.yml` を import する
- `ansible/roles/nas/tasks/smb_share.yml`・`templates/smb.conf.j2` — `security = ADS` に変え、tdbsam の `nextcloud` の登録(資格情報の確かめと `smbpasswd -a`)と `nas_smb_password` の assert をやめる。`force user` / `force group` は既にあるので変えない
- `ansible/roles/nas/defaults/main.yml` — `nas_smb_password` と `nas_smb_sync_*` を削る。`nas_smb_user`(`NEXTCLOUD_SMB_USER`)は残す
- `ansible/roles/nas/handlers/main.yml` — `Reload systemd daemon` と `Restart nas-smb-sync timer` を削る(同期ジョブだけが使う)
- `ansible/roles/mailserver/{defaults/main.yml,templates/compose.yaml.j2,templates/dovecot.cf.j2,templates/ldap.conf.j2}` — 接続先とフィルタを Samba AD に変える。`templates/user-patches.sh.j2` とその配置タスクを削る
- `ansible/roles/vps_proxy/defaults/main.yml` — `vps_proxy_static_dns_overrides` を `dc1.ad.fickledev.com` → `192.168.1.203` に置き換える
- `ansible/roles/gitea/{defaults/main.yml,tasks/main.yml,tasks/_oidc_auth_source.yml}`、`ansible/inventory/host_vars/gitea/main.yml` — `gitea_version`、認証ソース名・発見 URL・秘密の供給元、`[oauth2_client]` の 3 項目、`[service]` の 3 項目、`gitea_admin_create: false` と `gitea_admin_password`(`GITEA_ADMIN_PASSWORD`)の削除
- `ansible/roles/argocd/{defaults/main.yml,templates/argocd-helmchart.yaml.j2}` — issuer、groups の要求と RBAC
- `ansible/inventory/group_vars/console/main.yml` — `beszel_hub_trusted_user_email`、Gatus の DNS 監視
- `ansible/roles/console_proxy/{defaults/main.yml,templates/Caddyfile.j2}` — コメントの Kanidm を Keycloak にする
- `ansible/inventory/group_vars/all/vault.yml.example` — 変数名の一覧を更新する(`vault_nas_smb_sync_kanidm_token` を削る)
- `docs/mail-client-setup.md` — アプリケーションパスワードの手順を、ログインパスワードでの設定に書き換える
- `.kiro/steering/{product,tech,structure}.md` — 認証基盤の記述を Samba AD + Keycloak にする
- gitops-apps: `apps/oauth2-proxy/{deployment,infisical-secret,error-redirect-middleware}.yaml`、`apps/common/middlewares.yaml`、`apps/code-server/deployment.yaml`、`apps/hermes-agent/{values.yaml,README.md}`、`apps/nextcloud/{scripts/configure.sh,scripts/reassign-account.sh,infisical-secrets.yaml}`、`apps/mailbox/{configmap,deployment,service,networkpolicy,clamav}.yaml`、`apps/postgres/{postgres-cluster.yaml,kustomization.yaml}`、`apps/home-assistant/values.yaml`(`auth_oidc` の導入、`configuration`、`/` の Ingress の forward-auth の middleware の削除)、`apps/coredns-custom/configmap.yaml`(`mailbox.server` を `samba-ad.server` に置き換える)、`.kiro/steering/product.md`(認証基盤の記述)
- 削除: `terraform-kanidm/`(`nas.tf` を含む)、`ansible/roles/kanidm_unixd/`、`ansible/roles/mailserver/templates/user-patches.sh.j2`、`ansible/roles/nas/tasks/smb_kanidm_sync.yml`、`ansible/roles/nas/files/nas-smb-sync.py`、`ansible/roles/nas/templates/nas-smb-sync.{service,timer}.j2`、`scripts/test_nas_smb_sync.py`、gitops-apps の `apps/kanidm/`

## System Flows

### パスワードの変更
```mermaid
sequenceDiagram
    participant U as User
    participant K as Keycloak
    participant A as SambaAD
    participant C as AnyConsumer
    U->>K: account console update password
    K->>A: modify unicodePwd as keycloak-ldap
    K->>A: modify pwdLastSet and userAccountControl
    A-->>K: success
    U->>C: login with new password
    C->>A: LDAP bind or NTLM or Kerberos
    A-->>C: ok
```
- パスワードは Samba AD にしかないので、反映の待ち時間も同期も無い(6.1)。Keycloak 経由でなく、Windows のパスワード変更や `kpasswd` で変えても同じ。
- `old password allowed period = 0` により、旧パスワードは変更の直後から NTLM と LDAP bind でも拒否される(6.2)。

### Web ログイン
```mermaid
sequenceDiagram
    participant U as User
    participant R as RelyingParty
    participant K as Keycloak
    participant A as SambaAD
    U->>R: access
    R->>K: authorization request with PKCE
    alt passkey
        U->>K: WebAuthn assertion
    else password
        U->>K: username and password
        K->>A: search uidNumber present then bind as user
        A-->>K: ok
        U->>K: second factor WebAuthn or OTP
    end
    K-->>R: code then ID token
```
- 第 2 要素を未登録の利用者は、パスワードでの初回ログイン時に OTP の登録を求められる(Keycloak の `CONFIGURE_TOTP`)。Passkey は Keycloak のアカウントコンソールで登録する。

### メールの認証と配送
- submission(VPS):Postfix → Dovecot の `passdb ldap` が `mail-ldap-search` で `(&(objectClass=user)(sAMAccountName=%{user})(uidNumber=*))` を検索し、見つかった DN と利用者のパスワードで bind する。
- 宛先の照合(VPS):Postfix が `(&(objectClass=user)(mail=%s)(uidNumber=*))` で検索する。
- IMAP・LMTP(k3s):`passdb ldap` は VPS と同じ方式。`userdb ldap` は `sAMAccountName` と `mail` のどちらでも引き、`sAMAccountName` の小文字を利用者名と home にする。宛先アドレスとログイン名が同じ home に揃う(5.3)。

## Requirements Traceability

| Requirement | Summary | Components | Interfaces | Flows |
|-------------|---------|------------|------------|-------|
| 1.1 | アカウントは Samba AD だけ | SambaAdDc, KeycloakFederation | LDAP federation(Import は写し) | — |
| 1.2 | 同じ名前とパスワード | 全体 | `sAMAccountName` + AD のパスワード | 全フロー |
| 1.3 | 連携先のローカルユーザーを使わない | NasAdMember, MailAuth, RelyingParties | tdbsam の登録の撤去、LDAP 認証、Gitea の `ENABLE_PASSWORD_SIGNIN_FORM=false`、HA の `auth_providers: []` | — |
| 1.4 | 別の資格情報を使わない | MailAuth, NasAdMember | アプリケーションパスワード・RADIUS 秘密の不使用 | — |
| 1.5 | Keycloak 独自の利用者で認証しない | KeycloakRealm | master realm はサービスクライアントだけ、federation | — |
| 2.1〜2.3 | SMB の認証 | NasAdMember | `security = ADS`、winbind | — |
| 3.1, 3.2 | SSH ログイン | NasAdMember | `idmap_ad`、pam_winbind | — |
| 4.1 | OIDC の受け持ち | KeycloakClients, RelyingParties | issuer `https://id.fickledev.com/realms/fickledev` | Web ログイン |
| 4.2 | AD のパスワードで認証 | KeycloakFederation | LDAP bind | Web ログイン |
| 4.3 | Passkey | KeycloakRealm, KeycloakFlows | `passwordless_passkeys_enabled` | Web ログイン |
| 4.4 | 同じ利用者として扱う | RelyingParties | Nextcloud の soft auto provision、Gitea のメール一致の自動結び付け、HA の `automatic_user_linking` | — |
| 4.5 | グループの認可を持たない | ArgoCdOidc, CfAccess, NasAdMember | `policy.default`、`login_method`、`uidNumber` | — |
| 4.6 | パスワード単体を拒否 | KeycloakFlows | realm の browser flow | Web ログイン |
| 5.1, 5.2 | IMAP・SMTP の認証 | MailAuth | 検索 + bind | メール |
| 5.3 | 宛先の解決 | MailAuth | `mail` 属性、`userdb ldap` | メール |
| 5.4 | 既定設定の打ち消しに依らない | MailAuth | `dovecot.cf` の公式上書き、`user-patches.sh` の撤去 | — |
| 6.1, 6.2 | パスワードの一元的な変更 | SambaAdDc, KeycloakFederation | WRITABLE、`old password allowed period = 0` | パスワードの変更 |
| 7.1〜7.4 | Kanidm の撤去 | KanidmRemoval | 削除するファイル・資源の一覧 | 移行 |
| 8.1 | 宣言 | SambaAdDc, KeycloakDeploy, KeycloakRealm | Ansible、gitops-apps、Terraform | — |
| 8.2 | 人間の利用者を宣言しない | 全体 | 利用者の作成は手作業 | — |
| 8.3 | シークレットは Infisical | 全体 | Infisical のキー一覧 | — |
| 8.4 | 冪等 | SambaAdDc, NasAdMember, KeycloakRealm | 状態を確かめてから変える | — |

## Components and Interfaces

| Component | Domain/Layer | Intent | Req Coverage | Key Dependencies | Contracts |
|-----------|--------------|--------|--------------|------------------|-----------|
| SambaAdDc | VM / Ansible | ドメイン、方針、サービスアカウント、TLS | 1.1, 6.1, 6.2, 8.1, 8.3, 8.4 | Proxmox (P0), Cloudflare DNS-01 (P0) | State |
| KeycloakDeploy | k3s / gitops-apps | Keycloak の稼働と公開 | 4.1, 8.1, 8.3 | CNPG (P0), Traefik (P0), cloudflared (P0) | — |
| KeycloakRealm | Terraform | realm、federation、フロー | 1.5, 4.2, 4.3, 4.6, 6.1 | SambaAdDc (P0) | State |
| KeycloakClients | Terraform | OIDC クライアント 7 件 | 4.1, 4.5 | KeycloakRealm (P0) | API |
| RelyingParties | Ansible / gitops-apps / Terraform | 各連携先の向き先と、ローカルアカウントの結び付け・パスワード認証の停止 | 1.3, 4.1, 4.4, 4.5 | KeycloakClients (P0) | — |
| MailAuth | Ansible / gitops-apps | メールの認証と宛先解決 | 1.3, 1.4, 5.1〜5.4 | SambaAdDc (P0) | — |
| NasAdMember | Ansible | NAS の SMB と SSH | 1.3, 1.4, 2.1〜2.3, 3.1, 3.2, 4.5 | SambaAdDc (P0) | — |
| KanidmRemoval | 全リポジトリ | Kanidm の撤去 | 7.1〜7.4 | すべての切り替えの完了 (P0) | — |

### ディレクトリ

#### SambaAdDc(`ansible/roles/samba_ad_dc`、VM `samba-ad`)

| Field | Detail |
|-------|--------|
| Intent | AD ドメインを作り、パスワードの方針・TLS・サービスアカウントとその権限を宣言どおりに保つ |
| Requirements | 1.1, 6.1, 6.2, 8.1, 8.3, 8.4 |

**Responsibilities & Constraints**
- VM: `samba-ad`、VMID 203、node `n100`、2 コア、2048 MiB、32 GB、`ip0 = 192.168.1.203`、`ip1 = 172.16.0.203`。
- ドメイン: DNS ドメイン `ad.fickledev.com`、レルム `AD.FICKLEDEV.COM`、NetBIOS 名 `FICKLEDEV`、DC のホスト名 `dc1.ad.fickledev.com`、DNS バックエンド `SAMBA_INTERNAL`、`--use-rfc2307`。DNS の forwarder は OPNsense(`192.168.1.1`)。
- `smb.conf` に `old password allowed period = 0`、`tls enabled = yes`、`tls keyfile` / `tls certfile` / `tls cafile` に certbot の `live/dc1.ad.fickledev.com/` を指定する。`ldap server require strong auth` は既定(`yes`)のまま。平文の 389 での simple bind は拒否される。
- パスワードの方針: `samba-tool domain passwordsettings set --max-pwd-age=0`。それ以外(複雑性、最短長 7、履歴 24、ロックアウトなし)は Samba の既定。
- `Domain Users` に `gidNumber = 10000` を付ける。
- `Administrator` は `uidNumber` を持たないので、Keycloak・メール・NAS のどこにも入れない。用途は NAS の AD 参加(`net ads join`)だけ。DC の日常の管理は DC 上の root(Ansible)が `samba-tool` で行う。
- サービスアカウント(`uidNumber` を持たない。パスワードは Infisical):
  - `keycloak-ldap`: `CN=Users` に継承専用で、user オブジェクトに対する Reset Password(`00299570-246d-11d0-a768-00aa006e0529`)と Write Property(全属性)の ACE を与える
  - `mail-ldap-search`: 既定の Authenticated Users の読み取り権限だけ
- 人間の利用者は宣言しない。

**Dependencies**
- Outbound: Cloudflare API — DNS-01(P0)
- External: Debian パッケージ `samba`、`winbind`、`krb5-user`、`smbclient`、`ldb-tools`、`certbot`、`python3-certbot-dns-cloudflare`(P0)

**Contracts**: State [x]

##### State Management
- **State model**: `sam.ldb`。宣言の対象は、ドメインの存在、方針の値、`Domain Users` の `gidNumber`、サービスアカウント 2 件の存在とパスワード、`keycloak-ldap` の ACE 2 件。
- **Idempotency**: provision は `/var/lib/samba/private/sam.ldb` が無いときだけ行う。サービスアカウントは `samba-tool user show` で存在を確かめてから作る。パスワードは `ldapwhoami` 相当の bind(LDAPS、`ldapsearch -b "" -s base`)で確かめ、失敗したときだけ `samba-tool user setpassword` する(`smb_share.yml` の資格情報の確かめ方と同じ)。ACE は `samba-tool dsacl get` の出力に同じ文字列があるときは足さない。方針は `samba-tool domain passwordsettings show` の値と比べる。
- 秘密は標準入力か環境変数で渡し、`no_log: true` にする。

**Implementation Notes**
- Integration: Debian 12 の `samba-ad-dc.service` を有効にし、`smbd` / `nmbd` / `winbindd` の個別ユニットは無効にする(Samba の AD DC の推奨構成)。`/etc/krb5.conf` は provision が生成した `private/krb5.conf` を使う。
- TLS: certbot は `--dns-cloudflare` で `dc1.ad.fickledev.com` を取得する。認証情報ファイルは root:root 0600。更新は Debian パッケージの `certbot.timer`。deploy hook が `samba-ad-dc` を再起動する。初回の provision の前に証明書を取得し、`smb.conf` が存在しない鍵を指さないようにする。
- Risks: DC が 1 台だけなので、DC の停止で全経路の認証が止まる。PBS の退避対象に加える。

### IdP

#### KeycloakDeploy(`gitops-apps/apps/keycloak`)
要約のみ記載する。

- Deployment 1 レプリカ。`start`(本番モード)、`KC_DB=postgres`、`KC_DB_URL` は `postgres-cluster-rw.postgres.svc`、DB `keycloak`、`KC_HOSTNAME=https://id.fickledev.com`、`KC_PROXY_HEADERS=xforwarded`、`KC_HTTP_ENABLED=true`、`KC_HEALTH_ENABLED=true`(probe は管理ポート 9000)。
- `KC_BOOTSTRAP_ADMIN_CLIENT_ID=terraform`、`KC_BOOTSTRAP_ADMIN_CLIENT_SECRET` は Infisical。master realm に人のアカウントを作らない。
- DC の証明書は公開 CA なので truststore を設定しない。
- 公開: IngressRoute(`id.fickledev.com`、`tls-fickledev-com`)。Cloudflare のトンネルに `id.fickledev.com` → Traefik の ingress を明示し、DNS の CNAME も明示する(dev-platform 用のワイルドカードに依らない)。
- DB: `apps/postgres/keycloak-database.yaml`(CNPG `Database`、owner `keycloak`)。ロールは `postgres-cluster.yaml` の `spec.managed.roles` に `keycloak`(`passwordSecret` は Infisical から同期した Secret)。

#### KeycloakRealm(`terraform-keycloak/realm.tf`・`federation.tf`・`flows.tf`)

| Field | Detail |
|-------|--------|
| Intent | realm `fickledev` を宣言し、Samba AD を利用者の唯一の源にする |
| Requirements | 1.5, 4.2, 4.3, 4.6, 6.1 |

**Responsibilities & Constraints**
- realm `fickledev`。`registration_allowed = false`、`reset_password_allowed = false`(忘れたときの手段は AD 側の管理者の操作)、`edit_username_allowed = false`。
- `web_authn_passwordless_policy { passwordless_passkeys_enabled = true }`。Passkey の登録は利用者がアカウントコンソールで行う。
- LDAP federation(`keycloak_ldap_user_federation`):
  - `vendor = "AD"`、`edit_mode = "WRITABLE"`、`import_enabled = true`、`sync_registrations = false`
  - `connection_url = "ldaps://dc1.ad.fickledev.com"`、`use_truststore_spi = "ALWAYS"`
  - `bind_dn = "CN=keycloak-ldap,CN=Users,DC=ad,DC=fickledev,DC=com"`、`bind_credential` は `var.keycloak_ldap_bind_password`
  - `users_dn = "CN=Users,DC=ad,DC=fickledev,DC=com"`、`username_ldap_attribute = "sAMAccountName"`、`rdn_ldap_attribute = "cn"`、`uuid_ldap_attribute = "objectGUID"`、`user_object_classes = ["person", "organizationalPerson", "user"]`
  - `custom_user_search_filter = "(uidNumber=*)"`
  - `trust_email = true`(`mail` は管理者が AD に入れた値)
  - 定期同期は使わない(ログインと検索のたびに AD を引く)
- MSAD のアカウント制御マッパーは vendor AD の既定で作られる(Terraform で別に宣言しない)。パスワードの方針のヒント(`LDAP_SERVER_POLICY_HINTS`)は使わない。
- browser flow(`flows.tf`、realm の `browser_flow` に結ぶ):
  1. Cookie(ALTERNATIVE)
  2. フォームのサブフロー(ALTERNATIVE)
     1. Username Password Form(REQUIRED。Passkey の conditional UI と modal UI を含む)
     2. 第 2 要素のサブフロー(CONDITIONAL): 条件は `Condition - credential`(Passkey を使った場合は実行しない)だけ。WebAuthn Authenticator(ALTERNATIVE)、OTP Form(ALTERNATIVE)
- direct grant(パスワードを直接受け取る経路)は全クライアントで無効。

**Contracts**: State [x]

##### State Management
- **State model**: Terraform の state(HCP `keycloak-identity`)。利用者・資格情報・セッションは管理しない。
- **Consistency**: 2 回目の plan で差分が出ないことを確かめる。provider が正規化する値(末尾スラッシュ等)は、正規化後の形で書く。

**Implementation Notes**
- 利用者の属性: `givenName` と `sn` が無いと Keycloak の既定のユーザープロファイルで止まる(実験で確認)。利用者を作る手順で必須にする。realm のユーザープロファイルは変えない。
- Risks: bind 用アカウントの権限が広い。`research.md` の該当の決定を参照。

#### KeycloakClients(`terraform-keycloak/clients.tf`)

| client_id | 種別 | redirect URI | PKCE | 消費者 |
|-----------|------|--------------|------|--------|
| `argocd` | public | `https://argocd.fickledev.com/auth/callback`、`http://localhost:8085/auth/callback`、`https://argocd.fickledev.com/pkce/verify` | S256 | ArgoCD(UI と CLI で共用) |
| `gitea` | confidential | `https://gitea.fickledev.com/user/oauth2/keycloak/callback` | なし | Gitea |
| `forward-auth` | confidential | `https://forwardauth.fickledev.com/oauth2/callback` | S256 | oauth2-proxy |
| `nextcloud` | confidential | `https://cloud.fickledev.com/apps/user_oidc/code`、`https://cloud.fickledev.com/index.php/apps/user_oidc/code` | なし | Nextcloud |
| `hermes-dashboard` | public | `https://hermes.fickledev.com/auth/callback` | S256 | hermes ダッシュボード |
| `cloudflare-access` | confidential | `https://fickledev.cloudflareaccess.com/cdn-cgi/access/callback` | S256 | Cloudflare Access |
| `home-assistant` | public | `https://ha.fickledev.com/auth/oidc/callback` | S256 | Home Assistant(`auth_oidc`) |

- `home-assistant` には固定値の claim マッパー(`keycloak_openid_hardcoded_claim_protocol_mapper`、claim `groups`、`claim_value_type = "JSON"`、値 `["admins"]`、ID トークンに載せる)を付ける。`auth_oidc` の既定 `roles.admin = "admins"` により、ログインした利用者は全員 HA の管理者になる(4.5 の帰結。グループによる連携先ごとの認可を持たない)。`auth_oidc` のロールは利用者の初回作成時にだけ適用される。

- confidential クライアントの秘密は Terraform が生成せず、Infisical の値を `client_secret` に与える。消費者は同じキーを読む。`terraform-kanidm` のように出力を手で Infisical へ写す手順を無くす。
- すべてのクライアントで、全利用者がログインできる(グループやロールで絞らない、4.5)。
- issuer は全クライアント共通で `https://id.fickledev.com/realms/fickledev`(Kanidm と異なり、クライアントごとの issuer は無い)。

##### API Contract(連携先から見た Keycloak)
| Method | Endpoint | 用途 |
|--------|----------|------|
| GET | `/realms/fickledev/.well-known/openid-configuration` | 発見 |
| GET | `/realms/fickledev/protocol/openid-connect/auth` | 認可 |
| POST | `/realms/fickledev/protocol/openid-connect/token` | トークン |
| GET | `/realms/fickledev/protocol/openid-connect/certs` | JWKS |
| GET | `/realms/fickledev/account` | 利用者のパスワード変更と Passkey の登録 |

ID トークンの主な claim: `sub`(Keycloak の利用者 ID)、`preferred_username`(`sAMAccountName` の小文字)、`email`(`mail`)、`email_verified = true`。

### 連携先

#### RelyingParties
要約のみ記載する。

- **oauth2-proxy**: `--oidc-issuer-url=https://id.fickledev.com/realms/fickledev`、`--client-id=forward-auth`。`--oidc-email-claim=preferred_username` と `--insecure-oidc-allow-unverified-email` を削る(Keycloak は検証済みの `email` を返す)。`--extra-jwt-issuers` の Kanidm の `devplatform-gateway` を削る。秘密は `TF_VAR_oidc_forward_auth_client_secret`。
- **ArgoCD**: `argocd_oidc_issuer` を Keycloak に、`oidc.config` の `name` を `Keycloak` にする。`requestedScopes` から `groups`、`requestedIDTokenClaims` を削る。`policy.default: role:admin`、`policy.csv` の `g` 行を削る。
- **Gitea**:
  - 認証ソース: id 3 の `kanidm` を `keycloak` に改名して使い続ける(手作業 6)。発見 URL を Keycloak に、秘密を `TF_VAR_oidc_gitea_client_secret` にする。スコープから `groups` を削る。`--admin-group` は使わない(AdminGroup が空なら既存の管理者権限は保たれる)。
  - 結び付け(4.4): 利用者はローカルの管理者 `giteaadmin`(uid 1)だけで、OAuth2 で入った利用者は 0。ユーザー名は変えない。`giteaadmin` のメールを運用者の AD の `mail` に合わせ(手作業 6)、app.ini の `[oauth2_client]` に `ENABLE_AUTO_REGISTRATION = true`、`ACCOUNT_LINKING = auto`、`USERNAME = preferred_username` を足す(既存の `gitea_app_ini_base_settings` に追加)。初回の OIDC ログインで、作成しようとした利用者がメールで既存の `giteaadmin` と重複し、`auto` によって `giteaadmin` に外部 ID が結び付く(28.4.0 の `routers/web/auth/auth.go` の `createUserInContext`。管理者のまま新しい利用者を作らずに結び付くことはローカル実験で確認済み)。自動登録の分岐は `DISABLE_REGISTRATION` を見ない(既存の `true` のまま)。
  - 28.4.0 の結び付けは、メールの一致か、`USERNAME` から導いた名前と既存のユーザー名の一致で成立する。`preferred_username` と同名でメールの異なる既存の利用者があれば名前だけで結び付くが、既存の利用者は `giteaadmin` だけなので該当しない。
  - パスワード認証の停止: `gitea_version` を `28.4.0` にし、`[service]` に `ENABLE_PASSWORD_SIGNIN_FORM = false`、`ENABLE_BASIC_AUTHENTICATION = false`、`ENABLE_PASSKEY_AUTHENTICATION = false`(Gitea 自身に登録する Passkey は Gitea だけの資格情報なので使わない)を足す。1.22.6 にはフォームを止める設定が無い。`ENABLE_BASIC_AUTHENTICATION = false` が止めるのはユーザー名とパスワードの Basic 認証だけで、個人アクセストークン・OAuth2 アクセストークンでの API と git over HTTP は通る(`services/auth/basic.go`)。OAuth2 の認証ソースが 1 つで、パスワードのフォーム・OpenID・Passkey・SSPI がすべて無効なので、ログイン画面は Keycloak へ自動で転送される。
  - `gitea_admin_create: false` にして、管理者の作成タスクを実行しない。`gitea_admin_password`(`GITEA_ADMIN_PASSWORD`)を削り、Infisical から撤去する。
  - ArgoCD の `repo-gitops-apps` は `giteaadmin` の資格情報で使い続ける。それがトークンかパスワードかは未確認で、パスワードなら `ENABLE_BASIC_AUTHENTICATION = false` で通らなくなるので、適用の前にトークンへ置き換える(移行手順で確かめる)。
  - 未検証のまま残る経路: `/user/link_account_signin` は `ENABLE_PASSWORD_SIGNIN_FORM` を見ず、既存の利用者のパスワードを受け付ける(28.4.0 のコードを読んだだけで、実動作は未確認)。
  - 1.22.6 → 28.4.0 の更新の注意(公式のリリースノートと `docs.gitea.com` の更新手順):
    - DB マイグレーションは起動時に順に適用される(1.22.6 の DB 版 299 から 357 まで)。更新の前に DB を退避する(公式の推奨。gitea は PBS の対象外なので、MariaDB の dump を取る)。
    - MariaDB の最低版は 10.4 のまま(1.22 と同じ)。28.1.0 で MySQL / MariaDB のトランザクションが READ COMMITTED になり、MariaDB 11.6.2 以上の `innodb_snapshot_isolation=ON` による散発的な失敗(error 1020)が直った。28.4.0 はこれを含む。稼働中の MariaDB の版は未確認。
    - 起動時に照合順序を大文字小文字を区別するもの(`utf8mb4_0900_as_cs` か `uca1400_as_cs`)へ変更しようとする(`models/db/collation.go`)。role は `COLLATE = utf8mb4_general_ci` を宣言している。
    - 1.25.0 のマイグレーション 321 が MySQL 系で 3 列を LONGTEXT に変える。1.23・1.24・1.27・28 にインデックスやテーブルの作り直しを伴うマイグレーションがある(所要時間は未確認)。
    - 1.24.0 で `/etc/gitconfig` を無視し、マイグレーション 320 で認証ソースの `SkipLocalTwoFA` が `login_source.two_factor_policy` に移る。
    - 28.0.0: `DISABLE_REGISTRATION` の既定が `true`(role は明示しているので影響なし)、`[server] DOMAIN` を無視して `ROOT_URL` から決める(role は `SSH_DOMAIN` を明示しているので SSH の clone URL は変わらない)、Git 2.25 以上が必須(gitea の LXC の git の版は未確認)、`[security] EGRESS_MODE` の新設(OIDC の発見とトークン取得には効かず、`UPDATE_AVATAR` を使わないので影響なし)、通知が WebSocket(`/-/ws`)になる(`gitea.fickledev.com` の経路のリバースプロキシが Upgrade を中継するかは未確認)。
    - `[oauth2_client]` の `USERNAME = preferred_username` と `ACCOUNT_LINKING = auto` は 28.4.0 でも同じ名前で使える。
- **Nextcloud**: `configure.sh` の `OIDC_DISCOVERY` を Keycloak にする。プロバイダの識別子 `nextcloud` と `--mapping-uid=preferred_username --unique-uid=0` は変えない。秘密は `TF_VAR_oidc_nextcloud_client_secret`(`NEXTCLOUD_OIDC_CLIENT_SECRET` から置き換え)。
  - 同じ利用者になる根拠(4.4): 既存の利用者は backend `Database` の `tochi` だけで、`oc_user_oidc` は 0 行。`user_oidc` 8.13.0 は、`preferred_username` の値(AD の `sAMAccountName` の小文字 = `tochi`)と同じ uid の既存の `Database` 利用者を、soft auto provision(既定で有効)で引き当てる(`LoginController` / `ProvisioningService`、タグ v8.13.0)。`unique-uid=0` はこの引き当ての根拠ではない。
  - 条件: `soft_auto_provision` を無効にしない。`configure.sh` はこの値を設定しない(既定のまま)。
- **hermes ダッシュボード**: `admin.dashboard.oidc.issuer` を Keycloak にする。
- **Cloudflare Access**: `cloudflare_zero_trust_access_identity_provider` を `keycloak`(`type = "oidc"`、`client_id = "cloudflare-access"`、`auth_url` / `token_url` / `certs_url` は上表、`scopes = ["openid", "profile", "email"]`、`claims` と `email_claim_name` は既定、`pkce_enabled = true`)にする。console のポリシーは `include = [{ login_method = { id = <keycloak IdP> } }]`、名前を `Keycloak` にする。guacamole のアプリの `allowed_idps` とポリシーは、IdP の参照だけを同じ形に付け替える。
- **Home Assistant**(gitops-apps の `apps/home-assistant/values.yaml`):
  - 導入: `auth_oidc` v1.4.0 を、既存の `install-hacs` と同じ形の initContainer(`alpine` のダイジェスト固定、`curl` で `https://github.com/christiaangoossens/hass-oidc-auth/releases/download/v1.4.0/hass-oidc-auth.zip` を取得、sha256 `b0d27b8128ccc9bdca9f0962fd5fa44c5c790c34fa6c01851b73a8ac4b43a0fb` を `sha256sum -c` で確かめ、`/config/custom_components/auth_oidc/` へ展開)で置く。zip はリリース資産を使う(ソースの zip には `static/style.css` が無い)。既に `manifest.json` の `version` が 1.4.0 なら何もしない。
  - 設定: chart の `configuration.templateConfig` に `auth_oidc:` を足す。`client_id: home-assistant`、`discovery_url: https://id.fickledev.com/realms/fickledev/.well-known/openid-configuration`、`client_secret` は置かない(public + PKCE。PKCE は `auth_oidc` の既定)、`features.include_groups_scope: false`(Keycloak に `groups` スコープを作らず、固定値の claim で渡す)。`claims.username` は既定の `preferred_username`。
  - PVC 上の `configuration.yaml` に反映するため `configuration.forceInit: true` にする。chart 0.3.49 の `forceInit` は上書きではなく深いマージで(`yq` の `*d`)、テンプレートのスカラーは既存の値に勝つが、既存のキーと配列の要素は消せない。そのため値を外すときはキーを消さずに明示の値(`false` 等)を書く。PVC 上の `configuration.yaml` が `homeassistant.auth_providers` を既に持つかは未確認で、持つ場合は `auth_providers: []` のマージでは消えない(移行手順で確かめる)。
  - 結び付け: `automatic_user_linking` は `preferred_username` と HA のユーザー名の完全一致(大文字小文字を区別)で行う。owner のユーザー名はメールアドレス形式で、AD のアカウント名と一致しない。HA 2026.3.2 は owner が UI(設定 → ユーザー → ユーザー名の編集)か WebSocket `config/auth_provider/homeassistant/admin_change_username` で既存ユーザーのユーザー名を変えられ、新しい名前は小文字で既存と重複しないことだけが条件(`homeassistant/auth/providers/homeassistant.py`、タグ 2026.3.2)。この変更はローカル認証(`homeassistant` provider)が有効なうちにしかできない。
  - 移行の順序:
    1. owner のユーザー名を AD のアカウント名(小文字)に変える(owner が UI で行う)
    2. `features.automatic_user_linking: true` で適用し、owner が OIDC でログインして owner に結び付くことを確かめる
    3. `kiosk` を削除し、`features.automatic_user_linking: false` と `homeassistant: auth_providers: []` で適用し、ローカルのパスワード認証を止める。同じ適用で `/` の forward-auth を外す。止めた後は、ローカルのパスワードでのログインは成立せず、ローカル由来のリフレッシュトークンは無効になり、長期アクセストークンは有効のまま(ローカル実験で確認済み)
  - `automatic_user_linking` は有効な間、ユーザー名が一致する OIDC の利用者を既存ユーザーに結び付け、HA 側の MFA を通らない。上流は一時的な有効化を推奨しているので、手順 3 で必ず外す。
  - 上流の Discussion #67 には、`auth_providers: []` の後にログイン画面が壊れたという HA 2026.4.2・2026.10 の第三者の報告がある(作者の応答なし)。HA を更新するときは、ログインが成立することを確かめる(Revalidation Triggers)。
  - forward-auth: `/` の Ingress から `argocd-forward-auth-chain@kubernetescrd` の middleware を外す(上流の FAQ はリバースプロキシでの認証を外すよう求めており、残すとアプリの webview で二重ログインになる)。外した後の `/` の認証は HA の OIDC だけになる。`/api`(`local-whitelist`)は変えない。
  - `kiosk` アカウント(system-users)を削除する(移行の順序の手順 3 の前に、owner が UI で削除する)。
  - LoadBalancer の Service(`172.16.0.150`〜`152:8080`)が forward-auth を通らずに HA へ届く経路は残る。`auth_providers: []` の後は、この経路でも OIDC か長期アクセストークンでしか入れない。
- **Beszel**: `beszel_hub_trusted_user_email` を、Cloudflare Access が渡す `email` = 運用者の AD の `mail`(`tochi@fickledev.com`)にする。

### メール

#### MailAuth
要約のみ記載する。

- **VPS(docker-mailserver)**:
  - `LDAP_SERVER_HOST=ldaps://dc1.ad.fickledev.com`、`LDAP_SEARCH_BASE=CN=Users,DC=ad,DC=fickledev,DC=com`、`LDAP_BIND_DN=CN=mail-ldap-search,CN=Users,DC=ad,DC=fickledev,DC=com`、`LDAP_BIND_PW` は `MAIL_LDAP_SEARCH_PASSWORD`
  - `LDAP_QUERY_FILTER_USER=(&(objectClass=user)(mail=%s)(uidNumber=*))`。エイリアスとグループは `(&(objectClass=group)(mail=%s))`(AD のグループは `mail` を持たないので常に 0 件。空フィルタを避ける既存の理由のまま)
  - `DOVECOT_PASSDB_LDAP_FILTER=(&(objectClass=user)(sAMAccountName=%{user})(uidNumber=*))`
  - `dovecot.cf`: 既定の `passdb ldap` に `bind = yes` を足し、`fields` の `user = %{ldap:sAMAccountName}` と `password = %{ldap:userPassword | default}` を上書きする。Kanidm 用の `bind_userdn` / `ldap_base` 等の記述を削る。`noreply` と master user の passdb、`userdb static` は変えない
  - `user-patches.sh` とその配置を削る
  - 未決(ユーザー判断待ち): `noreply`(passwd-file の passdb にあるローカルのアカウント。Nextcloud の通知の送信に使う)の扱い。本書は現状の設定を変えない前提で書いているが、統合アカウント以外のアカウントを許容する根拠は無い
  - `ldap.conf`(システムの CA バンドル、`TLS_REQCERT demand`)は中身を変えない(コメントだけ)
  - 名前解決: ホストは `/etc/hosts` の `dc1.ad.fickledev.com 192.168.1.203`(`vps_proxy_static_dns_overrides`)。コンテナは `100.100.100.100` → OPNsense の `ad.fickledev.com` の domain override で解決する(「名前解決」節)
- **k3s(`mailbox` の Dovecot)**:
  - `passdb ldap`: `ldap_uris = ldaps://dc1.ad.fickledev.com`、`ldap_base` は上と同じ、`bind = yes`、`passdb_ldap_filter` は VPS と同じ
  - `userdb ldap`: `userdb_ldap_filter = (&(objectClass=user)(uidNumber=*)(|(sAMAccountName=%{user | username})(mail=%{user})))`、`fields { user = %{ldap:sAMAccountName | lower}; uid = vmail; gid = vmail; home = /srv/vmail/%{ldap:sAMAccountName | lower} }`。`userdb static` を置き換える
  - 検索用の資格情報(`ldap_auth_dn` と `ldap_auth_dn_password`、グローバル)は、`InfisicalStaticSecret` のテンプレートで描画した設定ファイルとして、ConfigMap と同じ `conf.d` へ projected volume で置く
  - `passdb static { password = {CRYPT}* }`、master user、quota、特別用途フォルダは変えない
  - 名前解決は CoreDNS の上書き(「名前解決」節)
  - メールボックスの home は、これまでと同じ `/srv/vmail/<アカウント名の小文字>` になる(既存の配置を移さない)

### NAS

#### NasAdMember(`ansible/roles/nas/tasks/ad_member.yml`)

| Field | Detail |
|-------|--------|
| Intent | NAS を AD のメンバーにし、SMB と SSH を AD のアカウントで認証する |
| Requirements | 1.3, 1.4, 2.1, 2.2, 2.3, 3.1, 3.2, 4.5 |

**Responsibilities & Constraints**
- `smb.conf` の `[global]`: `security = ADS`、`workgroup = FICKLEDEV`、`realm = AD.FICKLEDEV.COM`、`winbind use default domain = yes`、`template homedir = /home/%U`、`template shell = /bin/bash`、`idmap config * : backend = tdb`、`idmap config * : range = 3000-7999`、`idmap config FICKLEDEV : backend = ad`、`idmap config FICKLEDEV : schema_mode = rfc2307`、`idmap config FICKLEDEV : range = 10000-2147483647`、`idmap config FICKLEDEV : unix_nss_info = yes`、`map to guest = never`(既存)。
- `[smb]` 共有: 既存の `force user = nextcloud`、`force group = nextcloud`(NFS 側の `all_squash` と所有者を揃える)、`guest ok = no` のまま。`valid users` は既に無く、解決できる利用者 = `uidNumber` を持つ利用者すべてが入れる。
- tdbsam の登録を消す: `nextcloud` の登録と、その資格情報の確かめ(`smb_share.yml` の 2 タスク)を削り、`pdbedit -x` で `nextcloud` と `tochi` の登録を消す(`security = ADS` では tdbsam を認証に使わないが、7.4 のため残さない)。`nextcloud` の SMB 資格情報の消費者は無い。UNIX のローカルユーザー `nextcloud`(`force user` と NFS の所有者)は残す。
- 同期ジョブの撤去: `nas-smb-sync.timer` / `.service` を停止・無効化してユニットファイルを消し、`/usr/local/sbin/nas-smb-sync`、`/etc/nas-smb-sync.env`、`/var/lib/nas-smb-sync` を消す(`ad_member.yml` の中で `state: absent` で宣言する)。
- NSS: `/etc/nsswitch.conf` の `passwd` と `group` を `files winbind` にする。PAM: `libpam-winbind` と `pam_mkhomedir`(`pam-auth-update --enable winbind mkhomedir`)。
- sudo: `/etc/sudoers.d/domain-users` に `%domain\ users ALL=(ALL:ALL) ALL`(Kanidm の `nas_access` → `sudo` の写像の置き換え)。
- 参加: `net ads testjoin` が失敗するときだけ `net ads join -U Administrator` する(パスワードは `SAMBA_AD_ADMIN_PASSWORD`、標準入力で渡す)。管理者でないアカウントでは、`ms-DS-MachineAccountQuota = 10` のままでも Samba 4.17 は `User specified does not have administrator privileges` で参加を拒否する(実験で確認)。
- `kanidm_unixd` の撤去: パッケージ `kanidm-unixd` / `kanidm` と PPA、`/etc/kanidm`、`/etc/ssh/sshd_config.d/10-kanidm.conf`、motd の案内を削除する(`kanidm_unixd` role の逆を `ad_member.yml` の中で `state: absent` で宣言する)。
- NAS の名前解決: `/etc/resolv.conf` は OPNsense(`192.168.1.1`)のまま。AD の SRV は OPNsense の `ad.fickledev.com` の domain override で引く。override が無いと `*.fickledev.com` のワイルドカードに吸われる(「名前解決」節)。

**Implementation Notes**
- uid: NAS には Kanidm の人間の利用者のファイルとホームが無いので、Kanidm の `uidnumber` を引き継がない。利用者の `uidNumber` は idmap の範囲(`idmap config FICKLEDEV : range = 10000-2147483647`)の中で新しく採番し、`10001` 以降を使う(`10000` は `Domain Users` の `gidNumber`)。
- 未決(ユーザー判断待ち): NAS のローカル `tochi`(uid 1001、`sudo` 所属、Ansible の接続ユーザー)と AD の `tochi` の同名衝突。`nsswitch.conf` の `passwd: files winbind` では `files` が先に引かれるため、AD の `tochi` は NAS 上でローカルの `tochi` に隠れうる(未検証)。
- Risks: AD 参加の前に `kanidm_unixd` を外すと、その間 NAS には AD の利用者が入れない(ローカル管理者 `tochi` / `debian` の鍵認証は残る)。

### 名前解決

`dc1.ad.fickledev.com` は OPNsense の `ad.fickledev.com` の domain override(手作業 1)が無い経路では、公開 DNS の `*.fickledev.com` ワイルドカード(Cloudflare のトンネル)に解決される。誤った宛先への LDAPS は接続できないか証明書の検証で失敗し、認証が通らなくなる(安全側に倒れるが、全経路の認証が止まる)。クライアントごとに、DC の名前を DNS の経路に依らず固定できるものは固定する。

| クライアント | リゾルバ | 対処 |
|--------------|----------|------|
| k3s の Pod(Keycloak、`mailbox` の Dovecot) | CoreDNS → ノード(`192.168.1.1`) | gitops-apps の `apps/coredns-custom/configmap.yaml` の `mailbox.server` を `samba-ad.server` に置き換え、`dc1.ad.fickledev.com:53 { hosts { 192.168.1.203 dc1.ad.fickledev.com; fallthrough } }` にする(既存と同じ独立した Server Block。Dovecot の LDAP クライアントは `/etc/hosts` を見ないので、`hostAliases` ではなく DNS 応答で固定する) |
| VPS のホスト | `/etc/hosts` → tailscale DNS(`100.100.100.100`、Resolver `192.168.1.1`) | `vps_proxy_static_dns_overrides` を `dc1.ad.fickledev.com` → `192.168.1.203` に置き換える |
| VPS の docker-mailserver のコンテナ | `100.100.100.100` | 固定しない(Dovecot が `/etc/hosts` を見ないため、`extra_hosts` は効かない)。OPNsense の domain override に依る |
| NAS | `192.168.1.1` | 固定しない(AD 参加と winbind は `_ldap._tcp` 等の SRV を引くので、A の固定では足りない)。OPNsense の domain override に依る |

- 検知: Gatus の DNS 監視は、ワイルドカードに吸われた場合も `NOERROR` を返すので、応答の値で判定する(「Monitoring」)。

### 撤去

#### KanidmRemoval
要約のみ記載する。

- コードから削除: `terraform-kanidm/`(`nas.tf` のサービスアカウント `nas_smb_sync` を含む)、`ansible/roles/kanidm_unixd/`、`user-patches.sh.j2`、NAS の同期ジョブ一式(`smb_kanidm_sync.yml`、`nas-smb-sync.py`、service と timer のテンプレート、`scripts/test_nas_smb_sync.py`、CI の ruff の対象)、gitops-apps の `apps/kanidm/`。CoreDNS の上書きは `ldaps.kanidm.fickledev.com` から `dc1.ad.fickledev.com` に置き換える。Kanidm を指す記述とコメントを、File Structure Plan の変更ファイルで書き換える。
- NAS から削除: 同期ジョブのユニット・スクリプト・環境ファイル・状態ディレクトリと、tdbsam の `nextcloud` と `tochi` の登録(NasAdMember)。
- Cloudflare: `kanidm.fickledev.com` の CNAME とトンネルの ingress を削除する(`terraform/` の apply)。
- 稼働中の構成から削除(Git 外): ArgoCD の prune で `kanidm` namespace と PVC、HCP の `kanidm-identity` ワークスペース、OPNsense の `ldaps.kanidm.fickledev.com` の host override、Infisical のキー(下表)。
- 撤去の後、`git grep -i kanidm` が、本 spec の対象外として残すもの(下の「残る参照」)以外で 0 件になることを確かめる(7.4)。

| Infisical のキー | 扱い |
|------------------|------|
| `TF_VAR_kanidm_token` | 削除 |
| `KANIDM_OIDC_GITEA_CLIENT_SECRET` | 削除(`TF_VAR_oidc_gitea_client_secret` へ) |
| `KANIDM_OIDC_FORWARD_AUTH_CLIENT_SECRET` | 削除(`TF_VAR_oidc_forward_auth_client_secret` へ) |
| `KANIDM_ADMIN_PASSWORD` | 削除(Kanidm の `admin` のパスワード。Kanidm にだけ使う) |
| `NEXTCLOUD_OIDC_CLIENT_SECRET` | 削除(`TF_VAR_oidc_nextcloud_client_secret` へ) |
| `NAS_SMB_SYNC_KANIDM_TOKEN` | 削除(同期ジョブの撤去) |
| `NEXTCLOUD_SMB_PASSWORD` | 削除(tdbsam の `nextcloud` の登録をやめる)。`NEXTCLOUD_SMB_USER` は `force user` と NFS の所有者の名前として残す |
| `GITEA_ADMIN_PASSWORD` | 削除(`gitea_admin_create: false`) |
| `MAIL_LDAP_SEARCH_PASSWORD` | 残す。値を Samba AD の `mail-ldap-search` のパスワードに置き換える |

- 表のキーはすべて Infisical の `prod` に実在する(2026-12-09 にキー名で確認)。
- 撤去しない Kanidm のキー: `TF_VAR_kanidm_oidc_guacamole_client_secret`(Guacamole)、`KANIDM_OIDC_DEV_PLATFORM_SERVICES_CLIENT_SECRET`・`KANIDM_OIDC_DEV_PLATFORM_WORKSPACE_CLIENT_SECRET`(dev-platform 系)。いずれも Out of scope。
- 残る参照: 過去の spec(`.kiro/specs/` の他の spec、gitops-apps の `.kiro/specs/`)と、dev-platform 系(`apps/devplatform/values.yaml`)。本 spec の対象外。

## Data Models

### Domain Model
- **利用者**(Samba AD の user オブジェクト): `sAMAccountName`(小文字、連携先の利用者名)、`givenName`、`sn`、`mail`(`<アカウント名>@fickledev.com`)、`uidNumber`(利用者の印)、パスワード。主グループは `Domain Users`(`gidNumber = 10000`)。
- **サービスアカウント**: `keycloak-ldap`、`mail-ldap-search`。組み込みの `Administrator` を含め、`uidNumber` と `mail` を持たない。
- **Keycloak の利用者の写し**: federation link 付き。Passkey・OTP の資格情報とセッションだけが Keycloak の固有のデータ。
- 不変条件: パスワードは Samba AD にしか無い。`uidNumber` を持つアカウントだけが、どの連携先でも利用者として扱われる。

### Data Contracts & Integration

| Infisical のキー | 消費者 | 用途 |
|------------------|--------|------|
| `SAMBA_AD_ADMIN_PASSWORD` | `samba_ad_dc`、`nas` | provision 時の `--adminpass` と、NAS の AD 参加 |
| `TF_VAR_keycloak_ldap_bind_password` | `samba_ad_dc`、`terraform-keycloak` | `keycloak-ldap` のパスワード |
| `MAIL_LDAP_SEARCH_PASSWORD` | `samba_ad_dc`、`mailserver`、`mailbox` | `mail-ldap-search` のパスワード |
| `CLOUDFLARE_DNS01_API_TOKEN` | `vps_proxy`(既存)、`samba_ad_dc` | DNS-01 |
| `TF_VAR_keycloak_client_secret` | `apps/keycloak`、`terraform-keycloak` | ブートストラップの管理クライアント `terraform` |
| `KEYCLOAK_DB_PASSWORD` | `apps/keycloak`、`apps/postgres` | DB のロール `keycloak` |
| `TF_VAR_oidc_forward_auth_client_secret` | `terraform-keycloak`、`apps/oauth2-proxy` | — |
| `TF_VAR_oidc_gitea_client_secret` | `terraform-keycloak`、`gitea` | — |
| `TF_VAR_oidc_nextcloud_client_secret` | `terraform-keycloak`、`apps/nextcloud` | — |
| `TF_VAR_oidc_cloudflare_access_client_secret` | `terraform-keycloak`、`terraform/` | — |

- 表のキーのうち `MAIL_LDAP_SEARCH_PASSWORD` と `CLOUDFLARE_DNS01_API_TOKEN` は Infisical の `prod` に実在し、他は新設(2026-12-09 時点で未登録)。
- Terraform と他の消費者が同じ値を使うときは、`TF_VAR_` 付きのキーを 1 つだけ持ち、Ansible と k8s もそのキー名を読む(同じ値のキーを 2 つ持たない)。

## Error Handling

### Error Strategy
- 構成の適用は、状態を確かめてから変える。確かめられないとき(DC に到達できない等)は適用を失敗させ、推測で変更しない。
- 認証の失敗は、各製品の既定の振る舞い(拒否)に任せる。fail2ban(VPS)の Dovecot フィルタが数える失敗行は、1 回の誤パスワードで 1 行のまま(`noreply` の passdb の `result_failure = return-fail` は変えない)。

### Error Categories and Responses
- **パスワードの書き戻しの失敗**(AD の複雑性の方針に合わない等): Keycloak がアカウントコンソールでエラーを表示し、AD は変わらない。
- **DC に到達できない**: Keycloak・メール・NAS の認証が失敗する。既存のセッション(Keycloak の SSO、NAS の winbind のキャッシュ)は残る。
- **属性の欠け**: `uidNumber` が無い → どこにも入れない。`givenName` / `sn` が無い → Keycloak で止まる。`mail` が無い → メールの宛先にならず、Cloudflare Access で照合できない。

### Monitoring
- Gatus の `kanidm-ldaps-dns` を `samba-ad-dns`(`192.168.10.1` に `dc1.ad.fickledev.com` の A を問い合わせ、条件は `[DNS_RCODE] == NOERROR` と `[BODY] == 192.168.1.203`)に置き換える。ワイルドカードに吸われた応答は `[BODY]` の条件で失敗する。
- DC の VM は Beszel の監視対象(`beszel_hub` の宣言)に加える。
- certbot の更新の失敗は、DC の `certbot.service` に `OnFailure=notify-failure@%n.service`(既存の `systemd_failure_notify`)を付けて Discord に通知する。

## Testing Strategy

### Integration Tests(実機、適用後)
- 同じアカウント名とパスワードで、SMB(`smbclient //nas/smb`)、SSH(NAS)、IMAP(993)、SMTP submission(465)、各 Web サービスに入れること(1.2、2.1、3.1、4.2、5.1)
- 誤ったパスワードが、SMB・SSH・IMAP・SMTP・Keycloak のすべてで拒否されること(2.2、5.2)
- Keycloak のアカウントコンソールでパスワードを変えた直後に、新しいパスワードが全経路で通り、旧パスワードが全経路で拒否されること(6.1、6.2)
- サービスアカウント(`mail-ldap-search`)のパスワードで、Keycloak・SMB・SSH・IMAP に入れないこと(1.3)
- Web ログインで、パスワードの後に第 2 要素が求められること。Passkey だけでログインできること(4.3、4.6)
- Nextcloud・Gitea・Home Assistant の既存の利用者が、切り替え後のログインで同じ利用者になること(Nextcloud は `tochi`、Gitea は管理者のままの `giteaadmin`、HA は owner。4.4)
- Gitea のパスワードのフォームと Basic 認証(ユーザー名とパスワード)が拒否され、トークンでの API と git over HTTP が通ること。HA のローカルのパスワードでのログインが成立しないこと(1.3)
- ArgoCD に、グループを持たない利用者が admin として入れること。console の管理画面に Cloudflare Access 経由で入れ、Beszel が照合できること(4.5)
- メールの宛先(`<アカウント名>@fickledev.com`)に届いたメールが、IMAP で同じ利用者のメールボックスに見えること(5.3)
- `ansible-playbook playbooks/samba_ad_dc.yml`・`nas.yml`・`vps.yml` の 2 回目で changed が 0、`terraform-keycloak` の 2 回目の plan で差分が 0 であること(8.4)
- 撤去後に、`git grep -i kanidm`(両リポジトリ)が「残る参照」以外で 0 件であること(7.4)

### Static Checks(CI)
- `terraform validate`(`terraform-keycloak/` を matrix に追加)、`ansible-lint`(新 role と変更した role)

## Security Considerations
- `keycloak-ldap` は全利用者のパスワードを置き換えられる。値は Infisical と Keycloak の Pod の環境だけに置く。
- DC の LDAP は simple bind に TLS を要求する(Samba の既定)。クライアントはすべて `ldaps://` と証明書の検証(`TLS_REQCERT demand`、Keycloak の truststore SPI)を使う。
- Keycloak の master realm には人のアカウントを置かない。管理用のサービスクライアントの秘密は Infisical だけに置く。
- 利用者の印が属性 1 つなので、`uidNumber` を付けるのは利用者だけにする。

## Migration Strategy

```mermaid
graph TD
    P1[1 Samba AD DC and OPNsense forward] --> P2[2 Human account in AD]
    P2 --> P3[3 Keycloak and terraform-keycloak]
    P3 --> P4[4 Switch OIDC consumers]
    P2 --> P5[5 Switch mail]
    P2 --> P6[6 NAS join and drop kanidm_unixd]
    P4 --> P7[7 Remove Kanidm]
    P5 --> P7
    P6 --> P7
```
- 各連携先は、向き先を切り替えた時点で Kanidm を使わなくなる。Kanidm と Keycloak を同じ連携先で並行して使う期間は設けない。
- 4・5・6 は互いに依存しない。7 は 4〜6 のすべての完了の後に行う。
- 切り戻し: 7 より前なら、各連携先の変更を revert すれば Kanidm に戻る。

## 手作業(Git 外の操作)
1. OPNsense の Unbound に、`ad.fickledev.com` の問い合わせを `192.168.1.203` へ転送する domain override と、`ad.fickledev.com` の private domain(リバインディング対策の除外)を足す。撤去の段階で `ldaps.kanidm.fickledev.com` の host override を消す。
2. Infisical の `prod` に、Data Contracts の新しいキーを乱数の値で登録する。`MAIL_LDAP_SEARCH_PASSWORD` の値を置き換える。
3. HCP Terraform に `keycloak-identity` ワークスペースを作る。撤去の段階で `kanidm-identity` を消す。
4. 利用者の作成: DC 上で `samba-tool user create <name> --given-name --surname --mail-address=<name>@fickledev.com --uid-number=<10001 以降の未使用の値> --gid-number=10000 --login-shell=/bin/bash --unix-home=/home/<name>` を実行し、利用者自身がパスワードを設定する。`uidNumber` は idmap の範囲(`10000-2147483647`)の中で新しく採番する。
5. Keycloak で、利用者に `realm-management` の `realm-admin` を与える。
6. Gitea: role の適用の前に、認証ソースの名前を `gitea admin auth update-oauth --id 3 --name keycloak` で変え(role は名前でソースを探すので、変えないと新しいソースを作る)、`giteaadmin` のメールを運用者の AD の `mail` に変える(サイト管理のユーザーの編集)。ArgoCD の `repo-gitops-apps` の資格情報がトークンであることを確かめる。更新の前に MariaDB の dump を取る。
7. Home Assistant: 適用の前に、PVC 上の `configuration.yaml` に `homeassistant.auth_providers` が無いことを確かめる。owner のユーザー名を AD のアカウント名(小文字)に変える(owner が UI で行う)。ローカル認証を止める前に `kiosk` を削除する(owner が UI で行う)。その後 RelyingParties の HA の移行の順序に従う。
8. 撤去の段階で、Infisical の削除対象のキーを消す。
