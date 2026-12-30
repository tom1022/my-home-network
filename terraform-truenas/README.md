# terraform-truenas

TrueNAS Community Edition (`192.168.1.10`、HPE MicroServer Gen10) の構成を宣言的に
管理する、独立した Terraform ルートモジュール。

## 範囲

ネットワーク (LAN 側のブリッジ `br0`・ストレージ側の NIC、既定経路、DNS、ホスト名)、AD の DC の VM
(`dc1`) とその zvol、サービス
(SSH、SMB、NFS、iSCSI、UPS の NUT secondary)、AD への参加、NAS の dataset と SMB・NFS の共有、プールと zvol、iSCSI の target / extent、スナップショット、scrub、
アラートを宣言する。TrueNAS 本体の導入と `truenas_admin` の作成、DC の VM の OS の導入は
手作業で、本モジュールの対象外。

provider は `truenas/truenas` を `1.9.3` に完全一致で固定している
(`versions.tf`)。TrueNAS の WebSocket API (`wss://truenas.mgmt.fickledev.com/api/current`) で
接続する。

## state の分離

state は HCP Terraform の組織 `fickledev` の専用ワークスペース `truenas` に置く。
`my-home-network` (Proxmox / Cloudflare) や `kanidm-identity` とは関心事も変更頻度も
異なり、同一 state に混ぜると plan の差分がノイズ化するため分離している。

ワークスペースの実行モードは local にする。remote では HCP のランナーから
LAN 内の `192.168.1.10` に届かない。

## 認証

- API キー: TrueNAS のローカル管理者 `truenas_admin` で発行し、Infisical `prod` の
  `TF_VAR_truenas_api_key` に格納する。
- アラートの webhook: Infisical `prod` の `TF_VAR_truenas_alert_webhook_url` は
  `${PORTFOLIO_DISCORD_WEBHOOK_URL}` の参照で、値を複製しない。
- provider は `wss://truenas.mgmt.fickledev.com/api/current` に名前で接続し、証明書を標準の信頼ストアで検証する。Web UI の証明書は `acme.tf` で発行する Let's Encrypt の ACME 証明書 (DNS-01、残り 30 日で更新) で、`insecure` は指定しない。
- NUT の monuser のパスワード: Infisical `prod` の `TF_VAR_nut_monitor_password`。write-only で state には残らない。値を変えたら `ups.tf` の `monpwd_wo_version` を上げる。
- ACME の DNS-01 用トークン: Infisical `prod` の `TF_VAR_cloudflare_mgmt_dns01_api_token`。state には残さない。

## 初回の構築の順序

1. API キーを発行して Infisical に格納する。
2. ネットワークを適用する。
3. `sdc` を Gen10 へ移設した後に、プールと既存の zvol を import する。
4. iSCSI を適用する。
5. スナップショット・scrub・アラートを適用する。
6. `br0` を作る。TrueNAS の UI で `enp2s0f0` の alias の削除と `br0` (members `enp2s0f0`、
   `192.168.1.10/24`) の作成を 1 回の変更として Test Changes → Save で確定し、
   `terraform import truenas_network_interface.br0 br0` で取り込む。
7. DC の zvol と VM を適用し、VM に OS を導入する。
8. `ansible/playbooks/samba_ad_dc.yml` で DC を構成する。
9. OPNsense の `ad.fickledev.com` の転送を入れた後に、AD への参加 (`directory.tf`) を適用する。
   DC が無いと参加は失敗するので、作り直しのときはここまでを `-target` で先に適用する。

`sdc` の移設の前に適用できるのはネットワーク・サービス・SSH・アラートだけなので、
移設の前は `-target` で前段のリソースだけを適用する。移設の後は 1 回の
`terraform apply` で足りる。

import の直後の plan には、import で取れない属性の差分が出る。その apply の後の
plan で差分が 0 であることを確かめる。

## DC の VM の OS

Debian 13 を公式の netinst ISO (SHA512SUMS で照合) から導入する。導入の間だけ CDROM と
DISPLAY のデバイスを TrueNAS に足し、終わったら外す (宣言しない)。

- ホスト名 `dc1`、ドメイン `ad.fickledev.com`
- `192.168.1.20/24`、ゲートウェイと DNS は `192.168.1.1`
- root はロック。ログインユーザーは `tochi` でパスワードはロックし、SSH は公開鍵
  (`TF_VAR_ssh_public_key`) だけ
- `tochi` は `/etc/sudoers.d/90-tochi` でパスワードなしの sudo
- パッケージは SSH サーバー、`sudo`、`python3`、`systemd-timesyncd`
- NIC 名は `/etc/systemd/network/10-lan0.link` (`Driver=virtio_net`) で `lan0` に固定し、
  `update-initramfs -u` する。固定しないと、DISPLAY を外した時点で PCI スロットがずれて
  名前が変わり、ネットワークが上がらない。

## 適用方法

```sh
cd terraform-truenas
infisical run --token="$INFTOK" --projectId=<project-id> --env=prod -- terraform init
infisical run --token="$INFTOK" --projectId=<project-id> --env=prod -- terraform plan
infisical run --token="$INFTOK" --projectId=<project-id> --env=prod -- terraform apply
```

ローカルの `.env` / `terraform.tfvars` は使わない。

## TrueNAS の再起動

iSCSI の消費者を止めて umount してから再起動する。マウントしたままの切断が `iscsi_initiator_replacement_timeout` (`ansible/roles/iscsi_initiator`) を超えると、書き込みのある XFS が停止する。再起動の間は SMB と NFS の共有、DC の VM (AD とそれを使うログイン) も止まる。

毎時 0 分の CronJob が未マウントのディレクトリを使わないように、毎時 5 分以降に始めて次の 0 分より前に戻す。4 時台 (PBS の vzdump) は避ける。

1. `gitops/apps/nextcloud/deployment.yaml` の `replicas` と `gitops/apps/garage/values.yaml` の `replicaCount` を 0 にして main へ push し、ArgoCD の sync で Pod が消えたことと、実行中の Job が無いことを確かめる。
2. k3s-agent-z440 で umount する。`k3s.service` は止めない。`target is busy` になったら使っているプロセスを止める (`umount -l` は使わない)。

   ```bash
   sudo umount /var/lib/nextcloud /var/lib/garage-data /var/lib/nextcloud-backup
   ```

3. hp-z440 で LXC 202 (PBS) を止めて umount する。

   ```bash
   pct shutdown 202 && umount /mnt/pbs-datastore
   ```

4. TrueNAS を UI から再起動する。
5. プールが ONLINE になり、両ホストの `cat /sys/class/iscsi_session/session*/state` がすべて `LOGGED_IN` になるまで待つ。
6. マウントして戻す。

   ```bash
   # k3s-agent-z440
   for m in nextcloud garage-data nextcloud-backup; do sudo mount "/var/lib/$m"; done
   # hp-z440
   mount /mnt/pbs-datastore && pct start 202
   ```

7. 1 の変更を戻して push する。
8. Nextcloud の `status.php`、`garage status`、PBS の datastore、SMB の共有の一覧が応答することを確かめる。

## 作業機の known_hosts

作業機の `~/.ssh/known_hosts` に旧ホスト鍵が `192.168.1.10` で残っていると、
TrueNAS への初回の SSH でホスト鍵が食い違う。TrueNAS は Ansible の対象ではないので、
その行を消してから接続する。
