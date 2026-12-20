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
