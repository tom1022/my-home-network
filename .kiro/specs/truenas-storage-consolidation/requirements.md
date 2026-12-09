# Requirements Document

## Project Description (Input)
HPE MicroServer Gen10 の TrueNAS Community Edition 本体と、その構成(ネットワーク、プール、NFS、iSCSI、scrub、SSH のサービス)をコードで宣言する。hp-z440 の HDD 2 台(`sdc`、`sdb`)を Gen10 へ移設し、移設後も各 HDD の役割を保つ。PBS のデータストアを移行する。`sdb` の移設の時点で Nextcloud の宅内の退避先が未用意なら、TrueNAS 上に用意する。Samba AD DC、TrueNAS の AD 参加と SMB・SSH の認証、NAS のデータ移行は spec `unified-identity-directory` が扱う。

## Introduction
データ用ディスクを Gen10 の TrueNAS にまとめ、NAS と DC を置く土台にする。

Gen10 はメモリ 8GB、NIC 2 つ(LAN 側とストレージ側)である。TrueNAS CE 25.10.8 は Gen10 で既に稼働している(`192.168.1.10`)。導入は手作業で済んでおり、構成の宣言はまだ無い。

hp-z440 の `sdc` は Nextcloud の本番データ、Garage の実体、PBS のデータストアを載せ、`sdb` は移行元の VM 105 の領域である。本 spec は 2 台を Gen10 へ移し、各役割の消費者へ記憶領域を出し直して、各役割の機能とデータを保つ。

## Boundary Context
- **In scope**:
  - Gen10 への TrueNAS Community Edition 25.10.8 "Goldeye" の導入。起動用ディスクは余っている HDD を使う
  - TrueNAS 本体の構成と、その宣言: ネットワーク、プール、NFS、iSCSI、scrub、SSH のサービス
    - アドレスは `192.168.1.10`(決定 D-5)。iSCSI と NFS の通信はストレージ側(`172.16.0.10`)に通す(決定 Q-17)。ストレージ側の NIC `enp2s0f1` は既存の 172.16 のセグメントに結線し、PVE ノードのネットワークは変えない(決定 Q-18)
  - hp-z440 の HDD 2 台の Gen10 への移設と、移設後の各役割の維持
    - `sdc`(4TB、ST4000VN006、`zfs-pool`): Nextcloud の本番データ(`vm-152-disk-1`)、Garage の実体(`object_storage`)、PBS のデータストア(`subvol-202-disk-0`)
    - `sdb`(1.8T): 現在は VM 105 の領域
  - 移設後に、各役割の消費者へ記憶領域を iSCSI で出し直すこと(決定 D-1): VM 152 と VM 201 のゲストの iSCSI 接続、hp-z440 の PBS のデータストア。Garage の実体は vzdump の対象から外れ、TrueNAS の日次スナップショット(7 世代)で置き換える(決定 D-1)
  - PBS のデータストアの移行(新しい zvol(600G)と iSCSI に写す。決定 D-2)
  - `sdb` の移設の時点で spec `nextcloud-k3s-migration` のタスク 11(`/dev/sdb` の転用と退避の全段の有効化)が完了していない場合の、Nextcloud の宅内の退避先の用意と退避の全段の有効化
- **Out of scope**:
  - spec `unified-identity-directory` が扱うもの: Samba AD DC の VM と Samba AD、TrueNAS の AD 参加と SMB・SSH の認証、メール基盤の認証の切り替え、現 NAS(VM 201)のデータの移行と VM 201 の撤去、DC の名前解決
  - `sdc` の移設の前の、PBS のデータストアの複製(決定 Q-14)
  - TrueNAS 自身の構成の、標準の日次の設定 DB の保存を超える退避。TrueNAS 自身の構成は Terraform と Infisical から作り直す(決定 D-6)
- **Adjacent expectations**:
  - spec `unified-identity-directory` は本 spec に依存する。同 spec は DC の VM の zvol を `zfs-pool` に置くため、DC の構築は本 spec による `sdc` の移設の後になる。依存は一方向で、本 spec は同 spec に依存しない
  - `sdc` の移設は、spec `nextcloud-k3s-migration` のタスク 10.1(Pi-hole の参照が残っていないことの確認)の完了を前提にする(決定 Q-13)。`sdc` の移設で hp-z440 と一緒に VM 105 が止まることは、同 spec の関門 A2 の外の停止として許される(決定 Q-12)
  - Nextcloud の宅内の退避先を spec `nextcloud-k3s-migration` と本 spec のどちらが用意するかは実装順で決まる。同 spec のタスク 11 が `sdb` の移設より前に完了していれば、本 spec は `sdb` 上の退避先を移設後も保つ(要件 3)。完了していなければ本 spec が用意する(要件 4)。宅内の退避先が満たすべき条件は同 spec の要件 8 が定める

## Requirements

### Requirement 1: TrueNAS の導入
**Objective:** As a 管理者, I want Gen10 に TrueNAS を導入すること, so that NAS と DC を TrueNAS でまとめて管理できる

#### Acceptance Criteria
1. The Gen10 shall TrueNAS Community Edition 25.10.8 "Goldeye" で稼働する
2. The TrueNAS shall 余っている HDD を起動用ディスクに使う

### Requirement 2: 宣言的な管理
**Objective:** As a 管理者, I want TrueNAS 本体の構成を IaC で再現できること, so that 作り直しても同じ状態に戻せる

#### Acceptance Criteria
1. The 構成 shall TrueNAS 本体の構成(ネットワーク、プール、NFS、iSCSI、scrub、SSH のサービス)を、本リポジトリまたは `gitops-apps` のコードで宣言する
2. The 構成 shall シークレットを Infisical から供給し、リポジトリに平文で置かない
3. When 構成の適用を繰り返す, the 構成 shall 2 回目以降に変更を生じさせない

### Requirement 3: HDD の移設と各役割の維持
**Objective:** As a 管理者, I want hp-z440 の HDD 2 台を Gen10 へ移しても各 HDD の役割が保たれること, so that データ用ディスクを TrueNAS にまとめても既存のサービスが機能を失わない

#### Acceptance Criteria
1. The 移設作業 shall hp-z440 の `sdc`(4TB、`zfs-pool`)と `sdb`(1.8T)を Gen10 へ移設する
2. When `sdc` の移設が完了する, the 構成 shall Nextcloud の本番データ(`vm-152-disk-1`)・Garage の実体(`object_storage`)・PBS のデータストア(`subvol-202-disk-0`)のそれぞれの機能を保つ
3. The 移設作業 shall `sdc` 上の各役割のデータを失わずに移設する
4. The 移設作業 shall `sdb` を、spec `nextcloud-k3s-migration` による VM 105 の撤去の後に移設する
5. When `sdb` の移設が完了する, the 構成 shall 移設の時点で `sdb` が担っていた役割の機能を保ち、そのデータを失わない

### Requirement 4: Nextcloud の宅内の退避先
**Objective:** As a ホームラボ運用者, I want `sdb` の移設の時点で Nextcloud の宅内の退避先が未用意なら TrueNAS 上に用意すること, so that spec `nextcloud-k3s-migration` が定める退避の全段が動く

#### Acceptance Criteria
1. If `sdb` の移設の時点で spec `nextcloud-k3s-migration` のタスク 11 が完了していない, then the 構成 shall Nextcloud の宅内の退避先を TrueNAS 上に用意する
2. The 宅内の退避先 shall Nextcloud の本番データと物理的に異なるディスクに置く
3. The 宅内の退避先 shall spec `nextcloud-k3s-migration` の要件 8 が宅内の退避先に求める条件を満たす
4. When 宅内の退避先を用意する, the 構成 shall Nextcloud の退避の全段(宅内への取得と、宅内から宅外への複製)を有効にする
5. When 宅内の退避先の使用率が定めた閾値を超える, the 監視 shall 既存の通知経路へ通知する
