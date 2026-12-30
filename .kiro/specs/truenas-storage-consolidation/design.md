# Design Document

## Overview
**Purpose**: HPE MicroServer Gen10 で稼働中の TrueNAS Community Edition 25.10.8 の構成をコードで宣言し、hp-z440 のデータ用 HDD 2 台(`sdc`、`sdb`)を Gen10 へ移して、各役割の消費者へ iSCSI で記憶領域を出し直す。NAS と DC を TrueNAS に置く spec `unified-identity-directory` の土台になる。

**Users**: 管理者は `terraform-truenas/` を適用して TrueNAS を宣言どおりに保ち、作り直しても同じ状態に戻す。消費者(k3s-agent-z440 の Nextcloud と Garage、VM 201 の NAS、hp-z440 の PBS)は、移設の前と同じマウント先で同じデータを使う。

**Impact**: `zfs-pool`(`sdc`)は TrueNAS が import し、既存の zvol を iSCSI で元の消費者のゲストに出す。PBS のデータストアは新しい zvol へ写す。`sdb` は、場合 A(既存の `zfs-backup` をそのまま移す)では `sdc` と同じ hp-z440 の停止で移し、場合 B(TrueNAS 上に用意する)では VM 105 の撤去の後に移す。Nextcloud の宅内の退避先として保つか用意する。hp-z440 の PVE のストレージ `zfs-pool`・`zfs-backup` と、`zfs-pool` の監視は TrueNAS 側へ移る。

### Goals
- TrueNAS 本体の構成(ネットワーク、プール、NFS、iSCSI、scrub、SSH のサービス)を `terraform-truenas/` で宣言し、2 回目の plan で差分が出ない(2.1〜2.3)
- `sdc` と `sdb` を Gen10 へ移しても、各役割のデータを失わずに機能が続く(3.1〜3.5)
- `sdb` の移設の時点で宅内の退避先が無ければ、TrueNAS 上に用意して退避の全段を動かす(4.1〜4.5)

### Non-Goals
- spec `unified-identity-directory` の範囲: Samba AD DC の VM、TrueNAS の AD 参加と SMB・SSH の認証、`br0`、NAS の dataset と共有、現 NAS のデータの移行と VM 201 の撤去、メール、DC の名前解決
- `sdc` の移設の前の、PBS のデータストアの複製(決定 Q-14)
- TrueNAS 自身の構成の、標準の日次の設定 DB の保存を超える退避(決定 D-6)
- spec `nextcloud-k3s-migration` の文書と、退避の CronJob の中身の変更

## Boundary Commitments

### This Spec Owns
- Gen10 の TrueNAS の導入の確認と、その宣言 `terraform-truenas/`(ネットワーク、プール、zvol、定期スナップショット、scrub、NFS、iSCSI、SSH、サービス、アラートの送り先)
- `sdc` と `sdb` の移設と、移設後に各役割の消費者へ記憶領域を出し直すこと(k3s-agent-z440 と VM 201 のゲストの iSCSI 接続、hp-z440 の PBS のデータストアの iSCSI 接続)
- iSCSI の initiator の Ansible role `iscsi_initiator`
- PBS のデータストアの移行(新しい zvol、LXC 202 の `mp0` の切り替え)
- 要件 4 の条件のときの、Nextcloud の宅内の退避先の用意
- 移設に伴う hp-z440 の PVE のストレージ `zfs-pool`・`zfs-backup` の登録の撤去と、`host_health` の `zfs-pool` の監視の撤去

### Out of Boundary
- spec `unified-identity-directory` が本 spec の上に足すもの: `br0` と DC の VM、AD 参加と idmap、SSH の `password_login_groups`、SMB、NAS 用の dataset・NFS の共有(Nextcloud の `/mnt/smb`、gitea)、NAS のデータの移行、VM 201 の撤去とともに消える `nas-data` の iSCSI の target
- 退避のオフサイトへの複製(spec `backup-durability-and-alerting`)
- spec `nextcloud-k3s-migration` のタスク 11 の実装そのもの(場合 A では本 spec は移設だけを行う)

### Allowed Dependencies
- Proxmox(`terraform/` の `vms`・`containers`)、PBS(LXC 202)
- `storage_disk` role(`agent_data_disks`)、`nas` role(VM 201 の撤去まで)
- gitops-apps の `apps/nextcloud`(退避の CronJob、場合 B だけ)
- Infisical(`infisical run`)、HCP Terraform(state)
- 既存の通知経路(Discord の webhook `PORTFOLIO_DISCORD_WEBHOOK_URL`、Beszel の `Disk` アラート、`systemd_failure_notify`)

### Revalidation Triggers
- TrueNAS のメジャー更新(26 系)。iSCSI の extent の扱い、アラートの送り先の種類、REST の廃止(27)が変わりうる
- terraform-provider-truenas の更新(完全一致で固定する)
- hp-z440 側の OpenZFS の更新と `zpool upgrade`(移設前)
- TrueNAS のアドレス(`192.168.1.10`・`172.16.0.10`)の変更。iSCSI の portal と initiator の接続先が連動する
- spec `nextcloud-k3s-migration` のタスク 11 の宅内の退避先の形(プール名・マウント先・ラベル)の変更
- spec `unified-identity-directory` が `enp2s0f0` を `br0` へ移すこと。`network.tf` の `enp2s0f0` の宣言を同 spec が書き換える

## Architecture

### Existing Architecture Analysis
- hp-z440 の `zfs-pool`(`sdc`)に、Nextcloud の本番データ(`vm-152-disk-1`、xfs)、Garage の `data_dir`(`vm-152-disk-0`、xfs)、現 NAS のデータ(`vm-201-disk-0`、ext4)、PBS のデータストア(`subvol-202-disk-0`)がある。`sdb` は VM 105 の領域。
- 消費者はディスクを `storage_disk` role で FS のラベルから見つけてマウントする(k3s-agent-z440 の `agent_data_disks`、VM 201 の `nas` role)。ラベルが無いときの代わりの探し方は SCSI アドレス。
- hp-z440 の `host_health` が `zfs-pool` の状態と scrub を見ている。
- Gen10 の TrueNAS は手作業で導入済みで(`192.168.1.10`)、宣言は無い。
- 詳細は `research.md` の「実機の読み取り調査」。

### Architecture Pattern & Boundary Map

```mermaid
graph LR
    subgraph Gen10
        TrueNAS
        ZfsPool[zfs-pool sdc]
        ZfsBackup[zfs-backup sdb]
    end
    TrueNAS --> ZfsPool
    TrueNAS --> ZfsBackup
    K3sAgentZ440 -->|iSCSI 172.16| TrueNAS
    Nas201 -->|iSCSI 172.16| TrueNAS
    HpZ440 -->|iSCSI 172.16| TrueNAS
    Pbs[LXC 202 PBS] -->|bind mount| HpZ440
    Nextcloud --> K3sAgentZ440
    Garage --> K3sAgentZ440
    TrueNAS -->|alerts| Discord
```

- **Selected pattern**: 記憶領域を TrueNAS に集め、ブロックを iSCSI で消費者のゲスト(hp-z440 はホスト)に出す。消費者は FS とマウント先を自分で持つ。
- **Domain boundaries**: TrueNAS はプール・zvol・iSCSI の target を持つ。消費者は initiator と FS とマウントを持つ。1 つの zvol は 1 つの消費者だけに出す。
- **Existing patterns preserved**: 宣言は独立した Terraform ルートモジュールと HCP の state(`terraform-kanidm/` と同じ形)。ホストの構成は Ansible role。シークレットは Infisical(Terraform は `TF_VAR_`、Ansible は `lookup('env')`)。消費者のデータディスクは `agent_data_disks`(`storage_disk` role)。
- **Steering compliance**: 実体(Nextcloud、Garage、PBS、退避)は HDD に置く。Nextcloud の本番(`sdc`)と宅内の退避先(`sdb`)を同じディスクに置かない。Garage の `data_dir` は同じ `sdc` 上のスナップショットで守る(決定 D-1 で受け入れた例外)。

### Technology Stack

| Layer | Choice / Version | Role in Feature | Notes |
|-------|------------------|-----------------|-------|
| NAS | TrueNAS Community Edition 25.10.8 "Goldeye"(OpenZFS 2.3.9) | プール、iSCSI、NFS、スナップショット、scrub、アラート | 起動用は余っている HDD |
| TrueNAS の宣言 | Terraform >= 1.11 + `truenas/truenas` 1.9.3(完全一致で固定) | 本 spec の TrueNAS の構成すべて | HCP の state、ワークスペース `truenas` |
| iSCSI の接続 | open-iscsi(Debian のパッケージ) | k3s-agent-z440・VM 201・hp-z440 からの接続 | 新しい Ansible role |
| Proxmox | bpg/proxmox 0.111.1(既存) | VM からのディスクの取り外し、LXC 202 の `mp0` と `start_on_boot` | 既存の `terraform/` |

## File Structure Plan

### Directory Structure
```
terraform-truenas/                       # terraform-kanidm/ と同じ形の独立ルートモジュール
├── backend.tf                           # HCP ワークスペース truenas
├── versions.tf                          # Terraform >= 1.11、truenas/truenas 1.9.3 を完全一致で固定
├── providers.tf                         # API キー(var.truenas_api_key)
├── variables.tf                         # API キー、アラートの webhook の URL(どちらも sensitive)
├── network.tf                           # enp2s0f0(192.168.1.10/24)、enp2s0f1(172.16.0.10/24、MTU 9000)、既定経路、DNS、ホスト名
├── storage.tf                           # zfs-pool・zfs-backup、zvol、Garage の定期スナップショット、scrub
├── iscsi.tf                             # portal、initiator の許可、target と extent
├── nfs.tf                               # NFS のサービスと、PBS の移行の間だけの一時の共有
├── services.tf                          # SSH の構成、サービスの有効化
├── alerts.tf                            # 既存の Discord の webhook へのアラートの送り先
└── README.md                            # ブートストラップ(import の順序)と適用手順
ansible/roles/iscsi_initiator/
├── defaults/main.yml                    # portal、initiator 名、接続する target の一覧、iscsi_initiator_recover_units、iscsi_initiator_ct_start
├── tasks/main.yml                       # open-iscsi、initiator 名、discovery と login、自動 login、再試行の unit、drop-in
├── templates/iscsi-login.service.j2     # login を再試行する oneshot(成功の後に recover_units を起動)
├── templates/iscsi-mount-guard.conf.j2  # マウント前提の systemd drop-in(k3s-agent.service、pve-container@202.service)
├── templates/ct-start.service.j2        # `pct start` を包んだ oneshot(pbs-ct-start.service、hp-z440 だけ)
└── handlers/main.yml
ansible/playbooks/iscsi_initiator.yml     # role iscsi_initiator の後に、hp-z440 だけ role storage_disk(storage_disk_items: iscsi_initiator_storage_disks)で pbs-store を作ってマウントする
```

### Modified Files
- `ansible/inventory/inventory.yml` — `iscsi_initiators` グループ(k3s-agent-z440、hp-z440、nas)を足す
- `ansible/inventory/host_vars/k3s-agent-z440/main.yml` — 接続する target(`nextcloud`、`garage-data`、`sdb` の段階で `nextcloud-backup`)。iSCSI のディスクの `agent_data_disks` に `mount_opts: "_netdev,nofail"`。`iscsi_initiator_recover_units: [k3s-agent.service]`。場合 B で `nc-backup` を足す
- `ansible/inventory/host_vars/nas/main.yml` — 接続する target(`nas-data`)、`nas_data_mount_opts: "_netdev,nofail"`
- `ansible/roles/nas/{tasks/main.yml,defaults/main.yml}` — `storage_disk_items` に `mount_opts: "{{ nas_data_mount_opts }}"` を足し、defaults を `defaults` にする
- `ansible/inventory/host_vars/hp-z440/main.yml` — `host_health_zfs_pools` から `zfs-pool` を外し、`host_health_zfs_scrub_enabled` を false にする。target `pbs-datastore` と `/mnt/pbs-datastore` のマウント(`storage_disk_items`、ラベル `pbs-store`、`_netdev,nofail`)。`iscsi_initiator_recover_units: [pbs-ct-start.service]`、`iscsi_initiator_ct_start: 202`。`pbs-store` の項目は `iscsi_initiator_storage_disks` に置く(hp-z440 には `storage_disk` を実行する play が無いので、`iscsi_initiator.yml` が login の後に実行する)
- `ansible/inventory/host_vars/pbs/main.yml` — `k3s-agent-z440` の `backup_excluded_disks` から `scsi2` を外す(ディスクごと VM から外れる)。`zfs-pool` に触れるコメントを直す
- `ansible/roles/storage_disk/tasks/provision.yml` — 新しく作る iSCSI のディスク(`pbs-store`、場合 B の `nc-backup`)を SCSI アドレスでなく `by_path` の glob で特定できるようにする(項目に `by_path` を任意で足す。指定時は `scsi_address` の glob の代わりに使う)
- `ansible/playbooks/site.yml` — `iscsi_initiator.yml` を `nas.yml` より前に import する(VM 201 の再構築で、iSCSI の login の前に `nas` role がディスクを探して失敗しないように)
- `terraform/modules/container/{main.tf,variables.tf}` — `start_on_boot`(既定 true)を足して `proxmox_virtual_environment_container` に渡す
- `terraform/locals.tf` — `pbs` に `start_on_boot = false`。`sdc` の段階で VM 152 と VM 201 の `zfs_pools` を空にする。PBS の移行の段階で `containers.pbs.zfs_pools` を外す。`sdc` の段階で、場合 A の `datastore_disks.restic_local` も消す
- `terraform/terraform.tfvars` — PBS の移行の段階で、`container_bind_mounts` に `pbs` を足す(`/mnt/pbs-datastore` → `/mnt/zfs-pool-0`。既存の `gitea` の要素と同じ 5 属性 `volume`・`path`・`backup = false`・`shared = false`・`read_only = false`。変数は `map(any)` なので属性の組を揃える)
- `terraform/` の `proxmox_storage_zfspool` の `zfs-backup`(場合 A、spec `nextcloud-k3s-migration` が足したもの) — `sdc` の段階の移設の後に消す
- `.github/workflows/ci.yml` — Terraform の matrix に `terraform-truenas` を足す
- `scripts/check_host_address_drift.py` とそのテスト — TrueNAS(`192.168.1.10`)が Terraform の `locals` に無いホストとして扱われることを確かめ、必要なら `STATIC_UNMANAGED_HOSTS` に足す
- `ansible/inventory/group_vars/console/main.yml` — Beszel の hp-z440 の説明を直す。場合 B で k3s-agent-z440 の追加ファイルシステムに `/var/lib/nextcloud-backup` を足す
- gitops-apps(場合 B だけ): `apps/nextcloud` の退避の CronJob を spec `nextcloud-k3s-migration` のタスク 11.5 と同じ内容で有効にする。`apps/garage/values.yaml` の `data_dir` の注記を TrueNAS に直す

## System Flows

### `sdc` の移設
```mermaid
sequenceDiagram
    participant Op as Operator
    participant Z as HpZ440
    participant T as TrueNAS
    participant G as K3sAgentZ440
    participant N as Nas201
    Op->>Z: check feature flags of zfs-pool
    Op->>G: stop nextcloud and garage workloads
    Op->>N: stop nas services
    Op->>Z: record file count and size of each mount
    Op->>G: set fstab nofail and umount sdc filesystems
    Op->>N: set fstab nofail and umount nas-data
    Op->>Z: copy irreplaceable data to temporary LV via zfs clone and verify
    Op->>Z: plan then remove zfs-pool disks from vm 152 and vm 201
    Op->>Z: stop lxc 202 and keep mp0 as is
    Op->>Z: disable pve storage zfs-pool
    Op->>Z: zpool export zfs-pool
    Op->>Z: wait and confirm zfs-pool is not listed
    Op->>Z: shutdown and move sdc to Gen10
    Op->>T: import zfs-pool via UI and terraform import
    Op->>T: terraform apply iscsi targets and extents
    G->>T: iscsi login nextcloud and garage-data
    N->>T: iscsi login nas-data
    Op->>Z: verify counts then delete temporary LV
```
- 前提:
  - spec `nextcloud-k3s-migration` のタスク 10.1(Pi-hole の参照が残っていないことの確認)の完了(決定 Q-13)。10.1 は Pi-hole のクエリログを読むので、VM 105 が止まる前に要る。
  - 同 spec のタスク 8.5(宅外への最初の世代)と 9(宅外からの全量復元の確認)の完了。設計の判断(ユーザーの決定ではない)。根拠: `sdc` は Nextcloud の本番データの唯一の宅内の実体で、宅内の退避先はまだ無い。移設と import は本番の実体を危険にさらすので、残る複製(宅外)から戻せることを先に確かめる。8.5 の Job は k3s-agent-z440 の `/var/lib/nextcloud` を読むので、完了までは `sdc` の zvol を外さない。
  - 代わりの無いデータ 3 つ(`vm-201-disk-0` の `smb/` 212G と `shares/gitea` 8.8M、`vm-152-disk-0` の Garage の `data_dir` 1.5G)を、hp-z440 の `local-lvm`(約 472G 空き)に作った一時 LV へ複製し、ファイル数と合計サイズの一致を確かめてあること。根拠: この 3 つは `sdc` の外に複製が無く、vzdump の保存先の PBS のデータストアも同じ `sdc` にある。PBS のデータストアは複製しない(決定 Q-14。失うのは過去の世代だけで、移設の後に vzdump と `mail_backup` を取り直す)。
  - hp-z440 の停止で VM 105 も止まる。VM 105 は `onboot: 0` なので起動後も停止したまま撤去を待つ。spec `nextcloud-k3s-migration` の関門 A2 の外の停止として許される(決定 Q-12)。
  - `enp2s0f1` が結線済みでリンクが up で、各利用者から MTU 9000 で通ること(`ping -M do -s 8972 172.16.0.10`)。
  - 移設の日時はユーザーの判断事項として未定。
- hp-z440 の手順(順序が要る。PVE の `activate_storage` は有効なストレージのプールを pvestatd から import し直すため):
  1. `zpool get all zfs-pool` で 2.4 の feature が disabled のままであることを確かめる。`zpool upgrade` をしない
  2. 各マウント先のファイル数と使用量を記録する(Validation の基準)。同じ段階で VM 201 の `/srv/nas-data`(`sdb1`、ext4、ラベル無し)に `e2label /dev/sdb1 nas-data` でラベルを付ける(ext4 はマウント中でも付けられる。iSCSI のディスクを SCSI アドレスでは見つけられないため)
  3. fstab を移設後の形にする: `setup_agent_storage.yml`(k3s-agent-z440)と `nas.yml`(VM 201)を適用し、`sdc` の各ディスクの fstab の opts を `_netdev,nofail` にする。根拠: 今の fstab は `defaults`(`storage_disk/tasks/provision.yml` の `mount_opts | default('defaults')`)で、ディスクを外した後の VM の起動で `local-fs.target` が失敗して emergency mode に落ち、SSH も Ansible も届かなくなる。iSCSI の接続はまだ無いので、この段階では `iscsi_initiator` は適用しない
  4. ゲストの中で `sdc` の FS を外す: k3s-agent-z440 で `k3s-agent.service` を止めて `/var/lib/nextcloud` と `/var/lib/garage-data` を `umount` し、VM 201 で `nas` のサービス(smbd、nfs-server)を止めて `/srv/nas-data` を `umount` する。根拠: マウント中の FS のスナップショットはログ・ジャーナルの回復を要する状態で、読み取り専用のデバイスでは xfs は回復を拒否し(linux v6.12 `fs/xfs/xfs_log_recover.c` L3438-3442)、ext4 はマウントに失敗する(`fs/ext4/super.c` L6000-6008)。次の手順のディスクの取り外しを、マウント中のディスクに対して行わないためでもある
  5. 代わりの無い 3 つを一時 LV へ複製する: 対象の zvol のスナップショットを取り、`zfs clone` で書き込みのできる zvol にして hp-z440 の上でマウントし(スナップショットのデバイスは `snapdev` の既定 `hidden` で `/dev/zvol` に現れないため。xfs は `nouuid`)、`rsync -aHAX` で写し、ファイル数と合計サイズの一致を確かめる。写し終えたら clone を外して消す
  6. VM 152 と VM 201 の `zfs_pools` を空にする。適用の前に `terraform plan` を関門にする: VM は in-place の更新だけで replace と destroy が出ないこと。plan の表示は、`modules/vm/main.tf` がディスクを zfs の動的ブロック → lvm の動的ブロックの順に並べ、state がその順を保つため、「`disk[1]` の interface・size・datastore が変わり、後ろの要素が消える」形になる。実際の適用は interface をキーにした `delete=scsiN` で、`unusedN` にするだけでボリュームは消えない([vm.go L6489-L6523](https://github.com/bpg/terraform-provider-proxmox/blob/v0.111.1/proxmoxtf/resource/vm/vm.go#L6489-L6523))。そのため関門は「replace と destroy が無く、適用後の interface の集合が `zfs-pool` の分を除いたものになる」とし、適用の後に `qm config` に `unusedN`、`zfs list` に zvol が残ることを確かめる。replace が出たら適用せずに止める
  7. `pct shutdown 202`。`mp0` と `containers.pbs.zfs_pools` は変えない(`mount_point` の変更は ForceNew で、LXC 202 が replace され rootfs が消える)。`mp0` に触れるのは PbsDatastore の「`mp0` の切り替え」まで
  8. `pvesm set zfs-pool --disable 1`(ディスクの取り外しと LXC 202 の停止の後、export の直前に行う)
  9. `zpool export zfs-pool`
  10. pvestatd の周期より長くおいてから、`zpool list` に `zfs-pool` が出ないことを確かめる
  11. hp-z440 を停止し、`sdc` を Gen10 へ移す
- 移設から PBS の移行の完了まで、`terraform/` を適用しない。根拠: `modules/container/main.tf` は `started = var.start` で、`main.tf` は `start = true` を渡すので、LXC 202 を止めている間の適用は LXC 202 を起動する。適用が要るときは、plan に LXC 202 の `started` の差分が無いことを関門にする
- TrueNAS の手順: UI で `zfs-pool` を import し、`truenas_pool` と既存の zvol を `terraform import` してから、iSCSI の target と extent を適用する(TrueNasHost の「初回の構築の順序」)。
- 移設の後: 消費者が iSCSI に login し、ラベルで元のマウント先にマウントする。Validation の突き合わせが一致してから、Garage の `@truenas-move` のスナップショットを消し、一時 LV `truenas-move-tmp` は NAS の分を spec `unified-identity-directory` の NAS の移行まで残し(NAS の `@truenas-move` のスナップショットは、`zfs-pool/pbs-datastore` の thick 確保に必要な空きのため PBS の移行の前に削除済み)、PVE のストレージ `zfs-pool` の登録を消す(`terraform/` が管理していない手作業)。
- `sdc` の移設から PBS の移行までの間、LXC 202 は停止したままで、vzdump は止まる。

### PBS のデータストアの移行(決定 D-2)
- `zfs-pool/pbs-datastore`(新しい zvol、600G)を iSCSI の target `pbs-datastore` で hp-z440 に出し、xfs(ラベル `pbs-store`)で `/mnt/pbs-datastore` にマウントする。
- PBS を止めたまま、旧 dataset(TrueNAS の上の `/mnt/zfs-pool/subvol-202-disk-0`)を移行の間だけ hp-z440(`172.16.0.2`)へ読み取り専用の NFS(Maproot root)で出し、hp-z440 の上で `rsync -aHAX --numeric-ids` で uid と hardlink を保って写す。件数と合計サイズを突き合わせる。
- LXC 202 の `mp0` を切り替える(PbsDatastore)。非特権 LXC の uid の写像(100034 等)は旧 dataset と同じ値で保つ。
- 突き合わせが一致し、PBS の `verify` が通り、次の vzdump が成功した後に、一時の NFS の共有を宣言から消し、旧 dataset を消す。

### `sdb` の移設
- 前提(3.4): spec `nextcloud-k3s-migration` のタスク 10(VM 105 の撤去)が完了し、`pvesh get /cluster/resources` に VMID 105 が無いこと。場合 A と場合 B のどちらになるかは、同 spec のタスク 11 の進み具合で移設の時点に決まる。
- 手順は NextcloudBackupTarget。

### 起動の順序
```mermaid
graph TD
    Gen10Boot[Gen10 boot] --> IscsiUp[iSCSI target up]
    IscsiUp --> GuestLogin[iscsi login retry succeeds]
    GuestLogin --> Mounts[data mounts]
    Mounts --> K3s[k3s agent start]
    Mounts --> PbsCt[pbs-ct-start pct start 202]
```
- 消費者は、そのマウントを使う unit だけをマウントに依存させる。k3s-agent-z440 は `k3s-agent.service` に `RequiresMountsFor=/var/lib/nextcloud /var/lib/garage-data`(退避先を足した後はそれも)の drop-in を置く。hp-z440 は `pve-guests.service` をマウントに依存させず(他のゲストが TrueNAS の停止に巻き込まれないように)、LXC 202 の起動だけを依存させる。VM 201 は `nas` の各サービスを今のまま `/srv/nas-data` のマウントに任せる(VM 201 は spec `unified-identity-directory` で撤去されるので、回復の unit を足さない)。マウント先のディレクトリは未マウントの間 `chattr +i` にして、起動ディスクへ書き込む経路を作らない。
- iSCSI のディスクの fstab は `_netdev,nofail` で書く。`_netdev` が無いと、iSCSI 上の FS はローカルの FS として `local-fs.target` に入り、TrueNAS の停止中の起動を妨げる([systemd.mount](https://www.freedesktop.org/software/systemd/man/latest/systemd.mount.html))。
- 回復の経路(TrueNAS が遅れて起動した場合): `RequiresMountsFor=` は `Requires=` と `After=` を足すだけで、マウントの job が失敗すると依存する unit の起動 job も失敗のまま残る。`Restart=` は起動に成功した後の設定なので効かず、マウントも `nofail` なので自然には再試行されない。そのため回復は、iSCSI の login の成功を契機に依存する unit を起動し直す形にする。
  - `iscsi-login.service`(oneshot、`Restart=on-failure`、一定の間隔で再試行)に `ExecStartPost=-/usr/bin/systemctl --no-block start <iscsi_initiator_recover_units>` を置く。`-` は起動した unit の失敗で login の service を失敗にしないため。`--no-block` はマウントが login の後ろに並ぶ場合の循環を避けるため。起動済みの unit には何も起きない
  - hp-z440 の LXC 202(pve-manager 9.3.1、pve-container 6.1.29、systemd 257.13 で確かめた): `pct start` も `pve-guests` も最後に `systemctl start pve-container@<vmid>` を呼ぶ(`/usr/share/perl5/PVE/LXC.pm` L3282)。`pve-guests` は 1 回きりで、1 台の失敗を warn にして続ける(`API2/Nodes.pm` L2303)。`pve-container@.service` を直接起動すると PVE の前処理を飛ばすので、回復の契機は `pct start` を包んだ unit にする。
    - (1) drop-in `pve-container@202.service.d/requires-pbs-datastore.conf` に `RequiresMountsFor=/mnt/pbs-datastore`
    - (2) `pbs-ct-start.service`: `RequiresMountsFor=/mnt/pbs-datastore`、`After=pve-guests.service`、`Type=oneshot`、`ExecCondition=/bin/sh -c '! /usr/sbin/pct status 202 | grep -q running'`、`ExecStart=/usr/sbin/pct start 202`、`WantedBy=multi-user.target`
    - (3) `iscsi_initiator_recover_units: [pbs-ct-start.service]`
    - (4) LXC 202 は `onboot: 0`(Terraform の `start_on_boot = false`)。通常の起動も回復も (2) の 1 本の経路にするため。設計の判断(ユーザーの決定ではない)。bpg/proxmox v0.111.1 の `start_on_boot` は ForceNew でなく([container.go L1072-1079](https://github.com/bpg/terraform-provider-proxmox/blob/v0.111.1/proxmoxtf/resource/container/container.go#L1072-L1079))in-place の更新になる。適用の前の `terraform plan` で LXC 202 が in-place の更新だけであることを関門にする
    - 停止: `pve-guests` の `stopall` は `onboot` で絞らない(`API2/Nodes.pm` L2449、L2137)ので、`onboot: 0` の LXC 202 もホストの停止で止まる

## Requirements Traceability

| Requirement | Summary | Components | Interfaces | Flows |
|-------------|---------|------------|------------|-------|
| 1.1 | TrueNAS CE 25.10.8 で稼働 | TrueNasHost | 導入(手作業、済み)、`system.info` の版の確認 | — |
| 1.2 | 起動用は余っている HDD | TrueNasHost | `boot.get_disks` の確認 | — |
| 2.1 | 構成の宣言 | TrueNasHost, StorageRelocation, PbsDatastore | `terraform-truenas/` | — |
| 2.2 | シークレットは Infisical | TrueNasHost | Data Contracts の表 | — |
| 2.3 | 冪等 | TrueNasHost, IscsiInitiator | 2 回目の plan と playbook | — |
| 3.1 | HDD 2 台の移設 | StorageRelocation, NextcloudBackupTarget | export と import | `sdc` の移設、`sdb` の移設 |
| 3.2 | `sdc` の 3 役割の維持 | StorageRelocation, PbsDatastore, IscsiInitiator | iSCSI、Garage のスナップショット | `sdc` の移設、PBS の移行 |
| 3.3 | 無損失 | StorageRelocation, PbsDatastore | 一時 LV、件数と合計サイズの突き合わせ、`verify` | `sdc` の移設 |
| 3.4 | `sdb` は VM 105 の撤去の後 | NextcloudBackupTarget | 前提の確認 | `sdb` の移設 |
| 3.5 | `sdb` の役割の維持 | NextcloudBackupTarget | `zfs-backup` の import と iSCSI | `sdb` の移設 |
| 4.1 | 未用意なら用意 | NextcloudBackupTarget | 場合 B | `sdb` の移設 |
| 4.2 | 本番と別のディスク | NextcloudBackupTarget | `sdc` と `sdb` | — |
| 4.3 | 同 spec 要件 8 の条件 | NextcloudBackupTarget | 8.6〜8.8 の対応 | — |
| 4.4 | 退避の全段を有効化 | NextcloudBackupTarget | 退避の CronJob | — |
| 4.5 | 使用率の通知 | NextcloudBackupTarget | Beszel の `Disk` アラート | — |

## Components and Interfaces

| Component | Domain/Layer | Intent | Req Coverage | Key Dependencies | Contracts |
|-----------|--------------|--------|--------------|------------------|-----------|
| TrueNasHost | Gen10 / Terraform | TrueNAS のネットワーク・プール・サービス・アラートを宣言どおりに保つ | 1.1, 1.2, 2.1〜2.3 | Gen10 (P0), Infisical (P0) | State |
| IscsiInitiator | 消費者 / Ansible | 消費者から iSCSI に接続し、マウントを前提に起動・回復する | 2.3, 3.2 | TrueNasHost (P0) | State |
| StorageRelocation | Terraform / 手作業 | `sdc` を移し、zvol を iSCSI で元の消費者に出し直す | 3.1〜3.3 | TrueNasHost (P0), IscsiInitiator (P0), spec `nextcloud-k3s-migration` (P0) | State |
| PbsDatastore | Terraform / Ansible / 手作業 | PBS のデータストアを新しい zvol へ移す | 3.2, 3.3 | StorageRelocation (P0) | Batch |
| NextcloudBackupTarget | Terraform / Ansible / gitops-apps | `sdb` を移し、宅内の退避先を保つか用意する | 3.1, 3.4, 3.5, 4.1〜4.5 | StorageRelocation (P0), spec `nextcloud-k3s-migration` (P0) | State |

### Gen10

#### TrueNasHost(`terraform-truenas/`)

| Field | Detail |
|-------|--------|
| Intent | TrueNAS のネットワーク・プール・NFS・iSCSI・scrub・SSH・アラートを宣言どおりに保つ |
| Requirements | 1.1, 1.2, 2.1, 2.2, 2.3 |

**Responsibilities & Constraints**
- 導入(要件 1): TrueNAS CE 25.10.8 は余っている HDD(8,000,000,000 バイト以上)に手作業で導入済み。本 spec は版(`system.info`)と起動ディスク(`boot.get_disks`)を確かめて記録する。管理 UI と API はローカルの `truenas_admin` で使う。
- ネットワーク(決定 D-5・Q-17・Q-18):
  - `enp2s0f0`: `192.168.1.10/24`、MTU 既定。ゲートウェイと DNS は `192.168.1.1`、ホスト名 `truenas`(`truenas_network_config`)
  - `enp2s0f1`: `172.16.0.10/24`、MTU 9000、既定経路なし。既存の 172.16 のセグメントに結線する(配線先は用意済み)。PVE ノードの `vmbr1` は `172.16.0.0/16` でマスクは食い違うが、利用者はすべて `172.16.0.x` にあり支障は無い
  - ブリッジは作らない(`br0` は spec `unified-identity-directory` が DC の VM のために作る。research.md の Decision)
  - `truenas_network_interface` の変更はロールバック付きで commit する
- プール:
  - `zfs-pool` と(場合 A の)`zfs-backup` は UI で import し(手作業)、`truenas_pool` に `terraform import` する。場合 B の `zfs-backup` は `truenas_pool` で作る。
  - 既存の zvol(`vm-152-disk-0`、`vm-152-disk-1`、`vm-201-disk-0`)は `truenas_zvol` に `terraform import` する。名前は変えない(rename は iSCSI の extent が参照している間は拒否される)。
  - `force_destroy` は false のまま。
  - scrub は `truenas_scrub_task` で月次(各プール)。hp-z440 の `host_health` の scrub の監視(上限 35 日)を置き換える。
  - Garage の `data_dir`(`zfs-pool/vm-152-disk-0`)の日次スナップショット: `truenas_periodic_snapshot_task`、`lifetime_value = 7`、`lifetime_unit = DAY`、毎日 1 回(決定 D-1)。
- NFS: `truenas_nfs_config` と NFS のサービスを有効にし、nfsd は `172.16.0.10` だけで待ち受ける(rpcbind は全アドレス)。本 spec の共有は PBS の移行の間だけの一時の共有だけ(PbsDatastore)。NAS の共有は spec `unified-identity-directory` が足す。
- iSCSI: StorageRelocation の表。
- SSH: `truenas_ssh_config` で `passwordauth = false`、`kerberosauth = false`。ローカルの `truenas_admin` は公開鍵だけで入る。サービスを有効にする。AD の利用者のパスワード認証は spec `unified-identity-directory` が足す。
- アラート: `truenas_alert_service`(`type = Slack`、`level = WARNING`)で、既存の Discord の webhook の URL の末尾に `/slack` を付けたものへ送る。URL は `attributes_secrets_wo`(write-only)で渡し、`attributes_secrets_wo_version` を固定する。プールの状態・容量、SMART、scrub のエラーは TrueNAS の標準のアラートが出す。
- 2 回目の適用で差分を出さない(2.3): write-only の属性は version を変えない限り再送しない。

**Dependencies**
- External: `truenas/truenas` 1.9.3(P0)、Infisical(P0)、HCP Terraform(P1、state)

**Contracts**: State [x]

##### State Management
- **State model**: HCP ワークスペース `truenas`(state だけ。実行はローカルで `infisical run -- terraform apply`、`terraform-kanidm/` と同じ)。パスワード・webhook は write-only で state に戻らない。
- **Consistency**: 2 回目の plan で差分が 0 であることを確かめる。初回の import の直後は、import で取れない属性の差分が出るので、その apply の後の plan で確かめる。

**Implementation Notes**
- 初回の構築の順序(README に書く): API キーの発行 → ネットワーク → (`sdc` の移設の後)プールと既存の zvol の import → iSCSI → スナップショット・scrub・アラート。`sdc` の移設の前に適用できるのはネットワーク・サービス・SSH・アラートだけなので、移設の前は `-target` で前段だけを適用する。日常の適用は 1 回の `terraform apply`。
- 作業機の `known_hosts` に n100 の旧ホスト鍵が `192.168.1.10` で残っていると、TrueNAS への初回の SSH でホスト鍵の不一致になる。TrueNAS は Ansible の対象ではないので、運用者がその 1 行を消してから接続する。

### 消費者

#### IscsiInitiator(`ansible/roles/iscsi_initiator`)

| Field | Detail |
|-------|--------|
| Intent | 消費者から TrueNAS の iSCSI に接続し、マウントを前提に依存する unit を起動・回復する |
| Requirements | 2.3, 3.2 |

**Responsibilities & Constraints**
- open-iscsi を入れ、`/etc/iscsi/initiatorname.iscsi` をホストごとの固定の IQN(`iqn.2026-12.com.fickledev:<inventory_hostname>`)にする。
- host_vars の target(`iscsi_initiator_targets`)に discovery と login をして、`node.startup = automatic` にする。portal は `172.16.0.10:3260`。
- `node.session.timeo.replacement_timeout` は 600 秒(`iscsi_initiator_replacement_timeout`)。`iscsid.conf`、node の記録、稼働中のセッション(sysfs の `recovery_tmo`、再ログインしない)に入れる。
- `iscsi-login.service` と drop-in と(hp-z440 だけ)`pbs-ct-start.service` を置く(System Flows の「起動の順序」)。
- 対象: k3s-agent-z440(`nextcloud`、`garage-data`、`nextcloud-backup`)、nas(`nas-data`)、hp-z440(`pbs-datastore`)。

**Contracts**: State [x]

##### State Management
- **Invariant**: 1 つの target は 1 つのホストだけが login する。
- **Idempotency**: `iscsiadm -m session` を見て、未接続の target だけに login する。initiator 名の変更は無い限り書き換えない。

### 記憶領域

#### StorageRelocation

| Field | Detail |
|-------|--------|
| Intent | `sdc` を Gen10 へ移し、zvol を iSCSI で元の消費者に出し直す |
| Requirements | 3.1, 3.2, 3.3 |

**Responsibilities & Constraints**
- 出し直しの一覧(決定 D-1):

| zvol | iSCSI の target | 接続するホスト(172.16 側) | マウント先(FS のラベル) | 退避 |
|------|-----------------|---------------------------|--------------------------|------|
| `zfs-pool/vm-152-disk-1` | `nextcloud` | k3s-agent-z440(`172.16.0.152`) | `/var/lib/nextcloud`(`nextcloud`) | restic(spec `nextcloud-k3s-migration`)。vzdump の対象外は今と同じ |
| `zfs-pool/vm-152-disk-0` | `garage-data` | k3s-agent-z440(`172.16.0.152`) | `/var/lib/garage-data`(`garage-data`) | vzdump から外れ、TrueNAS の日次スナップショット(7 世代)で置き換える |
| `zfs-pool/vm-201-disk-0` | `nas-data` | nas(`172.16.0.201`) | `/srv/nas-data`(`nas-data`) | vzdump から外れる。spec `unified-identity-directory` の NAS の移行までの間 |
| `zfs-pool/pbs-datastore`(新設、600G) | `pbs-datastore` | hp-z440(`172.16.0.2`) | `/mnt/pbs-datastore`(`pbs-store`) | PbsDatastore |
| 場合 A は PVE が作った `zfs-backup/vm-152-disk-N`、場合 B は `zfs-backup/nextcloud-backup` | `nextcloud-backup` | k3s-agent-z440(`172.16.0.152`) | `/var/lib/nextcloud-backup` | NextcloudBackupTarget |

- iSCSI: portal は `172.16.0.10:3260`。SCST は 3260 を全アドレスで待ち受けるが、target ごとの `allowed_portal`(`per_portal_acl`)で `172.16.0.10` 以外からの discovery と login を拒む(middleware `TS-25.10.8` の `etc_files/scst.conf.mako` L525、L579)。target ごとに許可する initiator(IQN)と接続元(`/32`)を絞る。CHAP は使わない(172.16 の閉じたセグメントの中で、接続元と IQN で絞る)。extent の type は DISK、path は `zvol/<pool>/<zvol>`。
- 消費者のマウント: iSCSI のディスクの各エントリに `mount_opts: "_netdev,nofail"` を足す。既存のディスクは FS のラベルで見つかる(`storage_disk` role は先にラベルで探す)。新しく作るディスク(`pbs-store`、場合 B の `nc-backup`)は `by_path` で特定して FS を作る。
- `nas-data` の vzdump からの外れ: VM 201 の `scsi1` は今 `backup=1`。iSCSI に移ると vzdump の対象外になる。この間の 2 つ目の複製は一時 LV で、spec `unified-identity-directory` の NAS の移行が終わるまで一時 LV を消さない。設計の判断(ユーザーの決定ではない)。
- Terraform(`terraform/`): VM 152 と VM 201 の `zfs_pools` を空にする。PVE の `zfs-pool` のストレージは export の前に無効化し、登録の削除は移設の後に手作業で行う(`terraform/` が管理していない)。
- 監視: hp-z440 の `host_health_zfs_pools` から `zfs-pool` を外し、`host_health_zfs_scrub_enabled` を false にする。プールの監視は TrueNasHost のアラートが担う。

**Contracts**: State [x]

##### State Management
- **Invariant**: 1 つの zvol は 1 つの extent と 1 つの接続ホストだけに使う。
- **Validation**: import の後、各マウント先のファイル数と使用量が移設前の記録と一致すること(3.3)。

**Implementation Notes**
- Risks: Gen10 の 172.16 側の 1 本を全役割で分ける。夜間の PBS(04:30)と Nextcloud の退避が重なる。172.16 は corosync の link1 でもある(link0 が冗長として残る)。

#### PbsDatastore

| Field | Detail |
|-------|--------|
| Intent | PBS のデータストアを、PBS の文書が扱うローカルの FS の上に移す |
| Requirements | 3.2, 3.3 |

**Responsibilities & Constraints**
- 決定 D-2。新しい zvol `zfs-pool/pbs-datastore` は 600G(今の dataset の上限 500G と使用 313G に余裕を持たせた値。D-2 の推奨案の値として承認済み)。
- 手順は System Flows の「PBS のデータストアの移行」。コンテナ内のパス `/mnt/zfs-pool-0`、PVE のストレージ `pbs-zfs-pool`、`pbs_backup_target_dataset_path` は変えない。`mail_backup` role の `mail-backup/` も同じ FS に移る。
- 一時の NFS の共有: `truenas_nfs_share` で `/mnt/zfs-pool/subvol-202-disk-0`、読み取り専用、Maproot root、許可するホストは `172.16.0.2` だけ。移行の完了で宣言から消す。
- `mp0` の切り替え(ユーザーの決定。発言は「q11 推奨で」):
  1. 先に実機を変える。LXC 202 を止めたまま(`sdc` の移設で停止済み)、`root@pam` で `pct set 202 -mp0 /mnt/pbs-datastore,mp=/mnt/zfs-pool-0` を実行する。稼働中に実行すると pending に残る(`LXC/Config.pm` L1972-2027)。bind mount は vzdump に含まれないので `backup` と `shared` は付けない。旧ボリュームは `unusedN: zfs-pool:subvol-202-disk-0` として残る。bpg/proxmox v0.111.1 の LXC のリソースは `unusedN` を解釈しないので([containers_types.go L1126-1160](https://github.com/bpg/terraform-provider-proxmox/blob/v0.111.1/proxmox/nodes/containers/containers_types.go#L1126-L1160))、差分にならない
  2. `pbs-ct-start.service`(`pct start 202`)で LXC 202 を起動し、PBS の `verify` を通す
  3. Terraform の宣言を実機に合わせる: `locals.tf` の `containers.pbs.zfs_pools = [500]` を外し、`terraform.tfvars` の `container_bind_mounts` に `pbs`(gitea と同じ 5 属性)を足し、`start_on_boot = false` を足す
  4. LXC 202 の起動の後に `terraform plan` を実行し、LXC 202 に replace が出ず、`started` の差分も無いことを関門にする。出たら適用せずに止める。実機での plan の結果は未実測で、この関門で確かめる
  - 戻し方: `pct set 202 -mp0` で元の設定に戻す。`ignore_changes` は使わない(このモジュールを gitea の LXC と共用している)。
- 移設の後の取り直し: vzdump と `mail_backup` の次の実行が成功することを確かめる(決定 Q-14)。

**Contracts**: Batch [x]

##### Batch / Job Contract
- Trigger: `sdc` の移設の後の 1 回
- Input / validation: PBS を止め、旧 dataset と新しい FS のファイル数と合計サイズを突き合わせ、PBS の `verify` を通す
- Idempotency & recovery: rsync は再実行できる。不一致か `verify` の失敗なら、PBS を止めたまま写し直す。旧 dataset は一致と `verify` の成功まで消さない

#### NextcloudBackupTarget

| Field | Detail |
|-------|--------|
| Intent | `sdb` を Gen10 へ移し、Nextcloud の宅内の退避先を保つか用意する |
| Requirements | 3.1, 3.4, 3.5, 4.1, 4.2, 4.3, 4.4, 4.5 |

**Responsibilities & Constraints**
- 前提(3.4): System Flows の「`sdb` の移設」。
- 場合 A(spec `nextcloud-k3s-migration` のタスク 11 が完了済み、3.5): `sdc` の移設と同じ hp-z440 の停止で `zfs-backup` を移す。手順は `sdc` の手順(System Flows の「`sdc` の移設」)に並べて行う。
  1. `sdc` の手順 1 と同じ段階で、`zpool get all zfs-backup` で 2.4 の feature が active でないことを確かめ、export の直前にもう一度確かめる。`zfs-backup` は OpenZFS 2.4 で作ったため 2.4 の feature が enabled になっている。enabled のままの feature は、それを知らない版(TrueNAS 25.10 の OpenZFS 2.3)でも読み書きで import できる。`zpool upgrade` をしない
  2. `sdc` の手順 2 と同じ段階で、退避先のマウント先(`/var/lib/nextcloud-backup`)のファイル数と使用量を記録する
  3. `sdc` の手順 3 で、`agent_data_disks` の退避先の項目にも `_netdev,nofail` を足して `setup_agent_storage.yml` を適用する
  4. `sdc` の手順 4 で、退避の CronJob を止め(gitops-apps、Git 経由)、`/var/lib/nextcloud-backup` を `umount` する(手順 3 と同じ理由)
  5. `sdc` の手順 6 の Proxmox の宣言の変更で、VM 152 から `zfs-backup` の zvol も外す(`datastore_disks.restic_local` を消す)。関門は `sdc` の手順 6 と同じ。適用の後に `unusedN` と zvol の残りを確かめる
  6. `sdc` の手順 8 から 10 に並べて、`pvesm set zfs-backup --disable 1` の後、`zpool export zfs-backup`。pvestatd の周期より長くおいてから、`zpool list` に出ないことを確かめる
  7. `sdc` の手順 11 の停止で `sdb` も Gen10 へ移し、UI で import して `terraform import` する。zvol を target `nextcloud-backup` で k3s-agent-z440 に出し(`172.16.0.152`)、同 spec のタスク 11.4 で決めたラベルで `/var/lib/nextcloud-backup` にマウントし、退避の CronJob を有効に戻す
  8. 移設の後に、PVE のストレージ `zfs-backup` の登録と Terraform の `proxmox_storage_zfspool` の宣言を消し、`host_health_zfs_pools` から `zfs-backup` を外す
  - `zpool upgrade` をしない。
- 場合 B(タスク 11 が未完了、4.1): 同 spec のタスク 11 と同じ形を TrueNAS の上に作る。
  - `sdb` を移した後、TrueNAS の SMART の long テストの結果を記録してから(同 spec 8.8)、対象と影響範囲を記録して `sdb` をプール `zfs-backup` にする(同 spec 8.7)。暗号化しない(同 spec 8.6)
  - zvol `zfs-backup/nextcloud-backup`(プールの空きの 90% を 100G 単位で切り捨てた値)を target `nextcloud-backup` で k3s-agent-z440 に出し、`agent_data_disks` に `nc-backup`(`by_path` で特定、xfs、`/var/lib/nextcloud-backup`、`_netdev,nofail`)を足す。ラベルを `nextcloud-backup` にしないのは xfs のラベルの上限が 12 文字のため
  - gitops-apps の退避の CronJob を、同 spec のタスク 11.5 と同じ内容で有効にする(宅内のリポジトリの作成、宅内への取得と宅外への `copy`、`suspend: false`)。Nextcloud 本体の Pod はこの退避先をマウントしない(同 spec 8.6)(4.4)
  - 使用率の監視(4.5): Beszel の k3s-agent-z440 の追加ファイルシステムに `/var/lib/nextcloud-backup` を足し、既存の `Disk` アラートの閾値で通知する(同 spec のタスク 11.7 と同じ)
- 4.2: Nextcloud の本番データは `sdc`、宅内の退避先は `sdb` で、物理的に異なるディスクになる。
- 4.3: 同 spec の要件 8 が宅内の退避先に求める条件は 8.6(本体と別、k3s-agent-z440 へ渡す、本体はマウントしない、暗号化しない)、8.7(初期化の前に記録)、8.8(健全性の診断)。8.6 の「`/dev/sdb` とし」は、`sdb` が Gen10 に移っても同じ物理ディスクなので満たす。

**Contracts**: State [x]

## Data Models

### Domain Model
- **プール**: `zfs-pool`(`sdc`)、`zfs-backup`(`sdb`)。TrueNAS では `/mnt/<pool>` の下に現れる。
- **zvol と target**: 1 対 1。target の名前は StorageRelocation の表で固定する。
- **initiator**: ホストごとに固定の IQN。target ごとに許可する IQN と接続元のアドレスを持つ。
- 不変条件: 1 つの zvol を 2 つのホストに同時に出さない。消費者のマウント先とラベルは移設の前後で変えない。

### Data Contracts & Integration

| Infisical のキー | 消費者 | 用途 |
|------------------|--------|------|
| `TF_VAR_truenas_api_key` | `terraform-truenas` | TrueNAS の API キー(`truenas_admin`)。新設 |
| `TF_VAR_truenas_alert_webhook_url` | `terraform-truenas` | アラートの送り先。値は既存の `PORTFOLIO_DISCORD_WEBHOOK_URL` を Infisical の参照(`${PORTFOLIO_DISCORD_WEBHOOK_URL}`)で持ち、値を複製しない。新設 |

## Error Handling

### Error Strategy
- 構成の適用は、状態を確かめてから変える。TrueNAS に到達できないときは適用を失敗させる。
- 移設と移行は、件数と合計サイズの突き合わせが一致するまで、元のデータ(旧 zvol、旧 dataset、一時 LV)を消さない。
- Proxmox の宣言の変更は、適用の前の `terraform plan` で replace と destroy が出ないことを関門にし、出たら適用せずに止める。

### Error Categories and Responses
- **iSCSI の切断(TrueNAS の停止・再起動)**: 切断が `node.session.timeo.replacement_timeout` より短ければ I/O は保留され、再接続の後に続く。超えると I/O はエラーになり、書き込みのあった XFS はログの I/O エラーで停止する(umount して mount し直すまで戻らない)。切断の瞬間に実行中だった SCSI コマンドには別に `(再試行の回数 + 1) × device の timeout`の上限があり、超えた後の最初の応答がエラーだと失敗になる。iSCSI のディスクの `device/timeout` は udev で 120 秒(`iscsi_initiator_device_timeout`)にし、この上限(720 秒)を `replacement_timeout` より長くする。計画した再起動では消費者を止めて umount する(`terraform-truenas/README.md`)。起動時はマウントが揃うまで k3s の agent と LXC 202 を起動しない。TrueNAS が遅れて起動したときは、login の再試行の成功の後に起動し直す。
- **import の失敗**(feature の不一致等): hp-z440 に `sdc` を戻し、`zpool import` で元に戻す。`zpool upgrade` をしていなければ戻せる。
- **突き合わせの不一致**: 元のデータを消さずに止め、原因を調べる。

### Monitoring
- TrueNAS のアラート(プールの状態・容量、SMART、scrub)を既存の Discord の webhook へ送る(TrueNasHost)。
- 宅内の退避先の使用率は Beszel の `Disk` アラート(場合 B、場合 A は同 spec のタスク 11.7 で入っているもの)。
- iSCSI の login の失敗は `iscsi-login.service` の再試行で吸収し、依存する unit の失敗は既存の `systemd_failure_notify` の対象(k3s-agent-z440、hp-z440)で通知する。

## Testing Strategy

### Integration Tests(実機、適用後)
- TrueNAS の版が 25.10.8 で、起動ディスクが HDD であること(1.1、1.2)
- `terraform-truenas` の 2 回目の plan で差分が 0、`iscsi_initiator.yml` の 2 回目で changed が 0(2.3)
- リポジトリに平文のシークレットが無いこと(gitleaks、2.2)
- 各利用者から `172.16.0.10` へ MTU 9000 で通ること
- `sdc` の移設の前後で、各マウント先のファイル数と使用量が一致し、Nextcloud・Garage・NAS(SMB と NFS の共有)が動くこと(3.2、3.3)
- PBS の移行の後に `verify` が通り、次の vzdump と `mail_backup` が成功すること(3.2、3.3)
- Garage の `data_dir` の日次スナップショットが 7 世代で回ること
- TrueNAS のテストのアラートが Discord に届くこと
- Gen10 の再起動で、k3s-agent-z440 と hp-z440 がマウントを取り戻すこと。TrueNAS が 90 秒以上遅れて起動した場合(Gen10 の電源を後から入れる)に、k3s-agent-z440 の `k3s-agent.service` と hp-z440 の LXC 202 が login の成功の後に自動で起動すること
- `sdb` の移設の後、`/var/lib/nextcloud-backup` の中身が移設前の記録と一致すること(場合 A、3.5)
- 場合 B のとき: 退避の CronJob の毎晩の実行が成功し、宅内と宅外に世代が増えること。`/var/lib/nextcloud-backup` が Beszel に見えること(4.4、4.5)

### Static Checks(CI)
- `terraform validate`(`terraform-truenas/` を matrix に追加)、`ansible-lint`(新しい role と変更した role)、`pytest scripts/`

## Security Considerations
- TrueNAS の API キーは全権を持つ。Infisical とローカルの実行環境だけに置く。
- iSCSI は CHAP を使わず、target ごとに initiator の IQN と接続元のアドレスで絞る。iSCSI の target は `allowed_portal` で `172.16.0.10` からだけ見え、NFS の nfsd は `172.16.0.10` だけで待ち受ける。
- 一時の NFS の共有は読み取り専用で `172.16.0.2` だけに出し、移行の完了で消す。
- SSH はローカルの `truenas_admin` の公開鍵だけ。

## Migration Strategy

```mermaid
graph TD
    P1[1 Declare network services alerts] --> P2[2 sdc move and iSCSI]
    NC[nextcloud-k3s-migration 8.5 9 10.1] --> P2
    P2 --> P3[3 PBS datastore move]
    NC10[nextcloud-k3s-migration 10] --> P4
    P2 --> P4[4 sdb move case B]
    P2 --> UID[unified-identity-directory DC and NAS]
```
- 1 は `sdc` の移設の前に行う(API キー、`enp2s0f1` の結線、ネットワーク・SSH・NFS・iSCSI のサービス・アラートの宣言)。`iscsi_initiator` の配布と fstab の `_netdev,nofail` の反映は `sdc` の移設の手順の中で行う(手順 3 と移設の後)。
- 2 は hp-z440 の停止を伴う。Nextcloud、Garage、PBS、NAS、gitea、hp-z440 の他のゲストが止まる。
- 3 は 2 の直後(LXC 202 が止まっている間に)行う。
- 4 は場合 B のときだけで、2 以降で、VM 105 の撤去の後ならいつでもよい。場合 A の `sdb` は 2 の中で移す。
- spec `unified-identity-directory` の DC の VM の zvol は `zfs-pool` に置くので、同 spec の構築は 2 の後になる。
- 切り戻し: 2 の後に hp-z440 へ `sdc` を戻すことは想定しない(TrueNAS の上で iSCSI の構成を外して `zpool export` すれば戻せる)。

## 手作業(Git 外の操作)
1. TrueNAS で API キーを発行し、Infisical の `prod` に `TF_VAR_truenas_api_key` と `TF_VAR_truenas_alert_webhook_url`(参照)を登録する。HCP Terraform に `truenas` ワークスペースを作る。
2. `enp2s0f1` を既存の 172.16 のセグメントに結線し(決定 Q-18)、リンクが up で、各利用者から MTU 9000 で通ることを確かめる。
3. `sdc` の移設(System Flows の「`sdc` の移設」の hp-z440 の手順、TrueNAS の UI での import、`terraform import`、PVE のストレージ `zfs-pool` の登録の削除、一致の後の一時 LV の削除。`nas-data` の分は spec `unified-identity-directory` の NAS の移行の後)。
4. PBS のデータストアの移行の `mp0` の切り替え(`pct set 202 -mp0`)。
5. `sdb` の移設(NextcloudBackupTarget。場合 A は 3 の `sdc` の移設と同じ停止の中で、場合 B は VM 105 の撤去の後)。

## 決定
ユーザーが 2026-12-10 に推奨案で承認したもの(spec `unified-identity-directory` の設計で決めたもの):
- D-1: `sdc` の zvol をゲストの iSCSI で出し直す。Garage の `data_dir` は vzdump から外れ、TrueNAS の日次スナップショット(7 世代)で置き換える
- D-2: PBS のデータストアを新しい zvol(600G)+ iSCSI に写す
- D-6: TrueNAS 自身の構成は Terraform と Infisical から作り直す前提とし、標準の日次の設定 DB の保存以上の退避を足さない

ユーザーが 2026-12-10 に決めたもの:
- D-5: TrueNAS は `192.168.1.10`。発言は「proxmoxノードではないので10か20など別の場所にして」
- Q-12: `sdc` の移設で hp-z440 と一緒に VM 105 が止まることを、関門 A2 の外の停止として許す
- Q-13: `sdc` の移設の前提に、spec `nextcloud-k3s-migration` のタスク 10.1 の完了を足す。発言は「逆に何で足してないんですか？」
- Q-14: `sdc` の移設の前に、PBS のデータストアは複製しない。発言は「a」
- Q-17: iSCSI と NFS の通信は 172.16 側(`172.16.0.10`)に通す。発言は「a」
- Q-18: `enp2s0f1` は既存の 172.16 のセグメントに結線する。PVE ノードのネットワークは変えない。発言は「つなげていないだけと言いましたよね？」
- `mp0` の切り替えの順序。発言は「q11 推奨で」

設計の判断(ユーザーの決定ではない):
- `sdc` の移設の前提に spec `nextcloud-k3s-migration` のタスク 8.5・9 の完了を置き、代わりの無いデータを `local-lvm` の一時 LV へ複製する(spec `unified-identity-directory` の 3 回目の設計レビューの指摘を受けたもの)
- LXC 202 を `onboot: 0` にし、`pbs-ct-start.service` の 1 本の経路で起動する
- 本 spec ではブリッジを作らない
- `zfs-pool` の監視を TrueNAS のアラートへ移す
- `nas-data` の一時 LV を spec `unified-identity-directory` の NAS の移行まで残す
