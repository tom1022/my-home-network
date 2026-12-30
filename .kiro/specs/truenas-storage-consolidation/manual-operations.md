# 手作業の記録

## 1.1 TrueNAS の導入の状態 (2026-12-10 実測)

- 版: 25.10.8 (`system.info`)。要件どおり
- 起動ディスク: `sda` (`boot.get_disks`)。HDD、型番 ST1000LM035-1RK172、1,000,204,886,016 バイト。要件どおり (HDD、8,000,000,000 バイト以上)
- `enp2s0f0`: 192.168.1.10/24、MTU 1500、リンク UP
- `enp2s0f1`: 172.16.0.10/24、MTU 9000、リンク DOWN (未結線)
- ネットワーク設定: hostname `truenas`、ipv4gateway 192.168.1.1、nameserver1 192.168.1.1、nameserver2 8.8.8.8、nameserver3 8.8.4.4
- 172.16.0.10 への ping: k3s-agent-z440・hp-z440・nas・n100 の 4 台から、MTU 9000 でも通常でも不達 (ARP 未解決)。`enp2s0f1` が未結線のため

## 1.2 ストレージ側の NIC の結線 (2026-12-11 実測)

- 172.16 のセグメントはスイッチ TL-SG105 (jumbo frame 対応) で、n100 の `nic1`・hp-z440 の `nic0`・TrueNAS の `enp2s0f1` がつながる
- hp-z440 の `nic0`: リンク UP、1000Mb/s
- `ping -M do -s 8972 172.16.0.10`: k3s-agent-z440・hp-z440・nas・n100 の 4 台とも 3/3 応答
- corosync の link1 (`172.16.0.2`): nodeid 2 と connected

## 3.4 LXC の自動起動の変数 (2026-12-14)

- HCP Terraform に到達できないため `terraform plan` は実行していない。代わりに次の 2 点で既存のコンテナに差分が出ないことを確かめた
- bpg/proxmox v0.111.1 の `start_on_boot` は既定 `true` で、読み込み時に実機の `onboot` を state に入れる (`proxmoxtf/resource/container/container.go` L98、L1072-1077、L3396-3400)
- 実機の `onboot`: hp-z440 の CT202 と n100 の CT200 がともに `1`。モジュールの既定 `true` と一致する

## 4.1 移設前の準備 (2026-12-21 実測)

停止を伴わない準備だけを行った。ファイル数の記録はサービス停止後に行う。

### OpenZFS の feature flag

- hp-z440 の OpenZFS: 2.4.4 (`zfs-2.4.4-pve1`)。TrueNAS 25.10.8 の OpenZFS は 2.3 系 (公式リリースノートに 25.10.7 で 2.3.4 から 2.3.9 へ更新とある。`system.info` の API キーが取れず、TrueNAS 実機の版は未確認)
- 2.4 で追加された 8 個の feature は `redaction_list_spill`、`raidz_expansion`、`fast_dedup`、`longname`、`large_microzap`、`dynamic_gang_header`、`block_cloning_endian`、`physical_rewrite`
- `zfs-pool`: 8 個すべて `disabled`。`zpool status` の「一部の feature が未有効」は意図どおりで、`zpool upgrade` は実行していない
- `zfs-backup`: 8 個すべて `enabled` (`active` は 0 個)。`disabled` ではない。`active` の未知 feature だけがインポートを妨げるため、2.3 系でのインポートは通る見込み (未検証)。`zfs-backup` は `compatibility=off`
- `compatibility` は両プールとも `off`

### プールの状態

- `zfs-pool`: ONLINE、エラーなし。3.62T 中 893G 使用 (24%)。直近の scrub は 2026-12-13 に 0B 修復、エラー 0
- `zfs-backup`: ONLINE、エラーなし。1.81T 中 254G 使用 (13%)。scrub の履歴なし (`last_scrubbed_txg` が 0)
- `zfs list -t volume`:

  | zvol | USED | REFER | 接続先 |
  | --- | --- | --- | --- |
  | `zfs-pool/vm-152-disk-0` | 204G | 40.1M | VM 152 の `scsi3` (200G、Garage の data_dir) |
  | `zfs-pool/vm-152-disk-1` | 1016G | 291G | VM 152 の `scsi2` (1000G、Nextcloud) |
  | `zfs-pool/vm-201-disk-0` | 1016G | 212G | VM 201 の `scsi1` (1000G、NAS のデータ) |
  | `zfs-backup/vm-152-disk-0` | 1.59T | 254G | VM 152 の `scsi4` (1600G、退避先) |

### マウント先

| 用途 | ゲスト内デバイス | FS | マウント先 | 使用量 (`df -h`) |
| --- | --- | --- | --- | --- |
| Nextcloud | `/dev/sdd1` | xfs | `/var/lib/nextcloud` | 1000G 中 339G (34%) |
| Garage の data_dir | `/dev/sdc1` (label `garage-data`) | xfs | `/var/lib/garage-data` | 200G 中 1.5G (1%) |
| 退避先 | `/dev/sdb1` (label `nc-backup`) | xfs | `/var/lib/nextcloud-backup` | 1.6T 中 265G (17%) |
| NAS のデータ (nas) | `/dev/sdb1` | ext4 | `/srv/nas-data` | 984G 中 212G (23%) |

- Garage の metadata_dir (`/var/lib/garage-metadata`、`/dev/sde1`、SSD の `local-lvm`) は移設の対象外

### fstab

k3s-agent-z440 の 3 項目に `mount_opts: "_netdev,nofail"` を `ansible/inventory/host_vars/k3s-agent-z440/main.yml` で宣言し、`setup_agent_storage.yml` を適用した。適用後の fstab:

- `UUID=0964f2bd-652e-43a2-bc7d-2feaccb08d6c /var/lib/nextcloud xfs _netdev,nofail 0 0`
- `UUID=49ecfc41-feb9-4b7b-960e-9106adb1b428 /var/lib/garage-data xfs _netdev,nofail 0 0`
- `UUID=25bde1a4-b004-4876-8cc6-63f1948d7c2b /var/lib/nextcloud-backup xfs _netdev,nofail 0 0`
- `UUID=d5f21dd8-155c-4c86-ad88-2654e8c0f39e /var/lib/garage-metadata xfs defaults 0 0` (変更なし)
- nas: `UUID=48d9f554-6e4b-49f7-8de6-acf88ead21e2 /srv/nas-data ext4 _netdev,nofail 0 0` (変更なし、既に宣言済み)

- `storage_disk` ロールは `ansible.posix.mount` を `not ansible_check_mode` で skip するため、`--check --diff` では fstab の差分が出ない (changed=0)。他の差分が無いことだけを確認し、適用した (changed=3)
- 適用後も 4 つの FS はマウントされたまま (`findmnt` で確認)。マウントのオプションは再マウントまで変わらない

### NAS のデータの FS のラベル

- FS は ext4。稼働中に `e2label /dev/sdb1 nas-data` で付けた。`blkid` で `LABEL="nas-data"` を確認した

## 4.2〜4.4 sdc・sdb の切り離しと hp-z440 の停止 (2026-12-29 実測)

### サービスの停止と FS の取り外し

- Nextcloud の退避 CronJob の取得元は my-home-network の `gitops/apps/` (ArgoCD の ApplicationSet が参照)。`gitops/apps/nextcloud/backup-cronjob.yaml` を `suspend: true` にして main へ push し、ArgoCD の自動 sync で反映された。実行中の Job は無かった
- k3s-agent-z440 の k3s の unit は `k3s.service` (`k3s agent`)。`k3s-agent.service` と `/usr/local/bin/k3s-killall.sh` は存在しない。`k3s.service` の停止後も containerd-shim と apache2 が残ったため、`systemctl kill --signal=SIGTERM k3s.service` と apache2 の終了、kubelet の `volume-subpaths/nextcloud-pv` の bind mount の umount を行ってから、3 つの FS を `umount` した。無関係な Pod のプロセスは残っているが、マウントは握っていない
- nas は smbd と nfs-server を停止して `/srv/nas-data` を `umount` した
- 利用者の依頼で SMB を一時的にオンラインにした。NAS の記録とスナップショットはその後に取り直した

### 停止後の記録 (`find | wc -l` と `du -sb`)

| 対象 | ファイル数 | `du -sb` |
| --- | --- | --- |
| `/var/lib/nextcloud` | 683175 | 355786583952 |
| `/var/lib/nextcloud-backup` | 15603 | 271925855755 |
| `/var/lib/garage-data` (マウント中の値) | 3672 | 22136039 |
| `/srv/nas-data/smb` (最初の記録) | 22183 | 388114470578 |

- `/srv/nas-data/smb` は 388114470578 B と実測された (design の記述は 212G)。`/srv/nas-data/shares/gitea` は存在せず、`shares/` は空
- 一時 LV を 240G から 400G に変えた (smb の実測が design の想定を超えたため)

### 一時 LV への複製 (4.3)

- `pve/truenas-move-tmp` (thin、400G、ext4) を `/mnt/truenas-move-tmp` にマウント。スナップショット `zfs-pool/vm-201-disk-0@truenas-move` と `zfs-pool/vm-152-disk-0@truenas-move` の clone を読み取り専用でマウントし、`rsync -aHAXS --numeric-ids` で写した。sparse を保つため `-S` を付けた
- NAS は SMB のオンライン後にスナップショットを取り直した。clone の `smb/` が基準。複製と clone は一致した

| 対象 | clone のファイル数 | clone の `du -sb` | 複製のファイル数 | 複製の `du -sb` |
| --- | --- | --- | --- | --- |
| NAS の `smb/` | 22233 | 389138128110 | 22233 | 389138128110 |
| Garage の data_dir | 3672 | 22069227 | 3672 | 22069227 |

- Garage の基準は clone の値 (22069227)。マウント中に測った 22136039 とは 66812 B 差がある。スナップショットは `umount` の後に取っており、clone が最終的なディスク上の状態であるため clone の値を基準にした
- 2 つの clone は名前を指定して destroy 済み。スナップショットと LV は残してある

### Proxmox の宣言の変更 (4.4)

- `terraform/locals.tf` で VM 152 と VM 201 の `zfs_pools` を空にし、VM 152 の `datastore_disks.restic_local` を消した
- plan の関門: `Plan: 0 to add, 2 to change, 0 to destroy`。変更は VM 152 と VM 201 の in-place の更新だけで、LXC 202 とそれ以外に差分は無かった。保存した plan をそのまま適用した
- 適用後の `qm config`: VM 152 は `unused0: zfs-pool:vm-152-disk-1`、`unused1: zfs-pool:vm-152-disk-0`、`unused2: zfs-backup:vm-152-disk-0`。VM 201 は `unused0: zfs-pool:vm-201-disk-0`。`zfs list -t volume` には 4 つの zvol がすべて残っている
- 初回の plan は、MagicDNS が止まっていて `hp-z440.mgmt.fickledev.com` が Cloudflare の IP に解決されたため、接続のタイムアウトで失敗した。名前解決を戻して再実行した

### export と停止

- `pct shutdown 202` で LXC 202 を停止した (`mp0` は変更していない)
- feature の確認: `zfs-backup` の 2.4 の 8 個の feature はすべて `enabled` で `active` は無い。`zfs-pool` の 8 個はすべて `disabled`。`zpool upgrade` は実行していない
- `pvesm set zfs-pool --disable 1`、`pvesm set zfs-backup --disable 1` の後に両プールを `zpool export`。60 秒後に `zpool list` は `no pools available`
- クォーラム (`pvecm status`): ノード 3、Expected votes 3、Total votes 3、Quorate: Yes。QDevice は無い。hp-z440 の停止後は 2 票になり、3 ノード中 2 ノードで過半数を保つ
- hp-z440 を `shutdown -h now` で停止し、192.168.1.2 が ping に応答しなくなったことを確かめた

### TrueNAS でのプールの受け入れと宣言 (4.5)

- `sdc`(`WW68TWTP`)と `sdb`(`Z52C4M6N`)が Gen10 の `disk.query` に現れた。`pool.import_find` は `zfs-pool` と `zfs-backup` を ONLINE で返し、`pool.import_pool`(guid 指定、改名なし)で両方を import した。`zpool upgrade` は実行していない
- import 後: 両プールとも ONLINE・healthy。zvol の `volsize` は `zfs-pool/vm-152-disk-0` が 214748364800、`zfs-pool/vm-152-disk-1` と `zfs-pool/vm-201-disk-0` が 1073741824000、`zfs-backup/vm-152-disk-0` が 1717986918400 で、移設前と同じ。`@truenas-move` のスナップショットは 2 つとも残っている
- import で TrueNAS が作った週次の scrub(id 1 と 2)は、`terraform import` で取り込んで月次(毎月 1 日 `zfs-pool` は 03:00、`zfs-backup` は 04:00)に直した
- `terraform import`: `truenas_pool` 2 つ、`truenas_zvol` 4 つ、`truenas_scrub_task` 2 つ
- 1 回目の plan: `Plan: 17 to add, 2 to change, 0 to destroy`。change は scrub の schedule だけで、プールと zvol に差分は無かった。保存した plan を適用し、2 回目の plan は `No changes`
- 宣言したもの: 日次スナップショット(Garage の zvol、毎日 02:00、7 日保持)、target と extent と initiator(`nextcloud`・`garage-data`・`nas-data`・`nextcloud-backup`)。各 target は消費者の IQN と `/32` の接続元(k3s-agent-z440 は `172.16.0.152`、nas は `172.16.0.201`)に絞り、portal は `172.16.0.10`。API で宣言どおりに入っていることを確かめた
- 作業機に `iscsiadm` が無いため、`192.168.1.10:3260` への discovery で target が返らないことは未検証(TCP 3260 は LAN 側でも接続できる)

## 4.6 消費者への iSCSI の適用 (2026-12-29 実測、サービスは未起動)

### host_vars と適用

- `k3s-agent-z440`: `iscsi_initiator_targets` に `nextcloud`・`garage-data`・`nextcloud-backup`、`iscsi_initiator_recover_units` と `iscsi_initiator_mount_guards` の unit は `k3s.service` (実機の unit 名。design の `k3s-agent.service` は存在しない)、守るパスは 3 つのマウント先
- `nas`: `iscsi_initiator_targets` に `nas-data` だけ。design は「nas の各サービスを今のまま `/srv/nas-data` のマウントに任せる」「回復の unit を足さない」としているため、マウントの guard は置いていない (`/srv/nas-data` は `chattr +i` にならない)
- `--check --diff` は open-iscsi の未導入で `iscsid.service` の handler が失敗し、そこまで (パッケージ・initiator 名) しか見えない。role に mkfs・パーティションのタスクは無く、2 つ目の play は `iscsi_initiator_storage_disks` が 2 ホストで未定義のため skip される。適用で FS の作成・ラベル変更は起きていない
- nas は起動時に `smbd` が `/srv/nas-data` の未マウントのまま起動していたため、login の前に `smbd`・`nmbd` を止めた

### セッションとマウント

- k3s-agent-z440: `172.16.0.10:3260` に `nextcloud`・`garage-data`・`nextcloud-backup` の 3 セッション。`/var/lib/nextcloud` は `/dev/sdd1` (UUID `0964f2bd-652e-43a2-bc7d-2feaccb08d6c`)、`/var/lib/garage-data` は `/dev/sde1` (`49ecfc41-feb9-4b7b-960e-9106adb1b428`、XFS のログ回復が走った)、`/var/lib/nextcloud-backup` は `/dev/sdf1` (`25bde1a4-b004-4876-8cc6-63f1948d7c2b`)。UUID は記録と一致し、fstab の `_netdev,nofail` で自動マウントされた
- nas: `nas-data` の 1 セッション。`/srv/nas-data` は `/dev/sdc1` (ext4、UUID `48d9f554-6e4b-49f7-8de6-acf88ead21e2`、ラベル `nas-data`)。login 後は自動でマウントされず、`mount /srv/nas-data` で fstab どおりにマウントした

### discovery

- `192.168.1.10:3260`: `iscsiadm: No portals found` (rc=21)。作られた discovery の記録は `iscsiadm -m discoverydb -o delete` で消した
- `172.16.0.10:3260`: `garage-data`・`nextcloud`・`nextcloud-backup` の 3 つだけ (この host に許可した target)

### 件数と使用量の比較

| 対象 | ファイル数 (基準 → 実測) | `du -sb` (基準 → 実測) |
| --- | --- | --- |
| Nextcloud | 683175 → 683175 | 355786583952 → 355786583952 |
| 退避先 | 15603 → 15603 | 271925855755 → 271925855755 |
| Garage data | 3672 → 3672 | 22069227 → 22136039 |
| NAS `smb/` | 22233 → 22233 | 389138128110 → 389139815662 |

- Garage と NAS の `du -sb` は基準と一致しない。差はディレクトリ自身の `st_size` の合計と一致する: Garage は 66812 (ファイルだけの合計は 22069227 で基準と同じ)、NAS は 1687552 (301 ディレクトリ。389139815662 − 1687552 = 389138128110)。基準は clone と複製の値で、ディレクトリの `st_size` が元の FS と異なる。移設前にマウント中に測った Garage の値 22136039 とは一致する
- ファイルだけの合計 (通常ファイルの `st_size` の和): Garage は 22069227、NAS `smb/` は 389138128110 で、どちらも基準と完全に一致する。`du -sb` の差はディレクトリ自身の `st_size` だけ (Garage 66812、NAS 1687552)。基準は clone と複製の値でディレクトリの `st_size` が元の FS と異なるため、ファイル数とファイルだけの合計で一致を判定した
- nas は runtime の login の後に FS が自動でマウントされず、`mount /srv/nas-data` を手で実行した。起動時に自動でマウントされるかは未検証

### サービスの起動と確認

- nas の `nfs-server`・`smbd`・`nmbd` を起動した。NFS は `/srv/nas-data/smb` を `192.168.1.152` へ export (`showmount -e` を k3s-agent-z440 から実行して確認)。SMB は 445 で待ち受け、`smbclient -L //192.168.1.201 -N` が匿名で応答した (共有一覧は IPC$ のみ)
- k3s-agent-z440 の `k3s.service` を起動した。kubectl の context は `default` (家のクラスタ)。ノードは 4 台とも Ready。Nextcloud (app・cron の 2/2)・nextcloud-db・Garage・garage-dashboard が k3s-agent-z440 で Running
- `occ status`: installed true、maintenance false、needsDbUpgrade false (35.0.2)。`garage status`: HEALTHY NODES 1 台 (DataAvail 213.1 GB)

### 退避の CronJob

- `gitops/apps/nextcloud/backup-cronjob.yaml` の `suspend` を `false` にして main へ push。ArgoCD の sync で CronJob の `suspend` が false になった
- 手動の Job `nextcloud-backup-manual-20261229` を 1 回実行: 成功、所要 4 分 47 秒。成功後に Job を削除し、`occ maintenance:mode` は無効のまま

## 5.1 空き容量の確保 (2026-12-29 実測)

- 600G の zvol `zfs-pool/pbs-datastore` の作成が `[EINVAL] pool_dataset_create.volsize: It is not recommended to use more than 80% of your available space for VOLUME` で拒否された (thick・sparse とも)。原因は thick の zvol `zfs-pool/vm-201-disk-0` 上のスナップショット `@truenas-move` (referenced 363G) が同量の予約を余分に占めていたこと
- 内容は hp-z440 の LV `pve/truenas-move-tmp` に複製・照合済みのため、`DELETE /api/v2.0/pool/snapshot/id/zfs-pool%2Fvm-201-disk-0%40truenas-move` でこの 1 つだけを削除した (削除前に名前で GET し 1 件だけであることを確認)。他のスナップショット・zvol には触れていない
- `zfs-pool` の available: 637028655104 B (593.28GiB) → 1026674606080 B (956.2GiB)

## 5.1 新しい置き場の用意 (2026-12-29 実測)

- `terraform-truenas/` の plan は `Plan: 5 to add, 0 to change, 0 to destroy` (追加は `pbs_datastore` の zvol と、`pbs-datastore` の initiator・extent・target・targetextent だけ。既存のプール・zvol・target・extent・initiator・scrub・snapshot task に変更なし、replace・destroy なし)。適用後の 2 回目の plan は `No changes`。`truenas_nfs_share.pbs_old` は適用済み (id 1)
- zvol `zfs-pool/pbs-datastore` は thick の 644245094400 B (600GiB)
- hp-z440 に iSCSI の login だけを先に適用し、mkfs の前に LUN を確かめた (`storage_disk` は空の `iscsi_initiator_storage_disks` で実行):
  - by-path: `ip-172.16.0.10:3260-iscsi-iqn.2005-10.org.freenas.ctl:pbs-datastore-lun-0 -> ../../sdb`
  - サイズ: 644245094400 B (`lsblk -b`)
  - 既存の署名: なし (`blkid` rc=2、`wipefs -n` の出力なし)
- 次に playbook 全体を適用し、`sdb1` (xfs、ラベル `pbs-store`、UUID `2f9782fe-6359-4d8b-a391-f8db82211674`) が `/mnt/pbs-datastore` に `_netdev,nofail` でマウントされた。`/mnt/pbs-datastore` は未マウントの間 `chattr +i`。`pve-container@202.service.d/requires-iscsi-mounts.conf` と `pbs-ct-start.service` (enabled) が置かれた
- 2 回目以降の適用: `changed=0`
- 旧 dataset: hp-z440 から `172.16.0.10:/mnt/zfs-pool/subvol-202-disk-0` を NFSv4.2 の ro でマウントして `ct`・`mail-backup`・`vm` が uid 100034 / 100000 のまま見えることを確認した (マウント先 `/mnt/pbs-old`、手動のマウントで宣言外)。使用量 404G
- 適用で見つかった 2 つの不具合を role で直した: `storage_disk` の `by_path` 指定時に `scsi_address` 未定義で失敗する式、`iscsi_initiator` の discovery が毎回 `node.startup` を manual に戻して login の task が毎回 changed になる挙動

## 5.2 PBS のデータの複製 (2026-12-29 実測)

- PBS (LXC 202) を止めたまま、hp-z440 で `rsync -aHAX --numeric-ids /mnt/pbs-old/ /mnt/pbs-datastore/` を実行した (exit 0)。所要約 6 時間 (約 20MB/s)
- 12 並列の rsync は、単一の HDD(`sdc`)の読み出しと書き込みが競合して遅くなった (約 4MB/s)。直列の 1 本が速い
- 突き合わせ (`find -mindepth 1 -printf '%y %s\n'` の件数と通常ファイルの `st_size` の合計):

  | | ファイル数 | ディレクトリ数 | 通常ファイルの合計 (B) |
  | --- | --- | --- | --- |
  | 旧 (`/mnt/pbs-old`) | 251116 | 65567 | 428892441430 |
  | 新 (`/mnt/pbs-datastore`) | 251116 | 65567 | 428892441430 |

  (シンボリックリンクなどの他の種別は両方とも 0)

## 5.3 LXC 202 のマウントポイントの切り替え (2026-12-29 実測)

- LXC 202 の停止中に `pct set 202 -mp0 /mnt/pbs-datastore,mp=/mnt/zfs-pool-0 -onboot 0` を実行した。`pct config 202`: `mp0: /mnt/pbs-datastore,mp=/mnt/zfs-pool-0`、`onboot: 0`、旧ボリュームは `unused0: zfs-pool:subvol-202-disk-0` として残った。コンテナ内のパスは `/mnt/zfs-pool-0` のまま
- `systemctl start pbs-ct-start.service` で LXC 202 が起動し、コンテナ内の `/mnt/zfs-pool-0` は `/dev/sdb1` (600G、使用 412G)。`proxmox-backup` と `proxmox-backup-proxy` が active。`ct`・`vm` の所有者はコンテナ内で uid 34 (`backup`)
- `proxmox-backup-manager verify zfs-pool`: 9 グループ、17 スナップショット、エラー 0、`TASK OK` (所要約 2 時間 10 分)。verify-job の設定は元から無い
- 一時の NFS マウント `/mnt/pbs-old` は umount して削除した。旧 dataset と NFS 共有 `pbs_old` は 5.4 まで残す

## 5.3 後片付けとデータディスクの by-path 化 (2026-12-29 実測)

- hp-z440 の `/root` に置いた作業ファイル (`rsync-pbs.log`、`verify.log`、`cmp.*`、`rs1.sh`、`rsync-par.sh`、`k.sh`、`verify.sh`、`cmp.sh`) を名前で指定して消した。消す前に `rsync-pbs.log` の `exit=0` と `verify.log` の `TASK OK` (1 件) が上の 5.2・5.3 の記録と一致することを確かめた
- k3s-agent-z440 の `nextcloud`・`garage-data`・`nc-backup` の項目を、取り外し済みの仮想ディスクの `scsi_address` から by-path の IQN (`*172.16.0.10:3260-iscsi-iqn.2005-10.org.freenas.ctl:<target>-lun-0`) に置き換えた。IQN は `/dev/disk/by-path` の実測 (`nextcloud`→`sdd`、`garage-data`→`sde`、`nextcloud-backup`→`sdf`)
- `--check --diff` は `iscsi_initiator` の login の task だけが changed (k3s-agent-z440 に未適用だった、全 target の node 記録がある間は discovery しない変更のため)。`setup_agent_storage.yml` は changed=0 で、mkfs・パーティションの差分は無い。適用の 1 回目は changed=1 (login の task だけ)、2 回目以降は iscsi_initiator・setup_agent_storage とも changed=0。3 つの FS は同じデバイスのままマウントされている
- nas の `nas_data_disk_scsi_address` (`0:0:0:1`) は `roles/nas/tasks/main.yml` が `scsi_address` だけを `storage_disk` に渡し、`by_path` を受け付けない。未編集

## 4.7 hp-z440 側の名残の片付け (2026-12-29 実測)

- `terraform/` の plan: `Plan: 0 to add, 0 to change, 1 to destroy` (destroy は `proxmox_storage_zfspool.zfs_backup` だけ。replace・VM・LXC の変更は無い)。適用は `Apply complete! Resources: 0 added, 0 changed, 1 destroyed.`
  - この plan の前に、LXC 202 の宣言 (`zfs_pools` の削除、`start_on_boot = false`、`container_bind_mounts.pbs`) を 5.4 の分として先に編集した。宣言が旧ボリュームのままだと LXC 202 が replace になり、関門 (replace 0) を満たさないため。`terraform/main.tf` はモジュールに `start_on_boot` を渡していなかったので、渡すようにした
- `pvesm remove zfs-pool` を実行した。`pvesm status` に `zfs-pool`・`zfs-backup` は無く、`storage.cfg` に zfspool の項目は無い
- `host_health_zfs_scrub_enabled`・`host_health_zfs_pools` を hp-z440 の host_vars から外し、`host_health.yml --limit hp-z440` を適用した。1 回目 changed=2 (`zfs_scrub` の撤去)、2 回目 changed=0。zfs の timer は残っていない
- PBS の除外ディスクの設定 (`backup_excluded_disks`) を k3s-agent-z440 から外した。実機の `qm config`: VM 152 は `scsi0`・`scsi1` が `backup=1` で、`backup=0` のディスクは無い。VM 201 も `scsi0` だけ。`/etc/pve/jobs.cfg` の vzdump ジョブは `enabled 1`、vmid は 150,151,152,201,202,153。宣言と一致する
- `proxmox_backup.yml --check` の失敗の原因: `Read current PBS storage server` の `uri` が check モードで実行されず、`proxmox_backup_pbs_server_probe.status` が無いため、次のタスクの `when` の評価が失敗する (`'dict object' has no attribute 'status'`)。check モードの非対応。通常の適用は changed=0 (2 回とも)
- `console.yml` を適用した (Tailscale 経由)。console-pi は changed=0 (Beszel の description は config.yml に出力されない)
- Garage の `zfs-pool/vm-152-disk-0@truenas-move` を TrueNAS の API で削除した。名前で GET して 1 件だけと確認し、削除後の GET は 0 件。`truenas-move` を含むスナップショットは TrueNAS に残っていない
- 一時 LV `pve/truenas-move-tmp` は残してある
- nas の `nas_data_disk_by_path` を足し (`storage_disk` に `by_path` として渡す。空なら `scsi_address` の挙動のまま)、host_vars を `*172.16.0.10:3260-iscsi-iqn.2005-10.org.freenas.ctl:nas-data-lun-0` にした (実測は `sdc`)。`--check --diff` と適用は changed=0 で、mkfs・パーティションの差分は無い。2 回目も changed=0
- 旧 playbook `backup_disk_pool.yml` を削除した。steering の `tech.md` の記述を TrueNAS 上のプールに書き直した
- vzdump を止めた記録は、この manual-operations.md に無かった。実機の `jobs.cfg` は `enabled 1` のままで、戻す操作は無い

## 5.4 Proxmox の宣言の合わせ込みと移行の名残の片付け (2026-12-29 実測)

- LXC 202 の宣言 (`zfs_pools` の削除、`start_on_boot = false`、`container_bind_mounts.pbs`) は 4.7 の plan に含めて確かめた。LXC 202 の replace・`started` の差分・他の VM と LXC の変更は無く、plan の変更は `proxmox_storage_zfspool.zfs_backup` の destroy 1 件だけだった。LXC 202 の変更の適用は無い (実機が既に宣言どおり)
- vzdump の手動実行: hp-z440 で `vzdump 152 201 202 --storage pbs-zfs-pool --mode snapshot --compress zstd --bwlimit 204800`。VM 152 (15 分 19 秒)・VM 201 (5 分 32 秒)・CT 202 (26 秒) がすべて `Finished Backup`、`Backup job finished successfully`。n100・akishima のゲスト (150、151、153) は実行していない
- メールの退避 (`mail_backup`): pbs で `mail-backup-pull.service` を手動で起動し `Result=success`、`ExecMainStatus=0`。`/mnt/zfs-pool-0/mail-backup/mailbox-20261229T124411Z.tar.gz` が増えた
- PBS の datastore `zfs-pool` の path は `/mnt/zfs-pool-0` で、コンテナ内で `/dev/sdb1` (600G、使用 414G)。hp-z440 では `/dev/sdb1` が `pbs-store` ラベルで `/mnt/pbs-datastore`。verify の成功は 5.3 の記録のとおり
- `terraform-truenas/nfs.tf` の `truenas_nfs_share.pbs_old` を消した。plan は `0 to add, 0 to change, 1 to destroy`、適用後の plan は `No changes`
- `pct set 202 --delete unused0` で旧ボリュームを設定から外した。`zfs-pool` のストレージ登録が既に無いため `WARN: storage 'zfs-pool' no longer exists, volume ... will be removed from config` と出て、設定の項目だけが消えた
- 旧 dataset `zfs-pool/subvol-202-disk-0` を TrueNAS の API で消した。削除前に id で GET して 1 件 (FILESYSTEM、子 0、スナップショット 0、使用 432972017664 B) と確かめ、削除後の GET は 0 件
- 最後の plan: `terraform/` と `terraform-truenas/` がどちらも `No changes`

## 4.7 VM 152・VM 201 の unused の整理 (2026-12-29 実測)

- 整理前の `qm config`: VM 152 は `unused0: zfs-pool:vm-152-disk-1`、`unused1: zfs-pool:vm-152-disk-0`、`unused2: zfs-backup:vm-152-disk-0`。VM 201 は `unused0: zfs-pool:vm-201-disk-0`。`pvesm status` に `zfs-pool`・`zfs-backup` は無い (登録なし)
- `qm set 152 --delete unused0,unused1,unused2`、`qm set 201 --delete unused0` を実行した。`ownership of volume ... storage does not exist` の WARN だけが出て、設定の項目だけが消えた。両 VM の `qm config` に `unused` は無い
- 消した後の確認: TrueNAS の API で zvol `zfs-pool/vm-152-disk-0`・`zfs-pool/vm-152-disk-1`・`zfs-pool/vm-201-disk-0`・`zfs-backup/vm-152-disk-0` (と `zfs-pool/pbs-datastore`) がすべて残っている。VM 152・201 は running。k3s-agent-z440 で `/var/lib/nextcloud` (`sdd1`)・`/var/lib/garage-data` (`sde1`)・`/var/lib/nextcloud-backup` (`sdf1`) が、nas で `/srv/nas-data` (`sdc1`) がマウントされたまま。iSCSI のセッションは k3s-agent-z440 で 3 本
- `terraform/`・`terraform-truenas/` の plan はどちらも `No changes`

## 6.1・6.2 `sdb` の移設の前提と場合の判定 (2026-12-29 実測)

- spec `nextcloud-k3s-migration` のタスク 10 (10.1〜10.4) と 11 (11.1〜11.8) は、tasks.md ですべて完了。hp-z440 の `pvesh get /cluster/resources --type vm` の VMID は 108、110、150、151、152、153、201、202、9000、9001、9002 で、105 は無い
- 場合 A (移設だけ) と判定する。`sdb` の移設と退避先の維持はタスク 4.1〜4.7 の中で実施済み (`zfs-backup` を import し、zvol `zfs-backup/vm-152-disk-0` を iSCSI で k3s-agent-z440 の `/var/lib/nextcloud-backup` へ出している。4.6 の記録)。6.3・6.4 (場合 B) は実施しない

## 7.1 冪等性と gitleaks (2026-12-29 実測)

- `terraform-truenas/` の plan は `No changes` (4.7 の整理の後の実測)
- `iscsi_initiator.yml --limit k3s-agent-z440,nas,hp-z440`: 1 回目は hp-z440 だけ changed=2 (`pbs-store` のマウント先ディレクトリの属性の task)、2 回目は 3 台とも changed=0
- gitleaks (docker の `zricethezav/gitleaks:latest`、`detect --redact`、git 履歴 518 コミット): 初回の検出は 1 件 (`cloudflare-api-key`、`vault.yml.example` の 43 行目)。値は `CHANGEME_` で始まるプレースホルダで誤検知。`.gitleaks.toml` の allowlist に `^CHANGEME_` を足し、再実行で `no leaks found`

## 7.3 Garage のスナップショットと scrub の予定 (2026-12-29 実測、判定は日数待ち)

- スナップショット task (id 1): dataset `zfs-pool/vm-152-disk-0`、毎日 02:00、世代は 7 DAY、`enabled: true`。宣言は 4.5 で当日に入ったため、自動の世代はまだ無い (`zfs-pool/vm-152-disk-0` のスナップショットは手動の `pre-token-rotation-20260903` だけ)。最初の世代は 2026-12-30 02:00 以降、7 世代の巡回は 2027-01-06 以降に判定できる
- scrub: `zfs-pool` は毎月 1 日 03:00、`zfs-backup` は毎月 1 日 04:00、`enabled: true`、threshold 35。`zfs-pool` は 2026-12-13 03:05 JST に scrub が終了している。次の予定は 2027-01-01
- アラート: TrueNAS のアラートサービス `discord` (Slack 形式) は `enabled: false` (`terraform-truenas/alerts.tf`)。タスク 1.3・2.4 が未完了のためで、scrub・プールの状態のアラートの宛先として有効なのは既定の SNMP Trap と E-Mail だけ。Discord への到達は未検証

## 7.2 Gen10 の再起動 (2026-12-29 実測、遅れた起動は未実施)

- 再起動の前 (22:13): Nextcloud (`status.php` 200、Pod Running)、Garage (HEALTHY NODES 1)、NAS (SMB 445・NFS 2049 が待受、`/srv/nas-data` マウント済み)、PBS (CT 202 running、`proxmox-backup-proxy` active、datastore `zfs-pool` が `/mnt/zfs-pool-0`) が健全
- マウント先ディレクトリの `chattr +i` (マウントしていない側の実体を `mount --bind /` で見た): k3s-agent-z440 の 3 つと hp-z440 の `/mnt/pbs-datastore` は `i` あり。nas の `/srv/nas-data` は `i` なし。`iscsi_initiator` の chattr の task は `mountpoint -q` で skip するため、マウント中に適用した nas では付かなかった
- 修正 (2026-12-29): `iscsi_initiator` の chattr の task を、マウント済みなら親ディレクトリを一時 bind mount して下の実体に `chattr +i` を付ける形にした (bind mount は task の終了時に必ず umount して一時ディレクトリを消す)。nas の `--check --diff` は chattr の task だけが changed、適用で changed=1、2 回目は changed=0。`/srv/nas-data` の下の実体は `----i---------e-------` で `i` あり。マウント (`/dev/sdc1` ext4)・smbd・nfs-server は維持、bind mount の残りは 0。k3s-agent-z440・hp-z440 は changed=0
- 22:14:25 に TrueNAS の API (`POST /api/v2.0/system/reboot`、`reason` が必須) で再起動した。ping は 22:16:35〜22:18:35 が不達、22:18:47 に応答、22:20 に API が `READY`、`zfs-pool`・`zfs-backup` は ONLINE、iscsitarget・nfs・ssh は RUNNING
- kernel の log (k3s-agent-z440・hp-z440): 22:14:27 に `detected conn error (1020)`、22:16:28〜22:16:29 に `session recovery timed out after 120 secs`。再接続の後の最初の I/O の `Power-on or device reset occurred` は hp-z440 が 22:18:58、k3s-agent-z440 が 22:21:21
- 22:20〜22:21 の消費者: iSCSI のセッションは再接続し、マウントが残り、XFS は停止せず、ゲスト・ホストは再起動していない。k3s は active のまま、LXC 202 は running のまま。Nextcloud 200、Garage HEALTHY、SMB・NFS 待受、PBS active。4 つのマウント先すべてで書き込みが通る
- 2026-12-31 の再起動 (00:14:13 に要求、マウントしたまま): 00:14:19 に切断し、00:16:20 に k3s-agent-z440 の `session recovery timed out after 120 secs` と同時に `/var/lib/nextcloud` の XFS が `log I/O error` で停止して Nextcloud が応答しなくなった。hp-z440 の再接続の後の最初の I/O は 00:18:10。`garage-data`・`nextcloud-backup`・PBS の datastore の XFS は停止しなかった
- 未実施: TrueNAS の停止中にマウント先へ書き込みが起きないことと、90 秒以上遅れた起動からの自動回復 (login の再試行の成功の後の k3s の agent と LXC 202 の起動)。design の方式は「Gen10 の電源を後から入れる」で、電源の投入が物理操作のため止めた。再起動ではゲスト・ホストの起動を伴わないため、この 2 つの経路は動いていない
