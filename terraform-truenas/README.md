# terraform-truenas

TrueNAS Community Edition (`192.168.1.10`、HPE MicroServer Gen10) の構成を宣言的に
管理する、独立した Terraform ルートモジュール。

## 範囲

ネットワーク (LAN 側・ストレージ側の NIC、既定経路、DNS、ホスト名)、サービス
(SSH、iSCSI、UPS の NUT secondary)、プールと zvol、iSCSI の target / extent、スナップショット、scrub、
アラートを宣言する。TrueNAS 本体の導入と `truenas_admin` の作成は手作業で、
本モジュールの対象外。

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

`sdc` の移設の前に適用できるのはネットワーク・サービス・SSH・アラートだけなので、
移設の前は `-target` で前段のリソースだけを適用する。移設の後は 1 回の
`terraform apply` で足りる。

import の直後の plan には、import で取れない属性の差分が出る。その apply の後の
plan で差分が 0 であることを確かめる。

## 適用方法

```sh
cd terraform-truenas
infisical run --token="$INFTOK" --projectId=<project-id> --env=prod -- terraform init
infisical run --token="$INFTOK" --projectId=<project-id> --env=prod -- terraform plan
infisical run --token="$INFTOK" --projectId=<project-id> --env=prod -- terraform apply
```

ローカルの `.env` / `terraform.tfvars` は使わない。

## 作業機の known_hosts

作業機の `~/.ssh/known_hosts` に旧ホスト鍵が `192.168.1.10` で残っていると、
TrueNAS への初回の SSH でホスト鍵が食い違う。TrueNAS は Ansible の対象ではないので、
その行を消してから接続する。
