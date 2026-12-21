# Design Document

## Overview

**Purpose**: 宅内機器の管理画面 (OPNsense、Proxmox VE 3 ノード、PBS、TrueNAS) を、`mgmt.fickledev.com` 配下の名前と Let's Encrypt の証明書に揃える。端末に CA を入れずに、警告なしで開けるようにする。
**Users**: 管理者 (利用者 1 人) が、ブラウザと自動化 (Terraform、Ansible、console-pi) から管理画面を使う。
**Impact**: 自己署名とクラスタ内部 CA の証明書を、各製品の内蔵 ACME (Cloudflare DNS-01) が発行・更新する公的 CA の証明書に置き換える。利用側の検証無効化と、PEM・fingerprint の個別固定をリポジトリから除く。

### Goals
- 対象の 6 台の管理画面が、標準の信頼ストアで検証できる証明書を所定の名前で提示する
- 更新・再読込を各製品が人手なしで行い、期限は既存の監視が見る
- 利用側がすべて検証付きで動き、更新で壊れない

### Non-Goals
- 管理画面のインターネット公開。到達範囲は現状のまま
- k3s 上のサービスと console-pi の公開名 (Let's Encrypt の証明書をすでに提示している)
- IP アドレス直打ちでの警告の解消
- 期限監視の通知先の変更 (現行の `PORTFOLIO_DISCORD_WEBHOOK_URL` を使う。「Portfolio webhook はアラート宛先ではない」との食い違いは別件)
- tailnet の DNS 設定の IaC 化 (現状の手設定のまま使う)

## Boundary Commitments

### This Spec Owns
- 管理画面の名前の一覧 `mgmt_endpoints` (名前・宛先アドレス・ポート・発行方式)
- 各製品の ACME の設定 (アカウント、DNS プラグイン、ドメイン、更新の設定、Web GUI への割当)
- 管理画面用の DNS-01 トークン `TF_VAR_cloudflare_mgmt_dns01_api_token` (Infisical)
- 対象の管理画面を呼ぶ利用側の、接続先と検証の設定
- 期限監視 `host_health_cert_checks` の対象への管理画面の追加

### Out of Boundary
- 既存の発行系統 (cert-manager の `*.fickledev.com`、VPS の certbot) と、そのトークン `CLOUDFLARE_DNS01_API_TOKEN`
- OPNsense の宣言の枠組み (区分の分類、適用・戻しの仕組み、フィルタ規則)。opnsense-iac が持つ。本 spec はその枠組みに項目を足すだけ
- tailnet の DNS 設定と subnet route
- Home Assistant の PVE 連携 (`verify_ssl=False`)。設定がリポジトリに無いため
- PVE の OIDC 化 (keycloak-oidc)

### Allowed Dependencies
- Cloudflare DNS (ゾーン `fickledev.com`) と Let's Encrypt の本番ディレクトリ
- Infisical prod (トークン、`TF_VAR_cloudflare_zone_id`、`TF_VAR_cloudflare_account_id`、`LETSENCRYPT_CONTACT_EMAIL`)
- OPNsense の Unbound host override (`opnsense_unbound_host_overrides`) と opnsense-iac の role
- 導入済みのツール: community.proxmox 2.0.0、oxlorg.opnsense (固定コミット `c7907a15…`)、truenas/truenas 1.9.3、`proxmox-backup-manager`
- console-pi の `host_health` と `console_proxy` の role

### Revalidation Triggers
- `mgmt_endpoints` の名前・アドレスの変更 (host override、SAN、利用側、監視の対象がすべて追従する)
- opnsense-iac の区分の分類・API 権限・適用方式の変更
- tailnet の global nameserver の変更 (tailnet からの名前解決が成り立たなくなる)
- 各製品のメジャー更新 (PVE 10、PBS 5、TrueNAS 26、OPNsense 27、os-acme-client 5)

## Architecture

### Existing Architecture Analysis
- 名前解決: クライアント → AdGuard Home (OPNsense:53) → Unbound (:5353)。tailnet のクライアントも global nameserver 192.168.1.1 経由で同じ経路を通る。Unbound の host override (`local-data`) は rebind 対策の除去を受けない。
- 公開ゾーンの `*.fickledev.com` (proxied CNAME) は 2 段以上の名前にも当たる。公開ゾーンに RFC1918 のレコードを置かない方針がある (`terraform/cloudflare_dns.tf:112-116`)。
- 利用側は IP で接続し、`insecure = true` (Terraform)、`validate_certs: false` (Ansible)、`tls_insecure_skip_verify` (Caddy)、`insecure: true` (Gatus) で検証を飛ばしている。OPNsense は自己署名 PEM `opnsense_webgui_cert_pem` を、PBS は fingerprint `PROXMOX_PBS_FINGERPRINT` を固定している。
- console-pi の Caddy は、OPNsense への upstream を意図して IP で書いている。AdGuard が壊れたときに直す経路を名前解決に依存させないため (`group_vars/console/main.yml:2-3`)。

### Architecture Pattern & Boundary Map

```mermaid
graph TB
    Catalog[mgmt_endpoints catalog]
    Infisical[Infisical prod]
    Cloudflare[Cloudflare DNS zone]
    LE[Lets Encrypt]

    subgraph OPN[OPNsense]
        Unbound[Unbound host overrides]
        OpnAcme[os-acme-client]
        OpnGui[Web GUI]
    end
    subgraph PVE[PVE cluster]
        PveAcme[PVE ACME]
        Pveproxy[pveproxy x3]
    end
    subgraph PBSHost[PBS]
        PbsAcme[PBS ACME]
        PbsProxy[proxmox-backup-proxy]
    end
    subgraph NAS[TrueNAS]
        TnAcme[middlewared ACME]
        TnNginx[nginx]
    end

    Catalog --> Unbound
    Catalog --> OpnAcme
    Catalog --> PveAcme
    Catalog --> PbsAcme
    Catalog --> TnAcme
    Infisical --> OpnAcme
    Infisical --> PveAcme
    Infisical --> PbsAcme
    Infisical --> TnAcme
    OpnAcme --> Cloudflare
    PveAcme --> Cloudflare
    PbsAcme --> Cloudflare
    TnAcme --> Cloudflare
    Cloudflare --> LE
    OpnAcme --> OpnGui
    PveAcme --> Pveproxy
    PbsAcme --> PbsProxy
    TnAcme --> TnNginx

    Clients[Browser Terraform Ansible console-pi] --> Unbound
    Clients --> OpnGui
    Clients --> Pveproxy
    Clients --> PbsProxy
    Clients --> TnNginx
    Monitor[host_health on console-pi] --> OpnGui
    Monitor --> Pveproxy
    Monitor --> PbsProxy
    Monitor --> TnNginx
```

**Architecture Integration**:
- **Selected pattern**: 各製品の内蔵 ACME。発行・更新・再読込は製品が行い、リポジトリは初期設定と初回の発行だけを宣言する。cert-manager から配る案は、製品が持つ更新の検知と再読込を自作で置き換えることになるため採らない (research.md「発行方式は各製品の内蔵 ACME」)。
- **Domain boundaries**: 名前の一覧 `mgmt_endpoints` を唯一の正とし、host override、各製品の SAN、利用側の接続先、監視の対象はすべてここから導く。
- **Existing patterns preserved**:
  - 秘密は Infisical から `lookup('env', …)` で供給する
  - PBS の設定は `proxmox-backup-manager … --output-format json` で読み、差分があれば実行する (`roles/pbs/tasks/main.yml:92-135`)
  - OPNsense は opnsense-iac の宣言と stage の流れに載せる
  - console-pi の Caddy は OPNsense へ IP で接続する
- **New components rationale**: PVE の ACME は PVE クラスタという単一のコンポーネントに属し、既存のどの role の責務とも重ならない (`proxmox_backup` は vzdump、`proxmox_unattended_upgrades` は更新)。そのため role `pve_acme` を新設する。PBS・TrueNAS・OPNsense は既存の role とルートモジュールに足す。
- **Steering compliance**: Terraform はリソース作成、Ansible は構成適用の分担を保つ。TrueNAS は既存のとおり Terraform で宣言する。

### Technology Stack

| Layer | Choice / Version | Role in Feature | Notes |
|-------|------------------|-----------------|-------|
| CA | Let's Encrypt 本番 (`https://acme-v02.api.letsencrypt.org/directory`) | 証明書の発行 | 90 日証明書 |
| DNS-01 | Cloudflare (ゾーン `fickledev.com`) | `_acme-challenge` TXT の一時作成 | 管理画面専用トークン 1 本 |
| PVE | pve-manager 9.3.1 | ノード上の `pvesh` / `pvenode` (SSH、root) | 新規 role `pve_acme` |
| PBS | proxmox-backup-server 4.2.14 | `proxmox-backup-manager acme …` / `node update` | 既存 role `pbs` に追加 |
| TrueNAS | TrueNAS CE 25.10.8、truenas/truenas 1.9.3、Terraform 1.15.9 | `truenas_acme_dns_authenticator` / `truenas_certificate` / `truenas_system_general` | `attributes_secrets_wo` に Terraform 1.11 以上が要る |
| OPNsense | OPNsense 26.7.11、os-acme-client 4.18、oxlorg.opnsense | `acme_account` / `acme_validation` / `acme_certificate` / `acme_action` / `acme_general` | 新規プラグイン導入 |
| 名前解決 | OPNsense Unbound host override | `*.mgmt.fickledev.com` → 宅内アドレス | 既存の宣言に追加 |
| 監視 | `host_health` (console-pi) | `notAfter` の日次検査 (閾値 14 日) | 対象を追加 |

## File Structure Plan

### Directory Structure
```
ansible/
├── roles/pve_acme/                 # 新規: PVE クラスタの ACME (アカウント・プラグイン・ノードごとのドメインと初回発行。ノード上で pvesh / pvenode を実行する)
│   ├── defaults/main.yml
│   └── tasks/main.yml
├── roles/pbs/tasks/acme.yml        # 新規: PBS の ACME (main.yml から include)
├── roles/opnsense/tasks/stage_acme.yml  # 新規: os-acme-client の宣言と初回発行
└── playbooks/pve_acme.yml          # 新規: pve_acme の薄いラッパー
terraform-truenas/
└── acme.tf                         # 新規: authenticator・CSR・ACME 証明書・UI 割当
```

### Modified Files
- `ansible/inventory/group_vars/all/main.yml`
  - `mgmt_endpoints`、`mgmt_cert_acme_directory`、`mgmt_cert_contact_email`、Cloudflare の ID とトークンの lookup を足す。
  - `proxmox_api_host` を Infisical の値から `mgmt_endpoints` の名前に替える。
  - `opnsense_webgui_cert_pem` を削除する。
- `ansible/inventory/group_vars/opnsense/main.yml`
  - `opnsense_unbound_host_overrides` に `mgmt_endpoints` から導いたエントリを足す。
  - `opnsense_plugins` に `os-acme-client`、API 利用者 `iac` の権限と `opnsense_required_privileges` に `page-services-acmeclient` を足す。
  - `opnsense_config_sections` に `OPNsense/AcmeClient` を分類し、`cert`・`ca`・`OPNsense/trust` の「宣言しない」理由を書き換え、`OPNsense/cron` の理由に追記する。
  - `opnsense_system.webgui` の `althostnames` に 2 つの名前を足す。`ssl_certref` は直書きせず、実行時に合成する (OpnsenseAcme)。
  - `opnsense_api_host` を名前に替える。
- `ansible/roles/opnsense/` (`defaults/main.yml`、`tasks/{main,preflight,migrate,restore}.yml`)、`ansible/roles/opnsense_verify/`
  - `opnsense_webgui_cert_pem` 由来の `ca_path` / `ssl_ca_file` / `--cacert` を除き、標準の信頼ストアで検証する。
- `ansible/roles/opnsense_config_backup/` (console-pi)
  - 接続先を `opnsense-console.mgmt.fickledev.com` に替え、`--cacert` と `webgui-cert.pem` を除く。
- `ansible/inventory/group_vars/console/main.yml`
  - Caddy の `opnsense-admin` に `tls_server_name` を足し、`tls_insecure` を外す。
  - Gatus の `opnsense` を名前と検証付きに替える。
  - `host_health_cert_checks` に 5 件を足し、既存の `opnsense-admin` を `opnsense-console` に置き換える。
  - Gatus に `mgmt` の名前の DNS チェックを 1 件足す。
- `ansible/roles/console_proxy/templates/Caddyfile.j2`
  - `tls_server_name` を出せるようにする。
- `ansible/roles/proxmox_backup/` (`defaults/main.yml`、`tasks/main.yml`)
  - `validate_certs` を `true` にする。
  - PBS ストレージの `server` (`proxmox_backup_pbs_server`) を PBS の名前に替える。
  - fingerprint の assert と同期を除き、PVE 側の `fingerprint` を削除する。
- `ansible/roles/pbs/tasks/main.yml`
  - `acme.yml` を include する。
- `ansible/playbooks/site.yml`
  - `pve_acme.yml` を import する (`proxmox_backup` より前)。
- `terraform/providers.tf`、`terraform/variables.tf`、`terraform/terraform.tfvars`
  - `proxmox_api_url` を Infisical から `terraform.tfvars` (名前) に移し、`insecure = false` にする。
- `terraform-truenas/providers.tf`、`terraform-truenas/variables.tf`
  - endpoint を名前に替えて `insecure` を外し、トークンの変数を足す。
- `ansible/inventory/group_vars/all/vault.yml.example`
  - `TF_VAR_cloudflare_mgmt_dns01_api_token` を足し、`PROXMOX_PBS_FINGERPRINT` を除く。
- `.kiro/steering/tech.md`
  - TLS 節に、管理画面の証明書の方式と名前を追記する。

## System Flows

### 初回の発行と利用側の切り替え

```mermaid
sequenceDiagram
    participant Op as 作業機
    participant Inf as Infisical
    participant Unb as Unbound
    participant Prod as 対象機器
    participant CF as Cloudflare
    participant LE as Lets Encrypt

    Op->>Inf: トークンと ID を取得
    Op->>Prod: ACME の設定を適用 検証は旧設定のまま
    Op->>Prod: 初回の発行を指示
    Prod->>CF: acme-challenge TXT を作成
    Prod->>LE: 発行を要求
    LE->>CF: TXT を確認
    LE-->>Prod: 証明書
    Prod->>CF: TXT を削除
    Prod->>Prod: Web サーバーを再読込
    Op->>Unb: host override を適用
    Op->>Prod: 名前で検証付き接続を実測
    Op->>Op: 利用側を検証付きに切り替えて再適用
```

- 発行の段は、利用側が検証を無効にしたまま進める。利用側の切り替えは、全機器で名前による検証付きの接続を実測してからにする。逆の順にすると、証明書が出ていない機器への自動化が止まる。
- 更新の段は各製品の内部で閉じ、リポジトリは関与しない。

## Requirements Traceability

| Requirement | Summary | Components | Interfaces | Flows |
|-------------|---------|------------|------------|-------|
| 1.1 | 公的 CA の証明書を提示 | PveAcme, PbsAcme, TruenasAcme, OpnsenseAcme | 各製品の ACME | 初回の発行 |
| 1.2 | CA 追加なしで警告なし | 同上, EndpointCatalog | — | 初回の発行 |
| 1.3 | SAN に所定の名前 | EndpointCatalog, 各 Acme | `mgmt_endpoints[].fqdns` | — |
| 2.1 | 一つの命名体系 | EndpointCatalog | `mgmt_endpoints` | — |
| 2.2 | 宅内で引ける | InternalNames | host override | — |
| 2.3 | tailnet で引ける | InternalNames | host override + 既存の tailnet DNS | — |
| 2.4 | 公開ゾーンに私的アドレスを置かない | InternalNames | — | — |
| 2.5 | 一か所で宣言 | EndpointCatalog | `mgmt_endpoints` | — |
| 3.1 | 人手なしの更新 | 各 Acme | 製品内部の更新ジョブ | — |
| 3.2 | 期限監視の対象 | ExpiryMonitoring | `host_health_cert_checks` | — |
| 3.3 | 閾値割れで通知 | ExpiryMonitoring | 既存の notify-failure | — |
| 3.4 | 失敗の波及なし | Dns01Credential, 各 Acme | 機器ごとに独立した ACME | — |
| 4.1 | 宣言で適用 | 各 Acme | Ansible / Terraform | — |
| 4.2 | 再適用で変更なし | 各 Acme | 発行の条件 | — |
| 4.3 | 作り直しから復元 | 各 Acme | 発行の条件 | 初回の発行 |
| 5.1 | 利用側を検証付きに | ClientTrust | 利用側の設定 | 利用側の切り替え |
| 5.2 | 無効化と固定の除去 | ClientTrust | — | 利用側の切り替え |
| 5.3 | 更新で利用側が壊れない | ClientTrust, 各 Acme | 標準の信頼ストア | — |
| 6.1 | Infisical から供給 | Dns01Credential | `TF_VAR_cloudflare_mgmt_dns01_api_token` | — |
| 6.2 | 最小権限 | Dns01Credential | Zone.DNS:Edit (`fickledev.com` のみ) | — |
| 6.3 | 置く機器の列挙 | EndpointCatalog, Dns01Credential | `mgmt_endpoints[].acme` | — |

## Components and Interfaces

| Component | Domain/Layer | Intent | Req Coverage | Key Dependencies | Contracts |
|-----------|--------------|--------|--------------|------------------|-----------|
| EndpointCatalog | 宣言 (group_vars/all) | 名前・宛先・発行方式の唯一の正 | 1.3, 2.1, 2.5, 6.3 | — | State |
| InternalNames | OPNsense Unbound | 名前を宅内アドレスに解決 | 2.2, 2.3, 2.4 | EndpointCatalog (P0), opnsense-iac (P0) | State |
| Dns01Credential | Infisical | 管理画面専用の DNS-01 トークン | 3.4, 6.1, 6.2, 6.3 | Cloudflare (P0) | State |
| PveAcme | role `pve_acme` | PVE 3 ノードの ACME | 1.1-1.3, 3.1, 4.1-4.3 | community.proxmox (P0) | Batch |
| PbsAcme | role `pbs` | PBS の ACME | 1.1-1.3, 3.1, 4.1-4.3 | proxmox-backup-manager (P0) | Batch |
| TruenasAcme | `terraform-truenas` | TrueNAS の ACME と UI 割当 | 1.1-1.3, 3.1, 4.1-4.3 | truenas/truenas 1.9.3 (P0) | State |
| OpnsenseAcme | role `opnsense` | os-acme-client と Web GUI 割当 | 1.1-1.3, 3.1, 4.1-4.3 | oxlorg.opnsense (P0), opnsense-iac (P0) | Batch |
| ClientTrust | 利用側の設定 | 検証付きの接続への切り替え | 5.1-5.3 | 各 Acme の発行完了 (P0) | State |
| ExpiryMonitoring | role `host_health` | 期限の日次検査 | 3.2, 3.3 | console-pi から DMZ への到達 (P1) | Batch |

### 宣言

#### EndpointCatalog

| Field | Detail |
|-------|--------|
| Intent | 管理画面の名前・宛先・発行方式を一か所で宣言する |
| Requirements | 1.3, 2.1, 2.5, 6.3 |

**Responsibilities & Constraints**
- 名前は `<インベントリのホスト名>.mgmt.fickledev.com`。TrueNAS はインベントリに居ないため、自身のホスト名 `truenas` を使う。OPNsense だけは、Console 側の宛先用に `opnsense-console.mgmt.fickledev.com` も持つ。
- `acme` の値は、トークンを置く機器の列挙を兼ねる (要件 6.3)。
- `address` は IP で書く。名前解決の宣言自体が、名前解決に依存しないようにするため。

**Contracts**: State [x]

##### State Management
```yaml
# 型: mgmt_endpoints: dict[str, MgmtEndpoint]
MgmtEndpoint:
  fqdns: list[{name: str, address: IPv4}]  # 先頭が主名。全件が SAN に入り、全件に host override を作る
  port: int                                # 管理画面の待受 (443 / 8006 / 8007)
  acme: "pve" | "pbs" | "truenas" | "opnsense"  # 発行する製品の種別 = トークンを置く機器
```

確定値:

| キー | fqdns (name → address) | port | acme |
|------|------------------------|------|------|
| opnsense | opnsense.mgmt.fickledev.com → 192.168.1.1、opnsense-console.mgmt.fickledev.com → 192.168.10.1 | 443 | opnsense |
| n100 | n100.mgmt.fickledev.com → 192.168.1.3 | 8006 | pve |
| hp-z440 | hp-z440.mgmt.fickledev.com → 192.168.1.2 | 8006 | pve |
| akishima | akishima.mgmt.fickledev.com → 192.168.1.4 | 8006 | pve |
| pbs | pbs.mgmt.fickledev.com → 192.168.1.202 | 8007 | pbs |
| truenas | truenas.mgmt.fickledev.com → 192.168.1.10 | 443 | truenas |

- 不変条件: `fqdns[].name` はすべて `.mgmt.fickledev.com` で終わり、全体で重複しない。
- TrueNAS は Terraform 側で同じ名前を `terraform-truenas/acme.tf` の locals に書く。Terraform は group_vars を読めないためで、二重管理になるのはこの 1 名前だけ。

#### InternalNames

| Field | Detail |
|-------|--------|
| Intent | `mgmt_endpoints` の全名前を Unbound の host override で宅内アドレスへ解決する |
| Requirements | 2.2, 2.3, 2.4 |

**Responsibilities & Constraints**
- `opnsense_unbound_host_overrides` に、`mgmt_endpoints` の各 `fqdns[]` を `{hostname: <名前から .fickledev.com を除いた部分>, domain: fickledev.com, record_type: A, value: address}` として足す。`ldaps.kanidm` と同じく、hostname にドットを含む形を使う。
- 公開ゾーンにはレコードを作らない。`_acme-challenge` の TXT は、各製品が発行のたびに作って消す。
- tailnet のクライアントは既存の global nameserver 192.168.1.1 で同じ答えを得る。宛先 192.168.1.0/24 は subnet route で届く。192.168.10.1 (`opnsense-console`) は tailnet に広告されていないため、tailnet からは使わない。

**Contracts**: State [x]

**Implementation Notes**
- Integration: 適用は opnsense-iac の `stage_unbound.yml` がそのまま行う。
- Validation: 宅内の端末と tailnet の端末の両方で `dig +short <名前>` が `address` を返すこと。
- Risks: override を失うと、名前は公開ワイルドカードでトンネルに解決される。証明書の名前が一致しないため TLS は失敗し、管理画面の資格情報は外へ出ない。ただし、名前で接続する経路はすべて止まる。止まるのは PVE から PBS へのバックアップ (vzdump)、自動化、console-pi の控えと Gatus。期限監視は `notAfter` しか見ず、Cloudflare の edge 証明書を読んで成功と判定するため、この状態を検知できない。検知は ExpiryMonitoring の DNS チェックが担う。
- 前提: PVE 3 ノードと PBS は 192.168.1.1 で名前を引く (実測: 4 台とも `/etc/resolv.conf` が `nameserver 192.168.1.1`、PVE は `pvesh get /nodes/<node>/dns` も `dns1: 192.168.1.1`)。console-pi は quad100 経由で既存の host override (`argocd.fickledev.com` → 192.168.1.150) を引ける (実測)。

#### Dns01Credential

| Field | Detail |
|-------|--------|
| Intent | 管理画面の発行だけに使う Cloudflare トークン |
| Requirements | 3.4, 6.1, 6.2, 6.3 |

**Responsibilities & Constraints**
- Infisical prod のキーは `TF_VAR_cloudflare_mgmt_dns01_api_token` の 1 つ。Terraform (TrueNAS) は変数として、Ansible は `lookup('env', 'TF_VAR_cloudflare_mgmt_dns01_api_token')` で同じキーを読む。同じ値を 2 キーに置かない。
- 権限は Zone.DNS:Edit で、対象ゾーンは `fickledev.com` のみ。Cloudflare はゾーンより細かく絞れない。
- 既存の `CLOUDFLARE_DNS01_API_TOKEN` (certbot、cert-manager) と分ける。漏洩時のローテーションがメール基盤と cert-manager に波及しないようにする (要件 3.4)。
- 発行は手作業 (既存の DNS-01 トークンの前例に揃える)。Terraform で作るには、Terraform 用トークンに `Account API Tokens Write` を足す本番の権限変更が要るため採らない。
- 補助値は既存のキーを読む: `TF_VAR_cloudflare_zone_id` (`CF_Zone_ID`)、`TF_VAR_cloudflare_account_id` (`CF_Account_ID`)、`LETSENCRYPT_CONTACT_EMAIL` (ACME アカウントの連絡先)。

**Contracts**: State [x]

### 発行

#### PveAcme

| Field | Detail |
|-------|--------|
| Intent | PVE クラスタの ACME を宣言し、3 ノードの初回発行を行う |
| Requirements | 1.1, 1.2, 1.3, 3.1, 4.1, 4.2, 4.3 |

**Responsibilities & Constraints**
- クラスタ共通で 1 回:
  - アカウント (`pvesh create /cluster/acme/account`): name `default`、directory は本番、`tos_url` は ACME ディレクトリの `meta.termsOfService`、contact は `LETSENCRYPT_CONTACT_EMAIL`。無いときだけ作る。
  - DNS プラグイン (`pvenode acme plugin add/set`): name `cloudflare`、api `cf`、data は `CF_Token`・`CF_Zone_ID`・`CF_Account_ID`。data は一時ファイル (0600) で渡して直後に削除し、コマンドラインとログに出さない。API の値と比べて、無い・差があるときだけ作成・更新する。
- ノードごと:
  - ノード設定 (`pvenode config set --acme account=default --acmedomainN domain=<名前>,plugin=cloudflare`) と発行 (`pvenode acme cert order --force`): ドメインは `mgmt_endpoints[node].fqdns` の各名前。設定に差があるとき、または `pveproxy-ssl.pem` の SAN に名前が揃わないときだけ設定・発行する。
- 更新は `pve-daily-update` (有効期間の 1/3 前、90 日証明書で 30 日前) に任せる。role は期限による再発行をしない。
- PVE の ACME API は `root@pam` のチケット認証だけを受け付け、`root@pam` の API トークンも `403 user != root@pam` で拒否される。そのため API トークンもモジュールも使わず、既存の SSH 接続 (root) でノード上の `pvesh` / `pvenode` を実行する。API トークンの権限は変えない。
- アカウントとプラグインはクラスタ共通のため `run_once` で 1 ノードにだけ適用する。`--limit` でノードを絞って 1 ノードずつ発行できる。

**Dependencies**
- External: ノード上の `pvesh` / `pvenode` (P0)
- External: Cloudflare、Let's Encrypt (P0)
- Inbound: EndpointCatalog、Dns01Credential (P0)

**Contracts**: Batch [x]

##### Batch / Job Contract
- Trigger: `ansible-playbook playbooks/pve_acme.yml` (`site.yml` からも import)
- Input / validation: `mgmt_endpoints` に `acme: pve` の各ノードがあり、トークンが空でないこと (assert)。
- Output / destination: 各ノードの `/etc/pve/nodes/<node>/pveproxy-ssl.{pem,key}`。pveproxy は製品が再読込する。
- Idempotency & recovery: 設定の差、または証明書の SAN に名前が無いときだけ設定・発行する。再適用では発行しない。失敗したノードは次回の適用で再試行される (SAN が揃わないため)。

#### PbsAcme

| Field | Detail |
|-------|--------|
| Intent | PBS の ACME を宣言し、初回発行を行う |
| Requirements | 1.1, 1.2, 1.3, 3.1, 4.1, 4.2, 4.3 |

**Responsibilities & Constraints**
- `roles/pbs/tasks/acme.yml` を PBS 上で実行する。既存の `pbs` role の方式 (`proxmox-backup-manager … --output-format json` で読み、差分があれば実行) に揃える。
  - アカウント `default`: `proxmox-backup-manager acme account list/register`
  - プラグイン `cloudflare` (`cf`、データは PveAcme と同じ 3 変数): `acme plugin list/add/set`
  - ドメイン: `node show` / `node update --acme account=default --acmedomain0 domain=pbs.mgmt.fickledev.com,plugin=cloudflare`
  - 初回発行: `acme cert order`。ACME で発行した証明書が無いとき (現在の証明書の発行者が Let's Encrypt でないとき) だけ実行する。
- 更新は `proxmox-backup-daily-update` に任せる。
- 秘密を含むコマンドには `no_log: true` を付ける。

**Contracts**: Batch [x]

##### Batch / Job Contract
- Trigger: `ansible-playbook playbooks/pbs.yml` (`site.yml` に含まれる)
- Input / validation: PveAcme と同じ。
- Output / destination: `/etc/proxmox-backup/proxy.{pem,key}`。proxmox-backup-proxy は製品が再読込する。
- Idempotency & recovery: 読み取り結果と宣言が一致すれば何もしない。発行は、証明書の発行者が Let's Encrypt でないときだけ行う。

#### TruenasAcme

| Field | Detail |
|-------|--------|
| Intent | TrueNAS の ACME 証明書を作り、Web UI に割り当てる |
| Requirements | 1.1, 1.2, 1.3, 3.1, 4.1, 4.2, 4.3 |

**Responsibilities & Constraints**
- `terraform-truenas/acme.tf`:
  - `truenas_acme_dns_authenticator` `cloudflare`: トークンは `attributes_secrets_wo` (と `attributes_secrets_wo_version`) で渡し、state に残さない。
  - `truenas_certificate` CSR `mgmt-csr`: SAN は `truenas.mgmt.fickledev.com`、`store_privatekey = false`。
  - `truenas_certificate` ACME `mgmt-le`: `csr_id`、`dns_mapping` (名前 → authenticator)、`tos = true`、`renew_days = 30`、本番ディレクトリ。
  - `truenas_system_general.ui_certificate` を `mgmt-le` の ID にする。
- 更新は middlewared の日次ジョブ。同じ ID で再発行し、nginx を再読込する。
- 名前・SAN・ディレクトリを変えると作り直しになり、ID が変わる。`ui_certificate` も追従し、Web サーバーが一度再起動する。

**Dependencies**
- External: truenas/truenas 1.9.3、Terraform 1.11 以上 (P0)
- Inbound: Dns01Credential (P0)

**Contracts**: State [x]

**Implementation Notes**
- Integration: provider の接続先の切り替え (ClientTrust) は、ui 割当の apply とは別の apply で行う。割当の apply の時点では、旧証明書と `insecure = true` のまま接続する。
- Validation: 初回の自動更新の後に `terraform plan` が差分なしで終わること。
- 実機の現状 (実測): 証明書は iXsystems 既定の自己署名 `truenas_default` (id 1) の 1 枚だけで、`ui_certificate` もこれ。ACME DNS authenticator は 0 件。Terraform の state に証明書と authenticator は無い。したがって import は要らず、新規作成になる。戻しは `ui_certificate` を id 1 に戻す。
- 自動更新後の plan (provider v1.9.3 のソースで判定): `certificate` は Optional+Computed で RequiresReplace だが、ACME 証明書では設定に書かないため、refresh 後の state と計画値が一致して発火しない。`fingerprint`・`expired` は Computed のみ。`renew_days` は 30 を明示するので計画値が固定される。よって差分は出ない。

#### OpnsenseAcme

| Field | Detail |
|-------|--------|
| Intent | os-acme-client を宣言し、初回発行と Web GUI への割当を行う |
| Requirements | 1.1, 1.2, 1.3, 3.1, 4.1, 4.2, 4.3 |

**Responsibilities & Constraints**
- opnsense-iac の枠組みに次を足す:
  - `opnsense_plugins` に `os-acme-client`
  - API 利用者 `iac` の権限と `opnsense_required_privileges` に `page-services-acmeclient`
  - `opnsense_config_sections` に `OPNsense/AcmeClient` を「宣言する」で分類する。この区分には、プラグインが書き戻す `key`・`certRefId`・`lastUpdate`・`statusCode` も入る。分類は区分名の単位で、戻しは config.xml 全体の復元のため、これらのキーを特別に扱う仕組みは要らない。
  - `cert`・`ca`・`OPNsense/trust` の「宣言しない」理由を、「Web GUI の証明書は ACME が書く。宣言の正は `OPNsense/AcmeClient`」に書き換える。`OPNsense/cron` は既存の理由を残し、「ACME の更新 cron も入る」を追記する。
- `roles/opnsense/tasks/stage_acme.yml`:
  - `acme_general`: 有効、`autoRenewal` 有効
  - `acme_account`: `default`、Let's Encrypt 本番、連絡先 `LETSENCRYPT_CONTACT_EMAIL`
  - `acme_validation`: `cloudflare`、`dns_cf_token`・`dns_cf_zone_id`・`dns_cf_account_id`
  - `acme_action`: `restart-gui` (`configd_restart_gui`)
  - `acme_certificate`: `mgmt`、名前 `opnsense.mgmt.fickledev.com`、別名 `opnsense-console.mgmt.fickledev.com`、`renew_interval = 60`、restart action `restart-gui`
  - 更新の cron を作る API `api/acmeclient/settings/fetch_cron_integration` を呼ぶ。collection が呼ばないため、既存の API 呼び出しの方式で呼ぶ。
  - 初回発行: 証明書の `certRefId` が空のときだけ、API `api/acmeclient/certificates/sign/<uuid>` を呼ぶ。
- `ssl_certref` は group_vars に直書きしない。stage_acme が証明書 `mgmt` の `certRefId` を API で読み、`opnsense_system_effective` (apply_system が `opnsense_system` の代わりに使う) の `webgui.ssl_certref` に実行時に合成する。`certRefId` が空 (未発行) なら、またはフラグ `opnsense_webgui_acme_cert` が偽なら、合成せず、宣言に `ssl_certref` を持たないので実機の値を比べない。参照の読み取りは check mode でも行う (iac の権限の変更が残って 403 のときだけ空になる)。直書きすると、作り直したときに refid が変わり要件 4.3 を満たせないため。
- フラグ `opnsense_webgui_acme_cert` は、段 3a の間は偽で、段 3b の宣言で真にする。段 3b 以降の既定が最終状態で、通常の適用に追加の指定は要らない。割当を段 3b まで遅らせるのは、旧 PEM で検証する接続が、新証明書の割当後の commit の確認 (b) で失敗するため。
- プラグインの API とモジュールの扱い:
  - `acme_general` は `enabled` の切り替えで `KeyError: 'toggle'` になる。`api/acmeclient/settings/set` を直接呼んで有効にする。
  - `acme_account` の `register` は `accounts/register` を uuid 無しで呼び 404 になる。登録は `api/acmeclient/accounts/register/<uuid>` を直接呼び、登録後のアカウントの `statusCode` が 200 であることで確かめる。
  - `acme_validation` は `description` と `method` しか比べず毎回 changed になる。全項目を並べた diff の前後が違うときだけ changed とする。
  - `sign` の応答は発行の完了より先に返る。証明書の取り込み (`certRefId`) と GUI の再起動はその後なので、`certRefId` が埋まるまで読み直し、GUI が戻るのを待つ。
  - 更新の cron は `settings.UpdateCron` の選択が空のときだけ `fetch_cron_integration` で作る。
  - プラグインの導入は、ファームウェアが更新済みでないと拒否される。
- `althostnames` に 2 つの名前を足す。更新では certref が変わらないため、合成値は発行後ずっと同じになる。

**Dependencies**
- External: oxlorg.opnsense (固定コミット) の acme_* モジュール (P0)
- Inbound: opnsense-iac の role と宣言 (P0)。opnsense-iac は実装中で、同じファイルを別セッションが編集している。

**Contracts**: Batch [x]

##### Batch / Job Contract
- Trigger: `ansible-playbook playbooks/opnsense.yml` の stage の流れ (`stage_unbound` の後、`webgui` の適用の前)
- Input / validation: プラグインが導入済みで、`iac` に権限があること。
- Output / destination: trust の `cert` 区分に証明書、`ca` 区分に中間 CA。Web GUI は `configd_restart_gui` で再起動する。
- Idempotency & recovery: acme_* モジュールは差分があるときだけ更新する。発行は `certRefId` が空のときだけ行う。戻しは opnsense-iac の時限の戻し (適用前の config.xml) に従う。

**Implementation Notes**
- Integration: opnsense-iac の実装が完了してから着手する。完了前に着手が要る場合は、担当セッションへ渡す (peerboard)。
- Risks: opnsense role は、preflight で決めた接続 (`opnsense_stage_conn`: `opnsense_api_host` と `opnsense_api_ca_file`) を実行中ずっと使い、commit の確認 (b) もこの接続で行う (`roles/opnsense/defaults/main.yml:25-31`、`tasks/preflight.yml:66-118`)。旧証明書の SAN は IP と `OPNsense.internal` だけで、名前が入っていない。このため、Web GUI の証明書の切り替えを含む 1 回の実行では、旧と新の両方の証明書を検証することはできない。切り替えは、Migration Strategy の段 3a〜3c の 3 回の実行に分ける。

### 利用側と監視

#### ClientTrust

| Field | Detail |
|-------|--------|
| Intent | 対象の管理画面を呼ぶ利用側を、名前と標準の信頼ストアによる検証に切り替える |
| Requirements | 5.1, 5.2, 5.3 |

**Responsibilities & Constraints**

| 利用側 | 変更前 | 変更後 |
|--------|--------|--------|
| Terraform `bpg/proxmox` | Infisical `TF_VAR_proxmox_api_url` (IP)、`insecure = true` | `terraform.tfvars` の `https://hp-z440.mgmt.fickledev.com:8006/`、`insecure = false` |
| Terraform `truenas/truenas` | `wss://192.168.1.10/api/current`、`insecure = true` | `wss://truenas.mgmt.fickledev.com/api/current`、`insecure` を削除 |
| Ansible の PVE API (`proxmox_backup`、`pve_acme`) | Infisical の `proxmox_api_host`、`validate_certs: false` | `mgmt_endpoints` の名前、`validate_certs: true` |
| PVE の PBS ストレージ | server は IP、`fingerprint` は `PROXMOX_PBS_FINGERPRINT` | server は `pbs.mgmt.fickledev.com`、`fingerprint` を削除 |
| Ansible の OPNsense API (`opnsense`、`opnsense_verify`) | `192.168.1.1`、`opnsense_webgui_cert_pem` の `ca_path` | `opnsense.mgmt.fickledev.com`、標準の信頼ストア |
| console-pi の設定の控え | `192.168.10.1`、`--cacert webgui-cert.pem` | `opnsense-console.mgmt.fickledev.com`、`--cacert` を削除。段 3b の直後、次の opnsense の適用より前に切り替える |
| console-pi の Caddy `opnsense-admin` | `https://192.168.10.1:443`、`tls_insecure_skip_verify` | upstream は IP のまま、`tls_server_name opnsense-console.mgmt.fickledev.com`、検証を有効にする |
| console-pi の Gatus `opnsense` | `https://192.168.10.1/`、`insecure: true` | `https://opnsense-console.mgmt.fickledev.com/`、`insecure` を削除 |

- Proxmox の API の接続先は、Terraform と Ansible の両方で `hp-z440.mgmt.fickledev.com` にする。Terraform の現行の例示 (`terraform/.env.example:13`) に揃える。`vault.yml.example` の例示 (n100) は使わない。
- 名前解決への依存: console-pi の控えと Gatus は、名前で接続するため AdGuard / Unbound に依存する。Caddy だけは upstream を IP のままにして、AdGuard が壊れたときに直す経路を名前解決から切り離す既存の方針を保つ。控えと Gatus は直す経路ではない。また、DNS の障害は ExpiryMonitoring の DNS チェックで区別できる。そのため、この依存を受け入れる。opnsense-iac の戻しは、適用前に機器上で複製した config.xml を使い、console-pi の控えには依存しない。
- 接続先の名前はすべてリポジトリに書き、Infisical から外す。秘密ではないため。使われなくなった Infisical のキー (`TF_VAR_proxmox_api_url`、`PROXMOX_API_HOST`、`PROXMOX_PBS_FINGERPRINT`) は削除する。削除は本番のシークレットの削除なので、実装時に事前承認を取る。
- `fingerprint` の削除方法 (実測・ソースで確定): `PUT /api2/json/storage/pbs-zfs-pool` に `delete=fingerprint` を送る。`fingerprint` の schema は 32 バイトの 16 進表記の正規表現で、空文字は受け付けない。`proxmox_backup` role は、fingerprint の assert を外し、`community.proxmox.proxmox_storage` には fingerprint を渡さず、既存の同期タスク (GET と比較して PUT) を「GET の結果に fingerprint があれば `delete=fingerprint` を PUT する」に置き換える (`proxmox_storage` は既存ストレージを更新しないため)。
- `server` は PBS ストレージの作成後に変更できない (`PUT` が schema で拒否する)。IP を指す既存のストレージは、`proxmox_backup` role が DELETE (PVE の設定のみ、PBS のデータは残る) してから名前で再作成する。PBS の証明書を替えてから 4.4 を適用するまでの間、ストレージは fingerprint の不一致で一時的に inactive になる。
- fingerprint を外した後の検証: PVE の API 経路 (`PVE::APIClient::LWP`) は固定の指紋が無いとホスト名検証とシステムの信頼ストアで検証する。バックアップの経路 (proxmox-backup-client) の `PBS_FINGERPRINT` は「システムの CA 証明書で検証できない場合にだけ使われる」(PBS 4.2 のドキュメント)。したがって、Let's Encrypt の証明書なら fingerprint 無しで検証が通る。

**Contracts**: State [x]

**Implementation Notes**
- Validation: 切り替えの後、`terraform plan` (2 ルート) が差分なしで終わること。`ansible-playbook` の再適用が changed 0 で終わること。console-pi の控えと Gatus が成功すること。
- Risks: 発行が済んでいない機器があるまま切り替えると、その機器への自動化が止まる。切り替えは、全機器の実測が済んでから行う。

#### ExpiryMonitoring

| Field | Detail |
|-------|--------|
| Intent | 管理画面の証明書の期限を日次で検査し、閾値割れを通知する |
| Requirements | 2.2, 3.2, 3.3 |

**Responsibilities & Constraints**
- `host_health_cert_checks` に、`mgmt_endpoints` の各機器を `{name: <キー>, host: <主名>, port: <port>}` で足す (n100、hp-z440、akishima、pbs、truenas の 5 件)。OPNsense は `opnsense-console.mgmt.fickledev.com` を使い、既存の `opnsense-admin` (`192.168.10.1`) を置き換える。`opnsense.mgmt.fickledev.com` (192.168.1.1) は対象にしない。2 つの名前は同じ証明書なので、期限の検査は 1 件で足りる。
- Gatus に `mgmt-dns` を 1 件足す。既存の `kanidm-ldaps-dns` と同じ形で、`192.168.10.1` に `pbs.mgmt.fickledev.com` の A を問い合わせ、`[BODY] == 192.168.1.202` を条件にする。host override の消失を検知するため。
- 閾値 14 日・日次・通知経路は既存のまま。製品の更新は残り約 30 日で始まるので、約 16 日の再試行の余地がある。
- console-pi は quad100 → 192.168.1.1 で名前を引く。console-pi から 192.168.1.1:443、PVE 3 ノードの 8006、PBS の 8007、TrueNAS の 443、192.168.10.1:443 にはすべて届く (実測)。規則の追加は要らない。

**Contracts**: Batch [x]

## Error Handling

### Error Strategy
- 発行の失敗は機器の中に閉じる。旧証明書は発行が成功するまで提示され続ける (PVE は `pve-ssl.pem` に戻る、PBS・TrueNAS・OPNsense は旧証明書のまま)。
- 更新の失敗は各製品の日次ジョブが翌日に再試行し、閾値 14 日で監視が通知する。
- 名前解決の失敗 (override の消失、ノードの resolver の誤り) は TLS の名前不一致として表に出る。資格情報は送られない。ただし、PVE から PBS へのバックアップを含む、名前で接続する経路がすべて止まる。Gatus の `mgmt-dns` が検知する。

### Error Categories and Responses
- **トークンの失効・権限不足**: 全機器の発行と更新が止まる。監視が 14 日前に通知する。トークンを差し替えて Infisical を更新し、宣言を再適用する。
- **Let's Encrypt の rate limit**: 名前ごとの重複証明書は週 5 枚まで。再適用で再発行しない (4.2) ことで避ける。
- **OPNsense の Web GUI の切り替え失敗**: opnsense-iac の時限の戻しが、適用前の config.xml に戻す。

### Monitoring
- `host_health_cert_checks` (日次、閾値 14 日、notify-failure 経由)。
- Gatus の `mgmt-dns` (host override の消失)。
- 各製品の更新ログ: PVE / PBS は daily-update の journal、TrueNAS は middlewared のログ、OPNsense は acme-client のログ。障害調査のときだけ読む。

## Testing Strategy

- **名前解決**: 宅内の端末と tailnet の端末で、全名前の `dig +short` が `address` を返す。外 (`dig @1.1.1.1`) からは公開ワイルドカードに解決され、私的アドレスが返らない。
- **証明書**: CA を足していない作業機から `openssl s_client -connect <名前>:<port> -servername <名前> -verify_return_error` が成功し、発行者が Let's Encrypt、SAN に所定の名前が入っている。`curl` を `-k` なしで全名前に対して実行し、成功する。
- **冪等性**: `pve_acme.yml`、`pbs.yml`、`opnsense.yml` の再適用が changed 0。`terraform plan` (2 ルート) が差分なし。各製品で発行日が変わっていない。
- **更新と再読込**: PVE 1 ノードで `pvenode acme cert renew --force` を行い、pveproxy が新しい証明書を提示し、利用側の接続が継続する。OPNsense は API で再発行し、certref が変わらず Web GUI が新しい証明書を提示する。TrueNAS と PBS は、初回の自動更新の後に同じことを確かめる。
- **利用側**: 切り替えの後、Terraform・Ansible・console-pi の控え・Caddy・Gatus が検証付きで成功する。検証無効化の語 (`insecure`、`validate_certs: false`、`tls_insecure`、`PROXMOX_PBS_FINGERPRINT`、`opnsense_webgui_cert_pem`) が、対象の管理画面についてリポジトリに残っていない (grep)。
- **監視**: 置き換えた 1 件と新しい 5 件が console-pi の日次検査で成功する。Gatus の `mgmt-dns` が成功する。

## Security Considerations
- DNS 編集トークンは 6 台に置かれる: OPNsense (config.xml に平文)、PVE 3 ノード (pmxcfs の `/etc/pve/priv/acme/plugins.cfg`、root だけが読める)、PBS (`/etc/proxmox-backup/acme/plugins.cfg`)、TrueNAS (DB、pwenc で暗号化)。どの 1 台の漏洩でも、ゾーン全体の DNS が書き換えられうる。管理画面の機器は、すでにネットワークと仮想化基盤の全権を持つ。したがって、トークンが加わっても、これらの機器が侵害されたときの被害範囲は実質的に変わらない。
- OPNsense の config.xml の控え (console-pi) にトークンが平文で載る。控えには、すでに config.xml の他の秘密も平文で入っている。同じ扱いとする。
- TrueNAS のトークンは `attributes_secrets_wo` で渡し、HCP Terraform の state に残さない。
- 秘密を引数に取る Ansible のタスクには `no_log: true` を付ける (community.proxmox の `data`、oxlorg.opnsense の `dns_cf_token` はモジュール側で `no_log`)。

## Migration Strategy

```mermaid
graph TB
    S1[段1 トークン発行 Infisical 登録] --> S2[段2 PVE PBS TrueNAS の ACME と初回発行 利用側は旧設定のまま]
    S2 --> S3h[段3h opnsense-iac 完了後 host override を適用]
    S3h --> S3a[段3a IP と旧 PEM のまま OPNsense の ACME の設定と発行]
    S3a --> S3b[段3b 検証を一時無効にし GUI 割当と接続先の名前化 時限の戻しで保護]
    S3b --> S3c[段3c 検証付きで再実行し changed 0 を確認 console-pi の控えを切替]
    S3c --> S4[段4 全機器で名前による検証付き接続を実測]
    S4 --> S5[段5 Caddy Gatus の切替 固定値と不要キーを削除]
    S5 --> S6[段6 監視対象の追加 steering 更新]
```

- 前提 (console-pi から DMZ への到達、PVE と PBS の resolver、TrueNAS の現状) は設計段階で実測済み。
- 段 2 の発行は DNS-01 で、宅内の名前解決に依存しない。段 2 の確認は、IP へ接続して SNI に名前を指定する `openssl s_client -connect <IP>:<port> -servername <名前>` で行う。
- host override (段 3h) と OPNsense の ACME (段 3a〜3c) は opnsense-iac の適用経路 (反映・時限の戻し) で入る。opnsense-iac の実装が完了していない場合は、段 3h の前で止めて報告する。
- 段 3a は 2 回に分ける。preflight が宣言の権限 ID を実機の一覧と照合するため、`page-services-acmeclient` はプラグインの導入前には実機に無く、権限と ACME の宣言を同じ実行に入れられない。1 回目 (3a-0) は `opnsense_plugins` に `os-acme-client` を足すだけで適用する。2 回目 (3a) で権限・`opnsense_required_privileges`・`stage_acme` を適用する。
- 段 3b は 1 回限り、`-e opnsense_api_ssl_verify=false` を付けて実行する。この 1 回で、`ssl_certref` の合成、`opnsense_api_host` の名前化、`opnsense_webgui_cert_pem` 由来の `ca_path` の除去を同時に適用する。opnsense-iac の時限の戻しの予約で保護する。旧証明書と新証明書を 1 回の実行で両方は検証できないため、この 1 回だけ検証を外す。
- 利用側の切り替え (段 5) の条件は「接続先の機器の検証成功」で、全機器の検証成功ではない。PVE・TrueNAS の利用側 (Terraform 2 ルートと Ansible の PVE API) は、段 3h の後に、OPNsense・PBS の証明書を待たず切り替える。段 4 の全名前の実測は残し、console-pi の切り替えと固定値・キーの削除より前に行う。
- PBS の発行 (段 2 の PBS 分) は段 3h の後に行い、続けて PBS ストレージの切り替え (4.4) を適用する。PVE の PBS ストレージは IP 接続で旧証明書の fingerprint を固定しているため、発行だけを先に行うと接続が切れる見込み。
- 戻し:
  - 段 2: ACME の設定を外す。PVE は `pveproxy-ssl.pem` を消すと `pve-ssl.pem` に戻る。PBS と TrueNAS は旧証明書を残してあるので、割当を戻す。
  - 段 3a〜3c: opnsense-iac の時限の戻しで戻す。段 3b の後に戻す場合は、利用側の変更もリポジトリで差し戻す。
  - 段 5: 利用側の変更をリポジトリで差し戻して再適用する。
- Git の外の作業:
  - トークンの発行 (Cloudflare の管理画面)
  - Infisical へのキーの追加と、使われなくなったキーの削除
  - Let's Encrypt の規約への同意 (ACME アカウント登録時)

  実装時に、まとめて事前承認を取る。
