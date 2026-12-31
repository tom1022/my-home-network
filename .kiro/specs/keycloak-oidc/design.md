# Design Document

## Overview
**Purpose**: Web サービスと管理画面のログインを、Samba AD のアカウントに揃える。k3s に Keycloak を置いて OIDC と Passkey を担わせ、OIDC に対応しない OPNsense は LDAP で Samba AD に直接照合する。

**Users**: 利用者は、NAS・メールと同じアカウント名とパスワード(と第 2 要素)、または Passkey で、各 Web サービスと Proxmox VE に入る。OPNsense にはアカウント名とパスワードで入る。

**Impact**: OIDC の連携先を Kanidm から Keycloak へ移し、Home Assistant・Proxmox VE・OPNsense・ArgoCD の独自アカウントによる日常のログインをやめる。最後に Kanidm と、そのためだけにある構成を撤去する。撤去後、dev-platform 系はログインできなくなる(要件で許容済み)。

### Goals
- すべての連携先で、Samba AD のアカウントによるログインが成立する
- パスワードが漏れても、それだけでは Keycloak の連携先に入れない
- 移し替えの前後で、同じ利用者が同じ利用者として扱われる
- 構成をコードから再現でき、2 回目の適用で変更が出ない
- Kanidm への参照が、対象外の構成と過去の spec 以外に残らない

### Non-Goals
- 連携先ごとの利用者の絞り込み(グループによる認可)
- PBS と TrueNAS の管理画面、ホストの OS ログイン、Guacamole、dev-platform 系、Crafty Controller、code-server の VS Code tunnel
- OPNsense での第 2 要素(要件 2 は Keycloak の連携先が対象。OPNsense は宅内と Cloudflare Access の内側にある)
- Keycloak の管理コンソールの外部公開と、人の Keycloak 管理者

## Boundary Commitments

### This Spec Owns
- Keycloak の稼働(`gitops/apps/keycloak`)と DB、公開経路 `idp.fickledev.com`
- realm・LDAP federation・認証フロー・OIDC クライアントの宣言(`terraform-keycloak/`)
- Samba AD のサービスアカウント `keycloak-ldap`・`opnsense-ldap` と、`OU=People` への書き込み権限
- 連携先の認証の設定: oauth2-proxy、ArgoCD、Nextcloud、Hermes、Cloudflare Access、Beszel の照合、Home Assistant、Proxmox VE、OPNsense
- Proxmox VE のシステム用アカウント(`terraform@pve`、`ansible@pve`、Home Assistant 用トークン)
- Kanidm と、Kanidm のためだけにある構成・シークレット・名前解決・監視の撤去、steering の更新

### Out of Boundary
- Samba AD DC の VM・ドメイン・証明書・退避、NAS とメールの認証(spec `unified-identity-directory`)
- 人間の利用者の作成と属性(Samba AD 上の操作。コードで宣言しない)
- `kanidm-data` の退避(spec `truenas27-backup-realignment`)。撤去の完了を同 spec へ知らせる
- Guacamole の Access アプリケーション・ポリシー・トンネルの撤去
- k3s-agent-akishima の検索ドメインの修正(下の前提)

### Allowed Dependencies
- Samba AD(`dc1.ad.fickledev.com`、LDAPS)。k3s・VPS からの名前解決は宣言済み。OPNsense 自身は、tailnet の DNS 経由で DC の内部アドレスに解決する(2026-12-31 に実測)
- k3s の Traefik、cloudflared、CNPG の `postgres-cluster`、Infisical Operator、reflector、reloader
- HCP Terraform(state のみ)、Cloudflare、Infisical
- **前提**: k3s-agent-akishima のノードの検索ドメイン `fickledev.com` が外れていること。残っていると、このノードの Pod がクラスタ内の名前を公開ワイルドカードへ解決し、トンネル経由の公開名が 403 になる(2026-12-31 に実測)。Keycloak の DB 接続も同じ影響を受ける

### Revalidation Triggers
- Keycloak の更新: 認証フロー、Passkey、MSAD マッパーの書き込み対象
- terraform-provider-keycloak の更新(完全一致で固定)
- ホスト名 `idp.fickledev.com` の変更: issuer と Passkey の RP ID が変わり、登録済みの Passkey が使えなくなる
- 利用者の印(`uidNumber`)・`OU=People`・DC の名前の変更
- Home Assistant と `auth_oidc` の更新: `auth_providers: []` の後のログイン画面に、別の版で不具合の報告がある
- Nextcloud `user_oidc` の更新: 既存の利用者の引き当て
- OPNsense の更新: `authserver` の項目名と認証の順序

## Architecture

### Existing Architecture Analysis
- OIDC は Kanidm が担い、クライアントごとに issuer が違う。利用中の連携は ArgoCD、forward auth、Nextcloud、Hermes、Cloudflare Access の 5 件。グループで絞るのは ArgoCD の RBAC と Cloudflare Access のポリシーだけ。
- NAS とメールは Samba AD へ移行済み。Kanidm の LDAPS と POSIX は利用者がいない。
- Samba AD は Samba 4.22(Debian 13)。人間の利用者は `OU=People` で `uidNumber`・`givenName`・`sn`・`mail` を持ち、サービスアカウントは `CN=Users` で `uidNumber` を持たない。`old password allowed period = 0` は適用済み。
- Home Assistant 2026.3.2 は forward auth と自身のログインを二重に求める。ローカルアカウントは owner と `kiosk`。
- Proxmox VE 9.3.1 は 3 ノードのクラスタで、`/etc/pve` を共有する。realm は `pam` と `pve` だけ。
- OPNsense 26.7.11(CE)は認証サーバーの登録が無く、ローカルの `root` だけで入る。

### Architecture Pattern & Boundary Map

```mermaid
graph LR
    Browser --> Cloudflare
    Cloudflare --> CfAccess
    Cloudflare --> Traefik
    Traefik --> OAuth2Proxy
    Traefik --> WebApps
    Traefik --> Keycloak
    CfAccess --> Keycloak
    OAuth2Proxy --> Keycloak
    WebApps --> Keycloak
    Browser --> Proxmox
    Proxmox --> Keycloak
    Keycloak --> Postgres
    Keycloak --> SambaAD
    Browser --> OPNsense
    OPNsense --> SambaAD
    Terraform --> Keycloak
```

`WebApps` は ArgoCD・Nextcloud・Hermes・Home Assistant。

- **Selected pattern**: ディレクトリ 1 つ(Samba AD)と、OIDC の仲介 1 つ(Keycloak)。パスワードは Samba AD だけが持つ。
- **Domain boundaries**: Keycloak が固有に持つのは、Passkey・OTP の資格情報とセッションだけ。利用者の写しは federation link 付きで、名前・メールの正は Samba AD。
- **Dependency direction**: SambaAdAccounts → KeycloakDeploy → KeycloakRealm → KeycloakClients → 連携先 → KanidmRemoval。OPNsense だけは SambaAdAccounts に直接依存する。
- **Existing patterns preserved**: k3s は `gitops/apps/`、IdP の宣言は独立した Terraform ルートモジュール、ホストは Ansible role、シークレットは Infisical。

### Key Decisions
- **ホスト名は `idp.fickledev.com`**(ユーザー決定)。
- **公開するのは利用者向けの経路だけ**。Traefik は `/realms/fickledev/` と `/resources/` だけを Keycloak へ渡す。管理 API・管理コンソール・master realm は公開しない。Terraform は `kubectl port-forward` の `http://localhost:8080` から接続する。
- **Keycloak に人の管理者を置かない**。宣言は Terraform、資格情報の取り消しは port-forward 経由の `kcadm.sh` で行う。
- **MFA は realm 全体に掛ける**。クライアント単位にすると、パスワードだけで作られた SSO セッションを別のクライアントが引き継ぎうる。
- **Passkey を持つ利用者には、パスワードの後にも Passkey を求める**。求めないと、漏れたパスワードを持つ第三者が OTP を新規登録して入れる。
- **名前・メールは Keycloak から変えられない**。既定では本人が `email` を任意の値に変えられ、`email_verified = true` として連携先に渡る。
- **OPNsense の認証は `Local Database` を先に評価する**。逆順だと、DC の停止中に `root` のログインが LDAP の待ち時間(最大 30 秒)を負う。

### Technology Stack

| Layer | Choice / Version | Role | Notes |
|-------|------------------|------|-------|
| IdP | Keycloak 26.8.4 `quay.io/keycloak/keycloak@sha256:d6fa62cdbf02f731d58ecc23d26dc90d3696a7bd839d6452189ad19b454bb165` | OIDC、Passkey、MFA、AD への書き戻し | 26.8.3・26.8.4 に MFA 登録の回避と Passkey の認証回避の修正があるため、26.8.2 は使わない |
| IdP の宣言 | Terraform + `keycloak/keycloak` 5.12.0(完全一致で固定) | realm、federation、フロー、クライアント | HCP ワークスペース `keycloak-identity`、実行モード local |
| DB | CNPG `postgres-cluster`(既存、PostgreSQL 17.5) | Keycloak の DB | `Database` と `managed.roles` で追加。既存の Garage への退避に含まれる |
| Home Assistant | 2026.12.4(chart `pajikos/home-assistant` 0.3.99) | 本体 | API トークン対応の `proxmoxve` に必要 |
| HA の OIDC | hass-oidc-auth v1.4.0 | `auth_oidc` | リリース資産を sha256 で固定 |
| Proxmox VE | 9.3.1(既存) | OIDC realm | 変更なし |
| OPNsense | 26.7.11(既存) | LDAP 認証 | 変更なし |

## File Structure Plan

### Directory Structure
```
terraform-keycloak/               # terraform-kanidm/ を置き換える独立ルートモジュール
├── backend.tf                    # HCP ワークスペース keycloak-identity
├── versions.tf                   # provider を完全一致で固定
├── providers.tf                  # http://localhost:8080、client credentials
├── variables.tf                  # 秘密の入力
├── realm.tf                      # realm、Passkey、ユーザープロファイル
├── federation.tf                 # LDAP federation
├── flows.tf                      # browser flow、direct grant の拒否
├── clients.tf                    # OIDC クライアント 7 件
└── README.md                     # 起動、port-forward、適用、資格情報の取り消し
gitops/apps/keycloak/
├── namespace.yaml
├── deployment.yaml
├── service.yaml
├── ingressroute.yaml             # 公開する経路の限定
├── infisical-secret.yaml
└── kustomization.yaml
gitops/apps/postgres/
├── keycloak-database.yaml        # CNPG Database
└── infisical-keycloak-db.yaml    # managed role のパスワード
ansible/roles/proxmox_access/
├── defaults/main.yml             # realm、グループ、ロール、トークンの宣言
└── tasks/
    ├── main.yml                  # realm、グループ、ACL、ユーザー
    └── token.yml                 # トークンの作成と Infisical への登録
ansible/playbooks/proxmox_access.yml
```

### Modified Files
**Samba AD**
- `ansible/roles/samba_ad_dc/{defaults,tasks}/main.yml` — サービスアカウント 2 件、`OU=People` の ACE
- `ansible/inventory/host_vars/samba-ad/main.yml` — 2 件のパスワードの参照

**k3s**
- `gitops/apps/postgres/{postgres-cluster,kustomization}.yaml` — `managed.roles` に `keycloak`
- `gitops/apps/cluster-issuer/wildcard-certificate.yaml` — 証明書の複製先に `keycloak`
- `gitops/apps/oauth2-proxy/{deployment,infisical-secret,error-redirect-middleware}.yaml`、`gitops/apps/common/middlewares.yaml`、`gitops/apps/code-server/deployment.yaml` — issuer、秘密、説明
- `gitops/apps/nextcloud/{deployment.yaml,scripts/configure.sh,scripts/reassign-account.sh,infisical-secrets.yaml}` — 再起動の注釈、発見 URL、秘密の参照元、説明
- `gitops/apps/hermes-agent/{values.yaml,README.md}` — issuer
- `gitops/apps/home-assistant/{Chart.yaml,values.yaml}` — 版、`auth_oidc`、Ingress
- `gitops/apps/coredns-custom/configmap.yaml` — 撤去時に `mailbox.server` を削除
- `gitops/apps/mailbox/{deployment,networkpolicy,service,clamav}.yaml` — Kanidm を引くコメント

**Terraform**
- `terraform/cloudflare_dns.tf`、`terraform/cloudflare_zero_trust.tf`、`terraform/variables.tf` — `idp` の CNAME とトンネル、IdP、ポリシー

**Ansible**
- `ansible/roles/argocd/{defaults/main.yml,templates/argocd-helmchart.yaml.j2}` — OIDC、RBAC、`admin.enabled`
- `ansible/inventory/group_vars/opnsense/main.yml`、`ansible/roles/opnsense/{files/opnsense_system.php,tasks/apply_system.yml,tasks/preflight.yml}` — LDAP 認証
- `ansible/inventory/group_vars/console/main.yml` — Beszel の照合メール、Gatus の監視
- `ansible/roles/console_proxy/{defaults/main.yml,templates/Caddyfile.j2}`、`ansible/roles/vps_proxy/defaults/main.yml` — 説明、固定名の削除
- `ansible/inventory/group_vars/all/vault.yml.example`、`ansible/playbooks/site.yml`

**その他**
- `.github/workflows/ci.yml` — Terraform の matrix
- `terraform-truenas/{README.md,backend.tf}`、`.kiro/steering/{product,tech,structure}.md` — 記述
- 削除: `terraform-kanidm/`、`ansible/roles/kanidm_unixd/`、`gitops/apps/kanidm/`

## System Flows

### Web ログイン
```mermaid
flowchart TD
    Start[Authorization request] --> Cookie{SSO session}
    Cookie -->|yes| Code[Authorization code]
    Cookie -->|no| Method{Login method}
    Method -->|Passkey| Code
    Method -->|Password| AD{Samba AD bind}
    AD -->|reject| Deny[Error]
    AD -->|ok| Enrolled{Any factor registered}
    Enrolled -->|yes| Second[Passkey or WebAuthn or OTP]
    Second -->|ok| Code
    Second -->|fail| Deny
    Enrolled -->|no| Setup[Register OTP]
    Setup --> Code
```
- 第 2 要素を 1 つも持たない間は、パスワードを知る者が最初の OTP を登録できる(要件 2.3 の帰結)。Keycloak を公開したら、連携先を切り替える前に利用者が Passkey と OTP を登録し、この期間を閉じる。
- 唯一の Passkey を失うと自力では入れない。Passkey と OTP の両方を登録しておく。両方を失ったときは、管理者が port-forward 経由で資格情報を消す。

### パスワードの変更
```mermaid
sequenceDiagram
    participant U as User
    participant K as Keycloak
    participant A as SambaAD
    participant C as OtherService
    U->>K: update password in account console
    K->>A: replace unicodePwd as keycloak-ldap
    A-->>K: ok or policy error
    K-->>U: result
    U->>C: new password
    C->>A: bind or NTLM or Kerberos
    A-->>C: ok
```
- ログインから 5 分を超えていれば再認証を求める(Keycloak の既定)。Passkey での再認証でもよい。
- パスワードは Samba AD にしかないため、同期や待ち時間は無い。

## Requirements Traceability

| Requirement | Summary | Components | Interfaces / Flows |
|-------------|---------|------------|--------------------|
| 1.1, 1.2 | AD のパスワードで認証・拒否 | KeycloakRealm | LDAP federation、Web ログイン |
| 1.3 | Keycloak 独自の利用者を持たない | KeycloakRealm, KeycloakDeploy | 登録不可、master はサービスクライアントだけ |
| 1.4 | サービスアカウントを拒否 | KeycloakRealm | `users_dn`、`uidNumber` の条件 |
| 2.1 | Passkey だけで認証 | KeycloakRealm | Web ログイン |
| 2.2, 2.3, 2.4 | 第 2 要素の強制 | KeycloakRealm | browser flow、direct grant の拒否 |
| 2.5 | 第 2 要素の登録・削除 | KeycloakRealm | アカウントコンソール |
| 3.1, 3.6 | ArgoCD・Nextcloud・Hermes | KeycloakClients, WebRelyingParties | OIDC |
| 3.2 | forward auth | KeycloakClients, WebRelyingParties | oauth2-proxy |
| 3.3 | Cloudflare Access | KeycloakClients, CloudflareAccess | IdP |
| 3.4 | Nextcloud の利用者の引き継ぎ | WebRelyingParties | `preferred_username` |
| 3.5 | Beszel の利用者の引き継ぎ | CloudflareAccess | `email`、既存レコードの更新 |
| 4.1, 4.2 | グループで絞らない、ArgoCD は管理者 | KeycloakClients, WebRelyingParties | `policy.default` |
| 4.3 | Access でグループを使わない | CloudflareAccess | `login_method` |
| 5.1, 5.2 | HA の OIDC と owner の引き継ぎ | HomeAssistantOidc | `auth_oidc` |
| 5.3, 5.4 | HA のローカル認証の廃止 | HomeAssistantOidc | `auth_providers: []`、`kiosk` の削除 |
| 5.5 | 認証は 1 回 | HomeAssistantOidc | Ingress |
| 5.6 | 長期アクセストークン | HomeAssistantOidc | HA の既存機能 |
| 6.1, 6.2, 6.3 | PVE の OIDC、管理者権限、既定の realm | PveAccess, KeycloakClients | OIDC realm |
| 6.4 | Keycloak 停止中の `root@pam` | PveAccess | `pam` realm を変えない |
| 7.1, 7.2 | HA の `proxmoxve` をトークンに | PveAccess, HomeAssistantOidc | reconfigure |
| 7.3, 7.4, 7.5 | `terraform@pve`・`ansible@pve` | PveAccess | トークン、ACL |
| 8.1, 8.2 | ArgoCD の `admin` の無効化 | WebRelyingParties | `admin.enabled` |
| 9.1, 9.2 | パスワードの変更と反映 | KeycloakRealm, SambaAdAccounts | パスワードの変更 |
| 9.3, 9.4 | 全経路での一元性 | KeycloakRealm, SambaAdAccounts | パスワードの変更 |
| 9.5 | 書き込み権限の範囲 | SambaAdAccounts | `OU=People` の ACE |
| 10.1〜10.6 | Kanidm の撤去 | KanidmRemoval | Migration Strategy |
| 11.1 | Keycloak と連携先の宣言 | 全 component | File Structure Plan |
| 11.2 | PVE・OPNsense の宣言 | PveAccess, OpnsenseLdap | role の宣言 |
| 11.3 | 人間の利用者を宣言しない | 全 component | autocreate、照合メールは Infisical |
| 11.4 | シークレットは Infisical | 全 component | Data Contracts |
| 11.5 | 冪等 | 全 component | Testing Strategy |
| 12.1, 12.2, 12.3 | OPNsense の AD ログインと管理者権限 | OpnsenseLdap | LDAP、`admins` |
| 12.4 | AD 停止中の `root` | OpnsenseLdap | 認証の順序 |
| 12.5 | 既存の API キー | OpnsenseLdap | authmode は API キーに影響しない |

## Components and Interfaces

| Component | Layer | Intent | Req Coverage | Key Dependencies | Contracts |
|-----------|-------|--------|--------------|------------------|-----------|
| SambaAdAccounts | Ansible | bind 用アカウントと権限 | 9.1〜9.5 | Samba AD (P0) | State |
| KeycloakDeploy | k3s | 稼働、DB、公開 | 1.3, 11.1, 11.4 | CNPG (P0), Traefik (P0), cloudflared (P0) | State |
| KeycloakRealm | Terraform | 利用者の源、認証の方式 | 1.1〜1.4, 2.1〜2.5, 9.1〜9.4 | SambaAdAccounts (P0) | State |
| KeycloakClients | Terraform | OIDC クライアント | 3.1〜3.3, 3.6, 4.1, 6.1 | KeycloakRealm (P0) | API |
| WebRelyingParties | GitOps / Ansible | oauth2-proxy・ArgoCD・Nextcloud・Hermes | 3.1, 3.2, 3.4, 3.6, 4.1, 4.2, 8.1, 8.2 | KeycloakClients (P0) | State |
| CloudflareAccess | Terraform / Ansible | Access の IdP と Beszel の照合 | 3.3, 3.5, 4.3 | KeycloakClients (P0) | State |
| HomeAssistantOidc | GitOps | HA のログインの一本化 | 5.1〜5.6, 7.1, 7.2 | KeycloakClients (P0), PveAccess (P1) | State |
| PveAccess | Ansible | PVE の realm とシステム用アカウント | 6.1〜6.4, 7.1〜7.5, 11.2 | KeycloakClients (P0) | State |
| OpnsenseLdap | Ansible | OPNsense の LDAP 認証 | 11.2, 12.1〜12.5 | SambaAdAccounts (P0) | State |
| KanidmRemoval | 全体 | Kanidm の撤去 | 10.1〜10.6 | 全連携先 (P0) | Batch |

### ディレクトリ

#### SambaAdAccounts
**Responsibilities & Constraints**
- `samba_ad_dc_service_accounts` に次の 2 件を足す。どちらも `CN=Users` に置き、`uidNumber` を持たない。

| アカウント | 用途 | 権限 |
|---|---|---|
| `keycloak-ldap` | Keycloak の検索とパスワードの書き戻し | `OU=People` の下の user オブジェクトだけに、Reset Password と全属性の書き込み |
| `opnsense-ldap` | OPNsense の検索 | 追加なし |

- `OU=People` に付ける ACE(継承専用):
  - `(OA;CIIO;CR;00299570-246d-11d0-a768-00aa006e0529;bf967aba-0de6-11d0-a285-00aa003049e2;<SID>)`
  - `(OA;CIIO;WP;;bf967aba-0de6-11d0-a285-00aa003049e2;<SID>)`
- `CN=Users` には付けない。付けると `Administrator` と `krbtgt` にも及ぶ(実験で確認)。
- `opnsense-ldap` を `mail-ldap-search` と分ける。OPNsense はパスワードを `config.xml` に平文で持ち、その控えも残るため、漏洩と更新の影響をメールに広げない。

**State Management**
- ACE は、`samba-tool dsacl get` の出力に同じ ACE が無いときだけ足す。SID は実行時に引く。
- アカウントの存在とパスワードは、既存の `service_account.yml` の方式で合わせる。

### IdP

#### KeycloakDeploy
**Responsibilities & Constraints**
- Deployment 1 レプリカ、`Recreate`。メモリは requests == limits の 1152Mi、CPU は requests のみ 100m。
- 起動は `start`。主な設定:

| 設定 | 値 |
|---|---|
| `KC_HOSTNAME` | `https://idp.fickledev.com` |
| `KC_DB` / 接続先 | `postgres` / `postgres-cluster-rw.postgres.svc.cluster.local`、DB `keycloak` |
| `KC_HTTP_ENABLED` / `KC_PROXY_HEADERS` | `true` / `xforwarded` |
| `KC_HEALTH_ENABLED` | `true`(probe は管理ポート 9000) |
| `KC_BOOTSTRAP_ADMIN_CLIENT_ID` / `_SECRET` | `terraform` / Infisical |

- DC の証明書は公開 CA のものなので、truststore を足さない。
- IngressRoute の条件は ``Host(`idp.fickledev.com`) && (PathPrefix(`/realms/fickledev/`) || PathPrefix(`/resources/`))``。それ以外は 404。forward auth は付けない。
- Cloudflare は `idp` の CNAME と、Traefik へのトンネルの経路を明示する。dev-platform 用のワイルドカードに依らない。
- DB は CNPG の `Database`(owner `keycloak`、`databaseReclaimPolicy: retain`)と `managed.roles`。ArgoCD の prune から除外する。

**Implementation Notes**
- ブートストラップの秘密は初回起動時にだけ使われ、環境変数を変えても既存のクライアントの秘密は変わらない。更新するときは、`kcadm.sh` でクライアントの秘密を変えてから Infisical を更新する。
- Risks: DB は k3s-agent-z440 にあり、このノードか DC が止まると新しいログインができない。復旧の経路は、PVE が `root@pam`、OPNsense が `root`、k3s が kubeconfig、console-pi が tailnet。

#### KeycloakRealm
**Responsibilities & Constraints**
- realm `fickledev`: 自己登録、パスワードの再発行、ユーザー名の変更、メールアドレスでのログインを無効。`ssl_required = "all"`。
- Passkey を有効にする。RP ID は `idp.fickledev.com`、discoverable credential と user verification は必須。
- ユーザープロファイル: `username`・`email`・`firstName`・`lastName` は、本人は閲覧だけで編集できない。
- 総当たりの検知を既定値で有効にする(一時的な拒否だけ。永久ロックは AD のアカウントを無効にするため使わない)。拒否中も Passkey では入れる。

**LDAP federation**

| 項目 | 値 |
|---|---|
| 接続 | `ldaps://dc1.ad.fickledev.com`、bind は `keycloak-ldap` |
| `vendor` / `edit_mode` | `AD` / `WRITABLE` |
| `users_dn` / 範囲 | `OU=People,DC=ad,DC=fickledev,DC=com` / `ONE_LEVEL` |
| 条件 | `(uidNumber=*)` |
| 名前 / RDN / UUID | `sAMAccountName` / `cn` / `objectGUID` |
| 取り込み | `import_enabled = true`、`trust_email = true`、定期同期なし |

**browser flow**(`priority` の昇順)

| 階層 | 手順 | 要否 |
|---|---|---|
| 1 | Cookie | ALTERNATIVE |
| 1 | フォーム | ALTERNATIVE |
| 2 | ├ Username Password Form(Passkey の入力を含む) | REQUIRED |
| 2 | └ 第 2 要素 | CONDITIONAL |
| 3 | 　├ 条件: Passkey でログインしていない | REQUIRED |
| 3 | 　├ 登録済み | CONDITIONAL |
| 4 | 　│ ├ 条件: いずれかを登録済み | REQUIRED |
| 4 | 　│ ├ WebAuthn / OTP / Passkey | それぞれ ALTERNATIVE |
| 3 | 　└ 未登録 | CONDITIONAL |
| 4 | 　　├ 条件: 「登録済み」が実行されなかった | REQUIRED |
| 4 | 　　└ OTP(登録を求める) | REQUIRED |

- direct grant には、拒否だけを行うフローを結ぶ。組み込みの `admin-cli` は既定でパスワードからトークンを得られ、provider の仕様で個別の無効化が 1 回の適用では反映されないため、realm 側で塞ぐ。
- フローの bindings は、全手順の作成後に適用されるよう依存を明示する。

**Implementation Notes**
- Validation: 上の構成は Keycloak 26.8.4・provider 5.12.0・Samba AD のローカル実験で、1 回の適用と 2 回目の差分 0、各ログインの経路、書き戻しを確認した。
- Integration: パスワードが AD の複雑性に合わないときは、アカウントコンソールに方針違反の文言が出る。どの条件に反したかは出ない。

#### KeycloakClients

| client_id | 種別 | redirect URI |
|-----------|------|--------------|
| `argocd` | public | `https://argocd.fickledev.com/auth/callback`、`https://argocd.fickledev.com/pkce/verify`、`http://localhost:8085/auth/callback` |
| `forward-auth` | confidential | `https://forwardauth.fickledev.com/oauth2/callback` |
| `nextcloud` | confidential | `https://cloud.fickledev.com/apps/user_oidc/code`、`https://cloud.fickledev.com/index.php/apps/user_oidc/code` |
| `hermes-dashboard` | public | `https://hermes.fickledev.com/auth/callback` |
| `cloudflare-access` | confidential | `https://fickledev.cloudflareaccess.com/cdn-cgi/access/callback` |
| `home-assistant` | public | `https://ha.fickledev.com/auth/oidc/callback` |
| `proxmox` | confidential | `https://n100.mgmt.fickledev.com:8006`、`https://hp-z440.mgmt.fickledev.com:8006`、`https://akishima.mgmt.fickledev.com:8006` |

- `argocd` には `web_origins = ["https://argocd.fickledev.com"]` を宣言する。ArgoCD の UI はブラウザから直接トークンを要求し、provider は未指定の `web_origins` を空で送るため、宣言しないと Keycloak が `Invalid origin` で拒否する。
- `argocd` のアクセストークンの期限は 10 時間(SSO セッションの上限と同じ)にする。ArgoCD の UI は ID トークンをそのままセッションに使い、更新しない。ID トークンの期限はアクセストークンに従い、既定の 5 分では UI が 5 分ごとに切れる。他のクライアントは既定のまま。
- `nextcloud` 以外は PKCE S256 を必須にする。`nextcloud` は秘密による認証だけで、PKCE を強制しない。
- 全クライアントで direct grant と implicit を無効、`full_scope_allowed = false`。利用者を絞る条件は付けない。
- `home-assistant` と `proxmox` には、固定値の claim `groups = ["admins"]` を付ける。全利用者を連携先の管理者にするためのもので、利用者の所属は表さない。
- `proxmox` の redirect URI は、画面を開いた URL の origin と完全に一致する必要がある。PVE は IP アドレスではなく上の名前で開く。
- confidential クライアントの秘密は Infisical の値を Terraform に渡し、連携先も同じキーを読む。

##### API Contract
issuer は全クライアント共通で `https://idp.fickledev.com/realms/fickledev`。

| Method | Endpoint(issuer からの相対) | 用途 |
|--------|----------|------|
| GET | `/.well-known/openid-configuration` | 発見 |
| GET | `/protocol/openid-connect/auth` | 認可 |
| POST | `/protocol/openid-connect/token` | トークン |
| GET | `/protocol/openid-connect/certs` | 署名鍵 |
| GET | `/account` | パスワードの変更、Passkey・OTP の登録と削除 |

ID トークンの claim: `sub`、`preferred_username`(`sAMAccountName` の小文字)、`email`(AD の `mail`)、`email_verified = true`。

### 連携先

#### WebRelyingParties
- **oauth2-proxy**: issuer を差し替える。`--oidc-email-claim=preferred_username` と `--insecure-oidc-allow-unverified-email` を外す(Keycloak は検証済みの `email` を返す)。dev-platform 用の `--extra-jwt-issuers` を外す(残すと Kanidm の撤去後に起動を妨げうる)。dev-platform の Bearer トークンによる経路は、Kanidm の撤去より前の、この切り替えの時点で止まる。
- **ArgoCD**: issuer を差し替え、`groups` の要求を外し、`policy.default: role:admin`、`policy.csv` は空にする。UI と CLI は引き続き 1 クライアントを共用する。Keycloak でのログインを UI と CLI で確かめた後の別の適用で、`admin.enabled: "false"` にする。
- **Nextcloud**: `configure.sh` の発見 URL を差し替える。`--mapping-uid=preferred_username --unique-uid=0` は変えない。同じ uid の既存の利用者は、`user_oidc` の既定の soft auto provision が引き当てる。切り替えでは `configure.sh` 全体を流さず、同じ引数の `occ user_oidc:provider` だけを実行する(全体を流すとメール連携用のアプリパスワードが作り直される)。 クライアントの秘密は Pod の環境変数で、Secret が変わっても Pod は自動で再起動しない。Deployment に `secret.reloader.stakater.com/reload: nextcloud-secrets` を足し、Pod が新しい秘密で起動したことを確かめてから `occ` を実行する。戻すときも同じ順にする。
- **Hermes**: issuer だけを差し替える。

#### CloudflareAccess
- 既存の IdP リソースを `moved` で `keycloak` に改名し、同じ ID のまま接続先を Keycloak にする。`claims` と `email_claim_name` の指定を外す。
- `console` のポリシーの条件を、グループの claim から `login_method`(Keycloak)に変える。リソース名の変更には `moved` を使い、使用中のポリシーを作り直さない。
- 適用の後に、Access が渡すメールアドレスが AD の `mail` になったことを確かめる。外した `email_claim_name` が残ると、Beszel の照合が外れる。
- Guacamole のアプリケーションとポリシーは IdP の参照だけが追従する。旧グループの claim は一致しなくなり、誰も入れない(廃止済み)。
- Beszel は Access が渡すメールアドレスで利用者を照合する。role は未知のメールアドレスだと利用者を新しく作るため、適用の前に、既存の照合用レコードのメールアドレスを AD の `mail` に API で変える。値は公開リポジトリに書かず、Infisical から渡す。

#### HomeAssistantOidc
**Responsibilities & Constraints**
- `auth_oidc` を initContainer で `/config/custom_components/auth_oidc/` に置く。取得元は v1.4.0 の `hass-oidc-auth.zip`、sha256 は `b0d27b8128ccc9bdca9f0962fd5fa44c5c790c34fa6c01851b73a8ac4b43a0fb`。`install-hacs` は外す(HA 2026.11 以降は HACS を読み込まない)。
- `auth_oidc` の設定: `client_id: home-assistant`、Keycloak の発見 URL、`features.include_groups_scope: false`。秘密は使わない。
- Ingress は `/` の forward auth を外して `local-whitelist` にし、同じ条件になる `/api` 用の Ingress と 1 つにまとめる。トンネル経由の要求は接続元がクラスタ内になるため、HA のログイン画面は外部から届くようになる。`/api` は現在も同じ条件で届いている。
- `configuration.forceInit: true` で宣言を反映する。このマージは既存のキーを消せないため、値を外すときは明示の値(`false` 等)を書く。

**移行の順序**
1. Pod を止め、`/config` を PVC の外へ控える。2026.12.4 へ上げた DB は旧版で開けないため、切り戻しはこの控えで行う。
2. `/config/configuration.yaml` と `/config/.storage/http` を削除し、2026.12.4 を起動する。chart が `http` の設定を新しい形式で作り直す。削除しないと `trusted_proxies` の旧形式が残る。
3. owner のユーザー名を AD のアカウント名(小文字)に変える。
4. `features.automatic_user_linking: true` で適用し、owner が OIDC でログインして、同じ user id と owner の権限のままであることを確かめる。
5. PveAccess の手順で `proxmoxve` をトークンに切り替える。
6. OIDC のセッションから、ローカル認証由来のリフレッシュトークンと `kiosk` を削除する。残ったトークンを持つブラウザは、次の手順の後に再接続を繰り返して止まる。
7. `automatic_user_linking: false` と `homeassistant.auth_providers: []` を適用し、ローカルのパスワードが拒否されることを確かめる。
8. Ingress の forward auth を外す。手順 7 より前に外すと、ローカルのパスワードだけで入れるログイン画面が外部に出る。

### Proxmox VE

#### PveAccess
**Responsibilities & Constraints**
- `/etc/pve` は 3 ノードで共有するため、role は 1 ノードで 1 回だけ実行する。接続は既存の root の SSH、操作は `pveum`。Terraform のトークンには realm と ACL を作る権限が無く、権限を広げない。

**宣言する状態**

| 対象 | 値 |
|---|---|
| realm `fickledev` | openid、issuer は Keycloak、`username-claim = preferred_username`、`scopes = "openid email profile"`、`autocreate = 1`、`groups-claim = groups`、`groups-overwrite = 1`、`default = 1` |
| グループ `admins-fickledev` | `/` に `Administrator` |
| ロール `TerraformProvisioner` | 現在の権限をそのまま宣言する |
| `terraform@pve` | パスワードなし。トークン `terraform`(privsep 0)。ACL は `/` に `TerraformProvisioner`、`/sdn/zones/localnetwork/vmbr0` と `vmbr1` に `PVESDNUser` |
| `root@pam!homeassistant` | privsep 1。`/` に `PVEAuditor` |
| `ansible@pve` | 存在しない |

- PVE は claim の `admins` を `admins-fickledev` に写す。自動で作られた利用者はログインのたびにこのグループへ入るため、利用者名をコードに書かない。
- OIDC のログインでは PVE 自身の TFA を通らない。MFA は Keycloak が担う。
- `root@pam` とそのトークン(`ansible`)は変えない。

**State Management**
- 各 `pveum ... list` の結果と比べ、無いものだけを足し、違う項目だけを直す。realm の `client-key` は読み戻せないため、作成時にだけ渡す。
- `terraform@pve` のパスワードだけを消す手段は PVE に無い。`/etc/pve/priv/shadow.cfg` に行があるときだけ、利用者を削除して作り直す(トークンの値が変わる)。
- トークンは無いときだけ作り、出力された値を Infisical に登録する。登録は一時ファイル(0600)と `infisical secrets set --file` で行い、標準出力を捨て、ファイルを消す。登録できる認証が無ければ、トークンを作る前に失敗させる。登録に失敗したら、作ったトークンを消して失敗させる。

**Implementation Notes**
- Integration: HA の `proxmoxve` は、同じ config entry の reconfigure でトークンに切り替える。unique_id の形式は変わらず、エンティティの ID は保たれる。`PVEAuditor` では電源操作のボタンが作られないため、提供されなくなったボタンのエンティティを登録から消す(使用の記録も参照も無い)。
- Validation: PVE 9.3.1 の OIDC は常に PKCE S256 を使い、redirect URI に末尾の `/` を付けない。

### OPNsense

#### OpnsenseLdap
**Responsibilities & Constraints**
- 既存の `opnsense_system` の宣言に次を足す。グループと利用者は宣言しない(`admins` は既存)。

| 項目 | 値 |
|---|---|
| `webgui.authmode` | `Local Database,samba-ad` |
| `authserver.type` / `name` | `ldap` / `samba-ad` |
| `host` / `ldap_port` / `ldap_urltype` | `dc1.ad.fickledev.com` / `636` / `SSL - Encrypted` |
| `ldap_protver` / `ldap_scope` | `3` / `subtree` |
| `ldap_basedn` | `DC=ad,DC=fickledev,DC=com` |
| `ldap_authcn` | `OU=People,DC=ad,DC=fickledev,DC=com` |
| `ldap_extended_query` / `ldap_attr_user` | `uidNumber=*` / `sAMAccountName` |
| `ldap_binddn` / `ldap_bindpw` | `CN=opnsense-ldap,CN=Users,DC=ad,DC=fickledev,DC=com` / Infisical |
| `ldap_sync_create_local_users` / `ldap_sync_default_groups` | `true` / `admins` |
| `caseInSensitiveUsernames` | `true` |

- 初回のログインで、対応するローカル利用者が自動で作られて `admins` に入る。そのローカルパスワードは乱数で、ログインには使えない。
- `authmode` は console と SSH のパスワード認証にも効く。`Local Database` が先なので `root` は変わらず、自動で作られた利用者は shell を持たない。SSH 鍵と API キーの認証は `authmode` を読まない。
- AD の `OU=People` に `iac`・`config-backup`・`root` と同じ名前の利用者を作らない。OPNsense のローカル利用者と同一視される。

**State Management**
- `opnsense_system.php` は差分の値をそのまま出力するため、`ldap_bindpw` を伏せる。未知の区分は `tailscale` として報告されるため、`authserver` の区分を足す。適用の task は `no_log` にし、`preflight.yml` で秘密が空でないことを確かめる。
- 適用は既存のロールバックの予約に乗る。`authserver` は 1 件だけを扱い、宣言から消しても実機からは消えない。

### 撤去

#### KanidmRemoval
##### Batch / Job Contract
- **Trigger**: 要件 3 の全連携先(ArgoCD の UI と CLI、Nextcloud、Hermes、forward auth、Cloudflare Access)で Keycloak のログインを確認し、Kanidm のログに新しい OIDC・LDAPS の利用が無いこと。
- **削除する対象**:

| 種別 | 対象 |
|---|---|
| コード | `terraform-kanidm/`、`ansible/roles/kanidm_unixd/`、`gitops/apps/kanidm/`、CI の matrix |
| クラスタ | `kanidm` namespace(PVC `kanidm-data` を含む) |
| 公開 | `kanidm.fickledev.com` の CNAME とトンネルの経路 |
| 名前解決 | OPNsense の host override `ldaps.kanidm`、CoreDNS の `mailbox.server`、VPS の固定名 |
| 監視 | Gatus の `kanidm-ldaps-dns` |
| HCP Terraform | ワークスペース `kanidm-identity` |
| Infisical | `KANIDM_ADMIN_PASSWORD`、`TF_VAR_kanidm_token`、`KANIDM_OIDC_FORWARD_AUTH_CLIENT_SECRET`、`NEXTCLOUD_OIDC_CLIENT_SECRET`、`TF_VAR_kanidm_oidc_guacamole_client_secret`、`NAS_SMB_SYNC_KANIDM_TOKEN`、`MAIL_LDAP_SEARCH_PASSWORD` |

- `kanidm-data` の保護の注釈は PVC にしか無い。このまま `gitops/apps/kanidm/` を消すと、ArgoCD が namespace ごと消し、PVC と実体(reclaim policy は `Delete`)も失われる。次の順に消す:
  1. `namespace.yaml` にも `argocd.argoproj.io/sync-options: Prune=false,Delete=false` を付け、実機の namespace に反映されたことを確かめる。
  2. `gitops/apps/kanidm/` を消す。Pod が止まり、namespace と PVC は残る。
  3. 全連携先が動くことを確かめてから、namespace を消す。ここから先は戻せない。
- OPNsense の host override は、宣言から消すだけでは実機に残る。`state: absent` で適用してから宣言を消す。
- 残す参照: dev-platform 系(`gitops/apps/devplatform`、`KANIDM_OIDC_DEV_PLATFORM_*`)、Guacamole の Access の構成、過去の spec。
- **Idempotency & recovery**: namespace の削除(手順 3)より前なら、revert で戻せる。削除の後は戻せない。完了したら spec `truenas27-backup-realignment` へ知らせる。

## Data Models

### Data Contracts & Integration

新設する Infisical のキー:

| キー | 消費者 |
|---|---|
| `TF_VAR_keycloak_client_secret` | `gitops/apps/keycloak`、`terraform-keycloak` |
| `TF_VAR_keycloak_ldap_bind_password` | `samba_ad_dc`、`terraform-keycloak` |
| `KEYCLOAK_DB_PASSWORD` | `gitops/apps/keycloak`、`gitops/apps/postgres` |
| `TF_VAR_oidc_forward_auth_client_secret` | `terraform-keycloak`、`gitops/apps/oauth2-proxy` |
| `TF_VAR_oidc_nextcloud_client_secret` | `terraform-keycloak`、`gitops/apps/nextcloud` |
| `TF_VAR_oidc_cloudflare_access_client_secret` | `terraform-keycloak`、`terraform` |
| `TF_VAR_oidc_proxmox_client_secret` | `terraform-keycloak`、`proxmox_access` |
| `OPNSENSE_LDAP_BIND_PASSWORD` | `samba_ad_dc`、`opnsense` |
| `PROXMOX_HOMEASSISTANT_API_TOKEN_SECRET` | `proxmox_access` が登録、HA の reconfigure で入力 |
| `CONSOLE_BESZEL_TRUSTED_USER_EMAIL` | `beszel_hub` |

- `TF_VAR_proxmox_api_token_secret` は、`terraform@pve` の作り直しで値が変わる。
- 同じ値のキーを 2 つ持たない。Terraform も使う値は `TF_VAR_` 付きの 1 つだけにする。
- Infisical Operator は未登録のキーを参照すると Secret 全体を作らない。キーの登録を、参照するマニフェストの push より先に行う。

不変条件:
- パスワードは Samba AD にしか無い。
- `OU=People` にあり `uidNumber` を持つアカウントだけが、連携先で利用者として扱われる。
- `username`・`email`・氏名は Samba AD だけが変える。

## Error Handling

| 事象 | 振る舞い | 復旧の経路 |
|---|---|---|
| Keycloak・DB・トンネルの停止 | 新しい OIDC ログインができない。連携先の既存のセッションは期限まで有効 | PVE は `root@pam`、ArgoCD は `kubectl`、console-pi は tailnet |
| Samba AD の停止 | パスワードでのログインと OPNsense の AD ログインが失敗する | OPNsense は `root` |
| AD の利用者の属性の不足 | `uidNumber` が無いと入れない。`givenName`・`sn` が無いと Keycloak で止まる。`mail` が無いと forward auth と Access を通れない | AD の属性を直す |
| パスワードの方針違反 | アカウントコンソールにエラーが出て、AD は変わらない | 別のパスワードにする |
| Passkey と OTP の喪失 | ログインできない | 管理者が `kcadm.sh` で資格情報を消し、本人がすぐに登録し直す |
| HA のログイン画面の不具合 | OIDC で入れない | `auth_providers` に `homeassistant` を戻して適用する |

- 適用は、状態を確かめられないときに失敗させる。推測で変更しない。

### Monitoring
- Gatus に `https://idp.fickledev.com/realms/fickledev/.well-known/openid-configuration` の監視を足す(200 と issuer の一致)。Keycloak・DB・トンネルの停止を 1 つで検知する。
- DC の名前解決は既存の `samba-ad-dns` が見る。

## Testing Strategy

検証用の利用者 `idtest` を `OU=People` に一時的に作って確かめる。終わったら、AD、Infisical の `IDTEST_PASSWORD`、連携先に自動で作られた利用者を消す。既存の利用者の引き継ぎ(3.4、3.5、5.2)だけは、運用者本人のログインと各製品の記録で確かめる。

### Integration Tests(実機)
1. **認証の成否**: 正しいパスワードで通り、誤りとサービスアカウントが拒否される(1.1、1.2、1.4)
2. **MFA**: 未登録なら OTP の登録、Passkey だけの利用者はパスワードの後に Passkey を求められる。direct grant は拒否される(2.1〜2.5)
3. **公開範囲**: 外部から `/admin/`、`/realms/master/`、`..%2f` を使う迂回が 404 か 400 になり、アカウントコンソールの全操作が通る
4. **連携先**: ArgoCD(UI・CLI)、Nextcloud、Hermes、forward auth、Cloudflare Access に入れ、既存の利用者とデータが引き継がれる。ArgoCD の UI は、ログインから 5 分を過ぎても操作できる(3.1〜3.6、4.1〜4.3)
5. **Home Assistant**: owner の user id が変わらず、ローカルのパスワードが拒否され、認証が 1 回で済み、検証用の長期アクセストークンで API を使える。`X-Forwarded-For` が受理される(5.1〜5.6)
6. **Proxmox VE**: 3 ノードの名前で OIDC から管理者として入れる。Keycloak を止めた状態で `root@pam` で入れる(6.1〜6.4)
7. **システム用アカウント**: HA のエンティティの ID が切り替えの前後で一致し、`terraform plan` と `proxmox_backup.yml` が通る(7.1〜7.5)
8. **ArgoCD の `admin`** が拒否される(8.1)
9. **OPNsense**: AD の利用者が管理者として入れ、誤りは拒否される。DC に届かない状態で `root` が Web・SSH に入れる。`opnsense.yml` の適用と設定の控えが API キーで通る(12.1〜12.5)
10. **パスワードの一元性**: 変更の直後に、SMB・LDAP・Kerberos・IMAP・SMTP・OIDC で新しい値が通り、古い値が拒否される。`keycloak-ldap` による `Administrator`・`krbtgt`・サービスアカウントの変更が拒否される(9.1〜9.5)
11. **冪等性**: `terraform-keycloak`・`terraform` の 2 回目の plan と、変更した playbook の 2 回目に変更が無い(11.5)
12. **撤去**: `git grep -i kanidm` が「残す参照」だけになる(10.5)

### Static Checks(CI)
- `terraform validate`(`terraform-keycloak` を matrix に追加)、`ansible-lint`、マニフェストの検査
- `opnsense_system.php` の出力に `ldap_bindpw` の値が含まれないことの検査

## Security Considerations
- `keycloak-ldap` が漏れると、人間の利用者のパスワードを書き換えられる。`Administrator` と `krbtgt` には及ばない。値は Infisical と、Keycloak の DB、HCP Terraform の state に入る。
- Keycloak の管理 API は、クラスタ内と port-forward からだけ届く。
- Home Assistant は、総当たりとパスワード漏洩への防御を Keycloak に委ねる。
- Cloudflare Access の内側の管理画面は、Keycloak の MFA で守る。

## Migration Strategy

```mermaid
flowchart TD
    P0[0 Fix node search domain] --> P1[1 AD service accounts]
    P1 --> P2[2 Keycloak and realm]
    P1 --> P6[6 OPNsense LDAP]
    P2 --> P3[3 Register Passkey and OTP]
    P3 --> P4[4 Switch Kanidm consumers]
    P3 --> P5[5 Proxmox VE and Home Assistant]
    P4 --> P7[7 Disable ArgoCD admin]
    P4 --> P8[8 Remove Kanidm]
    P7 --> P8
    P5 --> P9[9 Verify password unity]
    P6 --> P9
    P8 --> P9
```
- 4 の連携先は 1 件ずつ切り替え、ログインを確かめてから次へ進む。互いに依存しない。失敗したら、その連携先だけを revert して Kanidm へ戻す。
- 5 は、PVE の realm とトークン、HA の順に行う(HA の `proxmoxve` がトークンを使う)。
- 本人の操作が要るのは、3 の登録、HA の owner のユーザー名の変更と初回の OIDC ログイン、引き継ぎの確認のためのログイン。
