# 手動操作の記録

宣言 (IaC / GitOps) の外で行った操作を記録する。

## 関門 A0: 移行元 (VM 105) への一時の ssh 公開鍵の追加

### 前提の確認結果

Phase 1 の宣言が済んでいること。

- `kubectl --context default -n argocd get app nextcloud traefik-config mailbox` は 3 つとも Synced / Healthy。
- nextcloud namespace に migration-mariadb、nextcloud-db-1 (CloudNativePG)、nextcloud-redis が Running。Deployment `nextcloud` は replicas 0。PVC `nextcloud-pvc` (900Gi) と `nextcloud-db-1` が Bound。IngressRoute `nextcloud` と `nextcloud-deny-password-login`、CronJob `nextcloud-backup` (suspend) が存在する。

接続先が VM 105 であること (192.168.1.11 は VM 110 の記述と重複している)。

- `qm config 105` は name=nextcloud、net0 の MAC は `BC:24:11:3B:60:EF`。`qm agent 105 get-host-name` は `tochiweb.mydns.jp`、ゲスト内 ens18 の IP は 192.168.1.11。
- k3s-agent-z440 の `ip neigh show 192.168.1.11` は `lladdr bc:24:11:3b:60:ef` で、VM 105 の MAC と一致する。
- VM 105 内で `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` を読むと `SHA256:AjzgjSkvCC9K1KSFcOn2Fbfd+tqZT2J3D36rbl20UHk`。k3s-agent-z440 からの `ssh-keyscan -t ed25519 192.168.1.11` と一致する。
- ホスト鍵 (k3s-agent-z440 から keyscan した値):
  - ED25519 `SHA256:AjzgjSkvCC9K1KSFcOn2Fbfd+tqZT2J3D36rbl20UHk`
  - ECDSA `SHA256:MdVfB9fI4ufpOAhe5Rgi/PCZzGNFJwQrzWXO76jFGk0`
  - RSA `SHA256:cx9srE+d4Oyql0a6M3SGnSOaz/6oegkZlwVon9C2kks`

追加先 (root) で受け入れられること。

- `sshd -T`: `permitrootlogin without-password`、`pubkeyauthentication yes`、`authorizedkeysfile .ssh/authorized_keys`。
- `/media/hdd0` は `www-data:www-data 770`、`config.php` は `www-data:www-data 640`。読み取りには root か www-data が要る。
- `/root/.ssh` (0700) と空の `/root/.ssh/authorized_keys` (0600) が既に存在した。

### 実施内容

- 追加先: VM 105 の `/root/.ssh/authorized_keys` に 1 行。実行は hp-z440 から `qm guest exec 105` (guest agent 経由、ゲストの root ディスク上の書き込みのみ)。
- 鍵: 一時の ed25519 鍵 (comment `nextcloud-migration-a0`)。行の先頭に `from="192.168.1.152",no-agent-forwarding,no-port-forwarding,no-X11-forwarding` を付けて接続元を k3s-agent-z440 に限る。
- 秘密鍵は作業機の scratchpad で生成し、k3s-agent-z440 の `/root/.a0_key` (0600) に置いた。ホスト鍵を固定する known_hosts は `/root/.a0_known_hosts` (0600)。
- 確認: k3s-agent-z440 から `ssh -i /root/.a0_key -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=/root/.a0_known_hosts -o PasswordAuthentication=no root@192.168.1.11 hostname` が `tochiweb.mydns.jp` を返した。
- 影響範囲: VM 105 では `authorized_keys` が 0 行から 1 行になっただけ。`/dev/sdb`、VM の設定、サービスには触れていない。ゲストの auth.log に接続の記録が残る。

### 元に戻す手順

1. hp-z440 から `qm guest exec 105 -- sed -i '/nextcloud-migration-a0/d' /root/.ssh/authorized_keys` を実行し、`grep -c nextcloud-migration-a0 /root/.ssh/authorized_keys` が 0 であることを確かめる。
2. k3s-agent-z440 の `/root/.a0_key` と `/root/.a0_known_hosts` を `shred -u` で消す。
3. 作業機の scratchpad の鍵ペアを `shred -u` で消す。

## タスク 8.1: `backup-durability-and-alerting` の要件 4.15 の確認

確認日 2026-12-09。

- origin/main (コミット 7a8373e 時点) の `.kiro/specs/backup-durability-and-alerting/requirements.md` の Requirement 4 の条項は 14 までで、4.15 は存在しない。`git show origin/main:<path> | awk '/^### Requirement 4:/,/^### Requirement 5:/' | grep -E '^[0-9]+\. '` で確かめた。
- 同 spec の `spec.json` は `phase: requirements-generated`、requirements の `approved: false`。`git ls-tree --name-only origin/main .kiro/specs/backup-durability-and-alerting/` に design.md と tasks.md は無い。
- 移行元の現状: hp-z440 (192.168.1.2) で `qm status 105` が `stopped`、`onboot: 0` (2026-12-09 確認。`ssh -o BatchMode=yes root@192.168.1.2 'qm status 105; qm config 105 | grep -E "^(onboot|name)"'` の読み取りのみ)。2026-11-25 に proxmox-ve9-upgrade の作業でユーザー承認のもと `qm set 105 --onboot 0` とされ、以後停止のまま。
- 2026-12-09 のユーザーの決定: 「backup-durability-and-alertingを考慮する必要はない」。これにより 4.15 は関門 A1 の前提から外す。
- 判定: ユーザーの決定により関門 A1 の前提から外す。

## 関門 A1: 移行元 (VM 105) の保守モードと `trusted_domains` の追加

### 前提の確認結果

- `backup-durability-and-alerting` の要件 4.15 は 2026-12-09 のユーザーの決定で前提から外した (タスク 8.1 の節)。
- リハーサルの検証 (要件 2、5.8) は合格。migration-records.md のタスク 7.1 (件数・サイズ・SHA-256 の差異 0 件) と 7.2 (Kanidm ログイン、パスワードログインの 403、WebDAV の 401、デスクトップの同期クライアント) の記録による。
- VM 105 は stopped (`onboot: 0`) だったため、hp-z440 から `qm start 105` で起動した。`onboot` は 0 のまま。ゲストの起動後、k3s-agent-z440 の root から一時鍵 (関門 A0) で `root@192.168.1.11` に入れ、`hostname` は `tochiweb.mydns.jp`。
- 移行元で `runuser -u www-data -- php /var/www/nextcloud/occ status` が応答した (版 30.0.2、`maintenance: false`)。`occ config:system:get trusted_domains` は 2 件 (添字 0 と 1、旧ドメイン 2 つ) で、LAN の名前・IP を含まなかった。

### 実施内容

- 対象: VM 105 の Nextcloud の `config.php` (`/var/www/nextcloud/config/config.php`)。2026-12-09 01:28 JST ごろ、`occ` で次の 2 つを順に実行した。
  - `occ config:system:set trusted_domains 2 --value=192.168.1.11`
  - `occ maintenance:mode --on`
- 影響範囲: 移行元の Nextcloud が保守モードになり、利用者は移行元を使えなくなる。VM 105 は止めておらず、同居する Pi-hole と samba には影響しない。`/dev/sdb` と VM の設定には触れていない。以降の移行元への操作は、ダンプ (`mysqldump --single-transaction`)、`config.php` と `/media/hdd0/` の rsync による読み取りだけ。

### 元に戻す手順

「切り戻し (タスク 8.2)」の節のコマンドで保守モードを解除する。`trusted_domains` の追加は残してよい。消す場合は `occ config:system:delete trusted_domains 2`。VM 105 を元の停止状態に戻す場合は、保守モードの解除とは別に、ユーザーの判断で `qm shutdown 105` を行う (関門 A2 の対象)。

## タスク 9: 宅外からの全量復元の確認

### 実施内容

- 復元元: 宅外のリポジトリの snapshot `f59d7842` (2026-12-09 16:21:22Z、host nextcloud)。368,222 files/dirs、323.141 GiB。
- 事前確認: 復元量 346,970,250,981 bytes に対し空き 709,755,109,376 bytes。
- 復元: gitops-apps の Job `nextcloud-restore-check-1` (コミット 981cad9) が `/disk/restore-tmp` へ全量を復元した。所要 2:11:30。
- `--verify`: `finished verifying 325582 files in /restore (took 47m6s)`、`restore-verify: exit 0`。
- DB の復元: 一時 DB `nc_restore_check` を作り `pg_restore --no-owner` で復元した (exit 0)。public の 191 テーブルの `count(*)` を本番と比べた。

| テーブル | 本番 | 復元 |
| --- | --- | --- |
| oc_filecache | 233,285 | 233,285 |
| oc_files_versions | 193,705 | 193,705 |
| oc_filecache_extended | 98,044 | 98,044 |
| oc_previews | 50,570 | 50,570 |
| oc_files_metadata_index | 41,893 | 41,893 |
| oc_files_metadata | 39,007 | 39,007 |
| oc_systemtag_object_mapping | 37,465 | 37,465 |
| oc_file_locks | 26,342 | 26,342 |
| oc_mail_recipients | 1,109 | 1,109 |
| oc_calendarobjects | 78 | 78 |
| oc_share | 6 | 6 |
| oc_activity | 4 | 4 |
| oc_users / oc_accounts / oc_cards | 1 | 1 |
| oc_job_runs | 8,926 | 5,336 |

- 差が出たのは `oc_job_runs` だけ。バックグラウンドジョブの実行履歴で、snapshot の取得後に本番で増える。
- 一時 DB の削除: `DROP` 済み。`pg_database` が postgres / nextcloud / template0 / template1 だけであることを実測した。
- 一時ディレクトリの削除: cleanup Job `nextcloud-restore-check-cleanup-1` (コミット b918f2b、`rm -rf /disk/restore-tmp`) は Complete。`/media/hdd0` に `restore-tmp` が無く、使用量が 339G に戻ったことを確かめた。
- Job 宣言の削除: gitops-apps のコミット 1136332 で `restore-check-job.yaml` と `restore-check-cleanup-job.yaml` を、b9e9645 で kustomization.yaml の該当行を消した。ArgoCD の `nextcloud` は b9e9645 で Synced / Healthy になり、両 Job がクラスタから消えたことを確かめた。
- 控えの鍵による復元: 復元用 Job は鍵を Secret `nextcloud-backup-secrets` の `RESTIC_PASSWORD` から読んでおり (gitops-apps 981cad9)、上の全量復元がそのまま控えの鍵による復元の確認になる。

## 切り戻し (タスク 8.2)

- 失われる範囲: 切り戻すと、切り替えの後に移行先で行われたすべての変更 (ファイル、共有、予定、連絡先、メール設定) が失われる。移行先から移行元へデータを戻す経路は持たない (要件 9.4)。運用者の確認は待たない。
- 手順 (要件 9.2): 移行元の保守モードを解除する。それだけで行う。`trusted_domains` に関門 A1 で足す `192.168.1.11` は残してよい。利用者は宅内の LAN から移行元へ直接接続する。外部公開は戻さない。
- 移行元での実行コマンド (VM 105 内で root から、ディレクトリは `/var/www/nextcloud`):
  - 保守モードを on にした行: `runuser -u www-data -- php occ maintenance:mode --on`
  - 解除する行: `runuser -u www-data -- php occ maintenance:mode --off`
  - VM 105 へは k3s-agent-z440 の root から関門 A0 の一時鍵で ssh して実行する。
- 切り戻しの猶予期間は置かない。移行の検証 (要件 2) と宅外からの復元の確認 (8.2) が済んだら VM 105 の撤去に進み、それまで移行元は保守モードのまま保持する。

## Kanidm が使えないときの管理 (タスク 8.2)

`kubectl --context default -n nextcloud exec deploy/nextcloud -c app -- runuser -u www-data -- php occ ...` で管理する (要件 5.5)。パスワードでログインできる Web の非常口は作らない。

## 関門 A2: VM 105 の停止 (タスク 10.3、2026-12-11)

### 前提の確認結果

- 移行の検証 (要件 2): migration-records.md のタスク 7.1 (件数・サイズ・SHA-256)、7.2 (認証)、7.3 (公開経路と管理画面) と、切り替え後の保守モードでの突き合わせ 8.4 (利用者のファイルの転送・削除の全件が一致、説明できない差異 0 件) が記録されている。tasks.md の 7.1〜7.3、8.4 は完了。
- 宅外からの全量復元 (8.2): タスク 9 が完了し、全量復元の記録がある。
- Pi-hole の参照: タスク 10.1 が完了。VM 110 の DNS を 192.168.1.1 に切り替え、切り替え後の問い合わせ元が 0 件であることを確かめた。
- samba の依存: タスク 10.2 で、VM 105 の samba に依存する利用が無いことを確かめた。
- 移行先 (k3s) は Deployment `nextcloud` が 1/1 で、`https://cloud.fickledev.com/status.php` は `maintenance: false`、版 35.0.2。

### 対象と影響範囲

- 対象: hp-z440 の VM 105 (name `nextcloud`、192.168.1.11)。`onboot: 0`。
- 影響: 移行元の Nextcloud (旧版 30.0.2) と、192.168.1.11 の Pi-hole・samba が止まる。移行先への影響は無い。192.168.1.11 の cifs を `/mnt/nas` にマウントする VM 110 の `mnt-nas.mount` は、停止前から失敗している (migration-records.md の 10.1)。
- 停止では VM 105 の設定とディスク (起動用 `scsi0` と `virtio2` の `/dev/sdb`) は変わらない。

### 元に戻す手順

hp-z440 で `qm start 105`。移行元の保守モードは on のままで、切り戻しは「切り戻し (タスク 8.2)」の節の手順による。

### 実施

hp-z440 で `qm shutdown 105 --timeout 300`。
- 結果 (15:26:43〜15:27:00 JST): `qm shutdown` は終了コード 0 で、`qm status 105` は stopped (止まるまで約 17 秒、`qm stop` は使っていない)。停止後も `https://cloud.fickledev.com/status.php` は応答し、`installed: true`、`maintenance: false`、版 35.0.2。

## 関門 A3: VM 105 の削除 (タスク 10.4、2026-12-11)

### 前提の確認結果

- A2 は完了済み (VM 105 は stopped)。
- `qm set 105 --delete virtio2` で `/dev/sdb` (`/dev/disk/by-id/ata-ST2000VN004-2E4164_Z52C4M6N`) の参照を設定から外した。外した後の `qm config 105` に `sdb` を指す行 (`unused` を含む) は無い。残る `scsi0` は `local-lvm:vm-105-disk-0` (32G)。`protection` は無い。
- hp-z440 の `/dev/disk/by-id/ata-ST2000VN004-2E4164_Z52C4M6N` (→ `../../sdb`) と `/dev/disk/by-partlabel/Nextcloud` (→ `../../sdb1`) が存在する。

### 失われるもの

- 起動用ディスク `local-lvm:vm-105-disk-0` (32G) と VM 105 の設定が失われる。内容は移行元の OS、旧版 (30.0.2) の Nextcloud のコードと設定、Pi-hole、samba。データ本体は `/dev/sdb` にあり、削除の対象ではない。移行元のコードと設定は移行先に引き継ぎ済みで、以降の切り戻しは VM 105 の起動を要するため行えなくなる。
- `qm destroy 105` は `--purge` も `--destroy-unreferenced-disks` も付けずに実行する。`unused` の `/dev/sdb` を消さないため。

### 元に戻す手順

削除は元に戻せない。起動用ディスクの内容は復元できない。

### 実施と結果

- `qm destroy 105` (終了コード 0、`vm-105-disk-0` が削除された)。`qm status 105` は設定ファイルが無いと返し、`qm list` に 105 は無い。hp-z440 の `/dev/disk/by-id/ata-ST2000VN004-2E4164_Z52C4M6N` と `/dev/disk/by-partlabel/Nextcloud` は残っている。`/dev/sdb` には書き込んでいない。
- 関門 A0 の一時鍵の削除: k3s-agent-z440 (VMID 152) のゲストエージェント経由で `ls -la /root/` を確かめ、`/root/.a0_key` と `/root/.a0_known_hosts` があること (`.a0_key.pub` は元から無い) を確認してから、3 つのファイルを名前で指定して `rm -f` した。再度の `ls` で `.a0_` の付くファイルは無い。

## 関門 A4: `/dev/sdb` の初期化 (タスク 11.4、2026-12-14)

### 前提の確認結果

hp-z440 でコマンドの結果として確かめた。
- VM 105 は無い (`qm status 105` は設定ファイルが無いと返し、`qm list` は 108・110・152・201・9001 のみ)。
- SMART の結果は migration-records.md のタスク 11.1 に記録済み (long 自己診断は `Completed without error`、代替・保留・修正不能セクタは 0)。宅外からの全量復元 (タスク 9) の合格は、本ファイルの「タスク 9」の節に記録済み (`--verify` 終了コード 0、DB の行数一致)。
- `/dev/disk/by-id/ata-ST2000VN004-2E4164_*` (`Z52C4M6N` で終わる 1 本) は `/dev/sdb` を指す。`/proc/mounts` に `sdb` は無く、`zpool list` と `zpool status` に `sdb` も by-id も現れない (プールは `zfs-pool` のみ)。`/etc/pve` の qemu-server と lxc に参照は無い。`sdb1` は ext4 (PARTLABEL `Nextcloud`、VM 105 の旧データ) で、`wipefs` の署名は GPT・PMBR のみ。
- VM 152 に `scsi4` は無く、`qm pending 152` に保留の変更は無い。`/etc/pve/storage.cfg` に `zfs-backup` は無く、プール `zfs-backup` も無い。

### 対象と影響範囲

- 対象: hp-z440 の `/dev/sdb` (ST2000VN004-2E4164、2.0 TB)。
- 影響: `/dev/sdb` の GPT と ext4 が破棄され、移行元 (VM 105) の Nextcloud のデータが失われる。移行先 (k3s) のデータと他のディスクには触れない。続けて hp-z440 に ZFS ストレージ `zfs-backup` を登録し、稼働中の VM 152 に `scsi4` をホットプラグし、ゲストの `agent_data_disks` に追加して xfs で初期化する。VM 152 の再起動と停止は行わない。

### 元に戻す手順

初期化は元に戻せない。移行元のデータは復元できない (宅外の restic のリポジトリに移行先の世代がある)。追加した設定を外すには、ゲストでアンマウントして `agent_data_disks` の項目を消し、`qm set 152 --delete scsi4`、`pvesm remove zfs-backup`、`zpool destroy zfs-backup` の順に行う。

### 実施と結果 (タスク 11.4、2026-12-14)

- `ansible/playbooks/backup_disk_pool.yml`: `--check` で型番の assert が通り、ガードは「`/dev/sdb` is not in any pool: will create zfs-backup」。実適用は changed=1、再実行は「already in a pool: nothing to do」で changed=0。`zpool status zfs-backup` は ONLINE (エラー無し)。
- サイズ: `zpool list -p` の FREE は 1,992,864,350,208 B。90% を 100 GiB 単位で切り捨てると 16 で、1600G。`terraform/locals.tf` の宣言と一致したため、注記の「(現値は試算)」だけを外した。
- hp-z440: `pvesm add zfspool zfs-backup --pool zfs-backup --content images --nodes hp-z440`、`qm set 152 --scsi4 zfs-backup:1600,aio=io_uring,backup=0,cache=none,discard=on,iothread=0,replicate=1,ssd=0`。前後の `qm config 152` の差は scsi4 の 1 行の追加のみ。VM 152 は稼働のまま (再起動・停止なし) で、ホットプラグでゲストに `0:0:0:4` の 1.6T が現れた。
- ゲスト: 適用前の 0:0:0:4 は 1.6T で署名が無かった。`agent_data_disks` に `nc-backup` (`0:0:0:4`、パーティション 1、xfs、`/var/lib/nextcloud-backup`) を追加した。`setup_agent_storage.yml --check --diff` の changed は nc-backup のパーティション作成とマウント先ディレクトリのみ。適用後の再実行は changed=0。
- 確認: `findmnt /var/lib/nextcloud-backup` は `/dev/sdf1` xfs。既存の `/var/lib/nextcloud` (sdc1)、`/var/lib/garage-metadata` (sdd1)、`/var/lib/garage-data` (sdb1) の UUID とマウントは適用前と同じ。

## 宅内の退避先の使用率の監視 (タスク 11.7、2026-12-14)

- `beszel_agent_extra_filesystems` に `/var/lib/nextcloud-backup` を追加し、`playbooks/host_health.yml --limit k3s-agent-z440` の beszel_agent で適用した。`--check --diff` の変更は `/etc/beszel-agent.env` の `EXTRA_FILESYSTEMS` と agent の再起動だけ。再実行は beszel_agent の changed=0。同じ playbook の 2 つ目の play (host_health) は通知先の webhook が空のため最初の assert で止まり、何も変えていない。
- 実測: `/etc/beszel-agent.env` は `EXTRA_FILESYSTEMS=/var/lib/nextcloud,/var/lib/nextcloud-backup`。agent のログに `Detected disk ... mount=/var/lib/nextcloud-backup`。
- 未確認: Beszel の hub 画面で使用率が表示されること、`Disk` アラート (85%) が追加ファイルシステムを判定対象に含むこと (hub の認証が要るため読み取りを行っていない)。

## Terraform の帳尻の事前確認 (タスク 11.4、2026-12-14)

ローカル state の写しに VM 152 (`hp-z440/152`) を import し、VM 152 と `proxmox_storage_zfspool.zfs_backup` を `-target` にして plan した。結果は `Plan: 1 to import, 0 to add, 1 to change, 0 to destroy`。ストレージの import 1 件、VM 152 の変更は既知の `agent.wait_for_ip` の追加のみで、ディスクの差分は無い。apply は実行していない。
