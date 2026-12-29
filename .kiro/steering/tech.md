# Technology Stack

## Architecture

2層構成の IaC。Terraform が Proxmox 上のリソース（VM/LXC）を宣言的に作成し、Ansible がその上の
OS/ミドルウェア構成を適用する。ArgoCD が、本リポジトリ（GitHub public）の `gitops/` から k3s への
マニフェスト同期を担う GitOps ループ。

## Core Technologies

- **IaC**: Terraform >= 1.5.0, provider `bpg/proxmox` >= 0.95.0
- **Configuration Management**: Ansible >= 10.7.0（Role ベース）, ansible-lint >= 26.3.0
- **Virtualization**: Proxmox VE 9（Debian 13 trixie ベース、カーネル 7.0 系）。VM: qemu-guest-agent 前提, LXC: Terraform の既定テンプレートは Debian 12（`debian-12-standard_12.12-1_amd64`）
- **Proxmox Backup Server**: 4 系（LXC 202、Debian 13 ベース）。LXC 202 は `features: nesting=1` が必要
- **GPU（hp-z440）**: NVIDIA ドライバ 620 系（CUDA リポジトリのオープンカーネルモジュール、DKMS、導入済みの全カーネルに対してビルド済み）
- **GitOps**: ArgoCD（`gitops/apps/`, ApplicationSet パターン）。`devplatform` を除く全 Application が
  `prune: true` + `selfHeal: true` の自動同期で(`devplatform` は手動同期)、`gitops/apps/` からマニフェストを消すと
  クラスタ上のリソース（PVC・CNPG Cluster を含む）も削除される。namespace は `CreateNamespace=true`
- **TLS**: cert-manager が `gitops/apps/cluster-issuer/wildcard-certificate.yaml` で
  `*.fickledev.com` のワイルドカード証明書を発行し（Secret `tls-fickledev-com`、`cert-manager`
  namespace）、reflector が同ファイルの注釈に列挙した namespace へ複製する。各 Ingress /
  IngressRoute が `tls:` で参照する
- **管理画面の TLS**: 宅内機器の管理画面 (OPNsense・Proxmox VE 3 ノード・PBS・TrueNAS) は
  `<host>.mgmt.fickledev.com` の名前で開き、Let's Encrypt 本番の証明書を使う。名前は OPNsense Unbound の
  host override で宅内アドレスへ解決し、公開ゾーンにはレコードを作らない。名前・宛先アドレス・ポート・
  発行方式の一覧は `ansible/inventory/group_vars/all/main.yml` の `mgmt_endpoints` が唯一の正で、
  host override・各製品の SAN・利用側の接続先・監視の対象はここから導く。発行・更新・再読込は各製品の
  内蔵 ACME (PVE・PBS・TrueNAS・OPNsense、DNS-01 は Cloudflare) が行う。DNS-01 には管理画面専用の
  トークン (Infisical prod の `TF_VAR_cloudflare_mgmt_dns01_api_token`、Zone.DNS:Edit、`fickledev.com`
  のみ) を使い、cert-manager・certbot 用の `CLOUDFLARE_DNS01_API_TOKEN` とは分ける。トークンは
  `mgmt_endpoints` の `acme` に現れる機器 (OPNsense・PVE 3 ノード・PBS・TrueNAS の 6 台) に置かれる
- **Identity**: Kanidm（k3s 上、OIDC / LDAPS / kanidm-unixd を提供）, oauth2-proxy（Traefik の
  forwardAuth 判定先）
- **Edge/Proxy**: Nginx, HAProxy（TCP stream）, Cloudflare, Tailscale
- **Runtime**: Python >= 3.10（uv 管理, `pyproject.toml` / `uv.lock`）

## Key Libraries

- `rlex.k3s`（外部 Ansible Role, k3s クラスタ構築）
- Terraform provider `bpg/proxmox`（VM/LXC/ストレージ/ネットワーク管理）
- Terraform provider `seanlatimer/kanidm`（サードパーティ製。Kanidm に宣言的適用の上流公式手段が
  無いため採用。`terraform-kanidm/versions.tf` でバージョンを完全一致固定し、`~>` は使わない）

## Development Standards

### Secrets
- シークレットの単一の正は Infisical（workspace は `.infisical.json` の `workspaceId` で固定、
  環境は `prod` 単一）。Ansible / Terraform / Kubernetes のいずれもここから値を取得する。
- Ansible: ロール本体は一般名の変数のみ参照する既存の変数間接化層を維持し、`group_vars` /
  `host_vars` の右辺だけを `lookup('env', 'VAR_NAME')` に束縛する。`inventory/**/vault.yml`
  （Ansible Vault 暗号化ファイル）は追跡対象・作業ツリーの双方から存在せず、供給経路として使わない。
  `vault.yml.example` は Infisical `prod` に登録すべき変数名の一覧であり、値の供給経路ではない
  （ヘッダーコメントがその位置づけと Infisical キー名への変換規則を示す）。
  `ansible-inventory --list` はインベントリのパースに成功する。
- Terraform: 変数名を変えず `TF_VAR_` 接頭辞を保持したまま Infisical に格納し、`infisical run` で
  子プロセスの環境変数として供給する。`terraform.tfvars` / `.env` はシークレットの供給経路として
  使わない。`terraform/terraform.tfvars` 自体は非機微な既定値（`gateway`, `nameservers`, `ci_user`,
  `vm_template_ids`, `insecure`, `container_bind_mounts`）のみを保持するファイルとして追跡対象に
  含めている。HCP Terraform への認証は `TF_TOKEN_app_terraform_io`（`TF_VAR_` 接頭辞を持たない
  Terraform CLI 標準の環境変数）を同様に Infisical から `infisical run` 経由で供給する。
- Kubernetes: Infisical Operator（`InfisicalStaticSecret`）が Infisical から Secret を同期する
  一方向構成。SealedSecrets・SOPS/age・ArgoCD Vault Plugin は両リポジトリのコード資産としては
  除去済みだが、**クラスタ上には残骸が現存する**（`argocd` namespace の ConfigMap
  `argocd-avp-plugin-config` と Secret `argocd-sops-age`）。参照元のマニフェストが存在しない孤児
  リソースであり、消費者はいない。除去は未実施（クラスタ孤児の除去作業の対象）。
- `terraform.tfstate` はローカルに存在せず HCP Terraform（organization `fickledev`）が保持する。
  ワークスペースは `terraform/` が `my-home-network`、`terraform-kanidm/` が `kanidm-identity`。
  Kanidm の認証は `TF_VAR_kanidm_token`（Kanidm のサービスアカウント API トークン）を Infisical
  から供給する。機微情報を含み得るためローカルへの生成物（`.terraform/` 含む）は
  コミット対象外方針を維持する。

#### Infisical CLI の使い方（machine identity / 非対話）
- machine identity（universal-auth）でのログインは以下の手順で行う。値は `~/.config/infisical/universal-auth.env`
  の `INFISICAL_UNIVERSAL_AUTH_CLIENT_ID` / `INFISICAL_UNIVERSAL_AUTH_CLIENT_SECRET` を使う。
  ```bash
  set -a; source ~/.config/infisical/universal-auth.env; set +a
  INFTOK=$(infisical login --method=universal-auth \
    --client-id="$INFISICAL_UNIVERSAL_AUTH_CLIENT_ID" \
    --client-secret="$INFISICAL_UNIVERSAL_AUTH_CLIENT_SECRET" \
    --plain --silent)
  infisical run --token="$INFTOK" --projectId=<project-id> --env=prod -- <command>
  ```
- **`--token` と `--projectId` を必ず明示する**。省略すると `infisical secrets` / `infisical run` は
  ローカルにキャッシュされた対話ログインセッション（`~/.infisical/infisical-config.json` の
  `loggedInUserEmail`）を優先して参照してしまう。別アカウントでの対話ログイン履歴が残っていると、
  machine identity のトークンが正しくても `This project does not belong to your selected organization`
  という誤解を招くエラーになる（project ID・org ID 自体は正しいため、この現象が出たら真っ先にセッション
  キャッシュの混在を疑う）。
- シークレット値をターミナル出力・ログに晒さない。`infisical secrets`（テーブル表示）は使わず、
  `infisical run -- <command>` で子プロセスの環境変数として渡すか、単一値のみが必要な場合は
  `infisical secrets get <name> --plain` を使う。

### Code Quality
- gitleaks で秘密情報の混入を検知する。強制力を持つのは `.github/workflows/secret-scan.yml`
  （push / PR は差分スキャン、日次スケジュールと手動実行は全履歴スキャン。設定は
  `.gitleaks.toml` を gitleaks 自身が自動検出する）。`.pre-commit-config.yaml` は同じフックを
  ローカルで走らせる任意の手段で、`pre-commit install` を実行した環境でのみ効く。
- ansible-lint を playbook 適用前に実行

### Testing
- Terraform: `terraform validate`
- Ansible: `ansible-lint playbooks/site.yml`

## Development Environment

### Required Tools
- Terraform >= 1.5.0
- Ansible / ansible-lint（uv 経由、`.venv` 使用）
- Proxmox API トークン（`proxmox_api_token_id` / `proxmox_api_token_secret`）

### Common Commands
```bash
# Terraform 検証（Infisical 経由でシークレットを供給）
cd terraform
infisical run --token="$INFTOK" --projectId=<project-id> --env=prod -- terraform init
infisical run --token="$INFTOK" --projectId=<project-id> --env=prod -- terraform validate

# Ansible Lint（コレクションの依存は ansible/collections/requirements.yml がバージョン範囲で宣言する）
cd ansible
ansible-galaxy collection install -r collections/requirements.yml
ansible-lint playbooks/site.yml

# Playbook 適用（例: 単一コンポーネント。シークレット変数を解決するため Infisical 経由が必須）
# 接続鍵はインベントリのパス指定ではなく Infisical のキー ANSIBLE_SSH_PRIVATE_KEY から供給する。
# ssh-add は infisical run の子プロセス内で実行し、環境変数 ANSIBLE_SSH_PRIVATE_KEY を渡す。
infisical run --token="$INFTOK" --projectId=<project-id> --env=prod -- \
  bash -c 'ssh-add - <<< "$ANSIBLE_SSH_PRIVATE_KEY" && ansible-playbook playbooks/nas.yml'
```
`$INFTOK` の取得手順は本ファイルの「Infisical CLI の使い方」を参照。

## Edge / Public Routing

- Terraform の state は HCP Terraform に移行済み。
- `cloudflare_dns.tf` の `proxied` は `root` / `www` / `console` / `crafty` / `idp` が `true`、
  `mc` / `mail` / `appflowy` が `false`（grey-cloud）。
- `fickledev.com` / `www.fickledev.com` の配信元は Cloudflare Workers (`fickledev-portfolio`)。
  `terraform/cloudflare_workers.tf` が `cloudflare_workers_custom_domain` で両ホスト名を Worker へ
  向け、`cloudflare_dns.tf` の対応する `vps_hosts` エントリは無効化してある（同一ホスト名に
  custom domain とアドレスレコードは共存できない）。`vps_proxy` role はこの 2 ホスト名向けの
  vhost を持たず、`fickledev.com.conf.j2` は `*.fickledev.com` の SNI 不一致キャッチオール
  (403 応答) のみを持つ。
- 証明書供給は VPS 上の certbot + `certbot-dns-cloudflare`（ACME DNS-01）が `vps_proxy` role の
  管理下で行う。`fickledev.com` + `*.fickledev.com` のワイルドカード証明書 1 枚を、上記の
  キャッチオール vhost（127.0.0.1:8443、Cloudflare を迂回した偽装 SNI のスキャンが直接届くため
  公的に信頼される証明書が要る）と、`/etc/letsencrypt` を読み取り専用マウントする
  docker-mailserver（`SSL_TYPE: letsencrypt`）が共有する。更新は `systemd` の
  `certbot-renew.timer`（日次）。そのため **1 枚の更新失敗がメールの TLS まで巻き込む**。
  443/TCP の HAProxy は SNI パススルーで、この証明書を終端に使わない。Cloudflare Origin CA
  機構 (`vps_proxy_origin_ca_*`) は proxied ホスト名の Workers 移設により利用者を失い撤去済み。

## Tailscale

OPNSense が subnet router として `192.168.1.0/24`（DMZ）を advertise する。`192.168.99.0/24`（LAN）は
advertise 対象外。tailnet 経由の疎通は **2 つの設定の両方**が揃って初めて双方向に成立する。片方だけでは
方向によって通らない。OPNSense 自身への SSH（ポート 2222、`root`）もこの tailnet 経由で到達する。

**1. netstack の無効化（`/etc/rc.conf.local`）**

FreeBSD 版 `tailscaled` は既定で advertised subnet 宛のトラフィックを userspace netstack（gVisor）で
処理する。この経路は「LAN 内ホストが自発的に外部 tailnode へ接続し、その応答が LAN 側へ戻る」方向を
処理できず、応答パケットが消失する。`tailscaled` 起動時に
`Warning: Subnet routing and exit nodes only work with additional manual configuration on freebsd,
and is not currently officially supported.` と表示される通り、FreeBSD 上の subnet routing は公式非サポート。

`/etc/rc.conf.local` に `export TS_DEBUG_NETSTACK_SUBNETS=0` を置いてカーネル TUN forwarding へ
切り替えている。このファイルは OPNSense の Tailscale GUI 設定から自動生成される
`/etc/rc.conf.d/tailscaled`（ヘッダーに `DO NOT EDIT` とあり GUI 保存のたびに上書きされる）とは
独立しており、GUI 側の設定変更では消えない。rc.subr が `load_rc_config` の過程で source するため、
`daemon(8)` 経由で起動される `tailscaled` の実プロセス環境まで継承される（`procstat -e <pid>` で確認可能）。

**2. pf の pass ルール（Firewall > Rules > Tailscale）**

netstack を無効化するとカーネル forwarding になり、tailnet 側から入るパケットの送信元は相手ノードの
Tailscale IP（例 `100.109.6.7`）のまま転送される。OPNSense が自動生成する既存ルールは送信元が
`(tailscale0:network)` になっているが、**`tailscale0` の IPv4 は `/32` のため、これは OPNSense 自身の
`100.93.205.102` 1 エントリしか展開しない**（`pfctl -sr -vv` の `(tailscale0:network:1)` の `:1` が
展開数）。他ノード発のパケットは pass にも block にもマッチせず、デフォルト deny で破棄される。

そのため tailnet の CGNAT レンジを送信元に明示した pass ルールを別途置いている。

```
pass in quick on tailscale0 inet from 100.64.0.0/10 to 192.168.1.0/24 flags S/SA keep state
```

- 送信元は **`100.64.0.0/10`**（tailnet CGNAT 全域）。GUI の "Tailscale net" を選ぶと
  `(tailscale0:network)` になり上記の罠を踏む。`/16` では他ノードのアドレスを取りこぼす。
- `block drop in quick on tailscale0 ... to (self)` より**上**に配置する。宛先 `192.168.1.0/24` は
  OPNSense 自身の LAN GW `192.168.1.1` を含むため、この順序で self 宛も許可される。
- Protocol は `any`。表示上の `flags S/SA` は TCP にのみ適用される条件で、`proto` を明示していない
  ルールでは非 TCP パケットに対してスキップされるため、ICMP も通る。

## Host Access

接続は作業環境の ED25519 鍵で行う。接続ユーザーはホストの種別で分かれる。

| ホスト | IP | 接続ユーザー | 到達性 |
|---|---|---|---|
| n100 / hp-z440 / akishima（Proxmox ノード） | 192.168.1.3 / 192.168.1.2 / 192.168.1.4 | `root` | 可 |
| nas / k3s-server / k3s-agent-minipc / k3s-agent-z440 / k3s-agent-akishima | 192.168.1.201 / .150 / .151 / .152 / .153 | `tochi` | 可 |
| vps | 100.109.6.7（tailnet） | `trvlr` | 可 |
| pbs（LXC 202） | 192.168.1.202 | `root` | 可 |
| opnsense | 192.168.1.1（tailnet 経由。SSH は 2222） | `root` | 可 |

- `192.168.1.200` 番台はゲスト(VM / LXC)用。物理ホストには使わない。NAS は HPE MicroServer Gen10 の
  物理ホストへ移るため、移行後は 200 番台から外れる。Gen10 の OS は TrueNAS。
- 接続鍵はファイルパスで指定しない。`inventory.yml` の `target_hosts.vars` に鍵ファイルの参照は
  無く、`ANSIBLE_SSH_PRIVATE_KEY`（Infisical）を `infisical run` の子プロセス内で ssh-agent へ
  登録して使う（詳細は README の再現性確認コマンドを参照）。認可済み公開鍵の宣言的な配布は
  `ansible/roles/ssh_authorized_keys` が担い、`target_hosts` の全ホスト（pbs を含む）に
  対して単一の管理対象エントリを追加する。pbs の PVE 管理ブロック（Proxmox クラスタ管理用
  RSA 鍵）はこの role の管理対象から意図して除外している。
- `ansible.cfg` の `host_key_checking` は `True`。`ansible/playbooks/refresh_known_hosts.yml` が
  ローカルの `known_hosts` を実機の鍵で更新する専用機構として存在し、`ssh_authorized_keys.yml`
  の先頭で import される（`site.yml` は `ping` の直後にこれを import する）。`known_hosts` が
  古い実行環境では、対象 playbook の実行前に `ansible-playbook playbooks/refresh_known_hosts.yml`
  を単独実行する必要がある。

## Backup

PBS（Proxmox Backup Server、LXC 202）が3 ノード(n100・hp-z440・akishima)のバックアップ先として稼働している。

- データストアは TrueNAS の zvol `zfs-pool/pbs-datastore`（600G）を iSCSI で hp-z440 の
  `/mnt/pbs-datastore`（xfs、ラベル `pbs-store`）にマウントし、LXC 202 の `/mnt/zfs-pool-0` へ
  bind mount している。PVE 側ストレージ名は `pbs-zfs-pool`。LXC 202 は自動起動せず、
  TrueNAS の接続が揃った後に `pbs-ct-start.service` が起動する。
- vzdump ジョブのスケジュール・対象・保持世代の正は `host_vars/pbs/main.yml`
  （`pbs_backup_schedule` / `pbs_backup_targets` / `pbs_backup_keep_last`）で、実行基盤側
  （`/etc/pve/jobs.cfg`）はこの宣言から生成される。件数やホスト名を別の場所に写して二重管理しない。
- ゲスト単位ではなくディスク単位の除外が必要な対象は、`pbs_backup_targets` の各エントリの
  `backup_excluded_disks` で外す。Nextcloud・Garage の data_dir・宅内の退避先・NAS のデータは
  ゲスト内から iSCSI で接続しており、VM のディスクではないため vzdump の対象にならない。
- 明示的除外は `pbs_backup_excluded_targets` に理由付きで列挙する。mirakurun-epgstation は録画データと OS が単一ディスクを
  共有しており、録画データだけを `backup_excluded_disks` で外す手段が無いため、ゲストごと
  除外している（OS / 設定も保護されないことを受け入れている）。

### Nextcloud の退避

Nextcloud 35.0.2 は k3s 上（`gitops/apps/nextcloud`、`https://cloud.fickledev.com`）で稼働し、
データベースは CNPG。実体は TrueNAS の zvol `zfs-pool/vm-152-disk-1`（1000G、iSCSI の target `nextcloud`）で、k3s-agent-z440 の
`/var/lib/nextcloud` にマウントされる。

- 退避は restic で、宅内（TrueNAS の `zfs-backup` の zvol、k3s-agent-z440 の
  `/var/lib/nextcloud-backup`、物理ディスクは `sdb`）と宅外（Google Drive）の 2 か所へ書く。k3s の CronJob が毎晩 03:00 JST に実行する。
- k3s の Job の失敗を通知する仕組みは無い。
- 宅内の退避先の使用率は Beszel（`k3s-agent-z440` の追加ファイルシステム）で見え、既存の `Disk`
  アラート（85%、10 分）の判定対象に入る。

## Storage

- 物理ディスクは n100 に SSD 1 本、hp-z440 に SSD 1 本、akishima に HDD 1 本（OS と
  `local-lvm`（`pve/data`））+ NVMe 1 本（`nvme-thin`）。**冗長性は無い**
  （mirror / raidz / mdadm のいずれも無い）。TrueNAS の `zfs-pool`・`zfs-backup` も単一 vdev。
- SMART は全台 PASSED、代替・保留セクタとも 0。ZFS の scrub は直近でエラー 0。
- LVM-thin プールは overcommit していない（割当率は n100・hp-z440 とも 65〜70%、metadata は 1.5% 前後。
  akishima は k3s-agent-akishima（VM 153、`nvme-thin`）のみで 64G を割り当てている）。
- スナップショットは全ノード・全ゲストで 0 件。参照されていない孤児ボリュームも無い。
- TrueNAS（HPE MicroServer Gen10、`192.168.1.10`、ストレージ側 `172.16.0.10`・MTU 9000）が
  プール `zfs-pool`（HDD `sdc`、ST4000VN006、3.62T、単一 vdev）を持つ。zvol を iSCSI で消費者へ出す（target 名: zvol、サイズ、接続元）:
  `nextcloud`: `vm-152-disk-1`、1000G、k3s-agent-z440。`garage-data`: `vm-152-disk-0`、200G、k3s-agent-z440、
  日次スナップショット 7 世代。`nas-data`: `vm-201-disk-0`、1000G、nas。`pbs-datastore`: `pbs-datastore`、600G、hp-z440。
- hp-z440 の `sda`（SSD、931.5G）は `local-lvm` のみに使う。thin プール `data` の使用率は
  約 41% で、SSD 上に新規 thin LV を切る余地がある。
- TrueNAS の `sdb`（HDD、1.8T）は単一ディスクのプール `zfs-backup`。zvol `zfs-backup/vm-152-disk-0`（1600G、target `nextcloud-backup`）を
  iSCSI で k3s-agent-z440 に出し、`/var/lib/nextcloud-backup`（xfs）にマウントする。Nextcloud の宅内の
  退避先（restic リポジトリ）で、Nextcloud のデータ（`zfs-pool`）とは別の物理ディスク。
- n100 は SSD 単体構成。HDD も ZFS プールも無い。
- 全 VM の disk は `discard=on`。ゲスト内で解放した領域は thin プールへ返る。
- `local-lvm:vm-107-disk-1` は VM 110 の起動ディスクとして**稼働中**。存在しない VM 107 由来の
  名前が残っているだけで孤児ではない。
- Garage の実体は k3s ノードの起動用ディスク上にあり、CNPG の継続的な退避先でもある。
  索引と実体の分離、および起動用ディスクからの分離が未了。

### 記憶装置の役割別の使い分け

置き場所はアプリケーション単位ではなく**役割単位**で決める。

| 役割 | 置き場所 | 理由 |
| --- | --- | --- |
| 索引・メタデータ・データベース | SSD | 不規則な小さい読み書きが主で、遅延が体感に直結する |
| 添付・画像・バックアップ・メールボックスの実体 | HDD | 逐次的な書き込みが主で、遅延の影響を受けない |

書き込み量の多い保存先を SSD に置かない。摩耗するのは SSD であり、HDD に書き込み回数の
上限は無い。バックアップやオブジェクト記憶のような書き込み主体の負荷は HDD に置く。

索引と実体を分離できる実装は分離する。Garage は `metadata_dir` と `data_dir`、Dovecot は
索引の格納先を、それぞれ別のパスに指定できる。

継続的な退避の保存先を、退避が守ろうとしている対象と同一の記憶装置に置かない。

## Proxmox Guests

`terraform/locals.tf` に定義があるのは k3s 4 台（150/151/152/153）、nas（201）、pbs（202）。
**以下は実機に存在するが Terraform 管理外**で、実機と定義の対応が付いていない。

| ノード | 種別 | ID | 名前 |
|---|---|---|---|
| n100 | VM | 9000 | debian-12-template（停止） |
| hp-z440 | VM | 108 | windows（停止、OS ディスクの定義が無い） |
| hp-z440 | VM | 110 | tv |
| hp-z440 | VM | 9001 | debian-12-template（停止） |
| akishima | VM | 9002 | debian-12-template（停止） |

## Cluster Management

クラスタ全体に対する無制限の管理操作（任意リソースの参照・手動介入）は kubeconfig と端末
クライアント（`kubectl` 等）に限る。kubeconfig は `~/.kube/config`（コンテキスト `default`）。
クラスタ全体を素通しにするブラウザ管理 UI（Kubernetes Dashboard の類）は置かない。

例外は ArgoCD の Web UI で、これは GitOps の同期状態に閲覧・操作範囲が限られる。
`argocd.fickledev.com` を cloudflared トンネル経由で Traefik の IngressRoute
（`ansible/roles/argocd/templates/argocd-ingressroute.yaml.j2`）が受け、認証は Kanidm への OIDC
直結、認可は `argocd-rbac-cm` の `policy.csv` によるグループ→ロールの写像
（`argocd_admins` → `role:admin`、`argocd_viewers` → `role:readonly`、`policy.default` は空）。
UI と CLI（`argocd login --sso`）は単一の公開クライアントを共有する。

```bash
kubectl get nodes
kubectl get applications -n argocd
```

この一本化の対象は**クラスタの管理操作の手段そのもの**であり、**ブラウザから提供される開発
ワークスペース**（クラウド IDE・ブラウザ内ターミナル等）を対象に含めない。そのようなワークスペース
上で kubeconfig と端末クライアントを使って操作すること自体は、この規約の対象外であり禁止しない。
両者を区別しないまま読むと、ブラウザのみで統合開発環境と端末を提供する構成が規約違反として
誤読されうる。

Proxmox クラスタ `cluster0`（n100・hp-z440・akishima の 3 ノード）の corosync は 2 リンク構成。
link0 は 192.168.1.0/24（`knet_link_priority` 10）、link1 は 172.16.0.0/16（同 20、優先）。
ノードの 172.16 側アドレスは hp-z440 が 172.16.0.2、n100 が 172.16.0.3、akishima が 172.16.0.4（vmbr1、MTU 9000）。

## Key Technical Decisions

- Terraform と Ansible の責務を厳密分離（リソース作成 vs 構成適用）し、変更の影響範囲を限定
- VM/LXC 定義は `for_each` + `locals` でホスト差分をデータ化し、モジュール本体は共通化
- ネットワーク層を Public/Edge/DMZ/LAN/Console に分離し、境界ごとにアクセス制御を設計

---
_Document standards and patterns, not every dependency_
