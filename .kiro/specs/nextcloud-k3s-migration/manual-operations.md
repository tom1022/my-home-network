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

## 切り戻し (タスク 8.2)

- 失われる範囲: 切り戻すと、切り替えの後に移行先で行われたすべての変更 (ファイル、共有、予定、連絡先、メール設定) が失われる。移行先から移行元へデータを戻す経路は持たない (要件 9.4)。運用者の確認は待たない。
- 手順 (要件 9.2): 移行元の保守モードを解除する。それだけで行う。`trusted_domains` に関門 A1 で足す `192.168.1.11` は残してよい。利用者は宅内の LAN から移行元へ直接接続する。外部公開は戻さない。
- 移行元での実行コマンドは、関門 A1 で保守モードにする際に使ったものを記録し、その逆の操作で解除する。
- 切り戻しの猶予期間は置かない。移行の検証 (要件 2) と宅外からの復元の確認 (8.2) が済んだら VM 105 の撤去に進み、それまで移行元は保守モードのまま保持する。

## Kanidm が使えないときの管理 (タスク 8.2)

`kubectl --context default -n nextcloud exec deploy/nextcloud -c app -- runuser -u www-data -- php occ ...` で管理する (要件 5.5)。パスワードでログインできる Web の非常口は作らない。
