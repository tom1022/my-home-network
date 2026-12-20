# ギャップ分析: agent-sandbox-node

対象は `requirements.md`（要件 9 本・受入基準 57 件、未承認）。要件が未承認のため、ここでの指摘は要件の見直しにも使う前提で書く。最終的な方式の決定は設計段階で行う。

## 1. 分析の要約

- **範囲が 2 層に分かれる。** 要件 1〜8 は「ノード追加 + サンドボックス VM + 隔離 + 到達手段 + 運用組み込み」で、既存の Terraform / Ansible / Beszel / PBS の型に載る。要件 9（Software Factory）は Alexa の受け口、チケットの状態機械、工程ごとの上限と通知を含み、既存資産がほぼ無い新規の仕組みである。
- **要件の前提が現状とずれている。** cluster0 は既に n100・hp-z440・akishima の 3 ノード構成で、OptiPlex は 4 台目になる。`two_node` の前提は成立しない。OPNsense の規則は `opnsense-iac` が宣言化を進めており「運用者の手作業」ではない。DMZ（`192.168.1.0/24`）には Proxmox ノード・PBS・NAS・k3s が同居しており、OPNsense の規則では DMZ 内の管理面への到達（要件 2.3）を止められない。
- **主要な技術課題**は、同一セグメント内の遮断をどこで担うか（Proxmox のゲスト firewall か、別 VLAN か）、8GB（Dell の公称上限も 8GB）からホストの分を引いた資源で何が動くか、Infisical に経路単位の最小権限の前例が無いこと、Alexa の受け口に要るインターネットからの HTTPS 着信の 3 つである。
- **開発系ワークロードの移行（要件 6）は構造的に難しい。** devplatform は k8s の operator で、Hermes は kube-apiserver（`workspaces` CRD・`pods/exec`）に依存する。サンドボックスへ移すには、サンドボックス内に k8s を立てるか、本番クラスタの資格情報をサンドボックスに置くかのどちらかになり、後者は要件 2.2 と衝突する。
- **方向**: 要件 1〜8 は Option C（既存の型を拡張しつつ、サンドボックス用の role と firewall の宣言を新設する）が自然。要件 9 は段階を分け、まず受け口を除いたライン（チケット・worktree・検証・通知）をサンドボックス内に作り、Alexa の受け口は経路の調査を済ませてから載せる構成が考えられる。全体の規模は XL、リスクは High。

## 2. 現状の資産と慣習

### 2.1 Proxmox ノードとゲストの宣言

- **ノードの宣言の型**（akishima を加えたときの変更の組）
  - `ansible/inventory/inventory.yml`: `target_hosts` と `proxmox_nodes` にホストを足す（`ansible_user: root`）
  - `ansible/roles/nas/defaults/main.yml`: `nas_smb_nfs_allowed_hosts` に NFS の許可を足す
  - `ansible/roles/proxmox_backup/defaults/main.yml`: PBS ストレージの `nodes` に足す（宣言と実機を同期するタスクあり）
  - `ansible/playbooks/host_health.yml`: 閾値監視の対象のホストパターンに足す
  - `ansible/inventory/group_vars/console/main.yml`: `beszel_systems` に足す
  - `terraform/terraform.tfvars`: `vm_template_ids` にノードごとのテンプレート ID（9000 番台）を足す
  - `terraform/main.tf`: ノード固有のストレージ（`proxmox_storage_lvmthin` 等）を登録する。VG / thin pool 自体は Ansible の play（例: `nvme_thin_pool.yml`）が作る
- **クラスタへの参加そのもの（`pvecm add`）と corosync の設定は宣言にも手順書にも無い。** akishima の参加は記録が残っていない。corosync は 2 リンク（link0 `192.168.1.0/24`、link1 `172.16.0.0/16`、vmbr1、MTU 9000）。`two_node` / `wait_for_all` の記述は 2 ノード時代の `proxmox-ve9-upgrade/manual-operations.md` と `ups-graceful-shutdown/research.md` に残るのみで、3 ノード化後の値はリポジトリから読めない。
- **ゲストの宣言**: `terraform/locals.tf` の `local.vms` に 1 エントリ足し、`terraform/modules/vm` を `for_each` で呼ぶ。VM の NIC は `bridge0`（DMZ）と `bridge1`（172.16）の固定 2 本で、**VLAN タグと NIC 単位の firewall の引数を持たない。** コンテナ側のモジュールだけが `network_interface_firewall` を持つ。
- 宣言外のゲストが残っている（steering の Proxmox Guests 節）。新ノードでは同じ状態を作らない前提で設計する必要がある。

### 2.2 ネットワークと境界

- セグメント: DMZ `192.168.1.0/24`（opt4）、LAN `192.168.99.0/24`、Private `192.168.20.0/24`（opt2）、Console `192.168.10.0/24`（opt3）、IoT `192.168.40.0/24`（opt6）、Tailscale（opt7）。
- **DMZ には Proxmox ノード（.2〜.4）・OPNsense（.1）・k3s（.150〜.152）・NAS（.201）・PBS（.202）が同居する。** 管理面と同じ L2 にサンドボックスを置くと、DMZ 内の通信は OPNsense を経由しない。
- OPNsense の規則（`group_vars/opnsense/main.yml` の `opnsense_filter_rules`、`opnsense-iac` が宣言・適用する。作業ツリーで編集中）:
  - DMZ → Console・Private は block、DMZ → self は DNS・NTP のみ pass、DMZ → `!RFC1918` は pass、その後 DMZ → any を block
  - sequence 16「DMZ pass DMZ net→any via Tailscale gw (IPv4)」がある。直前の sequence 15 の block（`inet46`）との評価順から実際に通るかはリポジトリからは確定できない
  - Tailscale → DMZ は pass（`100.64.0.0/10 → 192.168.1.0/24`）。tailnet の全ノードから DMZ 内のサンドボックスへ到達できる
- `opnsense-iac` の Non-Goals に「インタフェース・VLAN の割り当ての宣言化」が含まれる。新しい VLAN / セグメントを切る場合、その部分は手作業になる。
- OPNsense の外向きは Zenarmor を通る（Cloudflare の誤遮断の前例あり）。squid（`os-squid`）は導入済みだが、LAN の転送規則は無効（sequence 2）。

### 2.3 開発系ワークロード（k3s）

| ワークロード | 定義 | 資源 | 依存 |
|---|---|---|---|
| code-server | `gitops/apps/code-server`（Kustomize） | 2 コンテナ × requests/limits 2Gi（「仮値」の注記）、PVC 20Gi | Traefik の `forward-auth-chain`（Kanidm）。`vscode-tunnel` は Microsoft dev tunnels 経由で GitHub 認証 |
| devplatform | `gitops/apps/devplatform`（Helm、上流 chart 0.1.11） | controller・gateway（replicas 0）、ワークスペースは `k3s-agent-z440` に固定 | k8s の CRD・CNPG（`devplatform-db`）・Garage・Infisical Operator・tailscale-operator。ArgoCD は手動同期 |
| hermes-agent | `gitops/apps/hermes-agent`（Helm） | requests 1Gi / limits 3Gi、PVC 20Gi | `devplatform.fickledev.com` の CRD と `pods/exec` への RBAC、Anthropic API（`claude-sonnet-5-5`）、Discord/Slack bot。スキル（`skills/devplatform-*`）で dispatch・notify・recovery を担う |

- devplatform は既に「ブランチ単位の隔離ワークスペース」「人間とエージェントの共同駆動と排他」「作業内容のノード外退避」「Hermes からのディスパッチと通知」を持つ。要件 3・4・9 の一部と機能が重なる。
- `gitops/apps/devplatform` と `hermes-agent` は Gitea（`192.168.1.200`）を参照したまま。`gitops-monorepo-gitea-retirement` は implemented で、参照先の実在は未確認。

### 2.4 認証（Kanidm）

- `terraform-kanidm/` がグループと OAuth2 クライアントを宣言する（`dev_platform_workspace_access`、`forward_auth_access`、`console_access`、`guacamole_access` 等）。人間の所属は宣言しない。
- ブラウザの到達手段の型は 3 つある。
  1. Traefik の `forward-auth-chain`（oauth2-proxy → Kanidm）。code-server が使う
  2. Cloudflare Access（Kanidm を OIDC IdP として登録）+ cloudflared。console-pi の Caddy / ttyd が使う（`console_proxy`、`web_terminal`、`cloudflared_tunnel` role）
  3. OIDC 直結（ArgoCD、devplatform gateway）
- `kanidm_unixd` role（NAS）で Kanidm のアカウントによる SSH ログインができる。

### 2.5 秘匿値（Infisical）

- 環境は `prod` 単一、全アプリが `secretPath: "/"` を参照する。**フォルダや machine identity を経路単位で分けた前例は無い。**
- k8s 以外のホストへは、作業機の `infisical run` で Ansible が値を受け、ホスト上の env ファイル（0600）へ書く型（`systemd_failure_notify`、`cloudflared_tunnel`、`web_terminal`）。ホスト自身が Infisical から実行時に取りに行く型は無い。

### 2.6 監視・通知・バックアップ

- Beszel の hub は console-pi（Console）。hub が各 agent（45876/TCP）へ接続する向きなので、サンドボックスから Console への到達は要らない。`beszel_systems` が唯一の正。
- `host_health` の閾値監視と `systemd_failure_notify`（`OnFailure=notify-failure@%n`）。通知先は `PORTFOLIO_DISCORD_WEBHOOK_URL` で、自宅基盤のアラートに使う宛先としては位置づけが定まっていない。`backup-durability-and-alerting`（要件のみ・未承認）の要件 4 が通知経路を単一化する予定で、4.4 は「対話的な連絡手段への逐次の送信を用いない」と定める。
- PBS は `host_vars/pbs/main.yml` の `pbs_backup_targets` が正。ディスク単位の除外（`backup_excluded_disks`）がある。VM なら追加で対象にでき、取得はホスト側の vzdump が行うため、サンドボックスから PBS への到達は要らない。

### 2.7 GitHub と取り込み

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
| 2.3 管理面へ到達不可 | なし | **Constraint**: 同一 L2 のため OPNsense で止まらない。Proxmox のゲスト firewall（ホスト側で効く）か別 VLAN が要る。VM モジュールに firewall・VLAN の引数が無い |
| 2.4 到達先の列挙と宣言 | `opnsense_filter_rules`（宣言化済み） | **Missing**: サンドボックスの宛先の宣言。**Unknown**: FQDN 単位の許可の手段（OPNsense の FQDN エイリアス / squid） |
| 2.5 インターネット到達 | DMZ → `!RFC1918` の pass | 方針は設計で決める（要件どおり） |
| 2.6 筐体ごと停止して影響なし | 3 ノード構成 | **Constraint**: 4 ノードの過半数は 3。OptiPlex 停止中に他の 1 台が落ちると quorum を失う |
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
| 6.2 移行前後の実測 | なし（k3s のメトリクス基盤は無い。Beszel はノード単位） | **Missing**: 測り方（Beszel のノード資源 / `kubectl top`） |
| 6.3 k3s agent と共有しない | `k3s_agent` グループに足さない | なし |
| 6.4 収まらない場合の判断記録 | なし | 8GB 上限から見て記録が要る可能性が高い |
| 7.1 筐体固有の前提を最小に | `local.vms` の `node` 指定、ノード固有のストレージ宣言 | **Constraint**: テンプレート ID・ストレージ名・NIC 名がノードに紐づく |
| 7.2 移行先の目標仕様 | なし | 記録のみ |
| 7.3 購入なしで成立 | — | **Constraint**: Dell の公称上限が 8GB（2 スロット × 4GB）で増設の余地が無い |
| 7.4 故障時にサンドボックスだけを失う | — | 2.6 と同じ quorum の制約 |
| 8.1 Beszel の対象 | `beszel_systems`、`beszel_agent` role | 追加のみ。**Constraint**: 通知先の単一化は `backup-durability-and-alerting` 待ち |
| 8.2 PBS の対象と除外 | `pbs_backup_targets`、`backup_excluded_disks` | 追加のみ（永続とキャッシュのディスク分割が前提） |
| 8.3 冪等 | 既存の Ansible / Terraform の慣習 | なし |
| 8.4 クラスタの前提変更 | なし（参加手順・corosync の宣言が無い） | **Missing**: 参加手順書。**Unknown**: 現在の corosync の設定、link1 の物理（OptiPlex の NIC） |
| 8.5 分断時の挙動と復旧 | なし | **Missing**: 手順書 |
| 8.6 物理作業の提示 | `admin-plane-rebuild/manual-operations.md` の型 | 型あり |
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
- **OptiPlex 3010 のメモリ**: Dell の技術ガイドとメモリ互換ガイドは 2 スロット × 4GB の最大 8GB とする（[Dell KB 000132428](https://www.dell.com/support/kbdoc/en-us/000132428)）。16GB で動作する販売例はあるが公称外。

## 5. 実装方式の選択肢

### Option A: 既存の構成を拡張する

- ノード追加は akishima と同じ変更の組。サンドボックスは `local.vms` の 1 エントリ。
- 到達手段は k3s の Traefik に外部 Service（サンドボックスの IP を指す）を置き、`forward-auth-chain` で Kanidm を通す。code-server を移すときも同じ Ingress を使い続けられる。
- 秘匿値は既存の「作業機の `infisical run` → Ansible が env ファイルへ書く」型で、サンドボックス用のキーを足す。
- 通知は `systemd_failure_notify` の型に載せる。
- ライン（要件 9）は Hermes のスキルを拡張して、ディスパッチ先にサンドボックスを加える。

トレードオフ:
- ✅ 新しい型が最小。Kanidm のグループと forward-auth の既存の経路をそのまま使える
- ✅ 変更の大半が既存ファイルへの追記で、レビューしやすい
- ❌ ブラウザの到達が k3s に依存する。k3s の余力を作る目的（要件 6）と逆向きの依存が残る
- ❌ Hermes を k3s に残すとライン全体が k3s に依存し、要件 5（エージェント非依存）と要件 6 に反する
- ❌ DMZ 内の管理面の遮断（要件 2.3）は既存の資産では解けない。VM モジュールの拡張は避けられない

### Option B: サンドボックスを独立した構成として新設する

- サンドボックス用の Ansible role 群（実行環境・到達手段・常駐・ライン）を新設し、サンドボックス自身で完結させる。
- 到達手段はサンドボックス上の cloudflared + Cloudflare Access（Kanidm の OIDC）で、console-pi と同じ型を新しいホストに複製する。k3s に依存しない。
- 隔離はサンドボックス専用の VLAN を切り、OPNsense の規則で宛先を列挙する（VLAN の割り当ては手作業、規則は `opnsense-iac` の宣言に足す）。
- 秘匿値はサンドボックス専用の Infisical フォルダと machine identity を作り、サンドボックスが実行時に取りに行く。
- ライン（要件 9）はサンドボックス内に新規に作る（チケットは git 上のファイル、worktree、検証、通知）。

トレードオフ:
- ✅ k3s・既存ゲストから独立し、要件 6・7.4 の「サンドボックスだけを失う」が素直に成立する
- ✅ 管理面と L2 を分けられ、要件 2.3・2.4 を OPNsense の宣言で担える
- ❌ VLAN の新設は `opnsense-iac` の対象外で手作業になる。スイッチ側の設定と、OptiPlex の単一 NIC での tagged 運用も要る
- ❌ Infisical のフォルダ・identity の分離は前例が無く、既存の全キーが `/` にある前提との整合を取る必要がある
- ❌ devplatform と機能が重なる部分（ワークスペース・セッション・ディスパッチ）を二重に持つ

### Option C: ハイブリッド

- **拡張する部分**: ノード追加（akishima の型）、`local.vms` へのエントリ、`modules/vm` に NIC 単位の firewall と VLAN タグの引数を追加、`beszel_systems` / `pbs_backup_targets` / `host_health` への追加、`terraform-kanidm` へのグループとクライアントの追加、`opnsense_filter_rules` への宛先の追加。
- **新設する部分**: サンドボックスの role（実行環境・常駐・到達手段）、DMZ 内の遮断（Proxmox のゲスト firewall の宣言。datacenter の有効化を含む）か専用 VLAN のどちらか、Infisical の専用の供給経路、ライン（要件 9）。
- **段階**:
  1. ノード追加と corosync の前提の記録（要件 8.4・8.5）
  2. サンドボックス VM・隔離・到達手段・監視・バックアップ（要件 1・2・3・7・8）
  3. code-server の移行と k3s の実測（要件 6 の一部）
  4. 常駐実行・上限・チケット・worktree・検証・通知（要件 4・5・9 の受け口を除く部分）
  5. Alexa の受け口（要件 9.1〜9.3、9.12）
  6. devplatform・Hermes の移行可否の判断と記録（要件 6.4）
- **ロールバック**: サンドボックスは VM 1 台で、OptiPlex を cluster0 から外せば既存の状態へ戻る。DMZ 内の遮断を Proxmox の firewall で担う場合、datacenter の有効化だけは既存ノードに波及するため、段階 2 の中で独立した切り替えとして扱う必要がある。

トレードオフ:
- ✅ 要件 1〜8 を既存の型で進め、新規の仕組みを要件 9 とセキュリティ境界に絞れる
- ✅ 段階ごとに止められ、受け口の調査結果を待たずに 1〜4 を進められる
- ❌ 段階 2 の隔離の方式（ゲスト firewall か VLAN か）を設計で先に決める必要がある
- ❌ 計画の量が多く、段階間の整合（通知経路・Infisical の方式）を設計で固定しておく必要がある

## 6. 規模とリスク

- **規模: XL**（2 週間超）。ノード追加と VM は S〜M だが、隔離の方式の新設、Infisical の新しい供給経路、ラインの新規構築、Alexa の外部連携が重なる。
- **リスク: High**。DMZ 内の管理面の遮断は既存ノードの firewall の有効化か VLAN の新設を伴う。Alexa の受け口はインターネットからの着信を新設する。8GB の資源で何が動くかは実測まで確定しない。

要件群ごとの内訳（試算上の目安）:

| 範囲 | 規模 | リスク | 理由 |
|---|---|---|---|
| ノード追加（8.4〜8.6） | S | Medium | 型はあるが、参加手順と corosync の記録が無く 4 ノードの quorum を扱う |
| サンドボックス VM と運用組み込み（1, 7, 8.1〜8.3） | M | Low | 既存の型に追加する |
| 隔離と到達範囲（2） | M | High | 同一 L2 の遮断の方式が新しく、既存ノードへ波及しうる |
| 人間の介入（3） | M | Medium | 到達手段の型はあるが、取り込みの保護が無い |
| 常駐と上限、非依存（4, 5） | L | High | 予算の上限の強制手段がプロバイダ依存で未確認 |
| k3s の余力（6） | M | Medium | code-server は容易、devplatform・Hermes は k8s 依存で見送りの可能性 |
| 生産ライン（9） | L〜XL | High | 外部連携と状態機械が新規 |

## 7. 設計段階で要調査の項目

1. 現在の corosync の設定（`two_node` / `wait_for_all` / `expected_votes`、3 ノード化後の値）と、4 ノード化したときの quorum の扱い（QDevice、投票数の調整の要否）。
2. OptiPlex 3010 の NIC の数と、corosync の link1（`172.16.0.0/16`、MTU 9000）を物理的にどう載せるか（他ノードの vmbr1 の物理構成を含む）。
3. DMZ 内の管理面の遮断の方式。Proxmox の datacenter firewall を有効にしたときの既存 3 ノードへの影響（Beszel・NFS・iSCSI・PBS・corosync）と、`bpg/proxmox` での宣言の可否。別案の専用 VLAN の場合のスイッチ・OPNsense の作業量。
4. OPNsense の sequence 15（DMZ → any の block）と 16（DMZ → any via Tailscale gw）の評価順と、DMZ から tailnet へ実際に到達できるか。
5. 宛先の列挙（要件 2.4）を FQDN 単位で担う手段（OPNsense の FQDN エイリアス、squid、サンドボックス内のプロキシ）と、Zenarmor の誤遮断との関係。
6. Infisical でサンドボックス専用のフォルダと machine identity を分ける方法と、既存の `/` 前提の消費者への影響。
7. Proxmox ホスト（PVE 9）自身のメモリ消費を引いた、サンドボックス VM に割ける実メモリ。code-server（2Gi × 2）・エージェント（Claude Code 等）・コンテナを載せたときの収まり。
8. Muse の到達形態（クラウドのサービスからサンドボックスへ入るのか、サンドボックス内で動くのか）と、その場合の認証・失効の手段。
9. Claude Max 付帯の API クレジットと Google AI Pro 付帯のクレジットの適用範囲（API キー・Claude Code・Gemini CLI のどれに効くか）、使用量・残高の取得手段、上限の強制手段（Anthropic Console の workspace の支出上限等）。
10. Claude Code をサンドボックスで常駐させる場合の認証方式（サブスクリプションか API キーか）と利用規約上の扱い。
11. Alexa カスタムスキルの日本語での自由発話の取り方（`AMAZON.SearchQuery` 等とキャリアフレーズの制約）、応答の制限時間、開発段階のスキルを自分のアカウントだけに限る方法（`userId` の照合等）。
12. Echo へのアナウンス読み上げの手段（Proactive Events / 通知 API の可否と、読み上げではなく通知ランプになる制約）。
13. Alexa の受け口をどこに置くか（サンドボックスへの着信、VPS / Cloudflare Tunnel 経由、AWS Lambda）と、要件 2 の到達範囲・要件 9.1 との整合。
14. エージェントが main へ push できず、運用者は直接 push を続けられる GitHub 側の設定（ruleset の bypass、エージェント用の fine-grained token / deploy key）。
15. devplatform と Hermes をサンドボックスへ移す場合の形（サンドボックス内の単一ノード k8s か、移さないか）。Hermes の kube-apiserver 依存と要件 2.2 の両立。
16. `gitops/apps/devplatform` と `hermes-agent` が参照する Gitea（`192.168.1.200`）の現状（`gitops-monorepo-gitea-retirement` は implemented）。Hermes を移す場合の PR 操作の参照先。
17. 通知経路を `backup-durability-and-alerting` の定める単一の経路に揃えたとき、ラインの完了・レビュー待ちの通知（要件 9.10）が同要件 4.4（対話的な連絡手段への逐次送信を用いない）と両立するか。

## 8. 要件と現状の食い違い

1. **「cluster0 の 3 台目ノード」**（Project Description）: cluster0 は既に n100・hp-z440・akishima の 3 ノード構成（`inventory.yml` の `proxmox_nodes`、steering の Cluster Management 節）。OptiPlex は 4 台目になる。
2. **「two_node の扱い」**（要件 8.4）: `two_node` は 2 ノード時代の前提。3 ノード化で既に解消しているか、未確認のまま残っているかがリポジトリから読めない（調査項目 1）。4 ノード化で quorum は 3 票になり、1 台の故障にしか耐えない点は 3 ノードと同じ。
3. **「OPNsense の設定適用は運用者の手作業」「ファイアウォール規則の宣言化そのもの」を対象外**（Boundary Context）: `opnsense-iac` が規則を `group_vars/opnsense/main.yml` で宣言し Ansible で適用する（implementation 段階）。規則の追加は宣言への追記で済み、手作業の前提は現状と合わない。手作業で残るのはインタフェース・VLAN の割り当て。
4. **「DMZ に置かれる」と「管理面へ到達できない」**（要件 2.1 / 2.3）: DMZ に Proxmox ノード・PBS・NAS・OPNsense が同居しており、OPNsense の規則では DMZ 内の到達を止められない。DMZ に置いたまま 2.3 を満たすにはホスト側の firewall が要り、別セグメントに置くなら 2.1 の文言の変更が要る。
5. **「Proxmox の既存ゲストには読み取りを含め触れない」と要件 2.6 / 6.2 / 8.4**: Proxmox の firewall を datacenter で有効にする場合、既存ノードのホスト通信へ影響しうる。k3s の資源使用量の実測（6.2）は既存ゲスト（k3s の VM）の読み取りにあたる可能性がある。境界の文言の範囲（ゲストの構成変更の禁止か、読み取りも含むのか）の明確化が要る。
6. **「既存の監視（Beszel、PBS）に相乗り」「異常は既存の通知経路で」**（Introduction、要件 8.1、9.10）: 既存の通知経路は `PORTFOLIO_DISCORD_WEBHOOK_URL` を使う `systemd_failure_notify` で、自宅基盤のアラートの宛先として位置づけが定まっていない。`backup-durability-and-alerting` は未承認で、正とすべき経路がまだ無い。
7. **OptiPlex のメモリ**: 要件は「8GB」を前提とし増設に触れないが、Dell の公称上限も 8GB で、購入しない前提では増設の余地が無い。Proxmox のホスト分を引くと、サンドボックスに割けるのは 8GB より少ない。要件 9.8 の仕掛かり数の上限の根拠になる。
8. **「devplatform のワークスペース機構の変更」を対象外としつつ devplatform をサンドボックスへ移す**（要件 6.1）: devplatform は k8s の operator で、移すには k8s ごと移す必要がある。k3s へのノード追加も対象外のため、移すとしたらサンドボックス内の別クラスタになり、8GB の制約と合わない可能性が高い。
9. **Hermes の移行と要件 2.2**: Hermes は kube-apiserver の資格情報（`workspaces` CRD・`pods/exec`）で devplatform を操作する。サンドボックスへ移して devplatform を k3s に残すと、本番クラスタの資格情報をサンドボックスに置くことになる。
10. **Alexa の受け口と要件 2**: 受け口はインターネットからの 443/TCP の HTTPS 着信を要する（Amazon 公式）。要件 2 は外向きの到達だけを定め、着信の例外を定めていない。
