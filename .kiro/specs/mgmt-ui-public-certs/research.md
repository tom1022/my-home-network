# Research & Design Decisions

## Summary
- **Feature**: `mgmt-ui-public-certs`
- **Discovery Scope**: Complex Integration (4 製品・既存の DNS・監視・自動化の利用側にまたがる)
- **Key Findings**:
  - 4 製品とも内蔵の ACME で Cloudflare DNS-01 による発行と自動更新ができ、更新後は各製品が自分で Web サーバーを再読込する。リポジトリの既存ツール (community.proxmox 2.0.0、oxlorg.opnsense、truenas/truenas 1.9.3、proxmox-backup-manager) だけで宣言できる。
  - 4 製品とも、更新で証明書の参照 ID が変わらない (OPNsense の certref、TrueNAS の証明書 ID、PVE/PBS の `pveproxy-ssl.pem` / `proxy.pem`)。初回発行後の宣言を書き換え続ける必要がない。
  - tailnet のクライアントはすでに 192.168.1.1 (AdGuard → Unbound) を global nameserver として使っている。Unbound の host override は rebind 対策の対象外なので、host override を足すだけで宅内と tailnet の両方から名前を引ける。過去の「quad100 がプライベート応答を捨てる」記録は、commit 8bd4dfc で Unbound が原因だったと訂正済み。

## Research Log

### 稼働バージョンと ACME の現状 (2026-12-20 実機の読み取り)
- **Sources**: `pveversion -v`、`proxmox-backup-manager versions`、`opnsense-version`、`pkg info`、リポジトリ
- **Findings**:
  - PVE: proxmox-ve 9.3.0 / pve-manager 9.3.1 / libproxmox-acme-plugins 1.7.3。ACME アカウント 0 件、プラグインは `standalone` だけ、`pveproxy-ssl.pem` 無し。
  - PBS: proxmox-backup-server 4.2.14-1。ACME アカウント 0 件。証明書は自己署名 (CN=pbs.19ab.live-on.net)。
  - OPNsense: 26.7.11。os-acme-client は未導入で、入手可能な版は 4.18。`<ssl-certref>` は `6b276cf23d785`。
  - TrueNAS: 25.10.8。実機は未確認 (Infisical が 403 を返したため。実装時に確かめる)。
- **Implications**: 4 製品とも初めての導入になる。既存の ACME 設定との衝突はない。

### PVE / PBS の内蔵 ACME
- **Sources**: https://pve.proxmox.com/pve-docs/chapter-sysadmin.html#sysadmin_certificate_management 、 https://pbs.proxmox.com/docs/sysadmin.html#certificate-management 、実機の `/usr/share/proxmox-acme/dns-challenge-schema.json`、`PVE/Certificate.pm:392-413`、`/usr/bin/pveupdate:94-114`、`PVE/API2/ACME.pm:216-220,301-305`、community.proxmox 2.0.0 の `plugins/modules/proxmox_acme_*.py`
- **Findings**:
  - DNS プラグイン `cf` の変数は `CF_Token`・`CF_Account_ID`・`CF_Zone_ID` (トークン方式)。
  - PVE のアカウントとプラグインはクラスタ共通 (pmxcfs)。ドメイン (`acmedomainN`) はノードごとの設定。
  - 更新は `pve-daily-update` / `proxmox-backup-daily-update` が行う。前倒し期間は有効期間の 1/3 で、90 日の証明書なら残り 30 日。更新後に pveproxy / proxmox-backup-proxy を自動で再読込する。
  - 自動更新は、ドメイン設定があり ACME 証明書が存在するときだけ動く。初回の発行は外から指示する必要がある。
  - `proxmox_acme_certificate` が発行するのは、設定変更・force・`pveproxy-ssl.pem` 不在のときだけ。期限による更新は pveupdate に任せる。
  - community.proxmox の ACME モジュールは PVE 専用で、PBS には使えない (`module_utils/proxmox.py:221` が proxmoxer を PVE 前提で呼ぶ)。
  - PVE の PBS ストレージ定義の `fingerprint` は、信頼された証明書なら任意 (`PBSPlugin.pm:96`、pvesm のドキュメント)。
- **Implications**: PVE は community.proxmox のモジュールで、PBS は既存の `pbs` role と同じ「`proxmox-backup-manager … --output-format json` で読み、差分があれば実行」で宣言する。

### TrueNAS の内蔵 ACME
- **Sources**: truenas/terraform-provider-truenas v1.9.3 の `docs/resources/{acme_dns_authenticator,certificate,system_general}.md`、middlewared TS-25.10.8 の `plugins/crypto_/renew_certs.py`、`plugins/acme_protocol_/authenticators/cloudflare.py`、https://www.truenas.com/docs/scale/25.10/scaletutorials/credentials/certificates/settingupletsencryptcertificates/
- **Findings**:
  - provider 1.9.3 に `truenas_acme_dns_authenticator`、`truenas_certificate` (CSR / ACME)、`truenas_system_general.ui_certificate` がある。
  - Cloudflare authenticator は API トークン単独で使える。`attributes_secrets_wo` で渡すとトークンが state に残らない (Terraform 1.11 以上が要る。作業機は 1.15.9、`terraform-truenas/versions.tf` は `>= 1.11`)。TrueNAS の DB には pwenc で暗号化して保存される。
  - 更新は middlewared の 24 時間周期のジョブ。残り日数が `renew_days` (1〜30、既定 10) を下回ると同じ証明書 ID で再発行し、nginx を再読込する。
  - ACME 証明書の名前・SAN・発行先を変えると作り直しになり、ID が変わる。`ui_certificate` を変えると provider が Web サーバーを再起動する。
  - provider は自動更新の後の plan を検証していないと明記している。
- **Implications**: TrueNAS は `terraform-truenas/` に閉じて宣言する。`renew_days = 30` で他製品と更新の時期を揃える。

### OPNsense の os-acme-client
- **Sources**: opnsense/plugins `stable/26.7` の `security/acme-client` (AcmeClient.xml、LeCertificate.php、SettingsController.php、LeAutomation/ConfigdRestartGui.php)、oxlorg.opnsense の固定コミット `c7907a15…` の `acme_*` モジュール、`.kiro/specs/opnsense-iac/design.md`
- **Findings**:
  - Cloudflare の設定項目は `dns_cf_token`・`dns_cf_account_id`・`dns_cf_zone_id`。トークンは config.xml の `OPNsense/AcmeClient` に平文で入る。
  - 更新判定は「発行日から `renewInterval` 日 (既定 60) を過ぎたか」。90 日の証明書なら残り約 30 日。
  - 自動更新の cron は `api/acmeclient/settings/fetch_cron_integration` が `OPNsense/cron` に作る。collection の `acme_general` はこの API を呼ばない。
  - Automation `configd_restart_gui` が更新後に Web GUI を再起動する。
  - 発行した証明書は trust の `cert` 区分へ書かれ、更新時は同じ refid を上書きする。
  - `OPNsense/AcmeClient` 区分には、宣言したい値と、プラグインが書き戻す状態 (アカウント鍵、`certRefId`、`lastUpdate`、`statusCode`) が混在する。
  - opnsense-iac は API 利用者 `iac` の権限、プラグイン一覧、区分の分類 (`opnsense_config_sections`) を宣言している。`cert`・`ca`・`OPNsense/cron` は「宣言しない」に分類済み。
- **Implications**: OPNsense の変更は opnsense-iac の宣言と role に載る。区分の分類と API 権限の追加は opnsense-iac の所有物への変更になる。

### 名前解決
- **Sources**: `ansible/inventory/group_vars/opnsense/main.yml:51-58`、OPNsense 26.7.11 `src/etc/inc/plugins.inc.d/unbound.inc:494-650`、`templates/OPNsense/Unbound/core/private_domains.conf`、https://unbound.docs.nlnetlabs.nl/en/latest/manpages/unbound.conf.html 、https://tailscale.com/kb/1054/dns 、`.kiro/specs/mail-platform/manual-operations.md:78-81`、`terraform/cloudflare_dns.tf`
- **Findings**:
  - host override は名前ごとの `local-data` を 1 行出すだけで、local-zone は作らない。`local-data` は rebind 対策の除去を受けない。
  - サブドメインをまとめて static な local-zone にする宣言手段は無い。hostname `*` は全名前を 1 アドレスへ向ける `redirect` になり、機器ごとの宛先には使えない。
  - 公開ゾーンの `*.fickledev.com` は 2 段以上の名前にも当たる。override の無い名前は、外からも中からも Cloudflare のトンネルに解決される。
  - tailnet の DNS は手設定 (IaC 外) で、global nameserver 192.168.1.1、Override DNS servers 有効。Tailscale 公式にプライベート応答を捨てる記載はない。
  - 公開ゾーンに RFC1918 のレコードを置かない方針 (`cloudflare_dns.tf:112-116`)。
- **Implications**: 名前の解決は 1 名前 1 件の host override で足りる。サブドメイン方式と直下方式で宣言の量は変わらない。

### 期限監視
- **Sources**: `roles/host_health/templates/host-health-cert.sh.j2:15-16`、`roles/host_health/defaults/main.yml:17,51`、`group_vars/console/main.yml:199-232`、`roles/systemd_failure_notify/defaults/main.yml:9`
- **Findings**:
  - console-pi が 1 日 1 回、`openssl s_client -connect host:port -servername host` で `notAfter` だけを見る。閾値 14 日。チェーンと名前は検証しない。
  - 失敗は `notify-failure@` から Discord webhook (`PORTFOLIO_DISCORD_WEBHOOK_URL`) に飛ぶ。
  - console-pi から DMZ の 8006 / 8007 / 443 への到達は未実測。Console → DMZ の規則は実機の legacy 規則だけにある。
- **Implications**: 監視は対象の追加だけで足りる。到達できない場合は OPNsense のフィルタ規則の変更が要り、それは opnsense-iac の所有物になる。

### DNS-01 のトークン
- **Sources**: `.kiro/specs/infisical-cloudflare-iac-refactor/artifacts/secret-mapping.md:20-36,103`、https://developers.cloudflare.com/fundamentals/api/how-to/create-via-api/ 、cloudflare provider 5.24.0 docs
- **Findings**:
  - 既存の `CLOUDFLARE_DNS01_API_TOKEN` は手作業で発行したゾーン単位の DNS 編集トークンで、VPS の certbot (メール基盤) と cert-manager が共用している。
  - Cloudflare のトークンはゾーンより細かく絞れない。
  - Terraform でトークンを作るには、Terraform 用トークンに `Account API Tokens Write` を足す必要がある。作ったトークンの値は HCP Terraform の state に入る。
  - Infisical には `TF_VAR_cloudflare_account_id` / `TF_VAR_cloudflare_zone_id` がある (`terraform/.env.example:22-23`)。
- **Implications**: 管理画面用のトークンを既存のトークンと分ける。漏洩時のローテーションを、メール基盤と cert-manager に波及させないため。

## Architecture Pattern Evaluation

| Option | Description | Strengths | Risks / Limitations | Notes |
|--------|-------------|-----------|---------------------|-------|
| 各製品の内蔵 ACME | 各製品が自分で DNS-01 発行・更新・再読込する | 配布の仕組みが要らない。更新後の再読込を製品が保証する。秘密鍵が機器の外に出ない | DNS 編集トークンが 6 台に載る。製品ごとに 4 通りの宣言 | 採用 |
| cert-manager で発行して配布 | `*.fickledev.com` の Secret を Ansible で各機器へ配る | 発行元が 1 つ | ワイルドカードの秘密鍵が全機器に載る。更新を検知して配り直し、再読込させる処理を自作する。更新が Ansible の実行頻度に縛られる | 不採用 |
| 内部 CA (step-ca 等) | 自前 CA で発行 | トークン不要 | 端末に CA を入れる必要があり、要件 1.2 に反する | 不採用 |

## Design Decisions

### Decision: 発行方式は各製品の内蔵 ACME
- **Context**: 要件 3.1 (人手なしの更新)、4.1 (宣言的な適用)、6.3 (認証情報を置く機器の列挙)
- **Alternatives Considered**:
  1. 各製品の内蔵 ACME
  2. cert-manager で発行して Ansible で配布
- **Selected Approach**: 1
- **Rationale**: 4 製品とも更新と再読込を自分で行い、参照 ID も変わらない。案 2 は、製品がすでに持つ機能 (更新の検知・再読込) を自作で置き換えることになる。
- **Trade-offs**: DNS 編集トークンが 6 台 (PVE 3 ノード、PBS、TrueNAS、OPNsense) に載る。トークンはゾーン単位でしか絞れないため、1 台の漏洩でゾーン全体の DNS が書き換えられうる。
- **Follow-up**: トークンを置く機器を design.md に列挙する (要件 6.3)。

### Decision: 管理画面専用のトークンを 1 本、手作業で発行する
- **Context**: 要件 3.4、6.1、6.2
- **Alternatives Considered**:
  1. 既存の `CLOUDFLARE_DNS01_API_TOKEN` を流用
  2. 管理画面用に 1 本を新しく発行 (手作業)
  3. 製品ごとに 4 本を Terraform (`cloudflare_account_token`) で発行
- **Selected Approach**: 2
- **Rationale**: 1 は、6 台のどれかから漏れたときのローテーションがメール基盤と cert-manager に波及する。3 は Terraform 用トークンの権限拡張 (`Account API Tokens Write`) という本番の権限変更を伴う。さらに、どのトークンもゾーン全体を編集できるため、分けても被害範囲は縮まらない。分けて得られるのは失効の粒度だけになる。既存の DNS-01 トークンも手作業で発行している前例に揃える。
- **Trade-offs**: 1 台の漏洩でも 6 台すべてのトークンを差し替える必要がある。
- **Follow-up**: 発行は Git の外の作業になる。実装時に事前承認を取る。

### Decision: 名前は `<ホスト名>.mgmt.fickledev.com`
- **Context**: 要件 2.1〜2.5
- **Alternatives Considered**:
  1. サブドメイン `mgmt.fickledev.com` の下に置く
  2. 直下に置く (`n100.fickledev.com`)
- **Selected Approach**: 1。ホスト名はインベントリのホスト名に揃える。
- **Rationale**: 宣言の量はどちらも同じ (1 名前 1 件の host override)。直下に置くと、公開サービスの名前 (`ha`、`argocd` 等) と同じ名前空間に並ぶ。その結果、宅内だけで引ける名前と外から引ける名前の区別が名前から分からなくなる。`ad.fickledev.com` (DC 用) と同じく、用途ごとのサブドメインに揃える。
- **Trade-offs**: 名前が 1 段長くなる。
- **Follow-up**: なし。

### Decision: OPNsense は名前を 2 つ持つ
- **Context**: 作業機は OPNsense の DMZ 側 192.168.1.1 に、console-pi は Console 側 192.168.10.1 に接続する。host override はすべてのクライアントに同じ答えを返す。
- **Selected Approach**: `opnsense.mgmt.fickledev.com` (192.168.1.1) と `opnsense-console.mgmt.fickledev.com` (192.168.10.1) を両方 SAN に含めた 1 枚の証明書にする。console-pi の Caddy は、既存の「名前解決に依存しない」方針を保つため upstream を IP のままにし、検証名だけを `opnsense-console.mgmt.fickledev.com` に指定する。
- **Rationale**: console-pi から 192.168.1.1 への到達は未実測で、Console → DMZ の規則にも依存する。2 つ目の名前を置けば、既存の経路を変えずに検証を有効にできる。
- **Trade-offs**: OPNsense だけ名前が 2 つになる。

### Decision: 更新の時期は全製品で残り約 30 日に揃える
- **Context**: 要件 3.1、3.2
- **Selected Approach**: PVE/PBS は既定 (有効期間の 1/3)、TrueNAS は `renew_days = 30`、OPNsense は既定の `renewInterval = 60`。
- **Rationale**: 監視の閾値 14 日まで、約 16 日分の再試行の余地を全製品で同じにする。

## Risks & Mitigations
- 利用側を検証付きに切り替える前に証明書が出ていないと、自動化が全部止まる。発行・実測・利用側の切り替えを段階に分け、各段階の後に実測する (design.md の Migration Strategy)。
- console-pi から DMZ の管理画面ポートに届かないと、期限監視ができない。実装の最初に実測し、届かなければ止めて報告する。規則の追加は opnsense-iac の所有物になる。
- opnsense-iac が実装中で、同じ role と group_vars を別セッションが編集している。OPNsense の段は opnsense-iac の完了を待つか、担当セッションに渡す。
- TrueNAS provider は自動更新の後の plan を検証していない。初回の自動更新の後に plan を取り、差分が出たら止めて報告する。
- OPNsense の config.xml の控え (console-pi) にトークンが平文で載る。控えには、すでに config.xml の他の秘密も平文で入っている。同じ扱いとして受け入れ、design.md の Security Considerations に記録する。

## References
- https://pve.proxmox.com/pve-docs/chapter-sysadmin.html#sysadmin_certificate_management — PVE の ACME
- https://pbs.proxmox.com/docs/sysadmin.html#certificate-management — PBS の ACME
- https://www.truenas.com/docs/scale/25.10/scaletutorials/credentials/certificates/settingupletsencryptcertificates/ — TrueNAS の ACME
- https://github.com/opnsense/plugins/tree/stable/26.7/security/acme-client — os-acme-client 4.18
- https://unbound.docs.nlnetlabs.nl/en/latest/manpages/unbound.conf.html — private-address / private-domain
- https://tailscale.com/kb/1054/dns — tailnet の DNS
