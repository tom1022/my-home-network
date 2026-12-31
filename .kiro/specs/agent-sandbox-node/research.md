# ギャップ分析: agent-sandbox-node

対象は `requirements.md`（要件 8 本・受入基準 40 件、未承認）。要件が未承認のため、ここでの指摘は要件の見直しにも使う前提で書く。最終的な方式の決定は設計段階で行う。リポジトリは origin/main（996488a）、実機は 2026-12-31 15:24 JST 頃の 1 時点の実測に基づく。

## 1. 分析の要約

- **範囲**は「hp-z440 上のサンドボックス VM + 隔離 + 到達手段 + 運用組み込み」で、既存の Terraform / Ansible / Beszel / PBS の型に載る。
- **要件の前提が現状とずれている。** OPNsense の規則は `opnsense-iac`（implemented）が宣言・適用しており「運用者の手作業」ではない。DMZ（`192.168.1.0/24`）の L2 には Proxmox ノード・PBS・TrueNAS（NAS の移行先）・Samba AD DC・k3s が同居し、OPNsense の規則では DMZ 内の管理面への到達（要件 2.3）を止められない。認証は要件 3.2 が Kanidm を指定するが、Kanidm は spec `keycloak-oidc` で撤去される計画である。
- **hp-z440 の空きは、前提の移行・削除の後も試算より小さい。** 実測では VM 152 が割当 16 GiB をすべて常駐させており、PBS（LXC 202）の実使用は約 0.1 GiB、VM 108 は停止中である。PBS の移行と VM 108 の削除で増えるのは割当の余地で、実メモリはほとんど増えない。サンドボックスに充てられる実メモリは約 7.8 GiB（試算）。ディスクは `local-lvm` の使用率が 85.7% で、空きは約 113 GiB。NAS の移行用の一時 LV `truenas-move-tmp`（400G、約 370 GiB 使用）が残っている。
- **主要な技術課題**は、同一セグメント内の遮断をどこで担うか（Proxmox のゲスト firewall か、別 VLAN か）、約 7.8 GiB（試算）のメモリでサンドボックスと移行対象が収まるか、Infisical に経路単位の最小権限の前例が無いことの 3 つである。DMZ から tailnet へは到達でき、DMZ の全ホストが OPNsense の tailnet の身元を共有するため、tailnet 側の ACL ではサンドボックスだけを絞れない。
- **開発系ワークロードの移行（要件 6）は構造的に難しい。** devplatform は k8s の operator で、Hermes は kube-apiserver（`workspaces` CRD・`pods/exec`）に依存する。サンドボックスへ移すには、サンドボックス内に k8s を立てるか、本番クラスタの資格情報をサンドボックスに置くかのどちらかになり、後者は要件 2.2 と衝突する。前者は試算上のメモリに収まらない可能性が高い。
- **方向**: Option C（既存の型を拡張しつつ、サンドボックス用の role と firewall の宣言を新設する）が自然。全体の規模は XL、リスクは High。

## 2. 現状の資産と慣習

### 2.1 Proxmox ノードとゲストの宣言

- cluster0 は n100・hp-z440・akishima の 3 ノード（quorate、実測）。Proxmox VE 9.3.1、カーネル 7.0.14-36-pve（hp-z440、実測）。サンドボックスのためのノード追加は無い。
- **hp-z440 の宣言**（既存ノード）
  - `ansible/inventory/inventory.yml` の `target_hosts` と `proxmox_nodes`、`ansible/inventory/group_vars/console/main.yml` の `beszel_systems`、`ansible/playbooks/host_health.yml` の閾値監視の対象に既に含まれる。サンドボックス VM のゲスト側の監視対象の追加は別に要る
  - `terraform/terraform.tfvars` の `vm_template_ids` にノードごとのテンプレート ID（9000 番台）がある。hp-z440 には停止中のテンプレート VM 9001 がある
  - `ansible/inventory/host_vars/hp-z440/main.yml` が iSCSI の initiator（PBS のデータストア）と LXC 202 の起動用の `pbs-ct-start.service` を宣言する
- **ゲストの宣言**: `terraform/locals.tf` の `local.vms` に 1 エントリ足し、`terraform/modules/vm` を `for_each` で呼ぶ。VM の NIC は `bridge0`（vmbr0、DMZ）が必須で、`bridge1`（vmbr1、ストレージ網 `172.16.0.0/16`）は `ip1` を与えたときだけ付く。**VLAN タグと NIC 単位の firewall の引数を持たない。** コンテナ側のモジュールだけが `network_interface_firewall` を持つ。
- `terraform/locals.tf` の定義は k3s 4 台（150〜153）と pbs（202）。宣言外のゲストが残っている（steering の Proxmox Guests 節。hp-z440 の VM 110 tv・VM 108 windows も Terraform 管理外）。サンドボックスは宣言外の状態を作らない前提で設計する必要がある。

### 2.2 hp-z440 の資源（実測と試算）

実測（2026-12-31 15:24 JST 頃）:

- ハード: Xeon E5-2680 v4（14C/28T）、メモリ 32002 MiB、SSD `sda`（931.5G）1 本。HDD は無い（`sdc`・`sdb` は TrueNAS へ移設済み）。`sdb`（600G）は TrueNAS の iSCSI のディスク（PBS のデータストア）。NIC は nic4 → vmbr0（DMZ）、nic0 → vmbr1（ストレージ網）。vmbr0 は VLAN aware ではない
- ゲスト:

| ID | 名前 | 状態 | 割当 | 実使用 |
|---|---|---|---|---|
| VM 152 | k3s-agent-z440 | 稼働 | 8 vCPU / 16384 MiB（balloon 0） | RSS 約 16003 MiB |
| VM 110 | tv | 稼働 | 4 vCPU / 4096 MiB（Terraform 管理外） | RSS 約 2302 MiB |
| LXC 202 | pbs | 稼働 | 4 cores / 8192 MiB（自動起動なし、`pbs-ct-start.service` が起動） | 約 97 MiB |
| VM 108 | windows | 停止 | 4 vCPU / 8192 MiB（GPU パススルー） | 0 |
| VM 9001 | テンプレート | 停止 | — | — |

- メモリ: used 22138 MiB / available 9863 MiB / buff/cache 3614 MiB、swap 使用 683 MiB。ゲスト以外（Proxmox ホスト自身）の消費は約 3.7 GiB。load average 0.34
- `local-lvm`（thin pool `data`、794.3G）の使用率 85.74%、空き約 113 GiB。主な使用者:
  - `truenas-move-tmp`（400G、92.5%、約 370 GiB）。NAS の移行用の一時 LV で、spec `unified-identity-directory` のタスク 10.3 が「NAS の dataset の退避が別に用意されるまで残す」と定める
  - `vm-107-disk-1`（VM 110 の起動ディスク、128G、97%）
  - `vm-152-disk-0`（128G、57%）、`vm-152-disk-1`（50G）
  - VM 152 のスナップショット `pre-token-rotation-20260903`（disk-0・disk-1・cloudinit）。差分の保持量は上の合計との差から約 100 GiB（試算）
  - `vm-202-disk-0`（PBS の rootfs、64G、18%）
- PBS のデータストア `pbs-zfs-pool`: 599 GiB 中 414 GiB 使用

試算（仮の値）:

- NAS は移行済み。PBS（LXC 202 本体ごと）が TrueNAS へ移り、Windows VM 108 が削除された後に残るゲストは 152 と 110 の 2 台で、割当は 12 vCPU / 20 GiB。割当の余りはメモリ約 11.25 GiB・vCPU 16 スレッド。
- 実メモリは、32002 MiB から VM 152（16384 MiB）・VM 110（上限 4096 MiB）・ホスト自身（約 3.7 GiB）を引いて約 7.8 GiB。PBS の移行で増える実メモリは約 0.1 GiB、VM 108 の削除では増えない（停止中のため）。VM 108 の削除は、GPU パススルーの起動でメモリ 8 GiB が固定される経路を無くす点で効く。
- ディスクは、一時 LV が消えれば空きは約 483 GiB、VM 152 のスナップショットも消えれば約 580 GiB（試算）。一時 LV が残る間の空きは約 113 GiB。thin pool の使用率を監視・通知する宣言はリポジトリに無い（Beszel の `Disk` アラートはファイルシステムが対象）。
- サンドボックスの vCPU・メモリ・ディスクの値は未決。

### 2.3 ネットワークと境界

- セグメント: DMZ `192.168.1.0/24`（opt4）、LAN `192.168.99.0/24`、Private `192.168.20.0/24`（opt2）、Console `192.168.10.0/24`（opt3）、IoT `192.168.40.0/24`（opt6）、Tailscale（opt7）。ストレージ網 `172.16.0.0/16`（vmbr1、MTU 9000、OPNsense を経由しない）。
- **DMZ の L2 に同居する管理面**（hp-z440 の vmbr0 の近隣表と宣言から）:

| 宛先 | アドレス | 主な口 |
|---|---|---|
| OPNsense | 192.168.1.1 | 管理 UI、SSH 2222、NUT 3493 |
| Proxmox ノード | 192.168.1.2〜.4 | 8006、22 |
| TrueNAS（HPE MicroServer Gen10） | 192.168.1.10（br0、ストレージ側 172.16.0.10） | 管理 UI、SSH、SMB、NFS |
| Samba AD DC（TrueNAS 上の VM dc1） | 192.168.1.20 | LDAP(S)・Kerberos・SMB |
| VM 110 tv | 192.168.1.11 | — |
| k3s | 192.168.1.150〜.153 | kube-apiserver 等 |
| PBS（LXC 202） | 192.168.1.202（ストレージ側 172.16.0.202） | 8007 |

- サンドボックスを hp-z440 の vmbr0 に置くと、上の宛先と同じ L2 になり、DMZ 内の通信は OPNsense を経由しない。
- **ストレージ網**: TrueNAS の iSCSI の target は initiator の IQN と接続元の `/32` で絞られ、CHAP は無い（`terraform-truenas/iscsi.tf`）。NFS の共有も接続元のアドレスで絞る（`shares.tf`、`172.16.0.152`）。サンドボックスに vmbr1 の NIC を与えると、アドレスの詐称でこれらに届きうる。VM モジュールは `ip1` を空にすれば vmbr1 の NIC を付けない。
- **Proxmox の firewall**: datacenter で無効（`pve-firewall status` が disabled、`cluster.fw` 無し）。VM 110・108 の NIC は `firewall=1` だが、datacenter が無効のため効いていない。VM 152 は `firewall=0`。
- OPNsense の規則（`group_vars/opnsense/main.yml` の `opnsense_filter_rules`、`opnsense-iac` が宣言・適用）:
  - DMZ → Console・Private は block、DMZ → self は DNS・NTP のみ pass（UPS の secondaries と VM 152 から OPNsense の NUT 3493 への pass を追加で持つ）、DMZ → `!RFC1918` は pass、その後 DMZ → any を block、sequence 16 で DMZ → any via Tailscale gw を pass
  - Tailscale → DMZ は pass（`100.64.0.0/10 → 192.168.1.0/24`）。tailnet の全ノードから DMZ 内のサンドボックスへ到達できる
- **DMZ → tailnet は通る**（実測: hp-z440 から VPS の tailnet アドレスと作業機の tailnet アドレスへ ICMP が届き、console-pi の tailnet アドレスと Console の `192.168.10.100` へは届かない）。DMZ のホストは OPNsense の subnet router を経て tailnet に出るため、tailnet 側の ACL からはサンドボックスと他の DMZ ホストを区別できない。tailnet の ACL はリポジトリに宣言が無い。
- `opnsense-iac` の Non-Goals に「インタフェース・VLAN の割り当ての宣言化」が含まれる。新しい VLAN / セグメントを切る場合、その部分は手作業になる。
- OPNsense の外向きは Zenarmor を通る（Cloudflare の誤遮断の前例あり）。squid（`os-squid`）は導入済みで、DMZ（opt4）を含む各セグメントの 80/TCP を squid へ向ける DNAT の規則は宣言されているが無効。

### 2.4 開発系ワークロード（k3s）

| ワークロード | 定義 | 資源 | 依存 |
|---|---|---|---|
| code-server | `gitops/apps/code-server`（Kustomize） | 2 コンテナ × requests/limits 2Gi（「仮値」の注記）、PVC 20Gi | Traefik の `forward-auth-chain`（Kanidm）。`vscode-tunnel` は Microsoft dev tunnels 経由で GitHub 認証 |
| devplatform | `gitops/apps/devplatform`（Helm、上流 chart 0.1.11） | controller・gateway（replicas 0）、ワークスペースは `k3s-agent-z440` に固定 | k8s の CRD・CNPG（`devplatform-db`）・Garage・Infisical Operator・tailscale-operator。ArgoCD は手動同期 |
| hermes-agent | `gitops/apps/hermes-agent`（Helm） | requests 1Gi / limits 3Gi、PVC 20Gi | `devplatform.fickledev.com` の CRD と `pods/exec` への RBAC、Anthropic API（`claude-sonnet-5-5`）、Discord/Slack bot。スキル（`skills/devplatform-*`）で dispatch・notify・recovery を担う |

- devplatform は既に「ブランチ単位の隔離ワークスペース」「人間とエージェントの共同駆動と排他」「作業内容のノード外退避」「Hermes からのディスパッチと通知」を持つ。要件 3・4 の一部と機能が重なる。
- `gitops/apps/devplatform`（`gitCredential.protectedRepositories`）と `hermes-agent`（`gitea.baseUrl`）は Gitea（`192.168.1.200`）を参照したまま。作業機から `192.168.1.200` の 80/TCP・22/TCP に応答は無い（実測）。`gitops-monorepo-gitea-retirement` は implemented。

### 2.5 認証

- 現在の IdP は Kanidm（k3s）。`terraform-kanidm/` がグループと OAuth2 クライアントを宣言する（`dev_platform_workspace_access`、`forward_auth_access`、`console_access` 等）。人間の所属は宣言しない。
- **IdP の置き換えが進行中。** spec `unified-identity-directory`（implementation）が Samba AD DC（TrueNAS 上の VM、`192.168.1.20`）をアカウントの源とし、NAS（TrueNAS）の SMB・SSH とメール基盤は Samba AD へ移った。spec `keycloak-oidc`（initialized）が Keycloak による OIDC と Passkey、Web の連携先の移し替え、Kanidm の撤去を扱う。それまで Web の OIDC は Kanidm のまま。
- ブラウザの到達手段の型は 3 つある。
  1. Traefik の `forward-auth-chain`（oauth2-proxy → Kanidm）。code-server・Home Assistant・Garage が使う
  2. Cloudflare Access（Kanidm を OIDC IdP として登録）+ cloudflared。console-pi が使う（`cloudflared_tunnel` 等の role）
  3. OIDC 直結（ArgoCD、devplatform gateway）
- `kanidm_unixd` role は残っているが、使っていた NAS（VM 201）は撤去済み。Linux ホストへの Samba AD のアカウントでの SSH ログインは TrueNAS だけ。

### 2.6 秘匿値（Infisical）

- 環境は `prod` 単一、全アプリが `secretPath: "/"` を参照する。**フォルダや machine identity を経路単位で分けた前例は無い。**
- k8s 以外のホストへは、作業機の `infisical run` で Ansible が値を受け、ホスト上の env ファイル（0600）へ書く型（`systemd_failure_notify`、`cloudflared_tunnel`、`web_terminal`、`samba_ad_dc` の PBS のトークン）。ホスト自身が Infisical から実行時に取りに行く型は無い。

### 2.7 監視・通知・バックアップ

- Beszel の hub は console-pi（Console）。hub が各 agent（45876/TCP）へ接続する向きなので、サンドボックスから Console への到達は要らない。`beszel_systems` が唯一の正。
- **通知の宛先**: Beszel の hub・Gatus・`systemd_failure_notify`（`OnFailure=notify-failure@%n`）は、いずれも Infisical の `HOMELAB_DISCORD_WEBHOOK_URL`（自宅基盤用の Discord webhook）へ送る。`notify-failure` は失敗が続く間は初回の 1 回だけ送る。TrueNAS のアラートだけは `TF_VAR_truenas_alert_webhook_url`（`PORTFOLIO_DISCORD_WEBHOOK_URL` の参照、`terraform-truenas/README.md`）へ送る。
- `backup-durability-and-alerting` は要件のみ・未承認。要件 4 が通知経路の単一化を定め、4.4 は「対話的な連絡手段への逐次の送信を用いない」とする。実際の宛先は Discord に揃っており、4.4 との整合は同 spec 側で未決。
- PBS は `host_vars/pbs/main.yml` の `pbs_backup_targets` が正。ディスク単位の除外（`backup_excluded_disks`）がある。VM なら追加で対象にでき、取得はホスト側の vzdump が行うため、サンドボックスから PBS への到達は要らない。PBS 本体は LXC 202 として hp-z440 に残り、データストアは TrueNAS の zvol を iSCSI で受けている。PBS 本体の TrueNAS への移行を扱う spec はまだ無い。
- ゲスト内から PBS へ直接送る前例として、Samba AD DC が専用トークン（`DatastoreBackup` のみ）で host 型の退避を日次で送る（`samba_ad_dc` role）。この型はゲストから PBS への到達を要する。
- **UPS**: hp-z440 は UPS の secondary（`ups_secondaries`）。停電ではノードの停止で `pve-guests.service` の stopall がゲストを止め（各ゲストの timeout は既定 180 秒）、復電後は全台が自動で起動する（spec `ups-graceful-shutdown`）。

### 2.8 GitHub と取り込み

- 本リポジトリは GitHub public。CLAUDE.md の運用は main への直接 push。ブランチ保護・ruleset はリポジトリ内に宣言が無い（GitHub 側の設定）。CI は `ci.yml`（ruff / pytest / manifests）と `secret-scan.yml`（gitleaks）。

## 3. 要件と資産の対応

凡例: **Missing** = 資産が無い、**Unknown** = 調査が要る、**Constraint** = 既存の構造が制約になる。

| 要件 | 既存資産 | ギャップ |
|---|---|---|
| 1.1 宣言から再構築 | `local.vms` + `modules/vm`、Ansible role の型 | **Missing**: サンドボックスの role（パッケージ・コンテナ実行環境・常駐の定義）と、再構築の手順書（`docs/disaster-recovery-postgres.md` の型） |
| 1.2 内部で完結 | なし | **Missing**: コンテナ実行環境（Docker / Podman 等）の導入 role |
| 1.3 失われるもの・残るものの列挙 | PBS のディスク単位の除外の型 | **Missing**: 永続と使い捨ての区分（ディスク分割の設計） |
| 1.4 資源配分の宣言 | `local.vms` の `cores` / `mem` / `disk` | なし（既存の型で足りる） |
| 1.5 作業状態をバージョン管理下に | なし | **Missing**: 作業リポジトリと push 先、資格情報 |
| 2.1 DMZ に置き LAN・Console へ到達不可 | OPNsense の DMZ → Console・Private の block（実測で Console へ届かない）。LAN は DMZ → any の block で落ちる | **Constraint**: DMZ 内に管理面が同居（2.3 と連動）。LAN の遮断は個別規則でなく既定の block に依存 |
| 2.2 本番の資格情報を持たない | なし | **Constraint**: Infisical に経路単位の最小権限の前例が無い。Hermes を移すと kube-apiserver の資格情報が要る |
| 2.3 管理面へ到達不可 | なし | **Constraint**: 同一 L2 のため OPNsense で止まらない。対象は Proxmox 3 ノード（8006・22）、OPNsense、PBS（8007）、TrueNAS（管理 UI・SSH・SMB・NFS）、Samba AD DC。Proxmox のゲスト firewall（datacenter は無効のまま）か別 VLAN が要る。VM モジュールに firewall・VLAN の引数が無い。ストレージ網（vmbr1）の NIC は付けないことで避けられる |
| 2.4 到達先の列挙と宣言 | `opnsense_filter_rules`（宣言化済み） | **Missing**: サンドボックスの宛先の宣言。**Unknown**: FQDN 単位の許可の手段（OPNsense の FQDN エイリアス / squid）。**Constraint**: 同一 L2 の宛先は OPNsense で止まらない。tailnet 宛ては OPNsense の身元で出るため tailnet の ACL で区別できず、作業機の tailnet アドレスにも届く（実測） |
| 2.5 インターネット到達 | DMZ → `!RFC1918` の pass | 方針は設計で決める（要件どおり） |
| 2.6 VM ごと停止して影響なし | Proxmox からの VM 停止（既存の運用） | **Constraint**: 同居の 152・110 と CPU・メモリ・SSD の I/O を共有する。停止自体はノードの quorum に影響しないが、暴走中の資源競合を停止前にどう抑えるかは未定 |
| 2.7 内部の特権を許す | なし | 方式次第（VM なら制約なし） |
| 3.1 ブラウザでファイルと差分 | code-server（k3s）、ttyd | **Missing**: サンドボックス上の Web IDE / 差分ビュー |
| 3.2 Kanidm 認証と利用者の列挙 | 2.5 の 3 型、`terraform-kanidm` のグループ | **Missing**: 専用グループ・クライアント。**Constraint**: Kanidm は `keycloak-oidc` で撤去予定。型 1 は k3s の Traefik を経由する（k3s 停止時に到達できない）、型 2 はサンドボックスに tunnel token を置く |
| 3.3 作業単位の差分と取り込み | devplatform の機構（k3s 内） | **Missing**: 取り込みを運用者の操作に限る仕組み。**Constraint**: 運用者は main へ直接 push する運用で、エージェント側だけ止める保護が無い |
| 3.4 主体ごとの作業領域 | devplatform（k3s 内） | **Missing**: サンドボックス内の分離（worktree / ユーザー / コンテナ） |
| 3.5 エージェントに依存しない停止 | なし | **Missing**: プロセス管理（systemd の unit 単位の停止等）、最終手段としての Proxmox からの VM 停止 |
| 4.1 常駐実行 | なし | **Missing**: 常駐の仕組み（systemd / tmux 等）。停電後の自動起動（UPS の復電で全台起動）からの再開も含む |
| 4.2 タスクの投入・順序・完了 | devplatform の TaskRequest CRD（k3s 内） | **Missing**: サンドボックス側のキュー |
| 4.3 時間と予算の上限 | なし | **Unknown**: API の使用量・上限を取得・強制する手段（プロバイダごと） |
| 4.4 詰まったら止めて知らせる | Hermes の `devplatform-notify` スキル、`HOMELAB_DISCORD_WEBHOOK_URL` | **Missing**: エージェント非依存の通知の口 |
| 4.5 チェックポイント | なし | **Missing**: 規約と保存先（git の commit / ブランチ） |
| 4.6 承認を要する操作の列挙 | なし | **Missing**: 列挙と強制（資格情報を持たせないことで担うか） |
| 4.7 実行記録 | なし | **Missing**: 記録の形式と保存先 |
| 5.1 エージェントごとの到達手段と失効 | `ssh_authorized_keys` role（単一エントリ） | **Missing**: エージェント単位の鍵・アカウント。**Unknown**: Muse の到達形態（クラウドから入るのか） |
| 5.2 記憶と手順の正本を VCS に | `.kiro/` と CLAUDE.md の運用 | **Missing**: サンドボックスの作業リポジトリでの規約 |
| 5.3 別エージェントへの引き継ぎ | なし | 5.2・4.5 に従属 |
| 5.4 定期実行の宣言 | systemd timer の前例（`certbot-renew`、`samba-ad-backup` 等） | **Missing**: サンドボックスの定期実行の宣言 |
| 5.5 失効するクレジットの優先消費 | なし | **Unknown**: クレジットの適用範囲（API キー・Claude Code・Gemini CLI のどれに効くか）と使用量の取得手段 |
| 5.6 無料枠に依存しない | Hermes は Anthropic API の従量課金 | 方針の記録のみ |
| 6.1 移行対象と順序 | 2.4 の表 | **Constraint**: devplatform と Hermes は k8s に依存。code-server は単独で移せる |
| 6.2 移行前後の実測 | なし（k3s のメトリクス基盤は無い。Beszel はノード単位） | **Missing**: 測り方（Beszel のノード資源 / `kubectl top`）。hp-z440 ではサンドボックスと k3s agent（VM 152）が同じノード資源を共有し、VM 152 は割当 16 GiB を常駐させているため、ノード単位・VM 単位の値では移行の効果を切り分けられない |
| 6.3 k3s agent と共有しない | `k3s_agent` グループに足さない | **Constraint**: VM 152 は同じ hp-z440 上にあり、物理資源はホストで共有される。「分け合わない」を VM 単位の割当と予約で担うかは設計で決める（調査項目 3） |
| 6.4 収まらない場合の判断記録 | なし | 実メモリ約 7.8 GiB（試算）から見て、code-server（2Gi × 2）とエージェント・コンテナを載せると記録が要る可能性が高い |
| 7.1 ノード固有の前提を最小に | `local.vms` の `node` 指定、ノード固有のストレージ宣言 | **Constraint**: テンプレート ID・ストレージ名・NIC 名がノードに紐づく |
| 7.2 購入なしで成立 | — | **Constraint**: PBS の移行と Windows VM の削除の完了が前提。実メモリの空きは前提の完了でほとんど変わらず、ディスクの空きは一時 LV `truenas-move-tmp` の削除に左右される（調査項目 4） |
| 7.3 VM が壊れてもサンドボックスだけを失う | VM 単位の宣言 | 2.6 と同じ資源共有の制約。ホスト自体の故障は 152・110 と共倒れで、本要件の範囲外 |
| 8.1 Beszel の対象 | `beszel_systems`、`beszel_agent` role、hub の通知先 `HOMELAB_DISCORD_WEBHOOK_URL` | 追加のみ。**Constraint**: `backup-durability-and-alerting` が未承認で、通知経路の正が定まっていない |
| 8.2 PBS の対象と除外 | `pbs_backup_targets`、`backup_excluded_disks` | 追加のみ（永続とキャッシュのディスク分割が前提）。vzdump はホスト側で動き、PBS 本体の置き場が変わっても `pbs_backup_targets` への追加で済む。PBS 本体の移行の spec はまだ無い |
| 8.3 冪等 | 既存の Ansible / Terraform の慣習 | なし |

## 4. 外部依存の確認結果

- **Proxmox VE の firewall**（[公式 wiki](https://pve.proxmox.com/wiki/Firewall)）: NIC ごとの firewall フラグは「全体の有効化に加えて」必要。datacenter の firewall を有効にすると、全ホストへの通信が既定で遮断され、管理用（8006・22・VNC・移行）と corosync（UDP 5405–5412）、`local_network` だけが例外になる。`ipfilter`（IP の詐称防止）と `macfilter`（既定で有効）がある。**datacenter の有効化は既存 3 ノードのホスト通信（Beszel 45876、iSCSI、NUT、PBS 等）と、`firewall=1` を持つ VM 110・108 の NIC にも影響しうる。** 現状は datacenter で無効（実測）。

## 5. 実装方式の選択肢

### Option A: 既存の構成を拡張する

- サンドボックスは `local.vms` の 1 エントリ（`node` は hp-z440、`ip1` は与えない）。
- 到達手段は k3s の Traefik に外部 Service（サンドボックスの IP を指す）を置き、`forward-auth-chain` で Kanidm を通す。code-server を移すときも同じ Ingress を使い続けられる。
- 秘匿値は既存の「作業機の `infisical run` → Ansible が env ファイルへ書く」型で、サンドボックス用のキーを足す。
- 通知は `systemd_failure_notify` の型に載せる。

トレードオフ:
- ✅ 新しい型が最小。forward-auth の既存の経路をそのまま使える
- ✅ 変更の大半が既存ファイルへの追記で、レビューしやすい
- ❌ ブラウザの到達が k3s に依存する。k3s の余力を作る目的（要件 6）と逆向きの依存が残る。Kanidm の撤去時に IdP の付け替えが要る
- ❌ DMZ 内の管理面と同居ゲスト（152・110）への遮断（要件 2.3）は既存の資産では解けない。VM モジュールの拡張は避けられない

### Option B: サンドボックスを独立した構成として新設する

- サンドボックス用の Ansible role 群（実行環境・到達手段・常駐）を新設し、サンドボックス自身で完結させる。
- 到達手段はサンドボックス上の cloudflared + Cloudflare Access（OIDC の IdP）で、console-pi と同じ型を新しいホストに複製する。k3s に依存しない。
- 隔離はサンドボックス専用の VLAN を切り、OPNsense の規則で宛先を列挙する（VLAN の割り当ては手作業、規則は `opnsense-iac` の宣言に足す）。
- 秘匿値はサンドボックス専用の Infisical フォルダと machine identity を作り、サンドボックスが実行時に取りに行く。

トレードオフ:
- ✅ サンドボックスの VM 単位で作って壊せ、要件 7.3 の「サンドボックスだけを失う」が素直に成立する（ホスト資源の共有は別途 調査項目 3）
- ✅ 管理面と L2 を分けられ、要件 2.3・2.4 を OPNsense の宣言で担える。tailnet 宛ても専用セグメントを送信元として OPNsense の規則で絞れる
- ❌ VLAN の新設は `opnsense-iac` の対象外で手作業になる。スイッチ側の設定と、hp-z440 の vmbr0（nic4、VLAN aware でない）の tagged 運用への変更も要る。vmbr0 の変更は同居の 152・110 と hp-z440 自身の管理面に波及しうる
- ❌ Infisical のフォルダ・identity の分離は前例が無く、既存の全キーが `/` にある前提との整合を取る必要がある
- ❌ devplatform と機能が重なる部分（ワークスペース・セッション・ディスパッチ）を二重に持つ

### Option C: ハイブリッド

- **拡張する部分**: `local.vms` へのエントリ（vmbr1 の NIC なし）、`modules/vm` に NIC 単位の firewall と VLAN タグの引数を追加、`beszel_systems` / `pbs_backup_targets` / `host_health` への追加、IdP へのグループとクライアントの追加、`opnsense_filter_rules` への宛先の追加。
- **新設する部分**: サンドボックスの role（実行環境・常駐・到達手段）、DMZ 内の遮断（Proxmox のゲスト firewall の宣言。datacenter の有効化を含む）か専用 VLAN のどちらか、Infisical の専用の供給経路。
- **段階**:
  1. 前提の確認（PBS の TrueNAS への移行と Windows VM の削除の完了、一時 LV `truenas-move-tmp` の扱い、hp-z440 の空きの実測）
  2. サンドボックス VM・隔離・到達手段・監視・バックアップ（要件 1・2・3・7・8）
  3. code-server の移行と k3s の実測（要件 6 の一部）
  4. 常駐実行・上限・作業領域の分離・通知（要件 4・5）
  5. devplatform・Hermes の移行可否の判断と記録（要件 6.4）
- **ロールバック**: サンドボックスは VM 1 台で、VM を削除すれば既存の状態へ戻る。DMZ 内の遮断を Proxmox の firewall で担う場合、datacenter の有効化だけは既存の 3 ノードと VM 110・108 に波及するため、段階 2 の中で独立した切り替えとして扱う必要がある。

トレードオフ:
- ✅ 大半を既存の型で進め、新規の仕組みをセキュリティ境界と常駐実行に絞れる
- ✅ 段階ごとに止められる
- ❌ 段階 2 の隔離の方式（ゲスト firewall か VLAN か）を設計で先に決める必要がある
- ❌ 計画の量が多く、段階間の整合（通知経路・Infisical の方式・IdP の付け替え）を設計で固定しておく必要がある

## 6. 規模とリスク

- **規模: XL**（2 週間超）。VM は S〜M だが、隔離の方式の新設、Infisical の新しい供給経路、常駐実行と上限の新規構築が重なる。
- **リスク: High**。DMZ 内の管理面の遮断は既存ノードの firewall の有効化か VLAN の新設を伴う。同居の本番 k3s agent が割当メモリを常駐させており、サンドボックスの実メモリは約 7.8 GiB（試算）に限られる。

要件群ごとの内訳（試算上の目安）:

| 範囲 | 規模 | リスク | 理由 |
|---|---|---|---|
| サンドボックス VM と運用組み込み（1, 7, 8） | M | Medium | 既存の型に追加する。ディスクの空きが一時 LV の扱いに左右される |
| 隔離と到達範囲（2） | M | High | 同一 L2 の遮断の方式が新しく、既存ノードへ波及しうる。tailnet 宛ての絞り込みも新規 |
| 人間の介入（3） | M | Medium | 到達手段の型はあるが、取り込みの保護が無い。IdP の付け替えが控える |
| 常駐と上限、非依存（4, 5） | L | High | 予算の上限の強制手段がプロバイダ依存で未確認 |
| k3s の余力（6） | M | Medium | code-server は容易、devplatform・Hermes は k8s 依存でメモリにも収まらず見送りの可能性 |

## 7. 設計段階で要調査の項目

1. DMZ 内の管理面の遮断の方式。Proxmox の datacenter firewall を有効にしたときの既存 3 ノードへの影響（Beszel・iSCSI・NUT・PBS・corosync）と VM 110・108 の `firewall=1` の NIC への影響、`bpg/proxmox` での宣言の可否。別案の専用 VLAN の場合のスイッチ・OPNsense の作業量と、hp-z440 の vmbr0（nic4、VLAN aware でない）を tagged 運用へ変える影響。同一 vmbr0 上の VM 152・110・TrueNAS・DC と hp-z440 自身の管理面（8006・22）に対する遮断を、サンドボックス側の NIC の firewall だけで担えるか（要件 2.3、既存ゲストの構成変更は対象外）。
2. 宛先の列挙（要件 2.4）を FQDN 単位で担う手段（OPNsense の FQDN エイリアス、squid、サンドボックス内のプロキシ）と、Zenarmor の誤遮断との関係。tailnet 宛て（作業機・VPS 等）を許可・遮断する位置（OPNsense の規則か、サンドボックス側か）。
3. 同居する VM 152（balloon 0、割当を常駐）・VM 110 へ資源競合を波及させない方法。CPU・メモリの上限と予約、ホストの OOM、同一 SSD の I/O の取り合いを抑える手段と、暴走時に停止前から効く上限（要件 2.6・6.3・7.3）。
4. サンドボックス VM に割く vCPU・メモリ・ディスク。実メモリ約 7.8 GiB（試算）のもとで、code-server（2Gi × 2）・エージェント（Claude Code 等）・コンテナを載せたときの収まり。ディスクは一時 LV `truenas-move-tmp`（約 370 GiB）と VM 152 のスナップショット（差分約 100 GiB、試算）の扱いで空きが約 113〜580 GiB に変わる。一時 LV を消す条件（NAS の dataset の退避）の見通しと、永続とキャッシュのディスク分割。値は設計で決める。
5. Infisical でサンドボックス専用のフォルダと machine identity を分ける方法と、既存の `/` 前提の消費者への影響。
6. ブラウザの到達手段の IdP。Kanidm の撤去（`keycloak-oidc`）の前に作るなら Kanidm に作って付け替えるのか、Keycloak を待つのか。
7. Muse の到達形態（クラウドのサービスからサンドボックスへ入るのか、サンドボックス内で動くのか）と、その場合の認証・失効の手段。
8. Claude Max 付帯の API クレジットと Google AI Pro 付帯のクレジットの適用範囲（API キー・Claude Code・Gemini CLI のどれに効くか）、使用量・残高の取得手段、上限の強制手段（Anthropic Console の workspace の支出上限等）。
9. Claude Code をサンドボックスで常駐させる場合の認証方式（サブスクリプションか API キーか）と利用規約上の扱い。
10. エージェントが main へ push できず、運用者は直接 push を続けられる GitHub 側の設定（ruleset の bypass、エージェント用の fine-grained token / deploy key）。
11. devplatform と Hermes をサンドボックスへ移す場合の形（サンドボックス内の単一ノード k8s か、移さないか）。Hermes の kube-apiserver 依存と要件 2.2 の両立。
12. `gitops/apps/devplatform` と `hermes-agent` が参照する Gitea（`192.168.1.200`、作業機から応答なし）を、Hermes を移す場合に何へ付け替えるか。

## 8. 要件と現状の食い違い

1. **「OPNsense の設定適用は運用者の手作業」「ファイアウォール規則の宣言化そのもの」を対象外**（Boundary Context）: `opnsense-iac`（implemented）が規則を `group_vars/opnsense/main.yml` で宣言し Ansible で適用する。規則の追加は宣言への追記で済み、手作業の前提は現状と合わない。手作業で残るのはインタフェース・VLAN の割り当て。
2. **「DMZ に置かれる」と「管理面へ到達できない」**（要件 2.1 / 2.3）: DMZ の L2 に Proxmox ノード・PBS・TrueNAS・Samba AD DC・OPNsense が同居しており、OPNsense の規則では DMZ 内の到達を止められない。DMZ に置いたまま 2.3 を満たすにはホスト側の firewall が要り、別セグメントに置くなら 2.1 の文言の変更が要る。要件 2.3 の「NAS の管理・共有」は、現状では TrueNAS の管理 UI・SSH・SMB・NFS・iSCSI と、アカウントの源である Samba AD DC にあたる。
3. **「Proxmox の既存ゲストには読み取りを含め触れない」と要件 2.6 / 6.2**: Proxmox の firewall を datacenter で有効にする場合、既存ノードのホスト通信と VM 110・108 の NIC へ影響しうる。k3s の資源使用量の実測（6.2）は既存ゲスト（k3s の VM）の読み取りにあたる可能性がある。境界の文言の範囲（ゲストの構成変更の禁止か、読み取りも含むのか）の明確化が要る。
4. **「既存の監視（Beszel、PBS）に相乗り」「異常は既存の通知経路で」**（Introduction、要件 8.1）: PBS は監視・通知の機構ではない。既存の通知は Beszel・Gatus・`systemd_failure_notify` が `HOMELAB_DISCORD_WEBHOOK_URL` へ送る形に揃っているが、`backup-durability-and-alerting` は未承認で、その要件 4.4（対話的な連絡手段への逐次の送信を用いない）と Discord への送信の関係は定まっていない。
5. **「hp-z440 の資源は NAS と PBS の移行と Windows VM の削除で空く」**（Project Description）と要件 6.3・6.4: 実メモリで空くのは PBS の約 0.1 GiB だけで、VM 108 は停止中のため削除で実メモリは増えない。VM 152 が割当 16 GiB を常駐させており、サンドボックスの実メモリは約 7.8 GiB（試算）。ディスクは移行の一時 LV が残る間は空きが約 113 GiB。
6. **「devplatform のワークスペース機構の変更」を対象外としつつ devplatform をサンドボックスへ移す**（要件 6.1）: devplatform は k8s の operator で、移すには k8s ごと移す必要がある。k3s へのノード追加も対象外のため、移すとしたらサンドボックス内の別クラスタになり、実メモリ約 7.8 GiB（試算）と合わない可能性が高い。
7. **Hermes の移行と要件 2.2**: Hermes は kube-apiserver の資格情報（`workspaces` CRD・`pods/exec`）で devplatform を操作する。サンドボックスへ移して devplatform を k3s に残すと、本番クラスタの資格情報をサンドボックスに置くことになる。
8. **「認証は既存の Kanidm をそのまま用いる」**（Adjacent expectations、要件 3.2）: Kanidm は spec `keycloak-oidc` で撤去され、OIDC は Keycloak、アカウントの源は Samba AD に移る計画である。要件が特定の IdP の製品名に依存している。
