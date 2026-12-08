# Design Document

## Overview
**Purpose**: ホームラボの利用者のアカウントを Samba AD の 1 つに揃える。SMB・SSH・メールは Samba AD が直接認証し、Web サービスは Samba AD を LDAP federation で参照する Keycloak が OIDC で認証する。パスワードは Samba AD だけが持ち、どの経路から変更しても全経路に同時に効く。

**Users**: 利用者は、同じアカウント名とログインパスワードで、NAS の SMB 共有と SSH、メールクライアント、各 Web サービスに入る。Web サービスには Passkey でも入れる。管理者は Samba AD に利用者を作るだけで、連携先ごとの登録をしない。

**Impact**: Kanidm(k3s の `kanidm`、`terraform-kanidm/`、`kanidm_unixd`)を撤去する。新しく Proxmox VM の Samba AD DC と、k3s の Keycloak を置く。OIDC の 6 連携、メール基盤 2 系統、NAS の SMB と SSH の向き先を切り替える。ArgoCD と Cloudflare Access のグループによる認可を外す。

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
- Home Assistant、Gitea の `gitea_admin` 等、Kanidm に依存していない連携先のローカルアカウントの整理
- VPS の docker-mailserver の `noreply`(通知用のシステムアカウント。passwd-file のまま)

## Boundary Commitments

### This Spec Owns
- Samba AD DC の VM(`terraform/locals.tf` の 1 エントリ)と、その構成(Ansible role `samba_ad_dc`。ドメインの作成、TLS、パスワードの方針、サービスアカウントとその権限)
- Keycloak の稼働(gitops-apps の `apps/keycloak`)と、realm・LDAP federation・認証フロー・OIDC クライアントの宣言(`terraform-keycloak/`)
- 各連携先の IdP の向き先と、それに伴う設定(oauth2-proxy、ArgoCD、Gitea、Nextcloud、hermes-dashboard、Cloudflare Access、Beszel の照合メール)
- メール基盤 2 系統の LDAP 認証とアドレス解決
- NAS の AD メンバー化(SMB と SSH)
- Kanidm と、Kanidm のためだけにある構成・シークレット・名前解決・監視の撤去
- steering の Kanidm に関する記述の更新

### Out of Boundary
- 人間の利用者の作成と、その属性・パスワード・Keycloak の管理者ロールの付与(Samba AD と Keycloak の上で運用者が行う。コードは宣言しない)
- OPNsense の Unbound の設定(手作業。spec `opnsense-iac` が宣言化を扱う)
- Guacamole の Access アプリ・ポリシー・トンネルの撤去(IdP の参照の付け替えだけを行う)
- dev-platform 系の OIDC クライアントと、それに依る設定の移し替え
- `nas-smb-kanidm-auth` spec の変更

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
- DC のホスト名・ドメイン名の変更(証明書、各クライアントの接続先、OPNsense の転送が連動する)

## Architecture

### Existing Architecture Analysis
- 認証基盤は k3s の Kanidm 1.11.1 だけ。宣言は `terraform-kanidm/`(HCP ワークスペース `kanidm-identity`)。人間の利用者とその所属は宣言しない。
- OIDC は 6 クライアント。すべて `idm_all_persons` に結ばれ、グループで絞るのは ArgoCD の RBAC と Cloudflare Access のポリシーだけ。MFA は Kanidm ドメインの既定(`credential_type_minimum = mfa`)でアカウント単位にかかる。
- メールは、VPS の docker-mailserver(Postfix の宛先照合 + submission の認証)と、k3s の `mailbox`(IMAP・LMTP)が、`ldaps.kanidm.fickledev.com` にアプリケーションパスワードで bind する。名前は OPNsense の host override、VPS の `/etc/hosts`、k3s の CoreDNS の上書きで解決する。
- NAS は `kanidm_unixd` で SSH ログインを受け、SMB はローカルユーザー `nextcloud` だけを受ける。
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
    Browser --> Gitea
    CfAccess --> Keycloak
    OAuth2Proxy --> Keycloak
    ArgoCD --> Keycloak
    Gitea --> Keycloak
    Nextcloud --> Keycloak
    Hermes --> Keycloak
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
├── clients.tf                           # OIDC クライアント 6 件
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
- `.github/workflows/ci.yml` — Terraform の matrix の `terraform-kanidm` を `terraform-keycloak` にする
- `ansible/inventory/inventory.yml` — `samba-ad` ホストを追加する(`target_hosts` と専用グループ)
- `ansible/inventory/host_vars/pbs/main.yml` — `pbs_backup_targets` に `samba-ad` を追加する
- `ansible/playbooks/site.yml` — `samba_ad_dc.yml` を `nas` より前に import する
- `ansible/playbooks/nas.yml` — `kanidm_unixd` を外す
- `ansible/inventory/host_vars/nas/main.yml` — `kanidm_unixd_*` を削り、AD メンバーの変数を置く
- `ansible/roles/nas/tasks/main.yml`・`smb_share.yml`・`templates/smb.conf.j2` — `security = ADS` に変え、ローカルの SMB 資格情報の登録をやめる
- `ansible/roles/mailserver/{defaults/main.yml,templates/compose.yaml.j2,templates/dovecot.cf.j2,templates/ldap.conf.j2}` — 接続先とフィルタを Samba AD に変える。`templates/user-patches.sh.j2` とその配置タスクを削る
- `ansible/roles/vps_proxy/defaults/main.yml` — `vps_proxy_static_dns_overrides` を `dc1.ad.fickledev.com` に置き換える
- `ansible/roles/gitea/{defaults/main.yml,tasks/main.yml}`、`ansible/inventory/host_vars/gitea/main.yml` — 認証ソース名・発見 URL・秘密の供給元、`[oauth2_client]` の 3 項目
- `ansible/roles/argocd/{defaults/main.yml,templates/argocd-helmchart.yaml.j2}` — issuer、groups の要求と RBAC
- `ansible/inventory/group_vars/console/main.yml` — `beszel_hub_trusted_user_email`、Gatus の DNS 監視
- `ansible/roles/console_proxy/{defaults/main.yml,templates/Caddyfile.j2}` — コメントの Kanidm を Keycloak にする
- `ansible/inventory/group_vars/all/vault.yml.example` — 変数名の一覧を更新する
- `docs/mail-client-setup.md` — アプリケーションパスワードの手順を、ログインパスワードでの設定に書き換える
- `.kiro/steering/{product,tech,structure}.md` — 認証基盤の記述を Samba AD + Keycloak にする
- gitops-apps: `apps/oauth2-proxy/{deployment,infisical-secret,error-redirect-middleware}.yaml`、`apps/common/middlewares.yaml`、`apps/code-server/deployment.yaml`、`apps/hermes-agent/{values.yaml,README.md}`、`apps/nextcloud/{scripts/configure.sh,scripts/reassign-account.sh,infisical-secrets.yaml}`、`apps/mailbox/{configmap,deployment,service,networkpolicy,clamav}.yaml`、`apps/postgres/{postgres-cluster.yaml,kustomization.yaml}`
- 削除: `terraform-kanidm/`、`ansible/roles/kanidm_unixd/`、`ansible/roles/mailserver/templates/user-patches.sh.j2`、gitops-apps の `apps/kanidm/`・`apps/coredns-custom/configmap.yaml` の `mailbox.server`(これだけなら `apps/coredns-custom/` ごと)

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
| 1.3 | 連携先のローカルユーザーを使わない | NasAdMember, MailAuth, GiteaOidc | `valid users` の撤去、LDAP 認証 | — |
| 1.4 | 別の資格情報を使わない | MailAuth, NasAdMember | アプリケーションパスワード・RADIUS 秘密の不使用 | — |
| 1.5 | Keycloak 独自の利用者で認証しない | KeycloakRealm | master realm はサービスクライアントだけ、federation | — |
| 2.1〜2.3 | SMB の認証 | NasAdMember | `security = ADS`、winbind | — |
| 3.1, 3.2 | SSH ログイン | NasAdMember | `idmap_ad`、pam_winbind | — |
| 4.1 | OIDC の受け持ち | KeycloakClients, RelyingParties | issuer `https://id.fickledev.com/realms/fickledev` | Web ログイン |
| 4.2 | AD のパスワードで認証 | KeycloakFederation | LDAP bind | Web ログイン |
| 4.3 | Passkey | KeycloakRealm, KeycloakFlows | `passwordless_passkeys_enabled` | Web ログイン |
| 4.4 | 同じ利用者として扱う | RelyingParties | Nextcloud の uid、Gitea の自動結び付け | — |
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
| KeycloakClients | Terraform | OIDC クライアント 6 件 | 4.1, 4.5 | KeycloakRealm (P0) | API |
| RelyingParties | Ansible / gitops-apps / Terraform | 各連携先の向き先 | 4.1, 4.4, 4.5 | KeycloakClients (P0) | — |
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
- **Gitea**: 認証ソース名を `keycloak`、発見 URL を Keycloak に、秘密を `TF_VAR_oidc_gitea_client_secret` にする。スコープから `groups` を削る。app.ini の `[oauth2_client]` に `ENABLE_AUTO_REGISTRATION = true`、`ACCOUNT_LINKING = auto`、`USERNAME = preferred_username` を足す(既存の `gitea_app_ini_base_settings` に追加)。既存の利用者は、初回ログインで同名の利用者に自動で結び付く(4.4)。
- **Nextcloud**: `configure.sh` の `OIDC_DISCOVERY` を Keycloak にする。プロバイダの識別子 `nextcloud` と `--mapping-uid=preferred_username --unique-uid=0` は変えない。uid は AD のアカウント名の小文字になり、Kanidm の `prefer_short_username` と同じ値になる(4.4)。秘密は `TF_VAR_oidc_nextcloud_client_secret`(`NEXTCLOUD_OIDC_CLIENT_SECRET` から置き換え)。
- **hermes ダッシュボード**: `admin.dashboard.oidc.issuer` を Keycloak にする。
- **Cloudflare Access**: `cloudflare_zero_trust_access_identity_provider` を `keycloak`(`type = "oidc"`、`client_id = "cloudflare-access"`、`auth_url` / `token_url` / `certs_url` は上表、`scopes = ["openid", "profile", "email"]`、`claims` と `email_claim_name` は既定、`pkce_enabled = true`)にする。console のポリシーは `include = [{ login_method = { id = <keycloak IdP> } }]`、名前を `Keycloak` にする。guacamole のアプリの `allowed_idps` とポリシーは、IdP の参照だけを同じ形に付け替える。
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
  - `ldap.conf`(システムの CA バンドル、`TLS_REQCERT demand`)は中身を変えない(コメントだけ)
  - 名前解決: コンテナは quad100 → OPNsense の `ad.fickledev.com` の転送で解決する。ホストの `/etc/hosts` は `dc1.ad.fickledev.com 192.168.1.203`
- **k3s(`mailbox` の Dovecot)**:
  - `passdb ldap`: `ldap_uris = ldaps://dc1.ad.fickledev.com`、`ldap_base` は上と同じ、`bind = yes`、`passdb_ldap_filter` は VPS と同じ
  - `userdb ldap`: `userdb_ldap_filter = (&(objectClass=user)(uidNumber=*)(|(sAMAccountName=%{user | username})(mail=%{user})))`、`fields { user = %{ldap:sAMAccountName | lower}; uid = vmail; gid = vmail; home = /srv/vmail/%{ldap:sAMAccountName | lower} }`。`userdb static` を置き換える
  - 検索用の資格情報(`ldap_auth_dn` と `ldap_auth_dn_password`、グローバル)は、`InfisicalStaticSecret` のテンプレートで描画した設定ファイルとして、ConfigMap と同じ `conf.d` へ projected volume で置く
  - `passdb static { password = {CRYPT}* }`、master user、quota、特別用途フォルダは変えない
  - CoreDNS の `ldaps.kanidm.fickledev.com` の上書きを削る。Pod は CoreDNS → ノードのリゾルバ → OPNsense で解決する
  - メールボックスの home は、これまでと同じ `/srv/vmail/<アカウント名の小文字>` になる(既存の配置を移さない)

### NAS

#### NasAdMember(`ansible/roles/nas/tasks/ad_member.yml`)

| Field | Detail |
|-------|--------|
| Intent | NAS を AD のメンバーにし、SMB と SSH を AD のアカウントで認証する |
| Requirements | 1.3, 1.4, 2.1, 2.2, 2.3, 3.1, 3.2, 4.5 |

**Responsibilities & Constraints**
- `smb.conf` の `[global]`: `security = ADS`、`workgroup = FICKLEDEV`、`realm = AD.FICKLEDEV.COM`、`winbind use default domain = yes`、`template homedir = /home/%U`、`template shell = /bin/bash`、`idmap config * : backend = tdb`、`idmap config * : range = 3000-7999`、`idmap config FICKLEDEV : backend = ad`、`idmap config FICKLEDEV : schema_mode = rfc2307`、`idmap config FICKLEDEV : range = 10000-2147483647`、`idmap config FICKLEDEV : unix_nss_info = yes`、`map to guest = never`(既存)。
- `[smb]` 共有: `valid users` を削る(解決できる利用者 = `uidNumber` を持つ利用者すべて)。`force user = nextcloud`、`force group = nextcloud` を足し、NFS 側(`all_squash` で `nextcloud`)と所有者を揃える。`guest ok = no`。
- tdbsam の `nextcloud` の登録と、その資格情報の確かめ(`smb_share.yml` の 2 タスク)を削る。UNIX のローカルユーザー `nextcloud`(NFS の所有者)は残す。
- NSS: `/etc/nsswitch.conf` の `passwd` と `group` を `files winbind` にする。PAM: `libpam-winbind` と `pam_mkhomedir`(`pam-auth-update --enable winbind mkhomedir`)。
- sudo: `/etc/sudoers.d/domain-users` に `%domain\ users ALL=(ALL:ALL) ALL`(Kanidm の `nas_access` → `sudo` の写像の置き換え)。
- 参加: `net ads testjoin` が失敗するときだけ `net ads join -U Administrator` する(パスワードは `SAMBA_AD_ADMIN_PASSWORD`、標準入力で渡す)。管理者でないアカウントでは、`ms-DS-MachineAccountQuota = 10` のままでも Samba 4.17 は `User specified does not have administrator privileges` で参加を拒否する(実験で確認)。
- `kanidm_unixd` の撤去: パッケージ `kanidm-unixd` / `kanidm` と PPA、`/etc/kanidm`、`/etc/ssh/sshd_config.d/10-kanidm.conf`、motd の案内を削除する(`kanidm_unixd` role の逆を `ad_member.yml` の中で `state: absent` で宣言する)。
- NAS の名前解決: `/etc/resolv.conf` は OPNsense のまま。AD の SRV は OPNsense の `ad.fickledev.com` の転送で引ける。

**Implementation Notes**
- uid の引き継ぎ: 既存の利用者の AD アカウントには、Kanidm が割り当てた `uidnumber` を `uidNumber` として与える。Kanidm の割当範囲(`1879048192`〜`2147483647`)は idmap の範囲に含まれるので、NAS 上の既存のファイルの所有者とホームの symlink(`/home/<名前>` → `/home/<uuid>`)がそのまま使える。新しい利用者は `10001` 以降を使う。
- Risks: AD 参加の前に `kanidm_unixd` を外すと、その間 NAS には AD の利用者が入れない(ローカル管理者 `tochi` / `debian` の鍵認証は残る)。

### 撤去

#### KanidmRemoval
要約のみ記載する。

- コードから削除: `terraform-kanidm/`、`ansible/roles/kanidm_unixd/`、`user-patches.sh.j2`、gitops-apps の `apps/kanidm/`、CoreDNS の上書き。Kanidm を指す記述とコメントを、File Structure Plan の変更ファイルで書き換える。
- Cloudflare: `kanidm.fickledev.com` の CNAME とトンネルの ingress を削除する(`terraform/` の apply)。
- 稼働中の構成から削除(Git 外): ArgoCD の prune で `kanidm` namespace と PVC、HCP の `kanidm-identity` ワークスペース、OPNsense の `ldaps.kanidm.fickledev.com` の host override、Infisical のキー(下表)。
- 撤去の後、`git grep -i kanidm` が、本 spec の対象外として残すもの(下の「残る参照」)以外で 0 件になることを確かめる(7.4)。

| Infisical のキー | 扱い |
|------------------|------|
| `TF_VAR_kanidm_token` | 削除 |
| `KANIDM_OIDC_GITEA_CLIENT_SECRET` | 削除(`TF_VAR_oidc_gitea_client_secret` へ) |
| `KANIDM_OIDC_FORWARD_AUTH_CLIENT_SECRET` | 削除(`TF_VAR_oidc_forward_auth_client_secret` へ) |
| `TF_VAR_kanidm_oidc_guacamole_client_secret` | 削除(`TF_VAR_oidc_cloudflare_access_client_secret` へ) |
| `NEXTCLOUD_OIDC_CLIENT_SECRET` | 削除(`TF_VAR_oidc_nextcloud_client_secret` へ) |
| `MAIL_LDAP_SEARCH_PASSWORD` | 残す。値を Samba AD の `mail-ldap-search` のパスワードに置き換える |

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
- Gatus の `kanidm-ldaps-dns` を `samba-ad-dns`(`192.168.10.1` に `dc1.ad.fickledev.com` の A を問い合わせ、`NOERROR`)に置き換える。
- DC の VM は Beszel の監視対象(`beszel_hub` の宣言)に加える。
- certbot の更新の失敗は、DC の `certbot.service` に `OnFailure=notify-failure@%n.service`(既存の `systemd_failure_notify`)を付けて Discord に通知する。

## Testing Strategy

### Integration Tests(実機、適用後)
- 同じアカウント名とパスワードで、SMB(`smbclient //nas/smb`)、SSH(NAS)、IMAP(993)、SMTP submission(465)、各 Web サービスに入れること(1.2、2.1、3.1、4.2、5.1)
- 誤ったパスワードが、SMB・SSH・IMAP・SMTP・Keycloak のすべてで拒否されること(2.2、5.2)
- Keycloak のアカウントコンソールでパスワードを変えた直後に、新しいパスワードが全経路で通り、旧パスワードが全経路で拒否されること(6.1、6.2)
- サービスアカウント(`mail-ldap-search`)のパスワードで、Keycloak・SMB・SSH・IMAP に入れないこと(1.3)
- Web ログインで、パスワードの後に第 2 要素が求められること。Passkey だけでログインできること(4.3、4.6)
- Nextcloud・Gitea の既存の利用者が、切り替え後のログインで同じ利用者になること(ファイル・リポジトリが見える、4.4)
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
4. 利用者の作成: Kanidm の利用者の `uidnumber` を `kanidm person get` で読み、DC 上で `samba-tool user create <name> --given-name --surname --mail-address=<name>@fickledev.com --uid-number=<uidnumber> --gid-number=10000 --login-shell=/bin/bash --unix-home=/home/<name>` を実行し、利用者自身がパスワードを設定する。
5. Keycloak で、利用者に `realm-management` の `realm-admin` を与える。
6. Gitea の認証ソースの名前を、`gitea admin auth update-oauth --id <kanidm のソースの ID> --name keycloak` で変える(role の適用の前)。
7. 撤去の段階で、Infisical の削除対象のキーを消す。
