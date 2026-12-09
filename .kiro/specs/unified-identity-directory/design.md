# Design Document

## Overview
**Purpose**: ホームラボの利用者のアカウントを Samba AD の 1 つに揃える。メールは Samba AD が直接認証し、Web サービスは Samba AD を LDAP federation で参照する Keycloak が OIDC で認証する。パスワードは Samba AD だけが持ち、どの経路から変更しても全経路に同時に効く。

**Users**: 利用者は、同じアカウント名とログインパスワードで、メールクライアントと各 Web サービス(Proxmox VE の Web UI を含む)に入る。Web サービスには Passkey でも入れる。管理者は Samba AD に利用者を作るだけで、連携先ごとの登録をしない。

**Impact**: Kanidm(k3s の `kanidm`、`terraform-kanidm/`、`kanidm_unixd`、NAS の Kanidm → tdbsam 同期ジョブ `nas-smb-sync`)を撤去する。新しく Proxmox VM の Samba AD DC と、k3s の Keycloak を置く。OIDC の 5 連携とメール基盤 2 系統の向き先を切り替え、Proxmox VE に OIDC の realm を足し、Home Assistant を OIDC に載せる。Home Assistant の owner を統合アカウントに結び付け、ローカルのパスワード認証を止める。ArgoCD と Cloudflare Access のグループによる認可を外す。

### Goals
- すべての連携先で、Samba AD の同じアカウント名とパスワードで認証が成立する(1.1〜1.5、4.2、4.7、5.1〜5.3)
- パスワードの変更が、変更の直後から全経路に効き、旧パスワードは全経路で拒否される(6.1、6.2)
- Web サービスで Passkey を使え、パスワード単体では入れない(4.3、4.6)
- 移し替えの前と同じ利用者が、各連携先で同じ利用者として扱われる(4.4)
- Kanidm とその連携の構成が、コードと稼働中の構成から消える(7.1〜7.4)
- Samba AD と Keycloak の構成が IaC で再現でき、2 回目の適用で変更が出ない(8.1〜8.4)

### Non-Goals
- グループによる連携先ごとの認可(4.5)
- Gen10 の NAS の導入・OS(TrueNAS に決定)・AD 参加(別 spec)、Guacamole の撤去、dev-platform 系の移し替え
- NAS の AD 連携(SMB の認証と POSIX ログイン。現 NAS の `kanidm_unixd` と同期ジョブの Kanidm からの切り離しを含む)。Gen10 の NAS の spec が扱う
- ホストの OS ログイン(k3s・VPS・console-pi・PVE ノード・NAS のローカル `tochi`)
- Crafty Controller(`crafty.fickledev.com`、ローカル admin)と、code-server の VS Code tunnel(Microsoft dev tunnels、GitHub アカウント経由)
- Kanidm の利用者のパスワードの移行(Kanidm からはハッシュを取り出せない。利用者は Samba AD で新しいパスワードを設定する)

## Boundary Commitments

### This Spec Owns
- Samba AD DC の VM(`terraform/locals.tf` の 1 エントリ)と、その構成(Ansible role `samba_ad_dc`。ドメインの作成、TLS、パスワードの方針、サービスアカウントとその権限)
- Keycloak の稼働(gitops-apps の `apps/keycloak`)と、realm・LDAP federation・認証フロー・OIDC クライアントの宣言(`terraform-keycloak/`)
- 各連携先の IdP の向き先と、それに伴う設定(oauth2-proxy、ArgoCD、Nextcloud、hermes-dashboard、Cloudflare Access、Beszel の照合メール)
- Home Assistant の OIDC 化(2026.12.1 への更新、`install-hacs` の撤去、カスタム統合 `auth_oidc` の導入、owner の結び付け、`kiosk` の削除、ローカルのパスワード認証の無効化、`/` の forward-auth の撤去)
- メール基盤 2 系統の LDAP 認証とアドレス解決
- Proxmox VE の OIDC realm(Ansible role `proxmox_access`)と、PVE のシステム用アカウントの整理(`terraform@pve` のパスワードの撤去、`ansible@pve` の削除、Home Assistant の `proxmoxve` 連携の API トークン化)
- ArgoCD のローカル `admin` の無効化
- メール基盤のシステム用アカウント(`noreply`、`mailmaster`)の AD のサービスアカウント化
- Kanidm と、Kanidm のためだけにある構成・シークレット・名前解決・監視の撤去
- steering の Kanidm に関する記述の更新

### Out of Boundary
- 人間の利用者の作成と、その属性・パスワード・Keycloak の管理者ロールの付与(Samba AD と Keycloak の上で運用者が行う。コードは宣言しない)
- OPNsense の Unbound の設定(手作業。spec `opnsense-iac` が宣言化を扱う)
- Guacamole の Access アプリ・ポリシー・トンネルの撤去(IdP の参照の付け替えだけを行う)
- dev-platform 系の OIDC クライアントと、それに依る設定の移し替え
- spec `nas-smb-kanidm-auth` の文書の変更。その spec の実装物のうちコード(同期ジョブ一式、`terraform-kanidm/nas.tf`)は Kanidm のためだけにある構成として本 spec が撤去する
- NAS の AD 連携(SMB と POSIX ログイン)と、ホストの OS ログイン

### Allowed Dependencies
- Proxmox(`terraform/` の `vms`、Debian 12 テンプレート)、PBS(`pbs_backup_targets`)
- k3s の Traefik、cloudflared(`kubernetes-tunnel`)、CNPG の `postgres-cluster`、Infisical Operator、Reflector が複製する `tls-fickledev-com`
- Cloudflare の DNS-01(`CLOUDFLARE_DNS01_API_TOKEN`)
- OPNsense の Unbound による `ad.fickledev.com` の転送(手作業)
- Tailscale(VPS → DMZ の経路。OPNsense が `192.168.1.0/24` を広告済み)

### Revalidation Triggers
- Keycloak のメジャー更新。`MSADUserAccountControlStorageMapper` の書き込み対象、Passkey の設定項目、LDAP federation の設定キーが変わりうる
- terraform-provider-keycloak の更新(完全一致で固定する)
- Samba のメジャー更新。`old password allowed period` の挙動が変わりうる
- docker-mailserver の更新。既定の `auth-ldap.conf.ext` の `fields` の形が変わると、`dovecot.cf` の上書きが合わなくなる
- 利用者の印(`uidNumber`)の規則を変える変更
- DC のホスト名・ドメイン名の変更(証明書、各クライアントの接続先、OPNsense の転送、CoreDNS と VPS の固定が連動する)
- Home Assistant の更新と `auth_oidc` の更新(`auth_providers: []` の後のログイン画面の不具合の報告がある。`automatic_user_linking` の照合の規則)
- Nextcloud `user_oidc` の更新(soft auto provision による既存の利用者の引き当て)

## Architecture

### Existing Architecture Analysis
- 認証基盤は k3s の Kanidm 1.11.1 だけ。宣言は `terraform-kanidm/`(HCP ワークスペース `kanidm-identity`)。人間の利用者とその所属は宣言しない。
- OIDC は 5 クライアント。すべて `idm_all_persons` に結ばれ、グループで絞るのは ArgoCD の RBAC と Cloudflare Access のポリシーだけ。MFA は Kanidm ドメインの既定(`credential_type_minimum = mfa`)でアカウント単位にかかる。
- メールは、VPS の docker-mailserver(Postfix の宛先照合 + submission の認証)と、k3s の `mailbox`(IMAP・LMTP)が、`ldaps.kanidm.fickledev.com` にアプリケーションパスワードで bind する。名前は OPNsense の host override(`192.168.1.151`)、VPS の `/etc/hosts`(`vps_proxy_static_dns_overrides`)、k3s の CoreDNS の上書き(`coredns-custom` の `mailbox.server`。kanidm の Service に固定)で解決する。
- NAS は `kanidm_unixd` で SSH ログインを受ける。SMB は spec `nas-smb-kanidm-auth` の実装で、Kanidm の RADIUS 秘密を tdbsam へ写す同期ジョブ(`nas-smb-sync` の service と timer、`files/nas-smb-sync.py`、読み取り用のサービスアカウント `nas_smb_sync`)を通して Kanidm の利用者を受ける。共有は `force user` / `force group = nextcloud` で、`valid users` は無い。tdbsam の登録は `nextcloud` と `tochi`(同期ジョブが登録)。NAS には Kanidm の人間の利用者のファイルとホームは無い。
- Kanidm を介さない独自アカウント:
  - Home Assistant 2026.3.2(chart `pajikos/home-assistant` 0.3.49、gitops-apps の `apps/home-assistant`): ローカルアカウントは owner(ユーザー名はメールアドレス形式)、`kiosk`(system-users)、システム生成の `Home Assistant Content`。`/` は forward-auth の後ろにあり、HA 自身のログインも求める(二重)。`/api` は `local-whitelist` だけ。Service が LoadBalancer で `172.16.0.150`〜`152` の `8080` に直接公開され、forward-auth を通らない経路がある。
  - garage-webui 1.1.0 はローカルアカウントを持たない(forward-auth だけ)。
  - Nextcloud 35.0.2(`user_oidc` 8.13.0): 利用者は `tochi`(backend `Database`、admin)だけで、`oc_user_oidc` は 0 行。
- 名前解決: k3s の 3 ノードと NAS は `192.168.1.1` を参照する。53 番は AdGuard Home(upstream は `127.0.0.1:5353` だけ、rewrites と user_rules は空)、OPNsense の Unbound は 5353(再帰、転送なし、DNSSEC 有効)で、経路は AdGuard Home(53)→ Unbound(5353)。`ad.fickledev.com` の Query Forwarding は未設定で、`dc1.ad.fickledev.com` は公開 DNS の `*.fickledev.com` ワイルドカード(Cloudflare)に解決される。VPS は tailscale の DNS(`100.100.100.100`、Resolver `192.168.1.1`)と `/etc/hosts` の固定を使い、docker-mailserver のコンテナは `100.100.100.100` を引く。
- 詳細は `research.md` の「現行構成」。

### Architecture Pattern & Boundary Map

```mermaid
graph LR
    User --> Browser
    User --> MailClient
    Browser --> CfAccess
    Browser --> Traefik
    Traefik --> OAuth2Proxy
    Traefik --> Keycloak
    Traefik --> ArgoCD
    Traefik --> Nextcloud
    Traefik --> Hermes
    Traefik --> HomeAssistant
    CfAccess --> Keycloak
    OAuth2Proxy --> Keycloak
    ArgoCD --> Keycloak
    Nextcloud --> Keycloak
    Hermes --> Keycloak
    HomeAssistant --> Keycloak
    Browser --> Proxmox
    Proxmox --> Keycloak
    Keycloak --> KeycloakDb
    Keycloak --> SambaAD
    MailClient --> Dms
    MailClient --> Dovecot
    Dms --> SambaAD
    Dovecot --> SambaAD
```

- **Selected pattern**: ディレクトリ 1 つ(Samba AD)+ OIDC の仲介 1 つ(Keycloak)。パスワードと利用者の実体は Samba AD だけが持ち、Keycloak は検証と書き戻しを LDAP で Samba AD に委ねる。
- **Domain boundaries**: パスワードを検証するのは Samba AD だけ(LDAP bind、NTLM、Kerberos)。Keycloak が独自に持つのは、Passkey・OTP の資格情報、セッション、AD から取り込んだ利用者の写し(federation link 付き)だけ。連携先は OIDC か LDAP で Samba AD に聞き、利用者を独自に登録しない。
- **利用者の印**: 利用者は `uidNumber` を持つ。サービスアカウントは持たない。Keycloak・Postfix・Dovecot はフィルタ `(uidNumber=*)` で、サービスアカウントを利用者として扱わない。グループは条件に使わない。
- **Existing patterns preserved**: VM は `terraform/locals.tf` の `vms` + Ansible role。k3s のワークロードは gitops-apps。IdP の宣言は独立した Terraform ルートモジュールと HCP ワークスペース。シークレットは Infisical(Ansible は `lookup('env')`、Terraform は `TF_VAR_`、k8s は `InfisicalStaticSecret`)。人間の利用者は宣言しない。
- **New components rationale**: Samba AD は Kerberos・NT ハッシュ・LDAP 書き込みを持つ唯一の選択肢として、Keycloak は Samba AD が持たない OIDC と Passkey のために置く。

### Technology Stack

| Layer | Choice / Version | Role in Feature | Notes |
|-------|------------------|-----------------|-------|
| ディレクトリ | Samba 4.17.12(Debian 12、AD DC) | アカウント・パスワード・LDAP・Kerberos・NTLM | VM テンプレートが Debian 12 のため。4.17.12 で書き戻しを実験済み |
| IdP | Keycloak 26.8.2(`quay.io/keycloak/keycloak@sha256:b12c63c23040beff917078db3d32acfefae21383dc96362cd4b47dd7a9e3ec43`) | OIDC、Passkey、MFA、AD へのパスワードの書き戻し | k3s |
| IdP の宣言 | Terraform + `keycloak/keycloak` 5.11.0(完全一致で固定) | realm、LDAP federation、フロー、クライアント | HCP ワークスペース `keycloak-identity` |
| DB | CNPG `postgres-cluster`(既存) | Keycloak の DB | `Database` リソースで追加 |
| LDAPS の証明書 | certbot + `python3-certbot-dns-cloudflare`(Debian パッケージ) | `dc1.ad.fickledev.com` の公開 CA 証明書 | DNS-01 |
| メール | docker-mailserver v16.0.0(既存)、Dovecot 2.4.5(既存) | LDAP の検索 + bind で認証、`mail` 属性で宛先を解決 | ダイジェストは変えない |
| Home Assistant | 2026.12.1(chart `pajikos/home-assistant` 0.3.95。`image.tag` は上書きしない) | 本体 | gitops-apps の `apps/home-assistant`。chart 0.3.95 の appVersion が 2026.12.1 |
| Home Assistant の OIDC | `auth_oidc`(hass-oidc-auth)v1.4.0、`hass-oidc-auth.zip` の sha256 `b0d27b8128ccc9bdca9f0962fd5fa44c5c790c34fa6c01851b73a8ac4b43a0fb` | HA の OIDC ログイン | 上流の最小対応版は HA 2025.11。結び付けとローカル認証の無効化の挙動は、HA 2026.12.1 と Keycloak 26.8.2 のローカル実験で確認済み |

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
ansible/roles/proxmox_access/
├── defaults/main.yml                    # realm 名、issuer、client_id、管理者グループ名
└── tasks/main.yml                       # OIDC realm、グループと ACL、ansible@pve の削除、terraform@pve のパスワードが無いことの確かめ、HA 用のトークン `root@pam!homeassistant` と ACL
ansible/playbooks/proxmox_access.yml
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
- `ansible/playbooks/site.yml` — `samba_ad_dc.yml` と `proxmox_access.yml` を import する
- NAS(`ansible/playbooks/nas.yml`、`ansible/inventory/host_vars/nas/main.yml`、`ansible/roles/nas/{tasks/main.yml,defaults/main.yml,handlers/main.yml}`)— 撤去の段階で、`kanidm_unixd` の適用、`smb_kanidm_sync.yml` の import、`kanidm_unixd_*`・`nas_smb_sync_*` の変数、同期ジョブだけが使う handler を外す(NAS が Gen10 へ移行済みであることが前提。KanidmRemoval)
- `ansible/roles/mailserver/{defaults/main.yml,tasks/main.yml,templates/compose.yaml.j2,templates/dovecot.cf.j2,templates/ldap.conf.j2,templates/fail2ban-jail.cf.j2}`、`ansible/inventory/host_vars/vps/main.yml` — 接続先とフィルタを Samba AD に変える。`noreply` と `mailmaster` を AD の passdb にする。`templates/user-patches.sh.j2` とその配置タスク、`noreply.passwd` の配置、`MASTER_PASSWORD` を削る
- `ansible/roles/vps_proxy/defaults/main.yml` — `vps_proxy_static_dns_overrides` を `dc1.ad.fickledev.com` → `192.168.1.203` に置き換える
- `ansible/roles/argocd/{defaults/main.yml,templates/argocd-helmchart.yaml.j2}` — issuer、groups の要求と RBAC
- `ansible/inventory/group_vars/console/main.yml` — `beszel_hub_trusted_user_email`、Gatus の DNS 監視
- `ansible/roles/console_proxy/{defaults/main.yml,templates/Caddyfile.j2}` — コメントの Kanidm を Keycloak にする
- `ansible/inventory/group_vars/all/vault.yml.example` — 変数名の一覧を更新する(`vault_nas_smb_sync_kanidm_token` を削る)
- `docs/mail-client-setup.md` — アプリケーションパスワードの手順を、ログインパスワードでの設定に書き換える
- `.kiro/steering/{product,tech,structure}.md` — 認証基盤の記述を Samba AD + Keycloak にする
- gitops-apps: `apps/oauth2-proxy/{deployment,infisical-secret,error-redirect-middleware}.yaml`、`apps/common/middlewares.yaml`、`apps/code-server/deployment.yaml`、`apps/hermes-agent/{values.yaml,README.md}`、`apps/nextcloud/{scripts/configure.sh,scripts/reassign-account.sh,infisical-secrets.yaml}`、`apps/mailbox/{configmap,deployment,service,networkpolicy,clamav,kustomization}.yaml`(`infisical-mailbox-master-secret.yaml` を削除)、`apps/postgres/{postgres-cluster.yaml,kustomization.yaml}`、`apps/home-assistant/values.yaml`(chart 0.3.95 への更新、`install-hacs` の削除、`auth_oidc` の導入、`configuration`、`/` の Ingress の forward-auth の middleware の削除)、`apps/coredns-custom/configmap.yaml`(DC を作る段階で `samba-ad.server` を追加し、撤去の段階で `mailbox.server` を削除する)、`.kiro/steering/product.md`(認証基盤の記述)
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
| 1.3 | 連携先のローカルユーザーを使わない | MailAuth, RelyingParties, PveAccess | LDAP 認証、HA の `auth_providers: []` | — |
| 1.4 | 別の資格情報を使わない | MailAuth, KanidmRemoval | アプリケーションパスワード・RADIUS 秘密の不使用。ログインを経て発行され失効できるトークン(Nextcloud の Login Flow v2、HA の長期アクセストークン)は対象外 | — |
| 1.5 | Keycloak 独自の利用者で認証しない | KeycloakRealm | master realm はサービスクライアントだけ、federation | — |
| 1.6 | ArgoCD の `admin` を無効にする | RelyingParties | `configs.cm` の `admin.enabled: false` | — |
| 2, 3 | SMB・POSIX ログイン | — | 本 spec では扱わない(Gen10 の NAS の spec) | — |
| 4.1 | OIDC の受け持ち | KeycloakClients, RelyingParties | issuer `https://id.fickledev.com/realms/fickledev` | Web ログイン |
| 4.2 | AD のパスワードで認証 | KeycloakFederation | LDAP bind | Web ログイン |
| 4.3 | Passkey | KeycloakRealm, KeycloakFlows | `passwordless_passkeys_enabled` | Web ログイン |
| 4.4 | 同じ利用者として扱う | RelyingParties | Nextcloud の soft auto provision、HA の `automatic_user_linking` | — |
| 4.5 | グループの認可を持たない | ArgoCdOidc, CfAccess, PveAccess | `policy.default`、`login_method`、`uidNumber` | — |
| 4.6 | パスワード単体を拒否 | KeycloakFlows | realm の browser flow | Web ログイン |
| 4.7 | PVE の Web UI を OIDC で | PveAccess, KeycloakClients | PVE の OIDC realm `fickledev` | Web ログイン |
| 4.8 | `root@pam` を日常のログインに使わない | PveAccess | 人間の管理者権限を realm `fickledev` のグループに与える | — |
| 5.1, 5.2 | IMAP・SMTP の認証 | MailAuth | 検索 + bind | メール |
| 5.3 | 宛先の解決 | MailAuth | `mail` 属性、`userdb ldap` | メール |
| 5.4 | 既定設定の打ち消しに依らない | MailAuth | `dovecot.cf` の公式上書き、`user-patches.sh` の撤去 | — |
| 5.5 | `noreply`・`mailmaster` を AD で認証 | MailAuth, SambaAdDc | AD のサービスアカウント、LDAP bind | メール |
| 6.1, 6.2 | パスワードの一元的な変更 | SambaAdDc, KeycloakFederation | WRITABLE、`old password allowed period = 0` | パスワードの変更 |
| 7.1〜7.4 | Kanidm の撤去 | KanidmRemoval | 削除するファイル・資源の一覧 | 移行 |
| 8.1 | 宣言 | SambaAdDc, KeycloakDeploy, KeycloakRealm | Ansible、gitops-apps、Terraform | — |
| 8.2 | 人間の利用者を宣言しない | 全体 | 利用者の作成は手作業 | — |
| 8.3 | シークレットは Infisical | 全体 | Infisical のキー一覧 | — |
| 8.4 | 冪等 | SambaAdDc, KeycloakRealm, PveAccess | 状態を確かめてから変える | — |
| 9.1 | HA の `proxmoxve` を API トークンに | PveAccess | `root@pam!homeassistant`(権限分離、PVEAuditor を `/` に propagate)を role が作り、HA 2026.12.1 の reconfigure でトークンへ切り替える | — |
| 9.2 | `terraform@pve` はトークンだけ | PveAccess | ユーザーの作り直し(手作業 9) | — |
| 9.3 | `ansible@pve` を持たない | PveAccess | `pveum user delete` | — |

## Components and Interfaces

| Component | Domain/Layer | Intent | Req Coverage | Key Dependencies | Contracts |
|-----------|--------------|--------|--------------|------------------|-----------|
| SambaAdDc | VM / Ansible | ドメイン、方針、サービスアカウント、TLS | 1.1, 6.1, 6.2, 8.1, 8.3, 8.4 | Proxmox (P0), Cloudflare DNS-01 (P0) | State |
| KeycloakDeploy | k3s / gitops-apps | Keycloak の稼働と公開 | 4.1, 8.1, 8.3 | CNPG (P0), Traefik (P0), cloudflared (P0) | — |
| KeycloakRealm | Terraform | realm、federation、フロー | 1.5, 4.2, 4.3, 4.6, 6.1 | SambaAdDc (P0) | State |
| KeycloakClients | Terraform | OIDC クライアント 7 件 | 4.1, 4.5, 4.7 | KeycloakRealm (P0) | API |
| RelyingParties | Ansible / gitops-apps / Terraform | 各連携先の向き先と、ローカルアカウントの結び付け・パスワード認証の停止 | 1.3, 4.1, 4.4, 4.5 | KeycloakClients (P0) | — |
| MailAuth | Ansible / gitops-apps | メールの認証と宛先解決 | 1.3, 1.4, 5.1〜5.4 | SambaAdDc (P0) | — |
| PveAccess | Ansible | PVE の OIDC realm とシステム用アカウント | 4.7, 4.8, 8.4, 9.1〜9.3 | KeycloakClients (P0) | State |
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
- `Administrator` は `uidNumber` を持たないので、Keycloak とメールのどちらにも入れない。DC の日常の管理は DC 上の root(Ansible)が `samba-tool` で行う。
- サービスアカウント(`uidNumber` を持たない。パスワードは Infisical):
  - `keycloak-ldap`: `CN=Users` に継承専用で、user オブジェクトに対する Reset Password(`00299570-246d-11d0-a768-00aa006e0529`)と Write Property(全属性)の ACE を与える
  - `mail-ldap-search`: 既定の Authenticated Users の読み取り権限だけ
  - `noreply`(VPS の docker-mailserver の通知送信用)と `mailmaster`(Dovecot の master user): 自分の DN で bind できればよく、特別な権限は無い。`mail` を持たない(宛先にならない)
- 人間の利用者は宣言しない。

**Dependencies**
- Outbound: Cloudflare API — DNS-01(P0)
- External: Debian パッケージ `samba`、`winbind`、`krb5-user`、`smbclient`、`ldb-tools`、`certbot`、`python3-certbot-dns-cloudflare`(P0)

**Contracts**: State [x]

##### State Management
- **State model**: `sam.ldb`。宣言の対象は、ドメインの存在、方針の値、`Domain Users` の `gidNumber`、サービスアカウント 4 件の存在とパスワード、`keycloak-ldap` の ACE 2 件。
- **Idempotency**: provision は `/var/lib/samba/private/sam.ldb` が無いときだけ行う。サービスアカウントは `samba-tool user show` で存在を確かめてから作る。パスワードは `ldapwhoami` 相当の bind(LDAPS、`ldapsearch -b "" -s base`)で確かめ、失敗したときだけ `samba-tool user setpassword` する(`smb_share.yml` の資格情報の確かめ方と同じ)。ACE は `samba-tool dsacl get` の出力に同じ文字列があるときは足さない。方針は `samba-tool domain passwordsettings show` の値と比べる。
- 秘密は標準入力か環境変数で渡し、`no_log: true` にする。

**Implementation Notes**
- Integration: Debian 12 の `samba-ad-dc.service` を有効にし、`smbd` / `nmbd` / `winbindd` の個別ユニットは無効にする(Samba の AD DC の推奨構成)。`/etc/krb5.conf` は provision が生成した `private/krb5.conf` を使う。
- TLS: certbot は `--dns-cloudflare` で `dc1.ad.fickledev.com` を取得する。認証情報ファイルは root:root 0600。更新は Debian パッケージの `certbot.timer`。deploy hook が `samba-ad-dc` を再起動する。初回の provision の前に証明書を取得し、`smb.conf` が存在しない鍵を指さないようにする。
- Risks: DC が 1 台だけなので、DC の停止で全経路の認証が止まる。PBS の退避対象に加える。

### IdP

#### KeycloakDeploy(`gitops-apps/apps/keycloak`)
要約のみ記載する。

- Deployment 1 レプリカ。resources は `requests: { cpu: 100m, memory: 1152Mi }`、`limits: { memory: 1152Mi }`(gitops-apps の慣習どおり、メモリは requests == limits、CPU は requests のみ。根拠は research の「Keycloak の resources」)。`start`(本番モード)、`KC_DB=postgres`、`KC_DB_URL` は `postgres-cluster-rw.postgres.svc`、DB `keycloak`、`KC_HOSTNAME=https://id.fickledev.com`、`KC_PROXY_HEADERS=xforwarded`、`KC_HTTP_ENABLED=true`、`KC_HEALTH_ENABLED=true`(probe は管理ポート 9000)。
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
| `forward-auth` | confidential | `https://forwardauth.fickledev.com/oauth2/callback` | S256 | oauth2-proxy |
| `nextcloud` | confidential | `https://cloud.fickledev.com/apps/user_oidc/code`、`https://cloud.fickledev.com/index.php/apps/user_oidc/code` | なし | Nextcloud |
| `hermes-dashboard` | public | `https://hermes.fickledev.com/auth/callback` | S256 | hermes ダッシュボード |
| `cloudflare-access` | confidential | `https://fickledev.cloudflareaccess.com/cdn-cgi/access/callback` | S256 | Cloudflare Access |
| `home-assistant` | public | `https://ha.fickledev.com/auth/oidc/callback` | S256 | Home Assistant(`auth_oidc`) |
| `proxmox` | confidential | `https://192.168.1.10:8006`、`https://192.168.1.2:8006` | S256 | Proxmox VE の OIDC realm `fickledev` |

- `home-assistant` には固定値の claim マッパー(`keycloak_openid_hardcoded_claim_protocol_mapper`、claim `groups`、`claim_value_type = "JSON"`、値 `["admins"]`、ID トークンに載せる)を付ける。`auth_oidc` の既定 `roles.admin = "admins"` により、ログインした利用者は全員 HA の管理者になる(4.5 の帰結。グループによる連携先ごとの認可を持たない)。`auth_oidc` のロールは利用者の初回作成時にだけ適用される。

- `proxmox` にも同じ形の固定値の claim マッパー(claim `groups`、値 `["admins"]`)を付ける。PVE は claim の値 `admins` を PVE のグループ `admins-fickledev` に写す(PveAccess)。redirect URI は PVE の GUI が送る `location.origin`(`pvemanagerlib.js`)で、末尾の `/` もパスも付けない(oauth2 5.0.0 は正規化しない)。GUI を IP 以外の origin で開くと、redirect URI の照合に失敗する。PVE 9.3.1(libpve-rs-perl 0.16.8、proxmox-openid 1.0.3、oauth2 5.0.0)は常に PKCE S256 を使うので、クライアントは PKCE S256 を必須(`pkce.code.challenge.method = S256`)にする。ローカルの Keycloak 26.8.2 で、末尾 `/`・パス付き・未登録のホストは `Invalid parameter: redirect_uri`、PKCE なしは `Missing parameter: code_challenge_method` になることを実測した。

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
  - ローカルの `admin` を無効にする(1.6): `argocd-helmchart.yaml.j2` の `configs.cm` に `admin.enabled: false` を足し、`helmcharts.cattle.io/force-upgrade` の値を更新する。`argocd-cm` は k3s の HelmChart(chart `argo-cd` 7.4.4、ArgoCD v2.12.1)が Helm で管理しており、chart の既定は `admin.enabled: true`。
  - v2.12.1 の挙動(`util/settings/accounts.go`、`util/session/sessionmanager.go`、`util/settings/settings.go`): 無効にした `admin` はパスワードでのログインが `Account admin is disabled` で拒否され、`admin` に発行済みのトークンも検証で拒否される。起動時の初期パスワード(`argocd-initial-admin-secret`)の生成も行われない。稼働中の `argocd-secret` は `admin.password`・`admin.passwordMtime`・`server.secretkey` だけで `admin.tokens` は無く、`argocd-initial-admin-secret` も無い(2026-12-09 に名前で確認)。`admin.password` のハッシュは残るが、無効な間は使われない。
  - 適用の順序: Keycloak でのログインが admin として成立する(`policy.default: role:admin`)ことを確かめてから、同じ適用か後の適用で `admin` を無効にする。無効にした後に Keycloak が止まると ArgoCD の UI と `argocd login --sso` には入れない。そのときの操作は kubeconfig と `kubectl`(steering の Cluster Management)で行う。
- **Nextcloud**: `configure.sh` の `OIDC_DISCOVERY` を Keycloak にする。プロバイダの識別子 `nextcloud` と `--mapping-uid=preferred_username --unique-uid=0` は変えない。秘密は `TF_VAR_oidc_nextcloud_client_secret`(`NEXTCLOUD_OIDC_CLIENT_SECRET` から置き換え)。
  - 同じ利用者になる根拠(4.4): 既存の利用者は backend `Database` の `tochi` だけで、`oc_user_oidc` は 0 行。`user_oidc` 8.13.0 は、`preferred_username` の値(AD の `sAMAccountName` の小文字 = `tochi`)と同じ uid の既存の `Database` 利用者を、soft auto provision(既定で有効)で引き当てる(`LoginController` / `ProvisioningService`、タグ v8.13.0)。`unique-uid=0` はこの引き当ての根拠ではない。
  - 条件: `soft_auto_provision` を無効にしない。`configure.sh` はこの値を設定しない(既定のまま)。
- **hermes ダッシュボード**: `admin.dashboard.oidc.issuer` を Keycloak にする。
- **Cloudflare Access**: `cloudflare_zero_trust_access_identity_provider` を `keycloak`(`type = "oidc"`、`client_id = "cloudflare-access"`、`auth_url` / `token_url` / `certs_url` は上表、`scopes = ["openid", "profile", "email"]`、`claims` と `email_claim_name` は既定、`pkce_enabled = true`)にする。console のポリシーは `include = [{ login_method = { id = <keycloak IdP> } }]`、名前を `Keycloak` にする。guacamole のアプリの `allowed_idps` とポリシーは、IdP の参照だけを同じ形に付け替える。
- **Home Assistant**(gitops-apps の `apps/home-assistant/values.yaml`):
  - 導入: `auth_oidc` v1.4.0 を、initContainer(`alpine:3.22@sha256:14358309a308569c32bdc37e2e0e9694be33a9d99e68afb0f5ff33cc1f695dce`。既存の `install-hacs` と `apps/xrayvpn` が使う同じダイジェスト、`curl` で `https://github.com/christiaangoossens/hass-oidc-auth/releases/download/v1.4.0/hass-oidc-auth.zip` を取得、sha256 `b0d27b8128ccc9bdca9f0962fd5fa44c5c790c34fa6c01851b73a8ac4b43a0fb` を `sha256sum -c` で確かめ、`/config/custom_components/auth_oidc/` へ展開)で置く。zip はリリース資産を使う(ソースの zip には `static/style.css` が無い)。既に `manifest.json` の `version` が 1.4.0 なら何もしない。
  - 設定: chart の `configuration.templateConfig` に `auth_oidc:` を足す。`client_id: home-assistant`、`discovery_url: https://id.fickledev.com/realms/fickledev/.well-known/openid-configuration`、`client_secret` は置かない(public + PKCE。PKCE は `auth_oidc` の既定)、`features.include_groups_scope: false`(Keycloak に `groups` スコープを作らず、固定値の claim で渡す)。`claims.username` は既定の `preferred_username`。
  - HACS: 2026.11 で core の Marketplace に置き換わり、`hacs` は loader でブロックされ、起動時に `custom_components/hacs` が消される。initContainer `install-hacs` を外す。Lovelace の `/hacsfiles/` のリソースは UI に保存された設定なので、継続して動く。
  - 更新: HA 2026.12.1、chart `pajikos/home-assistant` 0.3.95(appVersion が 2026.12.1。`image.tag` は上書きしない)。2026.3.2 → 2026.12.1 の破壊的変更で影響するのは HACS、`http`、`proxmoxve`(PveAccess)、chart。chart 0.3.49 → 0.3.95 で削除・改名された values のキーは無い(両版の `helm template` の差分で確認)。影響が無いことを確認したもの: alexa_devices、backup、go2rtc、google、google_translate、met、radio_browser、shopping_list、sun。`tuya` は単位の変更で長期統計の Repair が出る可能性があり、2026.11 のマルチチャネルの子デバイス化は名前の変更だけ。2026.11 の認証の Origin の検査は影響しない。`tuya_smart_ir_ac` 2025.10.0 は config entry に無く未使用。
  - `http`: 2026.8 で `http` は UI 管理の `.storage/http` に移った。本番の PVC には v1 形式の `.storage/http` があり、`trusted_proxies` がマスク無し(`10.0.0.0` 等)で入っている。2026.12.1 は v1 を stable に移し、YAML の `http:` と「マスク欠落分だけ違う」ときはマスクを復元して pending を作らない(core 2026.12.1 の `components/http/config.py` の `_HTTPStore._async_migrate_func`〔約 683-735 行〕、`async_load_config`〔220 行〜〕、`_stable_differs_only_by_lost_proxy_masks`〔533 行〜〕)。YAML に `http:` が残ると Repair `deprecated_yaml` が出て、2027.2.0 で YAML の `http` は廃止される。
  - 決定: 2026.12.1 の Pod を起動する前に、PVC の `/config/configuration.yaml` と `/config/.storage/http` の 2 ファイルを削除する。chart 0.3.95 の initScript が、templateConfig から `http:` の無い `configuration.yaml` を新規に作り(`config_created=true`)、`.storage/http` が無いので `http-storage.json`(values の `trusted_proxies`、`yaml_migration_done: true`)をシードする。条件は、`configuration.enabled: true`、ingress か httpRoute が有効、`configuration.trusted_proxies` が `10.0.0.0/8, 10.42.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 127.0.0.0/8` であること。本番の `configuration.yaml` は `http:` 以外が templateConfig と同一(読み取りで確定)なので、失われる独自設定は無い。`auth_oidc` の設定は templateConfig に書くので、新規作成のときにそのまま入る。ローカルの実測では、`X-Forwarded-For` が受理され、`http` の Repair は出ず、他の `.storage`(`auth`、`core.config_entries`、`core.uuid`)の md5 は変わらなかった。本番の 2 ファイルの削除は本番データの変更なので、実施は実装時に別途承認を取る。
  - 既存の `configuration.yaml` への値の反映: `configuration.forceInit: true` にする。chart 0.3.95 の `forceInit`(`values.yaml` の initScript、`yq` の `*d`)は 0.3.49 と同じ深いマージで、テンプレートのスカラーは既存の値に勝つが、既存のキーと配列の要素は消せない。そのため値を外すときはキーを消さずに明示の値(`false` 等)を書く。本番の `configuration.yaml` に `homeassistant:` のブロック(`auth_providers`)は無い(読み取りで確定)ので、`auth_providers: []` はそのまま入る。`core.config` の language は `en`。
  - 結び付け: `automatic_user_linking` は `preferred_username` と HA のユーザー名の完全一致(大文字小文字を区別)で行う。owner のユーザー名はメールアドレス形式で、AD のアカウント名と一致しない。owner は WebSocket `config/auth_provider/homeassistant/admin_change_username`(UI ではユーザー詳細の owner 専用の編集ボタン)で、既存ユーザーのユーザー名を変えられる。条件は、新しい名前が小文字で前後に空白が無く既存と重複しないこと、呼び出しが owner であること、対象が `homeassistant` の credential を持つこと(つまりローカル認証が有効なうちだけ)(core 2026.12.1 の `homeassistant/auth/providers/homeassistant.py` L94-96、L195-234、L336-347、`components/config/auth_provider_homeassistant.py` L205-244)。ローカルの実測(Keycloak 26.8.2)では、`automatic_user_linking` で既存の owner に `auth_oidc` の credential が追加され、user id と `is_owner` は変わらなかった。日本語(ブラウザ ja、ユーザー言語 ja)での自動遷移とログインは成立する(#445 は v1.3.0 で解消)。結び付けの段階の welcome ページは英語だけ(v1.4.0 の翻訳は en と de)。デバイスコード `/auth/oidc/device` はログインの完了まで成立した(Companion app の実機は未試験。模擬)。
  - 移行の順序:
    1. owner のユーザー名を AD のアカウント名(小文字)に変える(owner が UI で行う)
    2. `features.automatic_user_linking: true` で適用し、owner が OIDC でログインして owner に結び付くことを確かめる
    3. OIDC でログインしたセッションから、`homeassistant` 由来の通常のリフレッシュトークンを削除する(プロフィールのリフレッシュトークンの一覧、または WebSocket `auth/delete_refresh_token`)。本番にはこのトークンがある
    4. `kiosk` を削除し、`features.automatic_user_linking: false` と `homeassistant: auth_providers: []` で適用し、ローカルのパスワード認証を止める。同じ適用で `/` の forward-auth を外す。止めた後は、ローカルのパスワードでのログインは成立せず、長期アクセストークンは有効のまま
  - `auth_providers: []` の適用後は、ローカル認証由来のリフレッシュトークンで `/auth/token` が 500(`InvalidProvider`)になる。そのトークンを持つブラウザは「Unable to connect to Home Assistant. Retrying…」で停止し、再起動しても解消しない(#293)。手順 3 で先に削除するのはこのため。
  - 再起動の直後の約 3 秒は、OIDC 由来のトークンでも 500 になる。ブラウザは自動で回復し、実害は無い(#434)。
  - `automatic_user_linking` は有効な間、ユーザー名が一致する OIDC の利用者を既存ユーザーに結び付け、HA 側の MFA を通らない。上流は一時的な有効化を推奨しているので、手順 4 で必ず外す。
  - 上流の Discussion #67 には、`auth_providers: []` の後にログイン画面が壊れたという HA 2026.4.2・2026.10 の第三者の報告がある(作者の応答なし)。HA を更新するときは、ログインが成立することを確かめる(Revalidation Triggers)。
  - forward-auth: `/` の Ingress から `argocd-forward-auth-chain@kubernetescrd` の middleware を外す(上流の FAQ はリバースプロキシでの認証を外すよう求めており、残すとアプリの webview で二重ログインになる)。外した後の `/` の認証は HA の OIDC だけになる。`/api`(`local-whitelist`)は変えない。
  - `kiosk` アカウント(system-users)を削除する(移行の順序の手順 4 の前に、owner が UI で削除する)。
  - LoadBalancer の Service(`172.16.0.150`〜`152:8080`)が forward-auth を通らずに HA へ届く経路は残る。`auth_providers: []` の後は、この経路でも OIDC か長期アクセストークンでしか入れない。
- **Beszel**: `beszel_hub_trusted_user_email` を、Cloudflare Access が渡す `email` = 運用者の AD の `mail`(`tochi@fickledev.com`)にする。

### Proxmox VE

#### PveAccess(`ansible/roles/proxmox_access`)

| Field | Detail |
|-------|--------|
| Intent | PVE の Web UI に Keycloak の OIDC でログインさせ、PVE のシステム用アカウントをトークンだけにする |
| Requirements | 4.7, 4.8, 8.4, 9.1, 9.2, 9.3 |

**Responsibilities & Constraints**
- n100 と hp-z440 は同じクラスタ `cluster0`(2 ノード)で、`/etc/pve` は共有。realm・グループ・ACL・ユーザーはクラスタに 1 つずつで、role は `proxmox_nodes` の 1 台で `run_once` で適用する。稼働中の realm は `pam` と `pve` だけ(`/etc/pve/domains.cfg` は無い)。
- OIDC realm `fickledev`(PVE 9.3.1、libpve-access-control 9.2.4 の `PVE/Auth/OpenId.pm` の項目):
  - `issuer-url = https://id.fickledev.com/realms/fickledev`、`client-id = proxmox`、`client-key` は `TF_VAR_oidc_proxmox_client_secret`
  - `username-claim = preferred_username`(作成後は変えられない。ユーザー ID は `<sAMAccountName の小文字>@fickledev`)。Keycloak の `edit_username_allowed = false` により、利用者は自分のユーザー名を変えられない(PVE の文書の注意)
  - `scopes = openid email profile`、`autocreate = 1`、`groups-claim = groups`、`groups-autocreate = 0`、`groups-overwrite = 1`、`default = 1`、`query-userinfo` は既定(1)
- 権限: autocreate で作られたユーザーには ACL が付かない。PVE のグループ `admins-fickledev` を作り、`/` に `Administrator`(propagate)を与える。Keycloak の `proxmox` クライアントの固定値の claim `groups = ["admins"]` が、ログインのたびに全利用者をこのグループに入れる(4.5 の帰結。グループで利用者を絞らない)。人間のユーザー ID と ACL はコードに書かない(8.2)。
- MFA(4.6): OIDC のコールバック(`PVE/API2/OpenId.pm` の `login`)は認可コードの検証の後にチケットを発行し、PVE 側の TFA を通らない。OIDC realm には `tfa` の項目も無い。MFA は Keycloak の browser flow だけで掛かる。`acr-values` は使わない(PVE は返された `acr` を検査しない)。
- `root@pam`(4.8): PVE の仕組み上削除できないので残す。人間の日常のログインは realm `fickledev` で行う。`root@pam` のトークン(`ansible`、`terraform`)と、ノードへの root の SSH(Ansible の接続ユーザー)は変えない。
- `ansible@pve`(9.3): `pveum user delete ansible@pve` で消す(ユーザーとともにトークン `ansible` と `/` の `Administrator` の ACL も消える)。存在するときだけ実行する。2026-12-02〜12-09 の `pveproxy` のアクセスログに `ansible@pve` の記録は無い。
- `terraform@pve`(9.2): PVE には、ユーザーを残したままパスワードだけを消す API・CLI が無い(`change_password` は 8 文字以上の値を必須とし、`update_user` に password は無い。shadow のエントリを消すのはユーザーの削除だけ)。そのため手作業 9 でユーザーを作り直す。role は `/etc/pve/priv/shadow.cfg` に `terraform:` の行が無いことを、値を出さずに数えて確かめ(`grep -c`)、あれば失敗させる。
- Home Assistant の `proxmoxve`(9.1): 現在は UI の config entry(`host = 192.168.1.2`、`username = root`、`realm = pam`、password)で、hp-z440 の `root@pam` の API アクセスは全件が k3s-agent-z440(`192.168.1.152`。HA の Pod のノード)から来ている(2026-12-02〜12-09 のアクセスログ)。HA 2026.12.1 の reconfigure で、同じ config entry のまま API トークンに切り替えられる。unique_id の形式は 2026.3.2 と同じで entity_id は保たれる(config entry の VERSION は 2026.4 で 2 から 3 に自動で移行する)。2026.12.1 は `access/permissions` で権限を確かめてからエンティティを作る(`button.py` L243-275、`coordinator.py` L285)。判定は対象のパスか直上の親だけなので、ロールは `/` に propagate 付きで付ける。監視(sensor・binary_sensor)は PVEAuditor で足りる。実機の PVE 9.3.1 の PVEAuditor は Datastore.Audit、Mapping.Audit、Pool.Audit、SDN.Audit、Sys.Audit、VM.Audit、VM.GuestAgent.Audit(`pveum role list`)で、ボタンは VM.PowerMgmt・Sys.PowerMgmt・VM.Snapshot が無いと作られない。トークンは `root@pam!homeassistant`(権限分離 `privsep = 1`)で、PVE に新しいユーザーは作らない(既存の `root@pam!ansible` と同じ作り方)。ロールは PVEAuditor を `/` に propagate 付きでトークンに付ける(`pveum acl modify / --tokens 'root@pam!homeassistant' --roles PVEAuditor --propagate 1`)。PVEAuditor には VM.PowerMgmt・Sys.PowerMgmt・VM.Snapshot が無いので、2026.12.1 は電源・スナップショットのボタンを作らない。現在のボタンのエンティティは提供されなくなり、押された記録・オートメーション・スクリプト・ダッシュボードからの参照は無い(確認済み)。
  - role `proxmox_access` は、トークン `root@pam!homeassistant` が無いときだけ `pveum user token add root@pam homeassistant --privsep 1` で作り(既にあれば作り直さない)、作成時に出力された値を Infisical の `PROXMOX_HOMEASSISTANT_API_TOKEN_SECRET` に登録する(`no_log: true`)。ACL は `pveum acl list` を見て無いときだけ足す。
  - HA の移行手順(実装者が行う。利用者に割り当てない): (1) role でトークンと ACL を作る。(2) HA の `proxmoxve` の config entry を reconfigure し、同じ config entry のまま認証をトークン(`root@pam!homeassistant` と Infisical の値)に切り替える。(3) 提供されなくなったボタンのエンティティを、エンティティ登録から削除する。(4) `root@pam` のパスワードの記載が config entry に残らないことと、監視のエンティティ(sensor・binary_sensor)が更新されることを確かめる。

**Contracts**: State [x]

##### State Management
- **State model**: `/etc/pve/domains.cfg`(realm)、`/etc/pve/user.cfg`(グループ、ACL、ユーザー、トークン)、`/etc/pve/priv/shadow.cfg`。
- **Idempotency**: `pveum realm list`・`pveum group list`・`pveum acl list`・`pveum user list` の出力を見て、無いものだけを足し、値の異なる realm の項目だけを `pveum realm modify` で直す。`client-key` は読み戻して比べられないので、realm の作成時にだけ渡す(値を変えるときは手作業で `pveum realm modify`)。`client-key` は `no_log: true` で渡す。
- 宣言の手段: Terraform(`terraform/` の bpg/proxmox 0.111.1)は `proxmox_realm_openid`・`proxmox_acl` を持つが、Terraform のトークン(`TerraformProvisioner`)は `Realm.Allocate`・`Group.Allocate`・`Permissions.Modify` を持たず、realm・グループ・ACL を作れない。Terraform に権限を足さず、ノードの root の SSH(既存の `proxmox_nodes` の Ansible)で `pveum` を使う。

**Implementation Notes**
- PVE のノードは `id.fickledev.com` の発見 URL・トークン・JWKS に HTTPS で届く必要がある。両ノードから到達できることを確認済み(`resolv.conf` は `192.168.1.1` だけで、Cloudflare に解決され、システムの CA で TLS の検証が成功する。pve-firewall は無効で規則が無く、OUTPUT は ACCEPT、`http_proxy` は無い)。
- Risks: Keycloak が止まると、PVE の Web UI には `root@pam` でしか入れない。

### メール

#### MailAuth
要約のみ記載する。

- **VPS(docker-mailserver)**:
  - `LDAP_SERVER_HOST=ldaps://dc1.ad.fickledev.com`、`LDAP_SEARCH_BASE=CN=Users,DC=ad,DC=fickledev,DC=com`、`LDAP_BIND_DN=CN=mail-ldap-search,CN=Users,DC=ad,DC=fickledev,DC=com`、`LDAP_BIND_PW` は `MAIL_AD_SEARCH_PASSWORD`
  - `LDAP_QUERY_FILTER_USER=(&(objectClass=user)(mail=%s)(uidNumber=*))`。エイリアスとグループは `(&(objectClass=group)(mail=%s))`(AD のグループは `mail` を持たないので常に 0 件。空フィルタを避ける既存の理由のまま)
  - `DOVECOT_PASSDB_LDAP_FILTER=(&(objectClass=user)(sAMAccountName=%{user})(uidNumber=*))`
  - `dovecot.cf`: 既定の `passdb ldap` に `bind = yes` と `username_filter = !{{ mailserver_noreply_address }}` を足し、`fields` の `user = %{ldap:sAMAccountName}` と `password = %{ldap:userPassword | default}` を上書きする。Kanidm 用の `bind_userdn` / `ldap_base` 等の記述を削る。`userdb static` は変えない
  - `noreply`(5.5): passwd-file の `passdb noreply` を `passdb noreply-ldap { driver = ldap; username_filter = {{ mailserver_noreply_address }}; passdb_ldap_bind = yes; passdb_ldap_filter = (&(objectClass=user)(sAMAccountName=%{user | username})); result_failure = return-fail }` に置き換える。ログイン名 `noreply@fickledev.com` のローカル部で AD のサービスアカウント `noreply` を検索し、その DN で bind する。`uidNumber` の条件は付けない
  - 既定の `passdb ldap` の `username_filter = !...` は必須。`user-patches.sh` を撤去すると既定の `passdb ldap` が `local.conf` の passdb より先に並び、`noreply` のログインのたびに `ldap: unknown user` の行が出る。fail2ban の dovecot フィルタはこれを失敗に数え(実験で、成功 1 回で 1 件、誤パスワード 1 回で 2 件)、`maxretry = 6`・`findtime = 1w` のもとで通知の送信元が BAN される。否定の filter で、誤パスワード 1 回につき 1 件、成功は 0 件になる
  - master user `mailmaster`(5.5): `passdb master-static` と `import_environment` を、k3s と同じ `passdb master-ldap`(下)に置き換える。compose の `MASTER_PASSWORD` を削る
  - 撤去: `user-patches.sh` とその配置、`noreply.passwd` の配置タスクと bind mount、`mailserver_noreply_salt`(`NEXTCLOUD_MAIL_SMTP_SALT`)、`mailserver_dovecot_gid`、`mailserver_master_password`、`--force-recreate` の条件の `mailserver_noreply_passwd_file`。`dovecot.cf` の変更はコンテナの再作成で反映される(`docker restart` では `local.conf` を作り直さない。既存の `--force-recreate` の分岐で満たす)
  - fail2ban: docker-mailserver v16.0.0 同梱の `jail.local`(maxretry = 6、findtime = 1w、bantime = 1w、banaction = nftables-allports、`ignoreip = 127.0.0.1/8`)は、dovecot・postfix(`mode = extra`)・custom の jail を持つ。既定では、誤パスワードは dovecot jail と postfix jail の両方が 1 件ずつ数える。DC の停止中の 535 は postfix jail だけが数えるので、postfix jail を `mode = normal` にして `mdre-auth` を外す(`extra` = `mdre-auth` + `mdre-normal`、`normal` = `mdre-normal`)。認証失敗は dovecot jail だけが数える。
    - 上書きファイル `fail2ban-jail.cf`(`mailserver_dms_config_dir` 直下。コンテナ内 `/tmp/docker-mailserver/fail2ban-jail.cf`)の内容は `[postfix]` と `mode = normal` の 2 行。起動スクリプト `/usr/local/bin/setup.d/security/misc.sh` L185-197 が `/etc/fail2ban/jail.d/user-jail.local` にコピーし、`jail.local` より後に読まれる。
    - 配布: 既存の `dovecot.cf`・`postfix-main.cf` と同じく、`tasks/main.yml` の「Deploy mailserver configuration files」の loop に `fail2ban-jail.cf.j2`(mode `0640`)を足す。内容が変わった回は既存の `--force-recreate` の分岐でコンテナを作り直す。反映は起動時のコピーだけで(`start-mailserver.sh` L178-192 の `/CONTAINER_START` の判定)、`docker restart` では反映されない。
    - 戻し方: 上書きファイルを消してコンテナを作り直す。
  - 送信者の照合: `SPOOF_PROTECTION` は未設定(既定 0)で、送信者とログイン名の照合は無い(v16.0.0 の `spoofing.sh`)。`noreply` は From `noreply@fickledev.com` で送れる(実験で確認)
  - `ldap.conf`(システムの CA バンドル、`TLS_REQCERT demand`)は中身を変えない(コメントだけ)
  - 名前解決: ホストは `/etc/hosts` の `dc1.ad.fickledev.com 192.168.1.203`(`vps_proxy_static_dns_overrides`)。コンテナは `100.100.100.100` → OPNsense の `ad.fickledev.com` の Query Forwarding で解決する(「名前解決」節)
- **k3s(`mailbox` の Dovecot)**:
  - `passdb ldap`: `ldap_uris = ldaps://dc1.ad.fickledev.com`、`ldap_base` は上と同じ、`bind = yes`、`passdb_ldap_filter` は VPS と同じ
  - `userdb ldap`: `userdb_ldap_filter = (&(objectClass=user)(uidNumber=*)(|(sAMAccountName=%{user | username})(mail=%{user})))`、`fields { user = %{ldap:sAMAccountName | lower}; uid = vmail; gid = vmail; home = /srv/vmail/%{ldap:sAMAccountName | lower} }`。`userdb static` を置き換える
  - 検索用の資格情報(`ldap_auth_dn` と `ldap_auth_dn_password`、グローバル)は、`InfisicalStaticSecret` のテンプレートで描画した設定ファイルとして、ConfigMap と同じ `conf.d` へ projected volume で置く。参照するキーは `MAIL_AD_SEARCH_PASSWORD`
  - master user `mailmaster`(5.5): `passdb master_static` と `import_environment`、Deployment の `MASTER_PASSWORD` の環境変数と `infisical-mailbox-master-secret.yaml`(`mailbox-master-secret`)を削り、次に置き換える。`auth_master_user_separator = *` は変えない(Nextcloud Mail の `<利用者>*mailmaster` は変わらない)
    ```
    passdb master-ldap {
      driver = ldap
      master = yes
      username_filter = mailmaster
      passdb_ldap_bind = yes
      passdb_ldap_filter = (&(objectClass=user)(sAMAccountName=%{user}))
      result_success = continue
    }
    ```
    - master の bind が成功すると、`result_success = continue` で続く `passdb ldap`(`uidNumber` の条件付き)が代理先の利用者を検索だけして存在を確かめ、利用者の DN での bind はしない(Dovecot 2.4 の master users の文書。`result_success = continue` は LDAP では `passdb_ldap_bind = yes` のときだけ働く)。`ldap_uris`・`ldap_base`・`ldap_auth_dn` はグローバルの値を継承する
    - 名前付きの ldap passdb では `bind`・`filter` の短い名前が使えず、`passdb_ldap_bind`・`passdb_ldap_filter` と書く(短い名前は起動時に `Unknown setting` で失敗する)。名前 `master-ldap`・`noreply-ldap` は fail2ban のフィルタの `[a-z\-]+` に合う
    - `passdb static { password = {CRYPT}* }` は残す。master の continue 先でこの static が照合を省いて成功するが、`userdb ldap` が存在しない利用者を `user not found` で拒否する(実験で確認)
  - quota、特別用途フォルダは変えない
  - k3s の Dovecot は 2.4.5(gitops-apps の `apps/mailbox/deployment.yaml` と稼働中のイメージ)。master user の構成は 2.4.5 で実験した
  - 名前解決は CoreDNS の上書き(「名前解決」節)
  - メールボックスの home は、これまでと同じ `/srv/vmail/<アカウント名の小文字>` になる(既存の配置を移さない)

### 名前解決

`dc1.ad.fickledev.com` は OPNsense の `ad.fickledev.com` の Query Forwarding(手作業 1)が無い経路では、公開 DNS の `*.fickledev.com` ワイルドカード(Cloudflare のトンネル)に解決される。誤った宛先への LDAPS は接続できないか証明書の検証で失敗し、認証が通らなくなる(安全側に倒れるが、全経路の認証が止まる)。クライアントごとに、DC の名前を DNS の経路に依らず固定できるものは固定する。

| クライアント | リゾルバ | 対処 |
|--------------|----------|------|
| k3s の Pod(Keycloak、`mailbox` の Dovecot) | CoreDNS → ノード(`192.168.1.1`) | DC を作る段階で、gitops-apps の `apps/coredns-custom/configmap.yaml` に `samba-ad.server` を**追加**する。内容は `dc1.ad.fickledev.com:53 { hosts { 192.168.1.203 dc1.ad.fickledev.com; fallthrough }; forward . /etc/resolv.conf }`(既存の `mailbox.server` と同じ、独立した Server Block を `.server` で import する形。Dovecot の LDAP クライアントは `/etc/hosts` を見ないので、`hostAliases` ではなく DNS 応答で固定する)。既存の `mailbox.server`(`ldaps.kanidm.fickledev.com` の上書き)は、メールの切り替えが終わるまで残す |
| VPS のホスト | `/etc/hosts` → tailscale DNS(`100.100.100.100`、Resolver `192.168.1.1`) | `vps_proxy_static_dns_overrides` を `dc1.ad.fickledev.com` → `192.168.1.203` に置き換える |
| VPS の docker-mailserver のコンテナ | `100.100.100.100` | 固定しない(Dovecot が `/etc/hosts` を見ないため、`extra_hosts` は効かない)。OPNsense の Query Forwarding に依る |

- OPNsense: `ad.fickledev.com` → `192.168.1.203` は、OPNsense 25.7 の Unbound の「Query Forwarding」(type forward)として足す。既存の host override 7 件(個別名の local-data)があり、`fickledev.com` の local-zone は無いので衝突しない。25.7 のテンプレート `private_domains.conf` が forward のエントリに `domain-insecure` と `private-domain` を自動で出すので、リバインディングの保護と DNSSEC で落ちない。追加の直後は、AdGuard Home のキャッシュにワイルドカードの応答が TTL 300 秒まで残りうる。
- 検知: Gatus の DNS 監視は、ワイルドカードに吸われた場合も `NOERROR` を返すので、応答の値で判定する(「Monitoring」)。

### 撤去

#### KanidmRemoval
要約のみ記載する。

- コードから削除: `terraform-kanidm/`(`nas.tf` のサービスアカウント `nas_smb_sync` を含む)、`ansible/roles/kanidm_unixd/`、`user-patches.sh.j2`、NAS の同期ジョブ一式(`smb_kanidm_sync.yml`、`nas-smb-sync.py`、service と timer のテンプレート、`scripts/test_nas_smb_sync.py`、CI の ruff の対象)、gitops-apps の `apps/kanidm/`。CoreDNS の `mailbox.server`(`ldaps.kanidm.fickledev.com` の上書き)は削除するだけにする(`dc1.ad.fickledev.com` の固定は DC を作る段階で追加済み)。Kanidm を指す記述とコメントを、File Structure Plan の変更ファイルで書き換える。
- 前提: 現 NAS(VM 201)の `kanidm_unixd`(POSIX ログイン)と同期ジョブ一式(SMB)は Kanidm に依存している。Kanidm の撤去は、NAS が Gen10(TrueNAS)へ移行済みで Kanidm から離れていること(別 spec)を前提にし、それまで完了できない。NAS 関連の撤去(`kanidm_unixd` role、同期ジョブ一式、`NAS_SMB_SYNC_KANIDM_TOKEN`)は撤去の対象に含める。
- Cloudflare: `kanidm.fickledev.com` の CNAME とトンネルの ingress を削除する(`terraform/` の apply)。
- 稼働中の構成から削除(Git 外): ArgoCD の prune で `kanidm` namespace と PVC、HCP の `kanidm-identity` ワークスペース、OPNsense の `ldaps.kanidm.fickledev.com` の host override、Infisical のキー(下表)。
- 撤去の後、`git grep -i kanidm` が、本 spec の対象外として残すもの(下の「残る参照」)以外で 0 件になることを確かめる(7.4)。

| Infisical のキー | 扱い |
|------------------|------|
| `TF_VAR_kanidm_token` | 削除 |
| `KANIDM_OIDC_FORWARD_AUTH_CLIENT_SECRET` | 削除(`TF_VAR_oidc_forward_auth_client_secret` へ) |
| `KANIDM_ADMIN_PASSWORD` | 削除(Kanidm の `admin` のパスワード。Kanidm にだけ使う) |
| `NEXTCLOUD_OIDC_CLIENT_SECRET` | 削除(`TF_VAR_oidc_nextcloud_client_secret` へ) |
| `NAS_SMB_SYNC_KANIDM_TOKEN` | 削除(同期ジョブの撤去) |
| `NEXTCLOUD_MAIL_SMTP_SALT` | 削除(`noreply.passwd` の撤去) |
| `MAIL_LDAP_SEARCH_PASSWORD` | 削除(Kanidm の `mail-ldap-search` の検索用トークン。メールの切り替えの後は参照されない。AD の検索用のパスワードは `MAIL_AD_SEARCH_PASSWORD`) |

- 表のキーはすべて Infisical の `prod` に実在する(2026-12-09 にキー名で確認)。
- 撤去しない Kanidm のキー: `TF_VAR_kanidm_oidc_guacamole_client_secret`(Guacamole)、`KANIDM_OIDC_DEV_PLATFORM_SERVICES_CLIENT_SECRET`・`KANIDM_OIDC_DEV_PLATFORM_WORKSPACE_CLIENT_SECRET`(dev-platform 系)。いずれも Out of scope。
- 残る参照: 過去の spec(`.kiro/specs/` の他の spec、gitops-apps の `.kiro/specs/`)と、dev-platform 系(`apps/devplatform/values.yaml`)。本 spec の対象外。

## Data Models

### Domain Model
- **利用者**(Samba AD の user オブジェクト): `sAMAccountName`(小文字、連携先の利用者名)、`givenName`、`sn`、`mail`(`<アカウント名>@fickledev.com`)、`uidNumber`(利用者の印)、パスワード。主グループは `Domain Users`(`gidNumber = 10000`)。
- **サービスアカウント**: `keycloak-ldap`、`mail-ldap-search`、`noreply`、`mailmaster`。組み込みの `Administrator` を含め、`uidNumber` と `mail` を持たない。
- **Keycloak の利用者の写し**: federation link 付き。Passkey・OTP の資格情報とセッションだけが Keycloak の固有のデータ。
- 不変条件: パスワードは Samba AD にしか無い。`uidNumber` を持つアカウントだけが、どの連携先でも利用者として扱われる。

### Data Contracts & Integration

| Infisical のキー | 消費者 | 用途 |
|------------------|--------|------|
| `SAMBA_AD_ADMIN_PASSWORD` | `samba_ad_dc` | provision 時の `--adminpass` |
| `TF_VAR_keycloak_ldap_bind_password` | `samba_ad_dc`、`terraform-keycloak` | `keycloak-ldap` のパスワード |
| `MAIL_AD_SEARCH_PASSWORD` | `samba_ad_dc`、`mailserver`、`mailbox` | AD の `mail-ldap-search` のパスワード |
| `IDTEST_PASSWORD` | 統合テスト(Playwright 等) | 検証用の利用者 `idtest` のパスワード。検証の間だけ置き、終わったら消す(「Testing Strategy」) |
| `NEXTCLOUD_MAIL_SMTP_PASSWORD` | `samba_ad_dc`、`apps/nextcloud` | `noreply` のパスワード(Nextcloud の `mail_smtppassword`)。`mailserver` は使わなくなる |
| `MAIL_MASTER_PASSWORD` | `samba_ad_dc`、`apps/nextcloud` | `mailmaster` のパスワード(Nextcloud Mail の代理接続)。`mailserver` と `apps/mailbox` は使わなくなる |
| `CLOUDFLARE_DNS01_API_TOKEN` | `vps_proxy`(既存)、`samba_ad_dc` | DNS-01 |
| `TF_VAR_keycloak_client_secret` | `apps/keycloak`、`terraform-keycloak` | ブートストラップの管理クライアント `terraform` |
| `KEYCLOAK_DB_PASSWORD` | `apps/keycloak`、`apps/postgres` | DB のロール `keycloak` |
| `TF_VAR_oidc_forward_auth_client_secret` | `terraform-keycloak`、`apps/oauth2-proxy` | — |
| `TF_VAR_oidc_nextcloud_client_secret` | `terraform-keycloak`、`apps/nextcloud` | — |
| `TF_VAR_oidc_cloudflare_access_client_secret` | `terraform-keycloak`、`terraform/` | — |
| `TF_VAR_oidc_proxmox_client_secret` | `terraform-keycloak`、`proxmox_access` | PVE の realm の `client-key` |
| `PROXMOX_HOMEASSISTANT_API_TOKEN_SECRET` | `proxmox_access`(作成時に登録)、HA の `proxmoxve`(reconfigure で入力) | `root@pam!homeassistant` の API トークンの値。Ansible の `PROXMOX_API_TOKEN_SECRET`(`root@pam!ansible`)と `PROXMOX_PBS_*` の `PROXMOX_` 接頭辞に揃え、Terraform は使わないので `TF_VAR_` は付けない |

- 表のキーのうち `CLOUDFLARE_DNS01_API_TOKEN` は Infisical の `prod` に実在する(2026-12-09 にキー名で確認)。`NEXTCLOUD_MAIL_SMTP_PASSWORD` と `MAIL_MASTER_PASSWORD` も実在する既存のキーで、値を AD のサービスアカウントのパスワードとして使う。この 2 つの値は、Samba の既定の複雑性(7 文字以上、大文字・小文字・数字・記号のうち 3 種以上、アカウント名を含まない)を満たす(値は出さずに確認済み)。他は新設(2026-12-09 時点で未登録)。
- `MAIL_AD_SEARCH_PASSWORD` は新しいキーとして登録し、既存の `MAIL_LDAP_SEARCH_PASSWORD`(Kanidm の `mail-ldap-search` の検索用トークン)は上書きしない。メールの切り替えまで VPS の宛先照合(`mailserver_ldap_search_*`)と k3s の Dovecot の検索が `MAIL_LDAP_SEARCH_PASSWORD` を使うので、切り替えの前に `vps.yml` / `site.yml` を流しても現在の検索が壊れず、切り戻しでも旧値が使える。参照するキーは、メールの切り替えの段階で `MAIL_AD_SEARCH_PASSWORD` に変える。旧キーは Kanidm の撤去の段階で、他の Kanidm 由来のキーと一緒に消す(KanidmRemoval)。
- Terraform と他の消費者が同じ値を使うときは、`TF_VAR_` 付きのキーを 1 つだけ持ち、Ansible と k8s もそのキー名を読む(同じ値のキーを 2 つ持たない)。

## Error Handling

### Error Strategy
- 構成の適用は、状態を確かめてから変える。確かめられないとき(DC に到達できない等)は適用を失敗させ、推測で変更しない。
- 認証の失敗は、各製品の既定の振る舞い(拒否)に任せる。fail2ban(VPS)は、SASL 認証の失敗を dovecot jail だけが数える(1 回の誤パスワードで 1 行。`noreply` の passdb の `result_failure = return-fail` は変えない)。postfix jail は `mode = normal` にして SASL 認証失敗の群(`filter.d/postfix.conf` の `mdre-auth`)を外す(MailAuth)。

### Error Categories and Responses
- **パスワードの書き戻しの失敗**(AD の複雑性の方針に合わない等): Keycloak がアカウントコンソールでエラーを表示し、AD は変わらない。
- **DC に到達できない**: Keycloak とメールの認証が失敗する。既存のセッション(Keycloak の SSO)は残る。`noreply` と `mailmaster` も AD で認証するので、DC が止まっている間は Nextcloud の通知メールが送れず、Nextcloud Mail の IMAP と送信も失敗する(現在の passwd-file と static の master は DC に依らない)。実験では、DC が接続を拒否すると k3s の Dovecot は `NO [UNAVAILABLE] Temporary authentication failure`、docker-mailserver の submission は毎回 `535 5.7.8` を返し、DC が応答しないと submission は 10 秒後に `454 4.7.0 Connection lost to authentication server`、IMAP は約 180 秒で切断された。DC が戻ると自動で再接続した。DC が接続を拒否している間の 535(`SASL PLAIN authentication failed: (reason unavailable)`)は、既定の設定では postfix jail が数え(dovecot jail は失敗行を出さないので数えない)、正しいパスワードでも 6 件で送信元が全ポート BAN される。Nextcloud(k3s)の submission と自宅のメールクライアントは、VPS からは同じ自宅の WAN の IP に見え、この IP は動的なので `ignoreip` では除外できない。そのため postfix jail の認証失敗の群を外す(MailAuth)。Dovecot は `code=temp_fail` を返すが、Postfix 3.10.13 の `xsasl_dovecot_server.c` L607-612 が code を読まずに 535 にするので、Dovecot の設定では 454 にできない(`result_internalfail = return-ok` は照合せずに通すので使わない)。稼働版は Nextcloud 35.0.2、activity 8.0.0、notifications 8.0.1、mail 5.13.1、docker-mailserver v16.0.0(Dovecot 2.4.1、Postfix 3.10.13)。Nextcloud 本体の通知とアクティビティのメールは、送れなかった分が再送されずに失われる(`lib/private/Mail/Mailer.php` L174-237 は例外を投げず、activity の `MailQueueHandler::deleteSentItems` L415 が行を消す。ローカルの nextcloud:35.0.2 で 535 と 454 のどちらも再送 0 回を実測した)。Mail アプリ 5.13.1 の送信は Outbox に「Mail server error」(status 13)で残り、利用者が開いて送り直すまで送られない(Horde_Smtp は 535・454 のどちらも例外 101 で、`MailTransmission.php` L57-61 の `RETRIABLE_CODES` の外)。送信済みフォルダへの保存だけが失敗した場合(status 11)は `OutboxWorkerJob` が 5 分ごとに再試行し、二重送信にはならない。1 回の送信の失敗で、submission の認証の失敗は 6 回に見える。
- **属性の欠け**: `uidNumber` が無い → どこにも入れない。`givenName` / `sn` が無い → Keycloak で止まる。`mail` が無い → メールの宛先にならず、Cloudflare Access で照合できない。

### Monitoring
- Gatus の `kanidm-ldaps-dns` を `samba-ad-dns`(`192.168.10.1` に `dc1.ad.fickledev.com` の A を問い合わせ、条件は `[DNS_RCODE] == NOERROR` と `[BODY] == 192.168.1.203`)に置き換える。ワイルドカードに吸われた応答は `[BODY]` の条件で失敗する。
- DC の VM は Beszel の監視対象(`beszel_hub` の宣言)に加える。
- certbot の更新の失敗は、DC の `certbot.service` に `OnFailure=notify-failure@%n.service`(既存の `systemd_failure_notify`)を付けて Discord に通知する。

## Testing Strategy

### Integration Tests(実機、適用後)
利用者の資格情報が要る項目は、実装者が検証用の利用者 `idtest` で実行する。

- 検証用の利用者: 実装者が `idtest` を Samba AD に一時的に作る(`uidNumber` あり、`givenName`・`sn`、`mail` は `idtest@fickledev.com`、パスワードは乱数で Infisical の `IDTEST_PASSWORD`)。`idtest` の作成はタスク 2.7 で行い、統合テストのタスク 9.1 の前に済ませる。Keycloak の MFA は、`idtest` に OTP を登録して(Playwright 等で TOTP を計算)通す。Passkey は Chromium の仮想認証器(CDP の WebAuthn)で登録とログインを試す。
- 後片付け: 検証が終わったら、`idtest` を AD から消し、`IDTEST_PASSWORD` を Infisical から消し、各連携先に作られた `idtest` の利用者(Nextcloud・ArgoCD 等の自動作成分、HA に作られた `idtest` のユーザー、メールボックス)も消す。
- `idtest` の作成と削除は本番の変更なので、実施の前に承認を取る。
- 運用者本人のアカウント(Nextcloud の `tochi`、HA の owner。4.4)の確認は、運用者がふだんどおりログインすることに任せ、実装者は Keycloak のイベント等のログで成功を確かめる。

以下の項目のうち、利用者のログインを伴うものを `idtest` で行う(4.4 の同じ利用者になることの確認を除く)。

- 同じアカウント名とパスワードで、IMAP(993)、SMTP submission(465)、各 Web サービス(PVE の Web UI を含む)に入れること(1.2、4.2、4.7、5.1)
- 誤ったパスワードが、IMAP・SMTP・Keycloak のすべてで拒否されること(5.2)
- Keycloak のアカウントコンソールでパスワードを変えた直後に、新しいパスワードが全経路で通り、旧パスワードが全経路で拒否されること(6.1、6.2)
- サービスアカウント(`mail-ldap-search`)のパスワードで、Keycloak・IMAP に入れないこと(1.3)
- Web ログインで、パスワードの後に第 2 要素が求められること。Passkey だけでログインできること(4.3、4.6)
- Nextcloud・Home Assistant の既存の利用者が、切り替え後のログインで同じ利用者になること(Nextcloud は `tochi`、HA は owner。4.4)
- HA のローカルのパスワードでのログインが成立しないこと(1.3)
- HA に `idtest` でログインでき、`idtest` のユーザーが作られること(`require_existing_user` が既定の false のため。1.3、4.4)
- ArgoCD に、グループを持たない利用者が admin として入れること。console の管理画面に Cloudflare Access 経由で入れ、Beszel が照合できること(4.5)
- `noreply@fickledev.com` が AD のパスワードで submission に認証して送信でき、誤パスワードが拒否されること。`<利用者>*mailmaster` で IMAP と submission に入れ、存在しない利用者・誤パスワードが拒否され、`mailmaster`・`noreply` 単独では IMAP に入れないこと。`noreply` の成功した送信で fail2ban の失敗行が出ないこと(5.5)
- PVE の Web UI に realm `fickledev` で入れ、Keycloak の第 2 要素が求められ、`admins-fickledev` の権限を持つこと(4.7)。`ansible@pve` が無く、`terraform@pve` にパスワードが無く、Terraform の plan がトークンで通ること(9.2、9.3)
- ArgoCD の `admin` でのログインが拒否されること(1.6)
- DC の停止中に、正しいパスワードで submission に繰り返し認証しても、dovecot jail・postfix jail のどちらも数えず、送信元が BAN されないこと(5.2)。誤パスワードを繰り返すと dovecot jail が 6 回目で BAN し、BAN 後は接続できないこと(5.2)
- `root@pam!homeassistant` で、HA の `proxmoxve` の監視のエンティティが更新され、`pveum acl list` の PVEAuditor が `/` の propagate で付いていること(9.1)
- Home Assistant の更新後、Traefik 経由の実アクセスで `X-Forwarded-For` が受理されること(`trusted_proxies`)と、`http` の Repair が出ないこと
- Home Assistant で `auth_providers: []` を適用した後、`homeassistant` 由来のリフレッシュトークンを削除したブラウザが「Unable to connect to Home Assistant. Retrying…」で停止しないこと
- メールの宛先(`<アカウント名>@fickledev.com`)に届いたメールが、IMAP で同じ利用者のメールボックスに見えること(5.3)
- `ansible-playbook playbooks/samba_ad_dc.yml`・`proxmox_access.yml`・`vps.yml` の 2 回目で changed が 0、`terraform-keycloak` の 2 回目の plan で差分が 0 であること(8.4)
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
    P3 --> P6[6 Proxmox VE OIDC realm]
    P8[8 NAS moved to Gen10 TrueNAS - other spec] --> P7
    P4 --> P7[7 Remove Kanidm]
    P5 --> P7
    P6 --> P7
```
- 各連携先は、向き先を切り替えた時点で Kanidm を使わなくなる。Kanidm と Keycloak を同じ連携先で並行して使う期間は設けない。
- 4・5・6 は互いに依存しない。7 は 4〜6 のすべてと、8(NAS の Gen10 への移行。別 spec)の完了の後に行う。
- 切り戻し: 7 より前なら、各連携先の変更を revert すれば Kanidm に戻る。

## 手作業(Git 外の操作)
1. OPNsense の Unbound に、`ad.fickledev.com` の問い合わせを `192.168.1.203` へ転送する Query Forwarding(type forward)を足す。撤去の段階で `ldaps.kanidm.fickledev.com` の host override を消す。
2. Infisical の `prod` に、Data Contracts の新しいキーを乱数の値で登録する。`MAIL_LDAP_SEARCH_PASSWORD` は上書きしない(Data Contracts)。
3. HCP Terraform に `keycloak-identity` ワークスペースを作る。撤去の段階で `kanidm-identity` を消す。
4. 利用者の作成: DC 上で `samba-tool user create <name> --given-name --surname --mail-address=<name>@fickledev.com --uid-number=<10001 以降の未使用の値> --gid-number=10000 --login-shell=/bin/bash --unix-home=/home/<name>` を実行し、利用者自身がパスワードを設定する。
5. Keycloak で、利用者に `realm-management` の `realm-admin` を与える。
6. (欠番)
7. Home Assistant: 2026.12.1 の Pod を起動する前に、PVC の `/config/configuration.yaml` と `/config/.storage/http` を削除する(本番データの変更。実装時に別途承認を取る)。owner のユーザー名を AD のアカウント名(小文字)に変える(owner が UI で行う)。ローカル認証を止める前に、OIDC でログインしたセッションから `homeassistant` 由来のリフレッシュトークンを削除し、`kiosk` を削除する(owner が UI で行う)。その後 RelyingParties の HA の移行の順序に従う。
8. 撤去の段階で、Infisical の削除対象のキーを消す。
9. `terraform@pve` の作り直し(root で実行): `pveum user delete terraform@pve` → `pveum user add terraform@pve`(パスワードを付けない)→ `pveum user token add terraform@pve terraform --privsep 0` → ACL 3 件(`/` の `TerraformProvisioner`、`/sdn/zones/localnetwork/vmbr0` と `vmbr1` の `PVESDNUser`)を `pveum acl modify` で付け直す。新しいトークンの秘密を Infisical に登録する。Terraform が使うトークンは `terraform@pve!terraform`(確認済み)で、作り直すとトークンが消えるので、作り直し後に `TF_VAR_proxmox_api_token_secret` を新しいトークンの値に更新する。
10. Keycloak の `proxmox` クライアントの秘密 `TF_VAR_oidc_proxmox_client_secret` を Infisical に登録する(手作業 2 に含む)。
11. 統合テストの `idtest`: 作成(AD、`IDTEST_PASSWORD` の登録)と、検証後の削除(AD、Infisical、各連携先の自動作成分)。いずれも本番の変更なので、実施の前に承認を取る。
