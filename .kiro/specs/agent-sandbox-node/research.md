# ギャップ分析: agent-sandbox-node

対象は `requirements.md`（要件 9 本・受入基準 56 件、未承認）。要件が未承認のため、ここでの指摘は要件の見直しにも使う前提で書く。最終的な方式の決定は設計段階で行う。

## 1. 分析の要約

- **範囲が 2 層に分かれる。** 要件 1〜8 は「hp-z440 上のサンドボックス VM + 隔離 + 到達手段 + 運用組み込み」で、既存の Terraform / Ansible / Beszel / PBS の型に載る。要件 9（Software Factory）は Alexa の受け口、チケットの状態機械、工程ごとの上限と通知を含み、既存資産がほぼ無い新規の仕組みである。
- **要件の前提が現状とずれている。** OPNsense の規則は `opnsense-iac` が宣言化を進めており「運用者の手作業」ではない。DMZ（`192.168.1.0/24`）には Proxmox ノード・PBS・NAS・k3s が同居しており、OPNsense の規則では DMZ 内の管理面への到達（要件 2.3）を止められない。サンドボックスを置く hp-z440 には本番の k3s agent（VM 152）と tv（VM 110）も同居し、隔離の単位はノードでなく VM とネットワークの境界になる。
- **主要な技術課題**は、同一セグメント内の遮断をどこで担うか（Proxmox のゲスト firewall か、別 VLAN か）、NAS・PBS の移行と Windows VM の削除の後に hp-z440 で空く資源（試算）でサンドボックスと同居ゲストが共存できるか、Infisical に経路単位の最小権限の前例が無いこと、Alexa の受け口に要るインターネットからの HTTPS 着信の 3 つである。
- **開発系ワークロードの移行（要件 6）は構造的に難しい。** devplatform は k8s の operator で、Hermes は kube-apiserver（`workspaces` CRD・`pods/exec`）に依存する。サンドボックスへ移すには、サンドボックス内に k8s を立てるか、本番クラスタの資格情報をサンドボックスに置くかのどちらかになり、後者は要件 2.2 と衝突する。
- **方向**: 要件 1〜8 は Option C（既存の型を拡張しつつ、サンドボックス用の role と firewall の宣言を新設する）が自然。要件 9 は段階を分け、まず受け口を除いたライン（チケット・worktree・検証・通知）をサンドボックス内に作り、Alexa の受け口は経路の調査を済ませてから載せる構成が考えられる。全体の規模は XL、リスクは High。要件 1〜8 の前提として NAS・PBS の TrueNAS への移行と Windows VM の削除の完了があり、完了前の hp-z440 の空きは試算より小さい。

## 2. 現状の資産と慣習

### 2.1 Proxmox ノードとゲストの宣言

- **hp-z440 の宣言**（既存ノード）
  - `ansible/inventory/inventory.yml` の `target_hosts` と `proxmox_nodes`、`ansible/inventory/group_vars/console/main.yml` の `beszel_systems`、`ansible/playbooks/host_health.yml` の閾値監視の対象に既に含まれる。サンドボックス VM のゲスト側の監視対象の追加は別に要る
  - `terraform/terraform.tfvars` の `vm_template_ids` にノードごとのテンプレート ID（9000 番台）がある。hp-z440 には停止中のテンプレート VM 9001 がある
  - ストレージは `local-lvm`（SSD、794.3G）。ノード固有のストレージ登録は `terraform/main.tf`、VG / thin pool 自体は Ansible の play が作る
- **cluster0 は n100・hp-z440・akishima の 3 ノードのまま変わらない。** 2026-12-22 の実測では 3 ノードとも quorum_votes 1、Expected 3、Quorum 2、`two_node` / `wait_for_all` の記述なし、HA リソース 0 件。corosync は 2 リンク（link0 `192.168.1.0/24`、link1 `172.16.0.0/16`、vmbr1、MTU 9000）。分断時の挙動と復旧の手順書は無い。
- **ゲストの宣言**: `terraform/locals.tf` の `local.vms` に 1 エントリ足し、`terraform/modules/vm` を `for_each` で呼ぶ。VM の NIC は `bridge0`（DMZ）と `bridge1`（172.16）の固定 2 本で、**VLAN タグと NIC 単位の firewall の引数を持たない。** コンテナ側のモジュールだけが `network_interface_firewall` を持つ。
- 宣言外のゲストが残っている（steering の Proxmox Guests 節。hp-z440 の VM 110 tv も Terraform 管理外）。サンドボックスは宣言外の状態を作らない前提で設計する必要がある。

### 2.2 hp-z440 の資源（実測と試算）

2026-12-22 00:17 JST 頃の 1 時点の実測。

- ハード: Xeon E5-2680 v4（14C/28T）、メモリ 32002 MiB、SSD `local-lvm` 794.3G（空き約 479.5 GiB）。NIC は nic4 → vmbr0、nic0 → vmbr1（1GbE）
- 稼働中のゲスト: VM 152 k3s-agent-z440（8 vCPU / 16384 MiB、balloon 0）、VM 201 nas（4 vCPU / 4096 MiB）、LXC 202 pbs（4 cores / 8192 MiB）、VM 110 tv（4 vCPU / 4096 MiB、Terraform 管理外）。停止中: VM 108 windows（4 vCPU / 8192 MiB、GPU パススルー）、テンプレート 9001
- 実使用メモリ: used 16170 MiB / available 15832 MiB
- 試算（仮の値）: NAS と PBS（LXC 202 本体ごと）が TrueNAS（HPE MicroServer Gen10）へ移り、Windows VM 108 が削除された後に残るゲストは 152 と 110 の 2 台で、割当は 12 vCPU / 20 GiB。割当の余りはメモリ約 11 GiB・vCPU 16 スレッド、実使用の空きは約 16 GiB。ストレージは SSD の `local-lvm` のみ（HDD の sdc・sdb は Gen10 へ移設）。サンドボックスの vCPU・メモリ・ディスクの値は未決。

### 2.3 ネットワークと境界

- セグメント: DMZ `192.168.1.0/24`（opt4）、LAN `192.168.99.0/24`、Private `192.168.20.0/24`（opt2）、Console `192.168.10.0/24`（opt3）、IoT `192.168.40.0/24`（opt6）、Tailscale（opt7）。
- **DMZ には Proxmox ノード（.2〜.4）・OPNsense（.1）・k3s（.150〜.152）・NAS（.201）・PBS（.202）が同居する。** サンドボックスを hp-z440 の vmbr0 に置くと、同ホストの k3s agent（VM 152）・tv（VM 110）・Proxmox の管理面と同じ L2 になり、DMZ 内の通信は OPNsense を経由しない。NAS と PBS は TrueNAS への移行予定で、移行後の所属セグメントは未確認。
- OPNsense の規則（`group_vars/opnsense/main.yml` の `opnsense_filter_rules`、`opnsense-iac` が宣言・適用する。作業ツリーで編集中）:
  - DMZ → Console・Private は block、DMZ → self は DNS・NTP のみ pass、DMZ → `!RFC1918` は pass、その後 DMZ → any を block
  - sequence 16「DMZ pass DMZ net→any via Tailscale gw (IPv4)」がある。直前の sequence 15 の block（`inet46`）との評価順から実際に通るかはリポジトリからは確定できない
  - Tailscale → DMZ は pass（`100.64.0.0/10 → 192.168.1.0/24`）。tailnet の全ノードから DMZ 内のサンドボックスへ到達できる
- `opnsense-iac` の Non-Goals に「インタフェース・VLAN の割り当ての宣言化」が含まれる。新しい VLAN / セグメントを切る場合、その部分は手作業になる。
- OPNsense の外向きは Zenarmor を通る（Cloudflare の誤遮断の前例あり）。squid（`os-squid`）は導入済みだが、LAN の転送規則は無効（sequence 2）。

### 2.4 開発系ワークロード（k3s）

| ワークロード | 定義 | 資源 | 依存 |
|---|---|---|---|
| code-server | `gitops/apps/code-server`（Kustomize） | 2 コンテナ × requests/limits 2Gi（「仮値」の注記）、PVC 20Gi | Traefik の `forward-auth-chain`（Kanidm）。`vscode-tunnel` は Microsoft dev tunnels 経由で GitHub 認証 |
| devplatform | `gitops/apps/devplatform`（Helm、上流 chart 0.1.11） | controller・gateway（replicas 0）、ワークスペースは `k3s-agent-z440` に固定 | k8s の CRD・CNPG（`devplatform-db`）・Garage・Infisical Operator・tailscale-operator。ArgoCD は手動同期 |
| hermes-agent | `gitops/apps/hermes-agent`（Helm） | requests 1Gi / limits 3Gi、PVC 20Gi | `devplatform.fickledev.com` の CRD と `pods/exec` への RBAC、Anthropic API（`claude-sonnet-5-5`）、Discord/Slack bot。スキル（`skills/devplatform-*`）で dispatch・notify・recovery を担う |

- devplatform は既に「ブランチ単位の隔離ワークスペース」「人間とエージェントの共同駆動と排他」「作業内容のノード外退避」「Hermes からのディスパッチと通知」を持つ。要件 3・4・9 の一部と機能が重なる。
- `gitops/apps/devplatform` と `hermes-agent` は Gitea（`192.168.1.200`）を参照したまま。`gitops-monorepo-gitea-retirement` は implemented で、参照先の実在は未確認。

### 2.5 認証（Kanidm）

- `terraform-kanidm/` がグループと OAuth2 クライアントを宣言する（`dev_platform_workspace_access`、`forward_auth_access`、`console_access`、`guacamole_access` 等）。人間の所属は宣言しない。
- ブラウザの到達手段の型は 3 つある。
  1. Traefik の `forward-auth-chain`（oauth2-proxy → Kanidm）。code-server が使う
  2. Cloudflare Access（Kanidm を OIDC IdP として登録）+ cloudflared。console-pi の Caddy / ttyd が使う（`console_proxy`、`web_terminal`、`cloudflared_tunnel` role）
  3. OIDC 直結（ArgoCD、devplatform gateway）
- `kanidm_unixd` role（NAS）で Kanidm のアカウントによる SSH ログインができる。

### 2.6 秘匿値（Infisical）

- 環境は `prod` 単一、全アプリが `secretPath: "/"` を参照する。**フォルダや machine identity を経路単位で分けた前例は無い。**
- k8s 以外のホストへは、作業機の `infisical run` で Ansible が値を受け、ホスト上の env ファイル（0600）へ書く型（`systemd_failure_notify`、`cloudflared_tunnel`、`web_terminal`）。ホスト自身が Infisical から実行時に取りに行く型は無い。

### 2.7 監視・通知・バックアップ

- Beszel の hub は console-pi（Console）。hub が各 agent（45876/TCP）へ接続する向きなので、サンドボックスから Console への到達は要らない。`beszel_systems` が唯一の正。
- `host_health` の閾値監視と `systemd_failure_notify`（`OnFailure=notify-failure@%n`）。通知先は `PORTFOLIO_DISCORD_WEBHOOK_URL` で、自宅基盤のアラートに使う宛先としては位置づけが定まっていない。`backup-durability-and-alerting`（要件のみ・未承認）の要件 4 が通知経路を単一化する予定で、4.4 は「対話的な連絡手段への逐次の送信を用いない」と定める。
- PBS は `host_vars/pbs/main.yml` の `pbs_backup_targets` が正。ディスク単位の除外（`backup_excluded_disks`）がある。VM なら追加で対象にでき、取得はホスト側の vzdump が行うため、サンドボックスから PBS への到達は要らない。

### 2.8 GitHub と取り込み

- 本リポジトリは GitHub public。CLAUDE.md の運用は main への直接 push。ブランチ保護・ruleset はリポジトリ内に宣言が無い（GitHub 側の設定）。CI は `ci.yml`（ruff / pytest / manifests）と `secret-scan.yml`（gitleaks）。

## 3. 要件と資産の対応

凡例: **Missing** = 資産が無い、**Unknown** = 調査が要る、**Constraint** = 既存の構造が制約になる。

| 要件 | 既存資産 | ギャップ |
|---|---|---|
| 1.1 宣言から再構築 | `local.vms` + `modules/vm`、Ansible role の型 | **Missing**: サンドボックスの role（パッケージ・コンテナ実行環境・常駐の定義） |
| 1.2 内部で完結 | なし | **Missing**: コンテナ実行環境（Docker / Podman 等）の導入 role |
| 1.3 失われるもの・残るものの列挙 | PBS のディスク単位の除外の型 | **Missing**: 永続と使い捨ての区分（ディスク分割の設計） |
| 1.4 資源配分の宣言 | `local.vms` の `cores` / `mem` / `disk` | なし（既存の型で足りる） |
| 1.5 再構築の手順 | `docs/disaster-recovery-postgres.md` の型 | **Missing**: 手順書 |
| 1.6 作業状態をバージョン管理下に | なし | **Missing**: 作業リポジトリと push 先、資格情報 |
| 2.1 DMZ に置き LAN・Console へ到達不可 | OPNsense の DMZ → Console・Private の block。LAN は DMZ → any の block で落ちる | **Constraint**: DMZ 内に管理面が同居（2.3 と連動）。LAN の遮断は個別規則でなく既定の block に依存 |
| 2.2 本番の資格情報を持たない | なし | **Constraint**: Infisical に経路単位の最小権限の前例が無い。Hermes を移すと kube-apiserver の資格情報が要る |
| 2.3 管理面へ到達不可 | なし | **Constraint**: 同一 L2 のため OPNsense で止まらない。hp-z440 自身の管理面（8006・22）も同じ vmbr0 から見える。Proxmox のゲスト firewall（ホスト側で効く）か別 VLAN が要る。VM モジュールに firewall・VLAN の引数が無い。NAS・PBS は TrueNAS への移行後に遮断対象の宛先が変わる（調査項目 9） |
| 2.4 到達先の列挙と宣言 | `opnsense_filter_rules`（宣言化済み） | **Missing**: サンドボックスの宛先の宣言。**Unknown**: FQDN 単位の許可の手段（OPNsense の FQDN エイリアス / squid）。同一 L2 の 152・110 宛の通信は OPNsense で止まらない |
| 2.5 インターネット到達 | DMZ → `!RFC1918` の pass | 方針は設計で決める（要件どおり） |
| 2.6 VM ごと停止して影響なし | Proxmox からの VM 停止（既存の運用） | **Constraint**: 同居の 152・110 と CPU・メモリ・SSD の I/O を共有する。停止自体はノードの quorum に影響しないが、暴走中の資源競合を停止前にどう抑えるかは未定 |
| 2.7 内部の特権を許す | なし | 方式次第（VM なら制約なし） |
| 3.1 ブラウザでファイルと差分 | code-server（k3s）、ttyd | **Missing**: サンドボックス上の Web IDE / 差分ビュー |
| 3.2 Kanidm 認証と利用者の列挙 | 2.4 の 3 型、`terraform-kanidm` のグループ | **Missing**: 専用グループ・クライアント。**Constraint**: 型 1 は k3s の Traefik を経由する（k3s 停止時に到達できない）、型 2 はサンドボックスに tunnel token を置く |
| 3.3 作業単位の差分と取り込み | devplatform の機構（k3s 内） | **Missing**: 取り込みを運用者の操作に限る仕組み。**Constraint**: 運用者は main へ直接 push する運用で、エージェント側だけ止める保護が無い |
| 3.4 主体ごとの作業領域 | devplatform（k3s 内） | **Missing**: サンドボックス内の分離（worktree / ユーザー / コンテナ） |
| 3.5 エージェントに依存しない停止 | なし | **Missing**: プロセス管理（systemd の unit 単位の停止等）、最終手段としての Proxmox からの VM 停止 |
| 4.1 常駐実行 | なし | **Missing**: 常駐の仕組み（systemd / tmux 等） |
| 4.2 タスクの投入・順序・完了 | devplatform の TaskRequest CRD（k3s 内） | **Missing**: サンドボックス側のキュー |
| 4.3 時間と予算の上限 | なし | **Unknown**: API の使用量・上限を取得・強制する手段（プロバイダごと） |
| 4.4 詰まったら止めて知らせる | Hermes の `devplatform-notify` スキル | **Missing**: エージェント非依存の通知の口 |
| 4.5 チェックポイント | なし | **Missing**: 規約と保存先（git の commit / ブランチ） |
| 4.6 承認を要する操作の列挙 | なし | **Missing**: 列挙と強制（資格情報を持たせないことで担うか） |
| 4.7 実行記録 | なし | **Missing**: 記録の形式と保存先 |
| 5.1 エージェントごとの到達手段と失効 | `ssh_authorized_keys` role（単一エントリ） | **Missing**: エージェント単位の鍵・アカウント。**Unknown**: Muse の到達形態（クラウドから入るのか） |
| 5.2 記憶と手順の正本を VCS に | `.kiro/` と CLAUDE.md の運用 | **Missing**: サンドボックスの作業リポジトリでの規約 |
| 5.3 別エージェントへの引き継ぎ | なし | 5.2・4.5 に従属 |
| 5.4 定期実行の宣言 | systemd timer の前例（`certbot-renew` 等） | **Missing**: サンドボックスの定期実行の宣言 |
| 5.5 失効するクレジットの優先消費 | なし | **Unknown**: クレジットの適用範囲（API キー・Claude Code・Gemini CLI のどれに効くか）と使用量の取得手段 |
| 5.6 無料枠に依存しない | Hermes は Anthropic API の従量課金 | 方針の記録のみ |
| 6.1 移行対象と順序 | 2.3 の表 | **Constraint**: devplatform と Hermes は k8s に依存。code-server は単独で移せる |
| 6.2 移行前後の実測 | なし（k3s のメトリクス基盤は無い。Beszel はノード単位） | **Missing**: 測り方（Beszel のノード資源 / `kubectl top`）。hp-z440 ではサンドボックスと k3s agent（VM 152）が同じノード資源を共有するため、ノード単位の値では移行の効果と切り分けられない |
| 6.3 k3s agent と共有しない | `k3s_agent` グループに足さない | **Constraint**: VM 152 は同じ hp-z440 上にあり、物理資源はホストで共有される。「分け合わない」を VM 単位の割当と予約で担うかは設計で決める（調査項目 7） |
| 6.4 収まらない場合の判断記録 | なし | 割当資源（試算上メモリ約 11 GiB）から見て記録が要る可能性がある |
| 7.1 ノード固有の前提を最小に | `local.vms` の `node` 指定、ノード固有のストレージ宣言 | **Constraint**: テンプレート ID・ストレージ名・NIC 名がノードに紐づく |
| 7.2 移行先の目標仕様 | なし | 記録のみ |
| 7.3 購入なしで成立 | — | **Constraint**: NAS・PBS の移行と Windows VM の削除の完了が前提。完了までは試算の空きが無い（調査項目 8） |
| 7.4 VM が壊れてもサンドボックスだけを失う | VM 単位の宣言 | 2.6 と同じ資源共有の制約。ホスト自体の故障は 152・110 と共倒れで、本要件の範囲外 |
| 8.1 Beszel の対象 | `beszel_systems`、`beszel_agent` role | 追加のみ。**Constraint**: 通知先の単一化は `backup-durability-and-alerting` 待ち |
| 8.2 PBS の対象と除外 | `pbs_backup_targets`、`backup_excluded_disks` | 追加のみ（永続とキャッシュのディスク分割が前提）。**Constraint**: PBS 本体が hp-z440 の LXC 202 から TrueNAS へ移る予定で、移行後の取得経路は移行の結果に依る（調査項目 9） |
| 8.3 冪等 | 既存の Ansible / Terraform の慣習 | なし |
| 8.4 分断時の挙動と復旧 | なし（corosync の設定と分断時の手順の記録が無い） | **Missing**: 手順書。**Unknown**: 3 ノードでの分断パターンごとの挙動（調査項目 1） |
| 8.5 物理作業の提示 | `admin-plane-rebuild/manual-operations.md` の型 | 型あり。サンドボックス自体に物理作業は無く、前提となる HDD の移設は `truenas-storage-consolidation` の範囲 |
| 9.1 Echo からの音声投入 | なし | **Missing**: Alexa カスタムスキル。**Unknown**: 日本語の自由発話の取り方 |
| 9.2 署名検証と自分のアカウントのみ | なし | **Missing**。署名検証は ASK SDK が持つ。**Unknown**: アカウントの限定方法 |
| 9.3 即応答と非同期 | なし | **Missing** |
| 9.4 チケットと状態 | devplatform の TaskRequest（k3s 内） | **Missing**: VCS 上のチケット形式 |
| 9.5 仕様化工程と省略条件 | `.kiro/` の spec 駆動、`.claude/commands/kiro/` | **Missing**: 承認の門と省略条件の列挙 |
| 9.6 worktree と検証の門 | CI（`ci.yml`） | **Missing**: サンドボックス内で検証を走らせる仕組み |
| 9.7 差分で取り込み | — | 3.3 と同じ |
| 9.8 仕掛かり数の上限とキュー | devplatform の利用枠判定（k3s 内） | **Missing** |
| 9.9 工程ごとの上限 | — | 4.3 と同じ |
| 9.10 通知（既存経路を正、Echo は補助） | `systemd_failure_notify`（Discord webhook） | **Constraint**: 通知経路が未確定。`backup-durability-and-alerting` の 4.4 と完了通知の性質が合うか要確認。**Unknown**: Echo への読み上げの手段 |
| 9.11 振り分け | Hermes の `devplatform-dispatch` | **Missing**: エージェント非依存の振り分け規則 |
| 9.12 曖昧な文字起こし | なし | **Missing** |

## 4. 外部依存の確認結果

- **Alexa カスタムスキルの Web サービス**（[Amazon 公式](https://developer.amazon.com/en-US/docs/alexa/custom-skills/host-a-custom-skill-as-a-web-service.html)で確認）: インターネットから到達でき、443/TCP の HTTPS で Amazon が信頼する証明書（ワイルドカード可）を要する。署名は `SignatureCertChainUrl` と `Signature-256` ヘッダで検証し、証明書 URL は `https` / `s3.amazonaws.com` / `/echo.api/` で始まるパス、証明書の SAN に `echo-api.amazon.com`、リクエストの `timestamp` は ±150 秒以内。失敗は 400 で返す。ASK SDK（Node.js / Java / Python）が検証を持つ。応答の制限時間と、特定アカウントへの限定はこのページに記載が無い。
  - 現行の公開経路は VPS の HAProxy（SNI パススルー）と Cloudflare Tunnel（k3s 上の `cloudflared-fickledev`、console-pi のトンネル）。サンドボックスに着信を通すと、要件 2 の到達範囲に「インターネットから受け口への着信」を例外として加える必要がある。受け口だけを AWS Lambda 等の外部に置く形は、要件 9.1 の「計算と状態はサンドボックス側」と両立するか（受け口を計算に数えるか）の判断が要る。
- **Proxmox VE の firewall**（[公式 wiki](https://pve.proxmox.com/wiki/Firewall)）: NIC ごとの firewall フラグは「全体の有効化に加えて」必要。datacenter の firewall を有効にすると、全ホストへの通信が既定で遮断され、管理用（8006・22・VNC・移行）と corosync（UDP 5405–5412）、`local_network` だけが例外になる。`ipfilter`（IP の詐称防止）と `macfilter`（既定で有効）がある。**datacenter の有効化は既存 3 ノードのホスト通信（Beszel 45876、NFS、iSCSI、PBS 等）にも影響しうる。**

## 5. 実装方式の選択肢

### Option A: 既存の構成を拡張する

- サンドボックスは `local.vms` の 1 エントリ（`node` は hp-z440）。
- 到達手段は k3s の Traefik に外部 Service（サンドボックスの IP を指す）を置き、`forward-auth-chain` で Kanidm を通す。code-server を移すときも同じ Ingress を使い続けられる。
- 秘匿値は既存の「作業機の `infisical run` → Ansible が env ファイルへ書く」型で、サンドボックス用のキーを足す。
- 通知は `systemd_failure_notify` の型に載せる。
- ライン（要件 9）は Hermes のスキルを拡張して、ディスパッチ先にサンドボックスを加える。

トレードオフ:
- ✅ 新しい型が最小。Kanidm のグループと forward-auth の既存の経路をそのまま使える
- ✅ 変更の大半が既存ファイルへの追記で、レビューしやすい
- ❌ ブラウザの到達が k3s に依存する。k3s の余力を作る目的（要件 6）と逆向きの依存が残る
- ❌ Hermes を k3s に残すとライン全体が k3s に依存し、要件 5（エージェント非依存）と要件 6 に反する
- ❌ DMZ 内の管理面と同居ゲスト（152・110）への遮断（要件 2.3）は既存の資産では解けない。VM モジュールの拡張は避けられない

### Option B: サンドボックスを独立した構成として新設する

- サンドボックス用の Ansible role 群（実行環境・到達手段・常駐・ライン）を新設し、サンドボックス自身で完結させる。
- 到達手段はサンドボックス上の cloudflared + Cloudflare Access（Kanidm の OIDC）で、console-pi と同じ型を新しいホストに複製する。k3s に依存しない。
- 隔離はサンドボックス専用の VLAN を切り、OPNsense の規則で宛先を列挙する（VLAN の割り当ては手作業、規則は `opnsense-iac` の宣言に足す）。
- 秘匿値はサンドボックス専用の Infisical フォルダと machine identity を作り、サンドボックスが実行時に取りに行く。
- ライン（要件 9）はサンドボックス内に新規に作る（チケットは git 上のファイル、worktree、検証、通知）。

トレードオフ:
- ✅ サンドボックスの VM 単位で作って壊せ、要件 7.4 の「サンドボックスだけを失う」が素直に成立する（ホスト資源の共有は別途 調査項目 7）
- ✅ 管理面と L2 を分けられ、要件 2.3・2.4 を OPNsense の宣言で担える
- ❌ VLAN の新設は `opnsense-iac` の対象外で手作業になる。スイッチ側の設定と、hp-z440 の vmbr0（nic4）での tagged 運用も要る
- ❌ Infisical のフォルダ・identity の分離は前例が無く、既存の全キーが `/` にある前提との整合を取る必要がある
- ❌ devplatform と機能が重なる部分（ワークスペース・セッション・ディスパッチ）を二重に持つ

### Option C: ハイブリッド

- **拡張する部分**: `local.vms` へのエントリ、`modules/vm` に NIC 単位の firewall と VLAN タグの引数を追加、`beszel_systems` / `pbs_backup_targets` / `host_health` への追加、`terraform-kanidm` へのグループとクライアントの追加、`opnsense_filter_rules` への宛先の追加。
- **新設する部分**: サンドボックスの role（実行環境・常駐・到達手段）、DMZ 内の遮断（Proxmox のゲスト firewall の宣言。datacenter の有効化を含む）か専用 VLAN のどちらか、Infisical の専用の供給経路、ライン（要件 9）。
- **段階**:
  1. 前提の確認（NAS・PBS の TrueNAS への移行と Windows VM の削除の完了、hp-z440 の空きの実測）と、分断時の挙動の記録（要件 8.4）
  2. サンドボックス VM・隔離・到達手段・監視・バックアップ（要件 1・2・3・7・8）
  3. code-server の移行と k3s の実測（要件 6 の一部）
  4. 常駐実行・上限・チケット・worktree・検証・通知（要件 4・5・9 の受け口を除く部分）
  5. Alexa の受け口（要件 9.1〜9.3、9.12）
  6. devplatform・Hermes の移行可否の判断と記録（要件 6.4）
- **ロールバック**: サンドボックスは VM 1 台で、VM を削除すれば既存の状態へ戻る。DMZ 内の遮断を Proxmox の firewall で担う場合、datacenter の有効化だけは既存の 3 ノードに波及するため、段階 2 の中で独立した切り替えとして扱う必要がある。

トレードオフ:
- ✅ 要件 1〜8 を既存の型で進め、新規の仕組みを要件 9 とセキュリティ境界に絞れる
- ✅ 段階ごとに止められ、受け口の調査結果を待たずに 1〜4 を進められる
- ❌ 段階 2 の隔離の方式（ゲスト firewall か VLAN か）を設計で先に決める必要がある
- ❌ 計画の量が多く、段階間の整合（通知経路・Infisical の方式）を設計で固定しておく必要がある

## 6. 規模とリスク

- **規模: XL**（2 週間超）。VM は S〜M だが、隔離の方式の新設、Infisical の新しい供給経路、ラインの新規構築、Alexa の外部連携が重なる。
- **リスク: High**。DMZ 内の管理面の遮断は既存ノードの firewall の有効化か VLAN の新設を伴う。Alexa の受け口はインターネットからの着信を新設する。同居の本番 k3s agent との資源競合と、移行・削除後の空きで何が動くかは実測まで確定しない。

要件群ごとの内訳（試算上の目安）:

| 範囲 | 規模 | リスク | 理由 |
|---|---|---|---|
| 分断時の記録（8.4・8.5） | S | Low | 3 ノードの現状を記録に落とす。構成の変更は無い |
| サンドボックス VM と運用組み込み（1, 7, 8.1〜8.3） | M | Low | 既存の型に追加する |
| 隔離と到達範囲（2） | M | High | 同一 L2 の遮断の方式が新しく、既存ノードへ波及しうる。同居の本番 k3s agent との資源競合の抑え方も新規 |
| 人間の介入（3） | M | Medium | 到達手段の型はあるが、取り込みの保護が無い |
| 常駐と上限、非依存（4, 5） | L | High | 予算の上限の強制手段がプロバイダ依存で未確認 |
| k3s の余力（6） | M | Medium | code-server は容易、devplatform・Hermes は k8s 依存で見送りの可能性 |
| 生産ライン（9） | L〜XL | High | 外部連携と状態機械が新規 |

## 7. 設計段階で要調査の項目

1. 3 ノード（Expected 3、Quorum 2、HA リソース 0 件、`two_node` / `wait_for_all` の記述なし）での分断パターンごとの挙動（孤立した 1 ノード側の VM の稼働継続、quorum を失った側の操作の制約）と、サンドボックスが hp-z440 にあることで影響を受けるパターン。要件 8.4 の記録と手順書の内容を定める。
2. DMZ 内の管理面の遮断の方式。Proxmox の datacenter firewall を有効にしたときの既存 3 ノードへの影響（Beszel・NFS・iSCSI・PBS・corosync）と、`bpg/proxmox` での宣言の可否。別案の専用 VLAN の場合のスイッチ・OPNsense の作業量と hp-z440 の vmbr0（nic4）の VLAN 運用の可否。同一 vmbr0 上の VM 152・110 と hp-z440 自身の管理面（8006・22）に対する遮断を、サンドボックス側の NIC の firewall だけで担えるか（要件 2.3、既存ゲストの構成変更は対象外）。
3. OPNsense の sequence 15（DMZ → any の block）と 16（DMZ → any via Tailscale gw）の評価順と、DMZ から tailnet へ実際に到達できるか。
4. 宛先の列挙（要件 2.4）を FQDN 単位で担う手段（OPNsense の FQDN エイリアス、squid、サンドボックス内のプロキシ）と、Zenarmor の誤遮断との関係。
5. Infisical でサンドボックス専用のフォルダと machine identity を分ける方法と、既存の `/` 前提の消費者への影響。
6. サンドボックス VM に割く vCPU・メモリ・ディスクと、Proxmox ホスト自身の消費を引いた実メモリ。移行・削除後の試算（割当の余りはメモリ約 11 GiB・vCPU 16 スレッド、実使用の空き約 16 GiB）のもとで、code-server（2Gi × 2）・エージェント（Claude Code 等）・コンテナを載せたときの収まり。単一 SSD の `local-lvm` での永続とキャッシュのディスク分割と thin pool の余裕。値は設計で決める。
7. 同居する VM 152（balloon 0）・VM 110 へ資源競合を波及させない方法。CPU・メモリの上限と予約、ホストの OOM、同一 SSD の I/O の取り合いを抑える手段と、暴走時に停止前から効く上限（要件 2.6・6.3・7.4）。
8. 前提である NAS・PBS の TrueNAS への移行と Windows VM 108 の削除の完了条件と、サンドボックスの割当を確定する順序。完了前の hp-z440 の空き（実使用の空き約 15.8 GiB）で着手できる範囲。
9. NAS・PBS が TrueNAS（HPE MicroServer Gen10）へ移った後の所属セグメント・IP・管理面・共有・iSCSI の経路と、要件 2.3・2.4 の遮断・許可の対象、要件 8.2 のバックアップ取得経路への反映。
10. Muse の到達形態（クラウドのサービスからサンドボックスへ入るのか、サンドボックス内で動くのか）と、その場合の認証・失効の手段。
11. Claude Max 付帯の API クレジットと Google AI Pro 付帯のクレジットの適用範囲（API キー・Claude Code・Gemini CLI のどれに効くか）、使用量・残高の取得手段、上限の強制手段（Anthropic Console の workspace の支出上限等）。
12. Claude Code をサンドボックスで常駐させる場合の認証方式（サブスクリプションか API キーか）と利用規約上の扱い。
13. Alexa カスタムスキルの日本語での自由発話の取り方（`AMAZON.SearchQuery` 等とキャリアフレーズの制約）、応答の制限時間、開発段階のスキルを自分のアカウントだけに限る方法（`userId` の照合等）。
14. Echo へのアナウンス読み上げの手段（Proactive Events / 通知 API の可否と、読み上げではなく通知ランプになる制約）。
15. Alexa の受け口をどこに置くか（サンドボックスへの着信、VPS / Cloudflare Tunnel 経由、AWS Lambda）と、要件 2 の到達範囲・要件 9.1 との整合。
16. エージェントが main へ push できず、運用者は直接 push を続けられる GitHub 側の設定（ruleset の bypass、エージェント用の fine-grained token / deploy key）。
17. devplatform と Hermes をサンドボックスへ移す場合の形（サンドボックス内の単一ノード k8s か、移さないか）。Hermes の kube-apiserver 依存と要件 2.2 の両立。
18. `gitops/apps/devplatform` と `hermes-agent` が参照する Gitea（`192.168.1.200`）の現状（`gitops-monorepo-gitea-retirement` は implemented）。Hermes を移す場合の PR 操作の参照先。
19. 通知経路を `backup-durability-and-alerting` の定める単一の経路に揃えたとき、ラインの完了・レビュー待ちの通知（要件 9.10）が同要件 4.4（対話的な連絡手段への逐次送信を用いない）と両立するか。

## 8. 要件と現状の食い違い

1. **「ノード間で分断が起きた場合」**（要件 8.4）: 3 ノードのまま変わらず、実測では quorum_votes 1・Expected 3・Quorum 2、`two_node` / `wait_for_all` の記述なし。分断時の挙動と復旧の手順はリポジトリに記録が無く、要件 8.4 が求める記録はまだ存在しない（調査項目 1）。
2. **「OPNsense の設定適用は運用者の手作業」「ファイアウォール規則の宣言化そのもの」を対象外**（Boundary Context）: `opnsense-iac` が規則を `group_vars/opnsense/main.yml` で宣言し Ansible で適用する（implementation 段階）。規則の追加は宣言への追記で済み、手作業の前提は現状と合わない。手作業で残るのはインタフェース・VLAN の割り当て。
3. **「DMZ に置かれる」と「管理面へ到達できない」**（要件 2.1 / 2.3）: DMZ に Proxmox ノード・PBS・NAS・OPNsense が同居しており、OPNsense の規則では DMZ 内の到達を止められない。DMZ に置いたまま 2.3 を満たすにはホスト側の firewall が要り、別セグメントに置くなら 2.1 の文言の変更が要る。サンドボックスを置く hp-z440 には VM 152・110 が同居し、これらも同じ vmbr0 の L2 に載る。
4. **「Proxmox の既存ゲストには読み取りを含め触れない」と要件 2.6 / 6.2**: Proxmox の firewall を datacenter で有効にする場合、既存ノードのホスト通信へ影響しうる。k3s の資源使用量の実測（6.2）は既存ゲスト（k3s の VM）の読み取りにあたる可能性がある。境界の文言の範囲（ゲストの構成変更の禁止か、読み取りも含むのか）の明確化が要る。hp-z440 の VM 152 のゲスト資源の実測もこれにあたりうる。
5. **「既存の監視（Beszel、PBS）に相乗り」「異常は既存の通知経路で」**（Introduction、要件 8.1、9.10）: 既存の通知経路は `PORTFOLIO_DISCORD_WEBHOOK_URL` を使う `systemd_failure_notify` で、自宅基盤のアラートの宛先として位置づけが定まっていない。`backup-durability-and-alerting` は未承認で、正とすべき経路がまだ無い。
6. **資源の前提**（要件 6.3・6.4・9.8）: 仕掛かり数の上限と収まりの判断は、サンドボックスに割り当てる資源から定める。hp-z440 の空きは NAS・PBS の移行と Windows VM の削除の完了が前提で、割当値は未決。試算上の割当の余りはメモリ約 11 GiB・vCPU 16 スレッドで、Proxmox ホスト自身の消費を含まない（調査項目 6・8）。
7. **「devplatform のワークスペース機構の変更」を対象外としつつ devplatform をサンドボックスへ移す**（要件 6.1）: devplatform は k8s の operator で、移すには k8s ごと移す必要がある。k3s へのノード追加も対象外のため、移すとしたらサンドボックス内の別クラスタになり、割当資源（試算上メモリ約 11 GiB の余り）と合わない可能性がある。
8. **Hermes の移行と要件 2.2**: Hermes は kube-apiserver の資格情報（`workspaces` CRD・`pods/exec`）で devplatform を操作する。サンドボックスへ移して devplatform を k3s に残すと、本番クラスタの資格情報をサンドボックスに置くことになる。
9. **Alexa の受け口と要件 2**: 受け口はインターネットからの 443/TCP の HTTPS 着信を要する（Amazon 公式）。要件 2 は外向きの到達だけを定め、着信の例外を定めていない。
