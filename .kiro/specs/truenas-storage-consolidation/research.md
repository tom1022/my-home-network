# Research & Design Decisions

## Summary
- **Feature**: `truenas-storage-consolidation`
- **Discovery Scope**: Extension(稼働中の TrueNAS の宣言化と、hp-z440 の HDD 2 台の移設。調査の多くは spec `unified-identity-directory` の research.md で実施済みで、本 spec の範囲に当たるものをここへ移した)
- **Key Findings**:
  - `zfs-pool` は OpenZFS 2.4 で増えた feature flag がすべて disabled のまま(2026-12-10 実測)なので、OpenZFS 2.3.9 の TrueNAS 25.10.8 で読み書きできる形で import できる。既存の zvol は複製せずに iSCSI の extent にできる
  - PVE の `ZFSPoolPlugin::activate_storage` は、有効なストレージのプールが import されていなければ pvestatd から `zpool import` し直す。export の前に PVE のストレージを無効化する必要がある
  - 公式の Terraform プロバイダ `truenas/truenas` v1.9.3 は、本 spec の対象(ネットワーク、プール、zvol、定期スナップショット、scrub、NFS、iSCSI、SSH、サービス、アラートの送り先)をすべてリソースとして持ち、既存のプールと zvol の `terraform import` に対応する。webhook の URL は write-only の属性で渡せる
  - 移設で hp-z440 の `host_health` が見ている `zfs-pool` の健全性と scrub の監視が消える。TrueNAS の標準のアラート(プール、SMART、scrub)を既存の Discord の webhook へ送ることで置き換える

## Research Log

### 実機の読み取り調査(2026-12-10、HDD の移設の前提)
- **Context**: 要件 3・4。`sdc` と `sdb` の上にあるものと、その消費者を確かめた。読み取りだけで、変更はしていない。spec `unified-identity-directory` の research.md の同名の節から、本 spec に関わる事実を移した。
- **Sources Consulted**: hp-z440 の `zfs version`・`zpool get all`・`zfs list`・`pvesm status`・`/etc/pve/storage.cfg`・`qm config 152/201`・`pct config 202`・`lsblk`、k3s-agent-z440 と nas の `df`・`lsblk`、TrueNAS の API(`GET /api/v2.0/interface` 等)
- **Findings**:
  - hp-z440 は PVE 9.3.1、OpenZFS 2.4.4。`zfs-pool`(`sdc`、ST4000VN006、3.62T)は ALLOC 935G。2.4 で増えた feature(`dynamic_gang_header`・`block_cloning_endian`・`physical_rewrite` 等)はすべて disabled。プールのルートの mountpoint は `/zfs-pool`、`compression=on`、`xattr=sa`、`acltype=off`。
  - `zfs-pool` の中身:
    | 名前 | 種別 | 使用 | 消費者 | 中の FS |
    |------|------|------|--------|---------|
    | `vm-152-disk-1` | zvol 1000G | 375G | VM 152 の `scsi2`(`backup=0`)→ `/var/lib/nextcloud` | xfs、339G 使用 |
    | `vm-152-disk-0` | zvol 200G | 36M | VM 152 の `scsi3`(`backup=1`)→ `/var/lib/garage-data`(Garage の `data_dir`) | xfs、1.5G 使用 |
    | `vm-201-disk-0` | zvol 1000G | 246G | VM 201 の `scsi1`(`backup=1`)→ `/srv/nas-data` | ext4、212G 使用 |
    | `subvol-202-disk-0` | dataset(上限 500G) | 313G | LXC 202(PBS、非特権)の `mp0` → `/mnt/zfs-pool-0` | ZFS。`ct/`・`vm/`・`.chunks` は uid 100034、`mail-backup/` は 100000 |
  - PBS のデータストアには、vzdump の退避と、`mail_backup` role が VPS から取る `mail-backup/` がある。
  - PVE のストレージ `zfs-pool` は hp-z440 だけ。`pbs-zfs-pool`(PBS、`192.168.1.202`)は両ノード。
  - `sdb`(ST2000VN004、1.8T)は ext4 の 1 パーティションで、VM 105 の領域のまま。
  - hp-z440 のメモリは 31G 中 29G を使用中。`local-lvm`(SSD)は 794G 中 約 472G が空き。
  - TrueNAS のインターフェース: `enp2s0f0` は `192.168.1.10/24`、MTU 既定、リンク up。`enp2s0f1` は `172.16.0.10/24`、MTU 9000、リンク down(未結線)。172.16 側の利用者は k3s-agent-z440 `172.16.0.152`、nas(VM 201)`172.16.0.201`、hp-z440 `172.16.0.2`、n100 `172.16.0.3`。PVE ノードの `vmbr1` は `172.16.0.0/16`、MTU 9000。
  - Gen10 の CPU は AMD Opteron X3216(2 コア)、メモリは 7.4GiB。
  - VM 201 の `/srv/nas-data` は `sdb1`(ext4)で、FS のラベルが無い。`ansible/roles/nas/tasks/main.yml` は `storage_disk_items` を固定で渡し、`mount_opts` の経路が無い。ラベルが無いときの代わりの探し方は SCSI アドレスで(`storage_disk/tasks/provision.yml` の `*-scsi-<address>` の glob)、iSCSI のディスクには当たらない。
  - hp-z440 の `host_health` は `host_health_zfs_pools: [zfs-pool]` と `host_health_zfs_scrub_enabled: true` で、`zfs-pool` の状態と scrub の経過日数(上限 35 日)を見ている。
- **Implications**:
  - `sdc` には要件 3.2 の 3 役割のほかに、現 NAS のデータ(`vm-201-disk-0`)がある。NAS のデータの移行は spec `unified-identity-directory` の範囲なので、本 spec は移設後も VM 201 が自分のデータを使い続けられるように iSCSI で出し直す(要件の範囲の「VM 201 のゲストの iSCSI 接続」)。
  - `sdc` の移設には hp-z440 の停止が要る。
  - 移設で `host_health` の `zfs-pool` の監視は対象を失う。TrueNAS 側で同じものを見る。

### TrueNAS 25.10 のハードウェア要件とメモリ
- **Context**: 要件 1。Gen10 はメモリ 8 GB。
- **Sources Consulted**: [Hardware Guide(25.10)](https://www.truenas.com/docs/scale/25.10/gettingstarted/scalehardwareguide/)、`truenas/truenas-installer` `TS-25.10.8` の `truenas_installer/disks.py`(L9、L44-45)
- **Findings**:
  - 最小構成は 2 コア / 8 GB / 16 GB の SSD の起動デバイス。iSCSI で VM を載せるなら 16 GB 以上が目安。
  - 起動デバイスに SSD は必須でなく、HDD は非推奨だが使える。インストーラーは 8,000,000,000 バイト未満のディスクを候補から外す。
- **Implications**: 本 spec の iSCSI は Nextcloud・Garage・PBS・NAS のデータディスクに使い、VM の起動ディスクには使わない。ARC が小さい分、読み出しの多くは HDD に落ちる(受け入れる)。

### `zfs-pool` の TrueNAS への移設
- **Context**: 要件 3.1〜3.3。
- **Sources Consulted**: [OpenZFS 2.4.0 Release](https://github.com/openzfs/zfs/releases/tag/zfs-2.4.0)、[zpool-features(7)](https://openzfs.github.io/openzfs-docs/man/master/7/zpool-features.7.html)、[25.10 Release Notes](https://www.truenas.com/docs/scale/25.10/gettingstarted/versionnotes/)、[Importing a Pool(25.10)](https://www.truenas.com/docs/scale/25.10/scaletutorials/storage/importpoolscale/)、middleware `TS-25.10.8` の `plugins/pool_/import_pool.py`(L90-93、L109-141、L245-270、L284-288)、[pve-storage の ZFSPoolPlugin.pm](https://git.proxmox.com/?p=pve-storage.git;a=blob_plain;f=src/PVE/Storage/ZFSPoolPlugin.pm;hb=HEAD)
- **Findings**:
  - TrueNAS 25.10.8 の OpenZFS は 2.3.9。2.4 で増えた feature は、enabled(未使用)なら非対応のソフトでも import でき、active なら読み書きの import ができない。`zfs-pool` では disabled。
  - TrueNAS の import は export 済みか disconnect 済みのプールに限る。WebUI か API で行い、CLI の import は避けるよう docs が書いている。
  - import は `altroot=/mnt`、hostid が違っても通す。ルート直下より下の dataset の `mountpoint` を継承へ戻す(`/mnt/zfs-pool/<dataset>`)。ルートの `sharenfs` / `sharesmb` を off にする。zvol のプロパティは変えない。
  - PVE の `activate_storage` は、プールが import されていないと `zpool import` を実行し、pvestatd の `storage_info` から定期的に呼ばれる。
- **Implications**:
  - hp-z440 で `zpool upgrade` をしない。export 前に feature の状態を再確認する。
  - zvol と dataset はそのまま TrueNAS の下に現れ、中身の複製は要らない。
  - export の前に `pvesm set zfs-pool --disable 1` で PVE のストレージを無効化し、export の後に pvestatd の周期より長くおいてから `zpool list` に出ないことを確かめる。`sdb` の `zfs-backup`(場合 A)も同じ。

### TrueNAS から各役割の消費者へ出し直す手段
- **Context**: 要件 3.2・3.5。
- **Sources Consulted**: middleware `TS-25.10.8` の `plugins/iscsi_/extents.py`(L132-140、L318-325、L461-494)、[PVE Storage](https://pve.proxmox.com/pve-docs/chapter-pvesm.html)、[ZFS over iSCSI](https://pve.proxmox.com/wiki/Storage:_ZFS_over_ISCSI)、[truenas-proxmox-plugin](https://github.com/truenas/truenas-proxmox-plugin)、[PBS Storage](https://pbs.proxmox.com/docs/storage.html)、bpg/proxmox の `docs/resources`
- **Findings**:
  - 既存の zvol は、extent の type を DISK、path を `zvol/<pool>/<zvol>` にすれば複製せずに iSCSI の LUN になる。extent を作ると zvol に `volthreading=off` を設定する。1 つの zvol は 1 つの extent にしか使えない。
  - PVE の ZFS over iSCSI の provider は TrueNAS(SCST)に対応しない。TrueNAS 公式の Proxmox プラグインは zvol を新しく作る方式。
  - bpg/proxmox に iSCSI のストレージのリソースは無い。
  - PBS の文書はデータストアを ext4・xfs・zfs 上のディレクトリとして説明し、NFS と iSCSI に触れない。
- **Implications**:
  - zvol は iSCSI で、消費者の VM のゲストの中から接続する(open-iscsi)。中の FS とマウント先は変わらず、gitops-apps の hostPath も変わらない。
  - ゲストの中の iSCSI のディスクは vzdump の対象にならない。Garage の `data_dir` は PBS の退避から外れる(決定 D-1 で受け入れ、TrueNAS の日次スナップショットで置き換える)。
  - PBS のデータストアは、新しい zvol を iSCSI で hp-z440 に出し、hp-z440 で xfs としてマウントして LXC 202 へ bind mount する(決定 D-2)。

### TrueNAS の宣言的な管理
- **Context**: 要件 2。
- **Sources Consulted**: [truenas/terraform-provider-truenas](https://github.com/truenas/terraform-provider-truenas)(v1.9.3 の README と `docs/resources`。2026-12-10 にタグの一覧を取得)
- **Findings**:
  - 公式の Terraform プロバイダ `truenas/truenas` の v1.9.3 は、25.10 と 26.0 を「fully tested」としている。JSON-RPC 2.0 over WebSocket、API キーで認証する。Terraform 1.11 以上が要る。
  - 本 spec が使うリソースはすべてある: `network_interface`・`network_config`・`pool`・`zvol`・`dataset`・`periodic_snapshot_task`・`scrub_task`・`nfs_config`・`nfs_share`・`iscsi_{global,portal,initiator,target,extent,targetextent}`・`ssh_config`・`service`・`alert_service`。
  - `pool` は既存のプールを `terraform import` しても作り直さない。dataset / zvol / pool の `force_destroy` は既定 false。`network_interface` の変更はロールバック付きで commit する。
  - `zvol` の `name` の変更は in-place の rename で、iSCSI の extent が参照している間はプロバイダが拒否する(`allow_rename_in_use` の既定は false)。
  - `alert_service` の `attributes` は JSON で `type`(Slack 等)を含む。webhook の URL は `attributes_secrets_wo`(write-only、state に残らない)と `attributes_secrets_wo_version` で渡せる。
  - `periodic_snapshot_task` は `dataset`・`lifetime_value`・`lifetime_unit`・`naming_schema`・`schedule` を持つ。
  - 公式の Ansible collection は無い。
- **Implications**: TrueNAS は公式の Terraform プロバイダで、`terraform-kanidm/` と同じ形の独立したルートモジュール(`terraform-truenas/`、HCP の state、ローカルで `infisical run` から実行)として宣言する。

### アラートの送り先
- **Context**: `zfs-pool` の監視の置き換えと要件 4.5。
- **Sources Consulted**: middleware `TS-25.10.8` の `alert/service/slack.py`、`api/v25_10_0/alertservice_attributes.py`(L76-80)、[Discord Webhook](https://docs.discord.com/developers/resources/webhook)、`ansible/roles/systemd_failure_notify/defaults/main.yml`
- **Findings**:
  - TrueNAS 25.10 のアラートの送り先に Discord は無い。Slack の送り先は `{"text": ...}` を JSON で POST する。
  - Discord の `POST /webhooks/{id}/{token}/slack` は Slack の形式を受ける(非対応は `channel`・`icon_emoji`・`mrkdwn`・`mrkdwn_in` だけ)。
  - 既存の通知経路の webhook は Infisical の `PORTFOLIO_DISCORD_WEBHOOK_URL`(`systemd_failure_notify` が `lookup('env')` で読む)。
  - Infisical の secret referencing は、同じ環境・フォルダのキーを `${KEY}` で参照でき、`infisical run` は既定(`--expand=true`)で参照を展開して注入する([Secret referencing](https://infisical.com/docs/documentation/platform/secret-reference))。
- **Implications**: TrueNAS の Slack の送り先に、既存の webhook の URL の末尾に `/slack` を付けたものを渡す。Terraform 用のキー `TF_VAR_truenas_alert_webhook_url` は値を `${PORTFOLIO_DISCORD_WEBHOOK_URL}` の参照にし、値を複製しない。実際の到達は未確認で、統合テストで確かめる。

### TrueNAS 自身の構成の退避
- **Context**: 決定 D-6。
- **Sources Consulted**: middleware `TS-25.10.8` の `plugins/config.py`(L21-26、L45-86、L257-285)、`etc_files/cron.d/middlewared.mako`(L13)、[Backing Up TrueNAS(25.10)](https://www.truenas.com/docs/scale/25.10/gettingstarted/configure/setupbackupscale/)
- **Findings**: TrueNAS は毎日 03:45 に設定 DB を system dataset の `configs-<uuid>/` に保存する。secret seed は含まない。
- **Implications**: 標準の日次の保存以上のものは足さない。作り直しは Terraform と Infisical から行う。

## Architecture Pattern Evaluation

### `sdc` の各役割の移設後の提供手段

| Option | Description | Strengths | Risks / Limitations | Notes |
|--------|-------------|-----------|---------------------|-------|
| zvol を iSCSI でゲストへ | `zfs-pool` を TrueNAS で import し、既存の zvol を extent にして、VM 152 / VM 201 のゲストが open-iscsi で接続する | 複製なし。中の FS・マウント先・hostPath が変わらない | ゲストの中のディスクは vzdump の対象外。TrueNAS の停止でディスクが消える | 採用(D-1) |
| zvol を iSCSI で PVE のストレージへ | hp-z440 が iSCSI のストレージとして LUN を持つ | vzdump の対象に残せる | bpg/proxmox に iSCSI のストレージのリソースが無い | 不採用 |
| ZFS over iSCSI / TrueNAS の Proxmox プラグイン | PVE が TrueNAS に zvol を作らせる | PVE の標準の操作に乗る | 標準の provider は TrueNAS に非対応。プラグインは既存の zvol を取り込めるか未確認 | 不採用 |
| ファイルへ写して NFS | 各 zvol の中身を dataset へ写す | ファイル単位のスナップショット | Nextcloud 339G の複製と gitops-apps の変更が要る | 不採用 |
| PBS のデータストアを NFS で | 既存の dataset を NFS で hp-z440 に出す | 複製なし | PBS の文書が扱わない置き場 | 不採用(D-2) |
| PBS のデータストアを新しい zvol + iSCSI で | 新しい zvol を hp-z440 に出し、xfs で LXC 202 へ bind mount | PBS の文書が扱うローカルの FS になる | 313G の複製と PBS の停止が要る | 採用(D-2) |

## Design Decisions

### Decision: TrueNAS は `192.168.1.10`、iSCSI と NFS は `172.16.0.10`
- **Context**: Gen10 は物理ホストで、Proxmox のノードではない。
- **Selected Approach**: 管理・LAN 側は `192.168.1.10`(決定 D-5)。iSCSI と NFS は `enp2s0f1` の `172.16.0.10`(決定 Q-17)。`enp2s0f1` は既存の 172.16 のセグメントに結線し、PVE ノードのネットワークは変えない(決定 Q-18)。

### Decision: `sdc` の zvol はゲストの iSCSI で出し直す
- **Selected Approach**: `zfs-pool` を TrueNAS で import し、既存の zvol を iSCSI の extent にして、VM 152 と VM 201 のゲストの中から接続する。
- **Rationale**: 中身を写さないので、要件 3.3 の失う経路が最も少ない。
- **Trade-offs**: Garage の `data_dir` が vzdump から外れ、TrueNAS の日次スナップショット(7 世代)で置き換える。ユーザーが 2026-12-10 に推奨案で承認した(D-1)。

### Decision: PBS のデータストアは新しい zvol を iSCSI で hp-z440 に出す
- **Selected Approach**: 新しい zvol `zfs-pool/pbs-datastore`(600G)を iSCSI で hp-z440 に出し、xfs で `/mnt/pbs-datastore` にマウントし、LXC 202 の `mp0` を host の bind mount にする。コンテナ内のパス `/mnt/zfs-pool-0` は変えない。
- **`mp0` の切り替え**(ユーザーの決定。発言は「q11 推奨で」): bpg/proxmox 0.111.1 では `mount_point` の変更が ForceNew([container.go L746-817](https://github.com/bpg/terraform-provider-proxmox/blob/v0.111.1/proxmoxtf/resource/container/container.go))なので、先に実機を `pct set 202 -mp0` で変え、その後に Terraform の宣言を実機に合わせる。適用の前の `terraform plan` で replace が出ないことを関門にする。
- **Trade-offs**: 313G の複製と PBS の停止が要る。ユーザーが 2026-12-10 に推奨案で承認した(D-2)。

### Decision: `sdb` は TrueNAS でも `zfs-backup` プールの zvol を VM 152 に出す
- **Selected Approach**: spec `nextcloud-k3s-migration` のタスク 11 が完了済みなら、`zfs-backup` を import して zvol を iSCSI で VM 152 に出す(場合 A)。未完了なら、TrueNAS 上に同じ形を作る(場合 B)。
- **Rationale**: どちらの順で進んでも、gitops-apps の退避の CronJob(hostPath `/var/lib/nextcloud-backup/restic`)と同 spec の要件 8 の条件がそのまま使える。

### Decision: 本 spec の TrueNAS のネットワークにブリッジを作らない
- **Context**: spec `unified-identity-directory` の DC の VM は、`enp2s0f0` を収めるブリッジ `br0` を要る。
- **Selected Approach**: 本 spec は `enp2s0f0` に `192.168.1.10/24` を直接置いた今の形を宣言する。`br0` は DC の VM を置く spec `unified-identity-directory` が作る。
- **Rationale**: 本 spec の範囲にブリッジの消費者が無い。iSCSI と NFS は `enp2s0f1` に乗るので、後で `enp2s0f0` をブリッジへ移しても記憶領域の通信は切れない。設計の判断で、ユーザーの決定ではない。

### Decision: `zfs-pool` の監視を TrueNAS のアラートへ移す
- **Context**: 移設で hp-z440 の `host_health` の `zfs-pool` の監視(状態と scrub の経過日数)は対象を失う。
- **Selected Approach**: scrub を TrueNAS の `scrub_task` にし、TrueNAS の標準のアラート(プールの状態・容量、SMART、scrub)を `alert_service`(Slack 形式)で既存の Discord の webhook へ送る。hp-z440 の `host_health_zfs_pools` から `zfs-pool` を外す。
- **Rationale**: 既製の検知を自前で書き直さない。TrueNAS のアラートはプールの劣化と scrub のエラーを標準で出す。設計の判断で、ユーザーの決定ではない。

## Risks & Mitigations
- TrueNAS の停止で、Nextcloud・Garage・PBS・NAS が同時に止まる — 消費者はマウントを前提に k3s の agent と LXC 202 を起動し、マウントが無いまま起動ディスクへ書き込む経路を作らない。TrueNAS が遅れて起動したときは、iSCSI の login の成功を契機に起動し直す。
- hp-z440 で `zpool upgrade` を実行すると、TrueNAS 25.10 で import できなくなりうる — export の直前に 2.4 の feature が disabled であることを確かめる。
- 移設中に `sdc` が壊れる — 代わりの無いデータ(NAS の `smb/` と `shares/gitea`、Garage の `data_dir`)を `local-lvm` の一時 LV へ複製してから移す。Nextcloud は宅外の世代とその復元の確認(spec `nextcloud-k3s-migration` のタスク 8.5・9)を前提にする。PBS のデータストアは複製しない(決定 Q-14)。
- Gen10 の 8 GB は TrueNAS の公式の目安を下回る — ARC が小さくなり、iSCSI の読み出しは HDD に落ちやすい。
- Gen10 の 172.16 側の 1 本を iSCSI(Nextcloud・Garage・PBS・NAS)と NFS が分け合う — 夜間の PBS(04:30)と Nextcloud の退避が重なる。
- 172.16 は corosync の link1 でもあり、ストレージの通信と同じ網に乗る。PVE の文書([Cluster Manager](https://pve.proxmox.com/pve-docs/chapter-pvecm.html))はこれを避けるよう勧める — link0(`192.168.1.0/24`)が冗長として残り、knet が切り替える。
- TrueNAS の Slack の送り先から Discord の `/slack` への到達は未確認 — 統合テストでテストのアラートを送って確かめる。

## References
- [truenas/terraform-provider-truenas v1.9.3](https://github.com/truenas/terraform-provider-truenas/tree/v1.9.3)
- [truenas/middleware TS-25.10.8](https://github.com/truenas/middleware/tree/TS-25.10.8) — pool の import・iSCSI の extent・アラートの送り先・設定の退避
- [TrueNAS 25.10 Hardware Guide](https://www.truenas.com/docs/scale/25.10/gettingstarted/scalehardwareguide/)、[25.10 Release Notes](https://www.truenas.com/docs/scale/25.10/gettingstarted/versionnotes/)、[Importing a Pool](https://www.truenas.com/docs/scale/25.10/scaletutorials/storage/importpoolscale/)、[Backing Up TrueNAS](https://www.truenas.com/docs/scale/25.10/gettingstarted/configure/setupbackupscale/)
- [OpenZFS 2.4.0](https://github.com/openzfs/zfs/releases/tag/zfs-2.4.0)、[zpool-features(7)](https://openzfs.github.io/openzfs-docs/man/master/7/zpool-features.7.html)
- [pve-storage の ZFSPoolPlugin.pm](https://git.proxmox.com/?p=pve-storage.git;a=blob_plain;f=src/PVE/Storage/ZFSPoolPlugin.pm;hb=HEAD) — `activate_storage`
- [PVE Storage](https://pve.proxmox.com/pve-docs/chapter-pvesm.html)、[PBS Storage](https://pbs.proxmox.com/docs/storage.html)
- [systemd.mount](https://www.freedesktop.org/software/systemd/man/latest/systemd.mount.html)、[systemd.unit](https://www.freedesktop.org/software/systemd/man/latest/systemd.unit.html)、[systemd.service](https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html)
- [bpg/terraform-provider-proxmox v0.111.1](https://github.com/bpg/terraform-provider-proxmox/tree/v0.111.1)
- [Discord Webhook](https://docs.discord.com/developers/resources/webhook)
