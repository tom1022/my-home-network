# Requirements Document

## Project Description (Input)
TrueNAS を 27 へ更新し、Garage を TrueNAS 27 組込みの S3 互換サービス (TrueNAS Object Storage) へ置き換える。PBS は廃止する。PBS にしか退避が無い状態データをアプリ単位の退避へ移したうえで、宅外への退避先を Google Drive に一本化し、対象に重み付けをして送る。NAS は主に LightCraft で使う、よくアクセスしたい画像の置き場なので、宅外へ退避する。

## Introduction

退避の仕組みを、TrueNAS 27 を中心に組み直す。

現状、オブジェクト記憶は k3s 上の Garage (1 replica、k3s-agent-z440 に固定) が担い、利用者は CNPG `postgres-cluster` の継続的な退避 (バケット `cnpg-backups`) と devplatform (バケット `workspace`) の 2 つである。TrueNAS 27 はバケットごとに ZFS データセットを作る S3 互換サービスを組み込みで持つ。ユーザーの発言は「garageをtruenas27のネイティブのs3互換にしたほうがいい気がしている」で、その後に置き換えで進める指示があった。

PBS は k3s の 4 ノードと PBS 自身を毎晩 vzdump している。ノード自体はステートレスで、Terraform・Ansible・GitOps から作り直せる。ユーザーの発言は「PBSって必要？基本的にステートレスなので非効率的では？」「PBSは廃止の方向で」。ただし local-path の PVC のいくつかは PBS にしか退避が無いため、廃止の前にアプリ単位の退避へ移す。

宅外の退避は現在すべて Google Drive にある (Nextcloud の restic、Garage の tar、その他)。NAS については「NASは主にLightCraftで使うよくアクセスしたい画像を保存しておく場所なのでオフサイトバックアップはしたい」「重み付けをしたうえでGoogleDriveへバックアップしたい」との発言がある。

TrueNAS 27 への更新について、ユーザーの発言は「ミッションクリティカルではないので27へのアップグレードをそこまで否定する意味が分からない」。

## Boundary Context

- **In scope**:
  - TrueNAS の 27 系への更新と、更新後の既存機能の維持
  - Garage から TrueNAS Object Storage への置き換え (CNPG・devplatform の接続先の切り替えと、Garage の撤去)
  - PBS にしか退避が無い状態データの、アプリ単位の退避への移行
  - PBS の廃止と、PBS が使っていた資源・宣言の撤去
  - 宅外への退避先の Google Drive への一本化と、対象への重み付け
  - NAS の画像の宅外への退避
- **Out of scope**:
  - Gitea (192.168.1.200) は 2026-12-31 時点で応答しない。本 spec では扱わない
  - TrueNAS Object Storage の有償機能 (versioning、object lock)。現状の Garage でも誰も使っていない
  - k3s ノードそのものの退避。ノードはステートレスで、宣言から作り直す
  - devplatform-db の退避。意図的に退避の対象外としている現状を変えない
- **Adjacent expectations**:
  - spec `agent-sandbox-node` (requirements-generated) は、監視・通知と作業状態の退避で PBS への相乗りを前提にしている。この書き換えは同 spec の担当が行い、本 spec はその要件を取り込まない
  - spec `nextcloud-k3s-migration` (implemented) が確立した Nextcloud の restic による退避 (宅内の `zfs-backup` と、Google Drive への `restic copy`) は、本 spec の宅外の退避の対象の 1 つとして扱う
  - spec `proxmox-ve9-upgrade` (implemented) は PBS を 4 系へ上げた。本 spec の PBS の廃止はその結果を前提にした撤去である
  - TrueNAS 本体の構成は `terraform-truenas/` で宣言されている (spec `truenas-storage-consolidation` 要件 2)。本 spec が加える構成も同じ場所に宣言する

### 既存 spec との関係

`backup-durability-and-alerting` と `truenas-storage-consolidation` について、ユーザーは「backupとconsolidationはもはや私が内容を覚えていない」と述べている。両 spec の条文はユーザーの決定として扱わず、本 spec の要件にも持ち込まない。重なり・矛盾を次に列挙する。持ち込むかどうかの判断が要るものは「確認事項」に回す。

| ID | 既存 spec の条項 | 本 spec との関係 |
|---|---|---|
| R-1 | backup-durability 要件 2.2 (既存の外部の記憶領域を使う) | 重なる。本 spec 要件 5.1 (Google Drive への一本化) と同趣旨 |
| R-2 | backup-durability 要件 2.3 (上限は契約容量のうち 4 TB) | 重なる。本 spec では未採用。確認事項 C-2 |
| R-3 | backup-durability 要件 2.4 (複製先の使用量の把握と上限接近の検知) | 重なる。本 spec では未採用。確認事項 C-3 |
| R-4 | backup-durability 要件 2.5 (提供元が内容を読めない形) | 重なる。本 spec 要件 5.3 に置いた。確認事項 C-1 |
| R-5 | backup-durability 要件 2.6 (PBS のデータストアを複製の対象に含める) | 矛盾する。本 spec 要件 4 で PBS を廃止するため対象が無くなる |
| R-6 | backup-durability 要件 2.7・2.9 (`gitops-apps` の実体の複製と復元検証) | 影響なし。本 spec は扱わない |
| R-7 | backup-durability 要件 2.8 (Gitea を対象外とする根拠の記述) | 影響なし。Gitea は本 spec の対象外 |
| R-8 | backup-durability 要件 2.10 (既存の宅外の複製の復元検証) | 重なる。本 spec では未採用。確認事項 C-5 |
| R-9 | backup-durability 要件 2.11 (上限に収まらないときの優先順位) | 重なる。本 spec 要件 6 (重み付け) が置き換える |
| R-10 | backup-durability 要件 3.1〜3.4・3.6・3.7 (PBS の prune・verify・GC とその宣言・通知、PBS 自身の永続状態) | 置き換わる。本 spec 要件 4 で PBS を廃止するため不要になる |
| R-11 | backup-durability 要件 3.5 (記憶装置の検査の定期実行と未実行の検知) | 影響なし。PBS に依らない。TrueNAS の scrub が該当する |
| R-12 | backup-durability 要件 1 (退避の書庫の完全性の検証) | 影響を受ける。本 spec 要件 3 で増えるアプリ単位の退避に適用するか未定。確認事項 C-4 |
| R-13 | backup-durability 要件 4.5 (仮想化基盤の退避失敗の通知) | 置き換わる。vzdump が無くなるため対象が無くなる |
| R-14 | backup-durability 要件 4.15 (k3s の CronJob・Job の失敗の通知) | 影響を受ける。本 spec 要件 3 の退避が Job で動く場合に該当する。確認事項 C-7 |
| R-15 | backup-durability 要件 5.1 (認証基盤の退避を実体と異なる場所へ) | 重なる。本 spec 要件 3 が kanidm-data を含む |
| R-16 | backup-durability 要件 5.3〜5.6 (認証基盤の退避の世代確認・通知・復元検証・版情報) | 重なる。本 spec では未採用。確認事項 C-6 |
| R-17 | backup-durability 要件 7 (退役したゲストの退避の扱い) | 影響を受ける。PBS の廃止で PBS が保持する全世代が消える。確認事項 C-8 |
| R-18 | backup-durability 要件 8.1 (退避の対象の件数と内訳をプロジェクトの記憶と一致させる) | 影響を受ける。本 spec 要件 4.5 で退避の記述が変わる |
| R-19 | backup-durability 要件 10.2 (VM 105 に触れない) | 影響なし。VM 105 は spec `nextcloud-k3s-migration` で撤去済み |
| R-20 | backup-durability 要件 10.3 (世代の削除前に残る世代からの復元を確認) | 重なる。本 spec 要件 4.2 が PBS の廃止の範囲で同趣旨を持つ。それ以外の削除への適用は未採用 |
| R-21 | consolidation 要件 1.1 (TrueNAS CE 25.10.8 "Goldeye" で稼働する) | 矛盾する。本 spec 要件 1 (27 系) が置き換える |
| R-22 | consolidation 要件 3.2 と決定 D-1 (Garage の実体と PBS のデータストアの機能を保つ。Garage の実体は日次スナップショット 7 世代) | 置き換わる。本 spec 要件 2・4 で Garage と PBS を撤去する |
| R-23 | consolidation タスク 7.2 (Gen10 の再起動後に Garage・PBS を含む全サービスが戻る) | 影響を受ける。本 spec の完了後は Garage・PBS の部分が対象外になる。同タスクは同 spec が扱う |
| R-24 | consolidation タスク 7.3 (Garage の `data_dir` の日次スナップショット 7 世代と scrub の確認) | 影響を受ける。Garage の部分は本 spec の完了後に対象が無くなる。scrub の部分は影響なし |
| R-25 | consolidation 要件 2 (TrueNAS 本体の構成の宣言と冪等性) | 重なる。本 spec 要件 1.3・2.5 が同じ宣言を引き継ぐ |
| R-26 | consolidation 決定 D-6 (TrueNAS 自身の構成は標準の設定 DB の保存を超えて退避しない) | 影響なし |

### 確認事項

既存 spec の条文のうち、本 spec の要件へ持ち込むか判断が要るもの。

- **C-1** 宅外の複製を提供元が読めない形にするか (backup-durability 要件 2.5)。以前ユーザーが承認しかけた方針。現状、Nextcloud の restic は restic のリポジトリ暗号化で読めない形だが、Garage の退避は tar を平文で `gdrive:backup/garage` に送っている。選択肢: 採用する / 採用しない。推奨: 採用する (本 spec 要件 5.3 として置いてある)。
- **C-2** 宅外の総量に上限 4 TB を置くか (backup-durability 要件 2.3)。Google Drive は総容量 5TiB、使用 290.6GiB。本 spec で増える候補は、画像の置き場 `zfs-pool/nas/smb` の 360G (データセット全体) と、要件 3 の PVC の実使用量の合計約 8G。選択肢: 4 TB を上限として要件に入れる / 入れない。推奨: 入れる (現状の見込みでは十分収まり、制約にならない)。
- **C-3** Google Drive の使用量を把握し、上限に近づいたことを検知できるようにするか (backup-durability 要件 2.4)。選択肢: 要件に入れる / 入れない。推奨: C-2 を採用するなら入れる。
- **C-4** 本 spec 要件 3 のアプリ単位の退避に、書庫の大きさの突き合わせ等の完全性の検証 (backup-durability 要件 1) を求めるか。選択肢: 要件に入れる / 入れない。推奨: 入れない (本 spec 要件 4.2 の復元の確認で廃止時点の成立は確かめる)。
- **C-5** Google Drive 上の既存の複製 (Nextcloud の restic) と本 spec で加える複製について、復元が成立することを実地に確かめるか (backup-durability 要件 2.10)。選択肢: 要件に入れる / 入れない。推奨: 本 spec で加える複製についてだけ入れる。
- **C-6** kanidm の退避について、世代数の確認・失敗時の通知・復元検証・版情報の付与 (backup-durability 要件 5.3〜5.6) を求めるか。選択肢: 要件に入れる / 入れない。推奨: 入れない (本 spec 要件 3 と 4.2 で退避先の分離と復元の成立は満たす)。
- **C-7** 本 spec 要件 3 の退避が k3s の CronJob・Job で動く場合、その失敗を通知するか (backup-durability 要件 4.15)。通知の宛先は未定。選択肢: 要件に入れる / 入れない。推奨: 入れる。宛先は別途ユーザーに聞く。
- **C-8** PBS の廃止で、PBS が保持するすべての世代が消える (backup-durability 要件 7)。今の PVE に存在しないゲストの退避は次の 3 つ: vm/201 (旧 NAS の VM、unified-identity-directory で撤去済み。最新 2026-12-29、3 世代)、ct/100 (ollama。最新 2026-09-03、2 世代)、ct/113 (MariaDB。最新 2026-09-03、5 世代)。vm/9001 は現存するテンプレート。選択肢: すべて捨てる / 指定したグループを取り出して TrueNAS に残してから捨てる。推奨: すべて捨てる (vm/201 のデータは TrueNAS へ移行済みで、ct/100・ct/113 は 4 か月前に役目を終えている)。
- **C-9** NAS の画像の宅外への退避に、`zfs-pool/nas/smb` の `Videos` と `backup` を含めるか。データセット全体は 360G で、ディレクトリ別の容量は truenas_admin の権限では測れていない。選択肢: 含める / 含めない / 設計で容量を測ってから決める。推奨: 設計で容量を測ってから決める。

### 実測で確定した事実 (2026-12-31)

- TrueNAS の稼働版は 25.10.8 (`/etc/version` と `system.version` が一致)。
- `zfs-pool/nas/smb` の直下は `LightCraft`、`LightCraft Exports`、`Videos`、`backup` の 4 ディレクトリ。
- Garage の `default-bucket` は空 (0B) で鍵の紐付けが無い。リポジトリ内の参照は `gitops/apps/garage/values.yaml` のバケットの宣言だけ。
- PBS のデータストアには、PVE のゲスト (150〜153、202) のほかに `host/samba-ad`、退役したゲスト (vm/201、ct/100、ct/113)、現存するテンプレート vm/9001 の退避と、VPS のメールの退避 (`mail-backup/`、日次の tar.gz) がある。
- `terraform-truenas/` は provider `truenas/truenas` を 1.9.3 に固定している。`truenas_s3_config` と `truenas_s3_access_key` は v1.9.0、`truenas_s3_bucket` は v1.10.0 で追加され、どれも TrueNAS 27.0 以降向け。1.9.3 の README で「Fully tested」なのは 25.10 と 26.0 で、27.0 は表に無い。v1.10.0 以降は、27.0 では細かい権限ロールが拒否され、定義済みのグループロール (`SHARING_ADMIN` 等) だけが使える。
- `gdrive:backup/Inspiron` (9.5GiB) は旧ノート PC の Ubuntu と Windows のホームの退避で、最終更新は 2026-09-05。本 spec は触れない。

### 未確認の事実

推測で埋めず、設計の段階で実測・公式ドキュメントにより確定させる。

- **U-2** 未確認: TrueNAS Object Storage が SigV4 の署名を受け付けること。公式ドキュメントに明記が無い。devplatform は SigV4 を自前で実装している。
- **U-3** 未確認: TrueNAS Object Storage が lifecycle に対応するか。現状の利用者は lifecycle を使っていない (CNPG の世代の整理は barman の retentionPolicy が行う)。
- **U-4** 未確認: TrueNAS 27 の Cloud Sync Task のエディション制限と、Terraform provider での宣言の可否。
- **U-7** 未確認: devplatform の `workspace` バケットの中身 (936KiB) と旧 `garage-pvc` (666M) の中身を、新しい置き場へ移す必要があるか。
- **U-12** 未確認: メモリ 8GB の Gen10 で、TrueNAS Object Storage を既存の役割 (iSCSI、SMB、DC の VM) と同時に動かせるか。

## Requirements

### Requirement 1: TrueNAS の 27 系への更新
**Objective:** As a ホームラボ運用者, I want TrueNAS を 27 系へ上げたい, so that 組込みの S3 互換サービスを使える

#### Acceptance Criteria
1. The TrueNAS shall TrueNAS 27 系で稼働する。具体的な版は設計で決める。
2. When 更新が完了したとき, the TrueNAS shall 更新前に提供していた機能 (iSCSI の各 target、AD 認証による SMB 共有、DC の VM、管理画面の証明書、アラート、スナップショット、scrub) を引き続き提供する。
3. When 更新が完了したとき, the TrueNAS の宣言 shall 再適用で差分を生じない。
4. The 更新作業 shall プール上のデータを失わない。
5. The プロジェクトの記憶 shall TrueNAS の稼働版を実機と一致させる。

### Requirement 2: Garage の TrueNAS Object Storage への置き換え
**Objective:** As a ホームラボ運用者, I want オブジェクト記憶を TrueNAS 27 の組込みの S3 互換サービスに移したい, so that k3s 上で自前の Garage を維持しなくて済む

#### Acceptance Criteria
1. The TrueNAS Object Storage shall CNPG `postgres-cluster` の継続的な退避と devplatform に、それぞれ専用のバケットを提供する。
2. When CNPG の接続先を切り替えたとき, the CNPG `postgres-cluster` shall 新しい置き場に、そこから復元できる base backup と WAL を持つ。
3. When devplatform の接続先を切り替えたとき, the devplatform shall バケット `workspace` に依存する機能と、現在 garage CLI に依存している Job の役割を、新しい置き場に対して成立させる。
4. Where Garage のバケットに移す必要のある中身がある場合, the 移行作業 shall その中身を新しい置き場へ移す。`default-bucket` は空 (0B) で鍵の紐付けも無いため移さない。`workspace` (936KiB) と、旧 local-path の `garage-pvc` (実使用 666M) の中身の扱いは設計で決める (U-7)。
5. The TrueNAS Object Storage の構成 (サービス、バケット、アクセスキー) shall 本リポジトリのコードで宣言し、シークレットを Infisical から供給する。
6. When すべての利用者が新しい置き場で動作したことを確かめた後, the 構成 shall Garage のワークロード、Garage の実体の zvol (`zfs-pool/vm-152-disk-0`) とその iSCSI target、Garage のバックアップ CronJob、Garage への経路の宣言を撤去する。旧 local-path の `garage-pvc` と、メタデータの置き場 (`/var/lib/garage-metadata`) も撤去の対象に含む。
7. If Garage の撤去の後に Garage を参照する宣言が残っている場合, then the 撤去作業 shall 当該の参照を取り除く。

### Requirement 3: PBS にしか退避が無い状態データのアプリ単位の退避
**Objective:** As a ホームラボ運用者, I want PBS の vzdump に頼っていた状態データを、アプリ単位で退避したい, so that PBS を廃止しても状態データを失わない

#### Acceptance Criteria
1. The アプリ単位の退避 shall 現在 PBS にしか退避が無い次の PVC を対象にする: mailbox-data (1.9M)、kanidm-data (6.2M)、minecraft-bedrock-data (752M)、hermes-agent-data (1.5G)、code-server-home (4.0G)、home-assistant-home-assistant-0 (194M)、nextcloud-db-1 (1.3G)、clamav-db (169M)。実使用量は 2026-12-31 の実測で合計約 8G。devplatform の PVC は devplatform-db-cluster-1 だけで、意図的な対象外とする (要件 3.4)。postgres-cluster-1 は CNPG の継続的な退避 (要件 2) で守る。
2. The アプリ単位の退避 shall 退避の出力を、退避対象と同じ PVC とは別の物理的な記憶装置に置く。kanidm と Crafty のように現在の出力先が同じ PVC にあるものも含む。
3. The アプリ単位の退避 shall 定期的に実行され、宣言として本リポジトリに保持される。退避の方式と保存先は設計で決める。
4. Where 対象を再生成可能と判断して退避の対象外にする場合, the 宣言 shall 対象外とした理由を記録する。devplatform-db は意図的な対象外として扱う。
5. When アプリ単位の退避を有効にしたとき, the 退避 shall 当該のアプリの状態を、退避から復元できる。
6. The 移設作業 shall PVE のゲスト以外で PBS を宛先にしている退避を、PBS の廃止の前に別の置き場へ移す。対象は、samba-ad の `proxmox-backup-client` による退避 (グループ `host/samba-ad`、`samba_ad_dc` ロール) と、VPS のメール基盤の退避を PBS の LXC 202 がデータストア直下の `mail-backup/` へ取り込む経路 (`mail_backup` ロール)。移す先は設計で決める。

### Requirement 4: PBS の廃止
**Objective:** As a ホームラボ運用者, I want PBS を廃止したい, so that ステートレスなノードを毎晩丸ごと退避する非効率をなくす

#### Acceptance Criteria
1. While 要件 3 の対象のいずれかで、アプリ単位の退避が有効になっていない間, the 構成 shall PBS による退避を止めない。
2. When PBS を廃止する前に, the 廃止作業 shall 要件 3 の各対象について、アプリ単位の退避から復元が成立することを確かめる。
3. When PBS を廃止したとき, the 構成 shall vzdump のジョブ、PBS の LXC 202、データストアの zvol (`zfs-pool/pbs-datastore`) とその iSCSI target、Proxmox VE のストレージ登録を撤去し、プールの領域を返す。
4. The 宣言 shall PBS を参照する定義 (Terraform、Ansible のロール・インベントリ・playbook、管理画面の証明書の対象、`samba_ad_dc` ロールの PBS への退避、`mail_backup` ロールの宛先) を残さない。
5. The プロジェクトの記憶 shall PBS を稼働中の退避基盤として記述しない。

### Requirement 5: 宅外への退避先の Google Drive への一本化
**Objective:** As a ホームラボ運用者, I want 宅外への退避先を Google Drive に揃えたい, so that 宅外の退避を 1 つの置き場で見渡せる

#### Acceptance Criteria
1. The 宅外への退避 shall 既存の Google Drive の契約だけを宛先とする。
2. The 宅外への退避 shall 宣言として本リポジトリに保持される。送る仕組みは設計で決める。
3. The 宅外に置く複製 shall 提供元が内容を読み取れない形にする (確認事項 C-1)。
4. When Garage を撤去したとき, the 宅外への退避 shall Garage の退避 (`gdrive:backup/garage`) を送らなくなる。既存の複製の扱いは設計で決める。
5. The Nextcloud の restic による宅外への複製 shall 一本化の後も途切れない。

### Requirement 6: 宅外への退避の重み付け
**Objective:** As a ホームラボ運用者, I want 宅外へ送る対象に重みを付けたい, so that 大事なものを優先して守れる

#### Acceptance Criteria
1. The 宅外への退避 shall 対象ごとに重みを持ち、その重みを宣言として保持する。
2. The 重み付け shall 宅外へ送る対象と送らない対象を、一覧として読み取れる形にする。
3. The 重みの順序と、重みが何に効くか (対象への採否、頻度、保持世代など) shall 設計で決める。
4. The 重み付けの対象の候補 shall NAS の画像、要件 3 のアプリ単位の退避、CNPG の継続的な退避、Nextcloud の restic の複製を含む。

### Requirement 7: NAS の画像の宅外への退避
**Objective:** As a ホームラボ運用者, I want LightCraft で使う画像を宅外にも置きたい, so that 自宅の設備を失っても画像を失わない

#### Acceptance Criteria
1. The 宅外への退避 shall NAS の画像の置き場を Google Drive へ複製する。
2. The 退避の対象 shall `zfs-pool/nas/smb` のうち `LightCraft` と `LightCraft Exports` を含む。同じデータセットにある `Videos` と `backup` を含めるかは確認事項 C-9 で決める。
3. When NAS の画像が追加・変更されたとき, the 宅外への退避 shall 定期的な実行の中でその変更を反映する。頻度は設計で決める。

### Requirement 8: 実施における制約
**Objective:** As a ホームラボ運用者, I want 置き換えの過程でデータを失いたくない, so that 退避を組み直す作業が退避を損なわない

#### Acceptance Criteria
1. The 運用者 shall 永続データを失う操作 (PBS のデータストア、Garage の実体、Google Drive 上の既存の複製の削除) の前に、対象と影響範囲を示して承認を得る。
2. The 構成 shall シークレットを Infisical から供給し、リポジトリに平文で置かない。
3. When 宣言の適用を繰り返したとき, the 構成 shall 2 回目以降に変更を生じさせない。
