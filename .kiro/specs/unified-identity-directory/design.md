# Design Document

## Overview
**Purpose**: ホームラボの利用者のアカウントを Samba AD の 1 つに揃え、NAS の SMB・SSH とメール基盤の認証を Samba AD のログインパスワードで成立させる。DC は HPE MicroServer Gen10 の TrueNAS Community Edition 25.10.8 の VM に置き、NAS は TrueNAS に移す。

**Users**: 利用者は、同じアカウント名とログインパスワードで、TrueNAS の SMB 共有・SSH と、メールクライアント(IMAP・SMTP 送信)に入る。管理者は Samba AD に利用者を作るだけで、連携先ごとの登録をしない。

**Impact**: Gen10 に TrueNAS を入れ、hp-z440 の HDD 2 台(`sdc`、`sdb`)を Gen10 へ移す。`sdc` の `zfs-pool` は TrueNAS が import し、各役割の消費者(VM 152 の Nextcloud と Garage、LXC 202 の PBS)へ iSCSI で出し直す。現 NAS(VM 201)のデータを TrueNAS の dataset へ移し、Nextcloud と gitea の NFS の参照先を TrueNAS に切り替えて VM 201 を撤去する。メール基盤 2 系統の LDAP の接続先を Kanidm から Samba AD に変え、`noreply` と `mailmaster` を AD のサービスアカウントにする。Web の OIDC は Kanidm のまま変えない。

### Goals
- TrueNAS の SMB と SSH、メールの IMAP・SMTP で、Samba AD の同じアカウント名とログインパスワードの認証が成立する(1.2、2.1、3.1、5.1)
- 利用者のアカウントが Samba AD だけにあり、別の資格情報(RADIUS 秘密、アプリケーションパスワード)を使わない(1.1、1.3、1.4、2.3、5.4)
- `sdc` と `sdb` を Gen10 へ移しても、各役割のデータを失わずに機能が続く(9.1〜9.5)
- 現 NAS のデータを件数と合計サイズの一致を確かめて TrueNAS へ移し、VM 201 を撤去する(7.1〜7.5)
- DC と TrueNAS の構成をコードで宣言し、2 回目の適用で変更が出ない(8.1〜8.4)

### Non-Goals
- spec `keycloak-oidc` の範囲(Keycloak、OIDC と Passkey、Web の連携先の移し替え、Kanidm の撤去、`terraform-kanidm/` と `kanidm_unixd` role の削除、Kanidm 由来の Infisical のキーの削除)
- TrueNAS の管理 UI への AD の利用者のログイン(Enterprise 限定。ローカル admin を使う)
- ホストの OS ログイン(k3s・VPS・console-pi・PVE ノード)
- spec `nextcloud-k3s-migration` の文書の変更と、同 spec の退避の CronJob の中身の変更
- Kanidm の利用者のパスワードの移行(Kanidm からはハッシュを取り出せない。利用者は Samba AD で新しいパスワードを設定する)

## Boundary Commitments

### This Spec Owns
- Gen10 の TrueNAS(導入、ネットワーク、AD 参加、SSH、SMB、NFS、iSCSI、DC の VM、データ用プールの扱い)と、その宣言(`terraform-truenas/`)
- Samba AD DC の構成(Ansible role `samba_ad_dc`。ドメイン、TLS、パスワードの方針、メール用のサービスアカウント、退避)
- `sdc` と `sdb` の移設と、移設後に各役割の消費者へ記憶領域を出し直すこと(VM 152 と VM 201 のゲストの iSCSI 接続、hp-z440 の PBS のデータストアの iSCSI 接続)
- 現 NAS のデータの TrueNAS への移行、Nextcloud(gitops-apps の `apps/nextcloud` の NFS の `server`)と gitea(`nfs_client` role)の参照先の切り替え、VM 201 とその宣言(`nas` role、`nas.yml`、インベントリ、Terraform、PBS の対象、監視の対象)の撤去
- 要件 10 の条件のときの、Nextcloud の宅内の退避先の用意
- メール基盤 2 系統の LDAP 認証とアドレス解決、`noreply` と `mailmaster` の AD のサービスアカウント化
- DC の名前解決(CoreDNS の固定、VPS の `/etc/hosts`、OPNsense の Query Forwarding の手作業、Gatus の DNS 監視)

### Out of Boundary
- 人間の利用者の作成とその属性・パスワード(DC 上で運用者が行う。コードは宣言しない)
- Keycloak の bind 用のサービスアカウント(`keycloak-ldap`)とその権限。spec `keycloak-oidc` が `samba_ad_dc` role に足す
- OPNsense の Unbound の設定の宣言化(spec `opnsense-iac`)
- spec `nas-smb-kanidm-auth` の文書。その spec の実装物のうち `nas` role の中にあるもの(同期ジョブ一式)は VM 201 の撤去とともに消える。`terraform-kanidm/nas.tf` と Infisical の `NAS_SMB_SYNC_KANIDM_TOKEN` は spec `keycloak-oidc` が消す
- 退避のオフサイトへの複製(spec `backup-durability-and-alerting`)

### Allowed Dependencies
- Proxmox(`terraform/` の `vms`)、PBS(LXC 202、`pbs_backup_targets`)
- k3s の CoreDNS(`coredns-custom`)、Infisical Operator、gitops-apps の `apps/nextcloud`・`apps/mailbox`
- Cloudflare の DNS-01(`CLOUDFLARE_DNS01_API_TOKEN`)
- OPNsense の Unbound による `ad.fickledev.com` の転送(手作業)
- Tailscale(VPS → `192.168.1.0/24` の経路)
- 既存の通知経路(`systemd_failure_notify`、Beszel、Gatus)

### Revalidation Triggers
- TrueNAS のメジャー更新(26 系)。idmap の API、`ssh.config` の `password_login_groups`、REST の廃止(27)、iSCSI の extent の扱いが変わりうる
- terraform-provider-truenas の更新(完全一致で固定する)
- hp-z440 側の OpenZFS の更新と `zpool upgrade`(移設前)
- docker-mailserver の更新。既定の `auth-ldap.conf.ext` の `fields` の形が変わると、`dovecot.cf` の上書きが合わなくなる
- 利用者の印(`uidNumber`)の規則を変える変更
- DC のホスト名・ドメイン名・アドレスの変更(証明書、メールの接続先、OPNsense の転送、CoreDNS と VPS の固定、TrueNAS の AD 参加が連動する)
- TrueNAS のアドレスの変更(iSCSI の portal、NFS の参照先が連動する)
- spec `nextcloud-k3s-migration` のタスク 11 の宅内の退避先の形(プール名・マウント先)の変更

## Architecture

### Existing Architecture Analysis
- 認証基盤は k3s の Kanidm。メールは VPS の docker-mailserver と k3s の `mailbox`(Dovecot)が `ldaps.kanidm.fickledev.com` にアプリケーションパスワードで bind する。NAS(VM 201)は `kanidm_unixd` で SSH を受け、SMB は Kanidm の RADIUS 秘密を tdbsam へ写す同期ジョブで受ける。
- hp-z440 の `zfs-pool`(`sdc`)に、Nextcloud の本番データ(`vm-152-disk-1`、xfs)、Garage の `data_dir`(`vm-152-disk-0`、xfs)、現 NAS のデータ(`vm-201-disk-0`、ext4)、PBS のデータストア(`subvol-202-disk-0`)がある。`sdb` は VM 105 の領域。
- NAS の共有の消費者は 2 つ。k3s の Nextcloud が `/srv/nas-data/smb` を NFS で `/mnt/smb` にマウントし、PVE ノードが `/srv/nas-data/shares/gitea` を NFS で `/mnt/pve/nas-gitea` にマウントして LXC 200 へ渡す。
- 名前解決: k3s のノードと NAS は `192.168.1.1`(AdGuard Home → Unbound)を引く。`ad.fickledev.com` の転送は未設定で、公開 DNS の `*.fickledev.com` ワイルドカードに吸われる。VPS は tailscale の DNS と `/etc/hosts` の固定を使う。
- 詳細は `research.md` の「現行構成」「実機の読み取り調査」。

### Architecture Pattern & Boundary Map

```mermaid
graph LR
    User --> SmbClient
    User --> SshClient
    User --> MailClient
    SmbClient --> TrueNAS
    SshClient --> TrueNAS
    MailClient --> Dms
    MailClient --> Dovecot
    TrueNAS --> SambaAD
    Dms --> SambaAD
    Dovecot --> SambaAD
    subgraph Gen10
        TrueNAS
        SambaAD
        ZfsPool
        ZfsBackup
    end
    SambaAD --> ZfsPool
    TrueNAS --> ZfsPool
    TrueNAS --> ZfsBackup
    K3sAgentZ440 --> TrueNAS
    Pbs --> HpZ440
    HpZ440 --> TrueNAS
    Nextcloud --> K3sAgentZ440
    Garage --> K3sAgentZ440
    Gitea --> N100
    N100 --> TrueNAS
```

- **Selected pattern**: ディレクトリ 1 つ(Samba AD)に、SMB・SSH(TrueNAS の winbind)とメール(LDAPS)が直接つながる。記憶領域は TrueNAS に集め、ブロックは iSCSI、ファイルは NFS / SMB で消費者に出す。
- **Domain boundaries**: パスワードを検証するのは Samba AD だけ(LDAP bind、NTLM、Kerberos)。TrueNAS は AD のメンバーで、利用者を独自に持たない。消費者の VM はゲストの中から iSCSI に接続し、FS とマウント先を自分で持つ。
- **利用者の印**: 利用者は `uidNumber` を持ち、サービスアカウントは持たない。TrueNAS の `idmap_ad` は `uidNumber` の無いアカウントを解決せず、Dovecot / Postfix はフィルタ `(uidNumber=*)` で除く。
- **Existing patterns preserved**: IdP 相当の宣言は独立した Terraform ルートモジュールと HCP ワークスペース(`terraform-kanidm/` と同じ形)。ホストの構成は Ansible role。シークレットは Infisical(Ansible は `lookup('env')`、Terraform は `TF_VAR_`、k8s は `InfisicalStaticSecret`)。人間の利用者は宣言しない。消費者のデータディスクは `agent_data_disks`(`storage_disk` role)でラベル付きの FS としてマウントする。
- **Steering compliance**: `192.168.1.200` 番台はゲスト(DC の VM)だけに使い、TrueNAS(物理ホスト)には使わない。実体(Nextcloud、Garage、PBS、退避)は HDD に置く。継続的な退避の保存先を、守る対象と同じ記憶装置に置かない(Nextcloud の本番 `sdc` と宅内の退避先 `sdb`)。例外は 2 つ。Garage の `data_dir`(同じ `sdc` 上のスナップショットで守る。D-1 で受け入れた例外)と、DC の退避(退避先の PBS のデータストアが DC の VM の zvol と同じ `sdc` 上にある。D-3 で受け入れた例外で、オフサイトの複製ができるまで続く。research.md の「Decision: DC の退避は `samba-tool domain backup offline` を PBS へ」)。

### Technology Stack

| Layer | Choice / Version | Role in Feature | Notes |
|-------|------------------|-----------------|-------|
| NAS / 仮想化 | TrueNAS Community Edition 25.10.8 "Goldeye"(OpenZFS 2.3.9) | SMB・NFS・iSCSI、DC の VM(libvirt)、AD メンバー | 起動用は余っている HDD |
| ディレクトリ | Samba 4.22 系(Debian 13 のパッケージ、AD DC) | アカウント・パスワード・LDAP・Kerberos・NTLM | 4.22.11 の DC で実験済み |
| TrueNAS の宣言 | Terraform >= 1.11 + `truenas/truenas` 1.9.3(完全一致で固定) | ネットワーク、プール、dataset、zvol、共有、iSCSI、VM、AD 参加、SSH | HCP ワークスペース `truenas` |
| LDAPS の証明書 | certbot + `python3-certbot-dns-cloudflare`(Debian パッケージ) | `dc1.ad.fickledev.com` の公開 CA 証明書 | DNS-01 |
| DC の退避 | `samba-tool domain backup offline` + `proxmox-backup-client` | DC の日次の退避を PBS へ | Proxmox の client リポジトリ |
| iSCSI の接続 | open-iscsi(Debian のパッケージ) | VM 152・VM 201・hp-z440 からの接続 | 新しい Ansible role |
| メール | docker-mailserver v16.0.0(既存)、Dovecot(`apps/mailbox` の既存のダイジェスト) | LDAP の検索 + bind で認証、`mail` 属性で宛先を解決 | ダイジェストは変えない |

## File Structure Plan

### Directory Structure
```
terraform-truenas/                       # terraform-kanidm/ と同じ形の独立ルートモジュール
├── backend.tf                           # HCP ワークスペース truenas
├── versions.tf                          # Terraform >= 1.11、truenas/truenas 1.9.3 を完全一致で固定
├── providers.tf                         # API キー(TF_VAR_truenas_api_key)
├── variables.tf                         # アドレス、AD の管理者パスワード
├── network.tf                           # br0(`enp2s0f0` を収める。IP 192.168.1.10/24)、既定経路、DNS、`enp2s0f1`(172.16.0.10/24、MTU 9000、既定経路なし)
├── storage.tf                           # zfs-pool・zfs-backup の import、dataset、zvol、scrub
├── shares.tf                            # NFS(nextcloud の smb、gitea、移行の間だけの一時の共有)、SMB、NFS 用のローカルのユーザー・グループ
├── iscsi.tf                             # portal、initiator の許可、target と extent
├── dc_vm.tf                             # DC の VM(CPU、メモリ、ディスク、NIC、autostart)
├── directory.tf                         # AD 参加と idmap
├── services.tf                          # SSH(password_login_groups)、SMB、NFS、iSCSI のサービス
├── alerts.tf                            # 既存の通知経路へのアラート
└── README.md                            # ブートストラップ(初回の順序)と適用手順
ansible/roles/samba_ad_dc/
├── defaults/main.yml                    # レルム、ドメイン、ホスト名、サービスアカウント名
├── tasks/main.yml                       # provision、smb.conf、TLS、方針、サービスアカウント、TrueNAS の A レコード、退避
├── templates/smb.conf.j2
├── templates/certbot-deploy-hook.sh.j2  # 証明書の更新後に samba-ad-dc を再起動する
├── templates/samba-ad-backup.{service,timer}.j2
└── handlers/main.yml
ansible/roles/iscsi_initiator/
├── defaults/main.yml                    # portal、initiator 名、接続する target の一覧、login の成功後に起動する unit(`iscsi_initiator_recover_units`)、起動する CT(`iscsi_initiator_ct_start`)
├── tasks/main.yml                       # open-iscsi、initiator 名、discovery と login、自動 login
├── templates/iscsi-mount-guard.conf.j2  # マウント前提の systemd drop-in(k3s-agent.service と pve-container@202.service)
└── templates/ct-start.service.j2        # `pct start` を包んだ oneshot の unit(`pbs-ct-start.service`、hp-z440 だけ)
ansible/playbooks/samba_ad_dc.yml
ansible/playbooks/iscsi_initiator.yml
ansible/inventory/host_vars/samba-ad/main.yml
```

### Modified Files
- `ansible/inventory/inventory.yml` — `samba-ad`(`192.168.1.20`)を `target_hosts` と専用グループに足す。`iscsi_initiators` グループ(k3s-agent-z440、hp-z440、移行中の nas)を足す。撤去の段階で `nas` を消す
- `ansible/inventory/host_vars/k3s-agent-z440/main.yml` — 接続する iSCSI の target(nextcloud、garage-data、退避先)。`agent_data_disks` の `garage-data` の注記を TrueNAS に直す。退避先の段階で `nc-backup` を足す
- `ansible/inventory/host_vars/hp-z440/main.yml` — `host_health_zfs_pools` から `zfs-pool` を外す。PBS のデータストアの iSCSI とマウント。`iscsi_initiator_recover_units: [pbs-ct-start.service]`、LXC 202 のマウント前提(`pve-container@202.service` の drop-in)と `pbs-ct-start.service`(`iscsi_initiator` role の変数)
- `ansible/inventory/host_vars/pbs/main.yml` — `k3s-agent-z440` の `backup_excluded_disks` から `scsi2` を外す(ディスクごと VM から外れる)。`nas` を撤去の段階で消す。コメントの `zfs-pool` を直す
- `ansible/roles/pbs/`(または `host_vars/pbs`) — DC 用の API トークンと datastore の権限、`host/samba-ad` の世代整理の prune job(`keep-last` は `pbs_backup_keep_last`)
- `ansible/roles/storage_disk/tasks/provision.yml` — 新しく作る iSCSI のディスクを、SCSI アドレスでなく `by_path` の glob で特定できるようにする(`agent_data_disks` の項目に `by_path` を任意で足す)
- `ansible/roles/nas/tasks/main.yml`、`ansible/roles/nas/defaults/main.yml`、`ansible/inventory/host_vars/nas/main.yml` — `nas_data_mount_opts`(defaults は `defaults`、host_vars は `_netdev,nofail`)を `storage_disk_items` に渡す。VM 201 の撤去とともに消える
- `ansible/roles/nfs_client/defaults/main.yml` — gitea の NFS の参照先を TrueNAS(`172.16.0.10:/mnt/zfs-pool/nas/gitea`)に変える
- `ansible/roles/mailserver/{defaults/main.yml,tasks/main.yml,templates/compose.yaml.j2,templates/dovecot.cf.j2,templates/ldap.conf.j2,templates/fail2ban-jail.cf.j2}`、`ansible/inventory/host_vars/vps/main.yml` — 接続先とフィルタを Samba AD に変える。`noreply` と `mailmaster` を AD の passdb にする。`templates/user-patches.sh.j2` とその配置、`noreply.passwd` の配置、`MASTER_PASSWORD` を削る
- `ansible/roles/vps_proxy/defaults/main.yml` — `vps_proxy_static_dns_overrides` に `dc1.ad.fickledev.com` → `192.168.1.20` を足す(`ldaps.kanidm` の固定は spec `keycloak-oidc` が消す)
- `ansible/inventory/group_vars/console/main.yml` — Beszel の `beszel_systems` に `samba-ad` を足し、`nas` を消し、hp-z440 の説明を直す。Gatus に `samba-ad-dns` を足す
- `ansible/inventory/group_vars/all/vault.yml.example` — 新しい変数名を足し、`nas` だけが使う変数名を消す
- `ansible/playbooks/site.yml` — `samba_ad_dc.yml` と `iscsi_initiator.yml` を import し、`nas.yml` を消す
- `terraform/modules/container/{main.tf,variables.tf}` — `start_on_boot` の変数(既定は true)を足し、`proxmox_virtual_environment_container` に渡す
- `terraform/locals.tf` — `pbs` に `start_on_boot = false` を足す(LXC 202 の起動を `pbs-ct-start.service` の 1 本にする。System Flows の「起動の順序」)。`sdc` の移設の段階で、VM 152 と VM 201 の `zfs_pools` を空にする(Nextcloud と Garage、旧 NAS のディスクを VM から外す。VM 201 は `zfs_pools.data` を先に外す)。`nas` を消すのは VM 201 の撤去の段階
- `.github/workflows/ci.yml` — Terraform の matrix に `terraform-truenas` を足す。ruff の対象から `ansible/roles/nas/files/nas-smb-sync.py` を外す
- `scripts/check_host_address_drift.py` とそのテスト — `samba-ad` と TrueNAS が Terraform の `locals` に無いホストとして扱われることを確かめ、必要なら `STATIC_UNMANAGED_HOSTS` に足す
- `docs/mail-client-setup.md` — アプリケーションパスワードの手順を、ログインパスワードでの設定に書き換える
- gitops-apps: `apps/nextcloud/deployment.yaml`(NFS の `server` と `path` を TrueNAS に)、`apps/mailbox/{configmap,deployment,kustomization}.yaml`(`infisical-mailbox-master-secret.yaml` を削除、検索用の資格情報の Secret を足す)、`apps/coredns-custom/configmap.yaml`(`samba-ad.server` を足す)、`apps/garage/values.yaml`(`data_dir` の注記)
- 削除: `ansible/roles/nas/`(同期ジョブ一式を含む)、`ansible/playbooks/nas.yml`、`ansible/inventory/host_vars/nas/`、`scripts/test_nas_smb_sync.py`、`ansible/roles/mailserver/templates/user-patches.sh.j2`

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
    Op->>N: stop nas
    Op->>Z: record file count and size of each mount
    Op->>Z: copy irreplaceable data to temporary LV on local-lvm and verify
    Op->>Z: disable pve storage zfs-pool
    Op->>Z: stop pbs lxc 202 and keep its mp0 as is
    Op->>Z: plan then remove zfs-pool disks from vm 152 and vm 201
    Op->>Z: zpool export zfs-pool
    Op->>Z: wait and confirm zfs-pool is not listed
    Op->>Z: shutdown and move sdc to Gen10
    Op->>T: import zfs-pool via UI
    Op->>T: terraform apply iscsi targets and extents
    G->>T: iscsi login nextcloud and garage-data
    N->>T: iscsi login nas data
    Op->>G: start workloads
```
- 前提(spec `nextcloud-k3s-migration` との関係):
  - 同 spec のタスク 8.5(宅外への最初の世代)が完了していること。実行中の Job `nextcloud-backup-initial-2` は k3s-agent-z440 の `/var/lib/nextcloud` を読むので、完了までは k3s-agent-z440 を止めず、`sdc` の zvol を外さない。
  - 同 spec のタスク 9(宅外からの全量復元の確認)も完了していること。根拠: `sdc` は Nextcloud の本番データの唯一の宅内の実体で、宅内の退避先(`sdb`)はまだ無い。本設計は「突き合わせが一致するまで元のデータを消さない」を移行の原則にしており(Error Strategy)、物理の移設と import は本番の実体そのものを危険にさらす操作なので、それに先立って、残るもう 1 つの複製(宅外)から戻せることが確かめられている必要がある。
  - 同 spec のタスク 10.1(Pi-hole の参照が残っていないことの確認)が完了していること。根拠: VM 105 は Pi-hole を載せており、hp-z440 の停止で止まる。Pi-hole を参照する機器や設定が残っていれば、その DNS は停止中も、`onboot: 0` のため起動後も切れたままになる。また 10.1 は Pi-hole のクエリログを読むので、VM 105 が止まった後では行えない。
  - 移設の前に、次の 3 つを hp-z440 の `local-lvm`(SSD。約 472G 空き)に作った一時的な LV へ複製し、ファイル数と合計サイズが元と一致することを確かめてあること。
    - `vm-201-disk-0` の `smb/`(212G)と `shares/gitea`(8.8M)
    - `vm-152-disk-0`(Garage の `data_dir`、1.5G)
    - 根拠: この 3 つは `sdc` の外に複製が無く、vzdump の保存先の PBS のデータストアも同じ `sdc` にある。spec `backup-durability-and-alerting` は要件が未承認で、宅外の複製はまだ無い。移設中に HDD が壊れると要件 9.3 を満たせない。PBS のデータストアは複製しない。ここにあるのは全ゲストの vzdump と VPS から取る `mail-backup/` の退避の世代で、元のデータは各ノードと VPS に残る(元が `sdc` にある NAS と Garage は上の一時的な複製で守る)。HDD が壊れた場合に失うのは過去の世代だけで、移設の後に vzdump と `mail_backup` を取り直す(決定 Q-14)。
  - 上記のほかに VM 105 についての前提は置かない。hp-z440 の停止で、保守モードで稼働中の VM 105 も止まる。VM 105 は `onboot: 0`(2026-12-10 に実機で確認)なので、hp-z440 の起動後も停止したまま撤去を待つ。spec `nextcloud-k3s-migration` は VM 105 への操作を関門 A0〜A4 に限っているが、この停止はその例外で、ユーザーの決定による(決定 Q-12)。`sdb` はこの移設で外さないので、VM 105 のデータディスクは残る。
  - 移設の日時はユーザーの判断事項として未定。
- 移設の前に hp-z440 で `zpool get all zfs-pool` を見て、2.4 の feature が disabled のままであることを確かめる。`zpool upgrade` をしない。
- hp-z440 での手順は次の順序にする。PVE の `ZFSPoolPlugin::activate_storage` は、プールが import されていないと `zpool import` を実行し、pvestatd の `storage_info` から定期的に呼ばれる。PVE のストレージ `zfs-pool` が有効なまま export すると、すぐに import し直されるため(research.md の「`zfs-pool` の TrueNAS への移設」)。
  1. 各マウント先のファイル数と使用量を記録する(移設前の記録。Validation の突き合わせの基準)
     - 同じ段階で、VM 201 の `/srv/nas-data` に FS のラベルを付ける。実測(2026-12-10、`lsblk`)で `/srv/nas-data` は `sdb1`(ext4)で、ラベルが無い。VM 201 で `e2label /dev/sdb1 nas-data` を実行する(ext4 はマウント中でも付けられる)。根拠: `roles/nas/tasks/main.yml` L2-12 は `storage_disk_items` を固定で渡し、ラベルが無いときの代わりの探し方は SCSI アドレスで、iSCSI のディスクには当たらない。同じ項目に `mount_opts` の経路も無いので、`storage_disk_items` に `mount_opts: "{{ nas_data_mount_opts }}"` を足し、defaults を `defaults`、nas の host_vars を `_netdev,nofail` にする
  2. 前提の 3 つ(`vm-201-disk-0` の `smb/` と `shares/gitea`、`vm-152-disk-0`)を `local-lvm` の一時的な LV へ複製する。対象の zvol のスナップショットを取り、そのスナップショットを hp-z440 の上で読み取り専用でマウントして、一時 LV に `rsync -aHAX` で写す。xfs のスナップショットのマウントには `nouuid` が要る。写し終えたらスナップショットのマウントを外し、ファイル数と合計サイズが元と一致することを確かめる
  3. PVE のストレージ `zfs-pool` を無効化する(`pvesm set zfs-pool --disable 1`)
  4. VM 152 と VM 201 の zvol をゲストから外す(Terraform の `zfs_pools` を空にする)。適用の前に `terraform plan` を実行し、関門にする。VM は更新(in-place)だけで、replace と destroy が出ず、差分が `scsiN` の取り外しだけであることを確かめる。bpg/proxmox 0.111.1 の VM のディスクの取り外しは `delete=scsiN` で `unusedN` に外すだけで、ボリュームは削除されない([vm.go L6489-L6523](https://github.com/bpg/terraform-provider-proxmox/blob/v0.111.1/proxmoxtf/resource/vm/vm.go#L6489-L6523))。適用の後に `qm config` に `unusedN` が現れ、`zfs list` に zvol が残ることを確かめる。plan に replace が出たら適用せずに止める
  5. LXC 202 を停止する(`pct shutdown 202`)。`zpool export` に要るのは、LXC 202 が `zfs-pool/subvol-202-disk-0` を使っていない状態だけで、`mp0` と Terraform の `containers.pbs.zfs_pools` は変えない。bpg/proxmox 0.111.1 では `mount_point` の変更が ForceNew で、`zfs_pools` を外すと LXC 202 が replace され、`pct destroy` で rootfs が消えるため。`mp0` に触れるのは PbsDatastore の「`mp0` の切り替え」(手作業の 4b)まで
  6. `zpool export zfs-pool`
  7. pvestatd の周期より長くおいてから、`zpool list` に `zfs-pool` が出てこないことを確かめる
  8. hp-z440 を停止する
  PVE のストレージ `zfs-pool` の登録の削除は、移設の後に行う。一時 LV とスナップショットは、TrueNAS への import の後、Validation の突き合わせが一致してから消す。この一時的な複製は、`sdc` の移設の間の 2 つ目の複製になる。
- import の後、VM 152 と VM 201 はラベルでディスクを見つけ、元のマウント先にマウントする。中身は変わらない。
- PBS のデータストアは別の段階で移す(下)。`sdc` の移設から PBS の移行までの間、LXC 202 は停止したままで、vzdump は止まる。

### PBS のデータストアの移行(決定 D-2)
- `zfs-pool/pbs-datastore`(新しい zvol)を iSCSI で hp-z440 に出し、xfs(ラベル `pbs-store`)で `/mnt/pbs-datastore` にマウントする。PBS を止めたまま、旧 dataset(`/mnt/zfs-pool/subvol-202-disk-0`、TrueNAS の上)を移行の間だけ hp-z440 へ読み取り専用の NFS(Maproot root)で出し、hp-z440 の上で rsync で uid と hardlink を保って写す。件数と合計サイズを突き合わせる。移行の後に一時の NFS の共有を消す。
- LXC 202 の `mp0` を、`zfs-pool:subvol-202-disk-0` から hp-z440 のホストのパス `/mnt/pbs-datastore`(コンテナ内は `/mnt/zfs-pool-0` のまま)へ変える(順序は PbsDatastore の「`mp0` の切り替え」)。非特権 LXC の uid の写像(100034 等)は旧 dataset と同じ値で保つ。
- 突き合わせが一致し、PBS の `verify` が通った後に、旧 dataset を消す。

### 起動の順序
```mermaid
graph TD
    Gen10Boot[Gen10 boot] --> SystemReady[TrueNAS system ready]
    SystemReady --> DcStart[DC VM autostart]
    SystemReady --> AdInit[AD init may FAULT]
    DcStart --> AdRecover[AD recover within about 10 min]
    SystemReady --> IscsiUp[iSCSI target up]
    IscsiUp --> GuestLogin[guest iSCSI login retry]
    GuestLogin --> Mounts[data mounts]
    Mounts --> K3s[k3s agent and PBS start]
```
- 消費者は、そのマウントを使うものだけをマウントに依存させる。k3s-agent-z440 は `k3s-agent.service` に `RequiresMountsFor=/var/lib/nextcloud /var/lib/garage-data`(退避先を足した後はそれも)の drop-in を置く。hp-z440 は `pve-guests.service` をマウントに依存させず(他のゲストが TrueNAS の停止に巻き込まれるのを避ける)、`/mnt/pbs-datastore` を使う LXC 202 の起動だけをマウントに依存させる(仕組みは下の「hp-z440 の LXC 202」)。マウント先のディレクトリは未マウントの間 `chattr +i` にして、起動ディスクへ書き込む経路を作らない。
- iSCSI のディスクの fstab は `mount_opts: "_netdev,nofail"` で書く(StorageRelocation)。`_netdev` が無いと、iSCSI 上のファイルシステムはローカルの FS として `local-fs.target` に入り、TrueNAS が起動していない間の起動を妨げる。
- 回復の経路(TrueNAS が遅れて起動した場合): `RequiresMountsFor=` は `Requires=` と `After=` を足すだけで([systemd.unit](https://www.freedesktop.org/software/systemd/man/latest/systemd.unit.html))、マウントの job が失敗すると `k3s-agent.service` の起動 job も dependency で失敗する。その unit は失敗のまま残り、`Restart=` は起動に成功した後の再起動の設定なので([systemd.service](https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html))効かない。マウントも `nofail` なので、自然には再試行されない。そのため回復は、iSCSI の login を再試行する unit が成功したことを契機に、依存する unit を起動し直す形にする。
  - `iscsi_initiator` role の oneshot の service(`Restart=on-failure`。TrueNAS が起動していない間は login が失敗し、一定の間隔で再試行する)に、`ExecStartPost=-/usr/bin/systemctl --no-block start <host_vars の iscsi_initiator_recover_units>` を置く。k3s-agent-z440 の `iscsi_initiator_recover_units` は `k3s-agent.service` だけで、マウントは `RequiresMountsFor=` の `Requires=` が起動 job に取り込む。失敗して残ったマウントの unit も、新しい起動 job で再び起動される
  - `ExecStartPost=` を選ぶ根拠: login の成功の直後に実行され、成功したときだけ走る。再試行の仕組み(`Restart=on-failure`)と契機が 1 つの unit にまとまり、drop-in を増やさずに済む。`-` を付けるのは、起動した unit の失敗で login の service を失敗(再試行)にしないため。`--no-block` を付けるのは、マウントが login の service の後ろに並ぶ場合に、この service の完了待ちで循環するのを避けるため
  - 通常の起動で login が 1 回で成功したときも同じコマンドが走るが、起動済みの unit に対しては何も起きない
  - hp-z440 の LXC 202(実機の pve-manager 9.3.1、pve-container 6.1.29、systemd 257.13 で確かめた):
    - 起動の経路: `pct start` も起動時の `pve-guests` も、最後に `systemctl start pve-container@<vmid>` を呼ぶ(`/usr/share/perl5/PVE/LXC.pm` L3282)。`pve-guests` は 1 台の失敗を warn にして続行し(`API2/Nodes.pm` L2303)、1 回きりの起動処理なので、login が再試行で成功しても再び走らない。`pve-container@.service` を直接起動すると PVE の前処理(pending の適用、`update_lxc_config`、`activate_volumes`、hookscript)を飛ばすので、回復の契機は `pct start` を包んだ unit にする。起動中の CT にも、ホストで後からマウントしたものは mp0 の中に見える(mp0 はホストのピアグループの slave)
    - (1) drop-in `/etc/systemd/system/pve-container@202.service.d/requires-pbs-datastore.conf` の `[Unit]` に `RequiresMountsFor=/mnt/pbs-datastore`。どの経路で起動しても、マウントが無ければ起動が失敗する
    - (2) oneshot の `pbs-ct-start.service`: `[Unit]` に `RequiresMountsFor=/mnt/pbs-datastore` と `After=pve-guests.service`、`[Service]` に `Type=oneshot`、`ExecCondition=/bin/sh -c '! /usr/sbin/pct status 202 | grep -q running'`(`pct start` は起動中の CT に die するため)、`ExecStart=/usr/sbin/pct start 202`、`[Install]` に `WantedBy=multi-user.target`
    - (3) hp-z440 の host_vars に `iscsi_initiator_recover_units: [pbs-ct-start.service]`。login の成功の後に (2) が起動する
    - (4) LXC 202 は `onboot: 0` にする(Terraform の `start_on_boot = false`)。設計の判断(ユーザーの決定ではない)。通常の起動も回復も `pbs-ct-start.service` の 1 本の経路にするため。bpg/proxmox v0.111.1 の `start_on_boot` は ForceNew でなく([container.go L1072-1079](https://github.com/bpg/terraform-provider-proxmox/blob/v0.111.1/proxmoxtf/resource/container/container.go#L1072-L1079) の `ForceNew: false`)、変更は in-place の更新に入る(L4089-4093 の `d.HasChange(mkStartOnBoot)` が `updateBody.StartOnBoot` を設定する)。適用の前の `terraform plan` で LXC 202 が in-place の更新だけであることを関門にする。replace が出たら適用せずに止める
    - 停止: `pve-guests` の停止処理(`stopall`)は `onboot` で絞らない。実機の `API2/Nodes.pm` は `stopall` が `get_start_stop_list($nodename, undef, ...)`(L2449)を呼び、`onboot` の絞り込み(L2137 の `next if $autostart && !$conf->{onboot}`)は `$autostart` が真のときだけ働く(startall は L2268 で渡す)。`onboot: 0` の LXC 202 も、ホストの停止で止まる
    - 置き場所: (1) は `iscsi_initiator` role の `iscsi-mount-guard.conf.j2`、(2) は同 role の `ct-start.service.j2`(hp-z440 だけが `iscsi_initiator_ct_start` を定義する)。
- AD の FAULTED は受け入れたリスク(research.md の Decision)。

### メールの認証と配送
- submission(VPS): Postfix → Dovecot の `passdb ldap` が `mail-ldap-search` で `(&(objectClass=user)(sAMAccountName=%{user})(uidNumber=*))` を検索し、見つかった DN と利用者のパスワードで bind する。
- 宛先の照合(VPS): Postfix が `(&(objectClass=user)(mail=%s)(uidNumber=*))` で検索する。
- IMAP・LMTP(k3s): `passdb ldap` は VPS と同じ方式。`userdb ldap` は `sAMAccountName` と `mail` のどちらでも引き、`sAMAccountName` の小文字を利用者名と home にする。

## Requirements Traceability

| Requirement | Summary | Components | Interfaces | Flows |
|-------------|---------|------------|------------|-------|
| 1.1 | アカウントは Samba AD だけ | SambaAdDc, TrueNasDirectory, MailAuth | `idmap_ad`、LDAP の検索 | — |
| 1.2 | 同じ名前とパスワード | TrueNasDirectory, MailAuth | `sAMAccountName` + AD のパスワード | メール |
| 1.3 | 連携先のローカルユーザーを使わない | TrueNasDirectory, NasShares, MailAuth | SMB・SSH は AD のアカウントだけ。NFS 用のローカルのユーザーは認証に使わない | — |
| 1.4 | 別の資格情報を使わない | MailAuth, Nas201Removal | アプリケーションパスワードと RADIUS 秘密の同期ジョブの撤去 | — |
| 2.1, 2.2 | SMB の認証 | TrueNasDirectory, NasShares | `security = ADS`、NTLMv2 / Kerberos | — |
| 2.3 | SMB 用の資格情報を別に持たない | TrueNasDirectory | winbind が DC で検証 | — |
| 3.1 | AD の利用者の SSH | TrueNasDirectory | `password_login_groups = ["FICKLEDEV\\domain users"]`、`passwordauth = true` | — |
| 3.2 | `kanidm_unixd` に依らない | TrueNasDirectory | winbind | — |
| 4.1, 4.2 | TrueNAS 25.10.8、HDD の起動 | TrueNasHost | インストール(手作業) | — |
| 4.3 | AD 参加 | TrueNasDirectory | `truenas_directoryservices` | 起動の順序 |
| 5.1, 5.2 | IMAP・SMTP の認証 | MailAuth | 検索 + bind | メール |
| 5.3 | 宛先の解決 | MailAuth | `mail` 属性、`userdb ldap` | メール |
| 5.4 | 既定設定の打ち消しに依らない | MailAuth | `dovecot.cf` の公式の上書き、`user-patches.sh` の撤去 | — |
| 5.5 | `noreply`・`mailmaster` を AD で | MailAuth, SambaAdDc | AD のサービスアカウント、LDAP bind | メール |
| 6.1, 6.2 | DC は TrueNAS の VM、ブリッジ | TrueNasHost, SambaAdDc | `truenas_vm`、`br0` | 起動の順序 |
| 7.1, 7.2, 7.3 | NAS のデータの移行と突き合わせ | NasShares | rsync、件数と合計サイズ | 移行 |
| 7.4 | Nextcloud の参照先の切り替え | NasShares | `apps/nextcloud` の NFS | 移行 |
| 7.5 | VM 201 の撤去 | Nas201Removal | Proxmox と宣言 | 移行 |
| 8.1 | 宣言 | TrueNasHost, TrueNasDirectory, SambaAdDc, NasShares | `terraform-truenas/`、`samba_ad_dc` | — |
| 8.2 | 人間の利用者を宣言しない | 全体 | 利用者の作成は手作業 | — |
| 8.3 | シークレットは Infisical | 全体 | Data Contracts の表 | — |
| 8.4 | 冪等 | 全体 | 状態を確かめてから変える | — |
| 9.1 | HDD 2 台の移設 | StorageRelocation, NextcloudBackupTarget | 物理の移設と import | `sdc` の移設 |
| 9.2, 9.3 | `sdc` の 3 役割の維持と無損失 | StorageRelocation, PbsDatastore | iSCSI、PBS のデータストアの移行 | `sdc` の移設 |
| 9.4 | `sdb` は VM 105 の撤去の後 | NextcloudBackupTarget | 移設の前提の確認 | 移行 |
| 9.5 | `sdb` の役割の維持 | NextcloudBackupTarget | `zfs-backup` の import と iSCSI | 移行 |
| 10.1〜10.5 | 宅内の退避先の用意 | NextcloudBackupTarget | `zfs-backup`、`/var/lib/nextcloud-backup`、Beszel | 移行 |

## Components and Interfaces

| Component | Domain/Layer | Intent | Req Coverage | Key Dependencies | Contracts |
|-----------|--------------|--------|--------------|------------------|-----------|
| TrueNasHost | Gen10 / Terraform | TrueNAS のネットワーク、プール、DC の VM、サービス | 4.1, 4.2, 6.1, 6.2, 8.1, 8.4 | Gen10 (P0) | State |
| SambaAdDc | DC の VM / Ansible | ドメイン、方針、サービスアカウント、TLS、退避 | 1.1, 5.5, 6.1, 8.1, 8.3, 8.4 | TrueNasHost (P0), Cloudflare DNS-01 (P0), PBS (P1) | State, Batch |
| TrueNasDirectory | Terraform | AD 参加、idmap、SSH、SMB の認証 | 1.2, 1.3, 2.1〜2.3, 3.1, 3.2, 4.3 | SambaAdDc (P0) | State |
| NasShares | Terraform / gitops-apps / Ansible | NAS の dataset・共有、データの移行、参照先の切り替え | 1.3, 7.1〜7.4 | TrueNasDirectory (P0) | Batch |
| StorageRelocation | Terraform / Ansible | `sdc` の移設と zvol の iSCSI での出し直し | 9.1〜9.3 | TrueNasHost (P0) | State |
| PbsDatastore | Terraform / Ansible | PBS のデータストアの新しい置き場への移行 | 9.2, 9.3 | StorageRelocation (P0) | Batch |
| NextcloudBackupTarget | Terraform / Ansible | `sdb` の移設と宅内の退避先 | 9.1, 9.4, 9.5, 10.1〜10.5 | StorageRelocation (P0), spec `nextcloud-k3s-migration` (P0) | State |
| MailAuth | Ansible / gitops-apps | メールの認証と宛先解決 | 1.2〜1.4, 5.1〜5.5 | SambaAdDc (P0), NameResolution (P0) | — |
| NameResolution | 手作業 / gitops-apps / Ansible | `dc1.ad.fickledev.com` の解決 | 4.3, 5.1 | OPNsense (P0) | — |
| Nas201Removal | 全リポジトリ | VM 201 とその宣言の撤去 | 1.4, 7.5 | NasShares (P0) | — |

### Gen10

#### TrueNasHost(`terraform-truenas/`)

| Field | Detail |
|-------|--------|
| Intent | TrueNAS のネットワーク・プール・サービス・DC の VM を宣言どおりに保つ |
| Requirements | 4.1, 4.2, 6.1, 6.2, 8.1, 8.4 |

**Responsibilities & Constraints**
- 導入(手作業): TrueNAS CE 25.10.8 を、余っている HDD(8,000,000,000 バイト以上)に入れる。HDD の起動は公式に非推奨だが許される。管理 UI はローカルの `truenas_admin`(公開鍵とパスワード)で使う。
- アドレス(決定 D-5): TrueNAS は `192.168.1.10/24`、ゲートウェイと DNS は `192.168.1.1`。ユーザーの決定で、発言は「proxmoxノードではないので10か20など別の場所にして」。Proxmox ノードの連番(hp-z440 `.2`、n100 `.3`、akishima `.4`)とは別の範囲に置き、空いている `.10` を使う。DC の VM は `192.168.1.20`(決定 D-5。ユーザーの発言は「20の方がnasの物理ホストときれいに分かれていると思うのですが」。TrueNAS の VM は Proxmox のゲストでも LXC でもないので、Proxmox のゲスト用の 200 番台に入れず、TrueNAS 本体の `.10` と分ける)。`192.168.1.0/24` に DHCP の範囲と静的割り当ては無い。
- 172.16 側(決定 Q-17): Gen10 の物理 NIC は 2 つある(2026-12-10 に TrueNAS の API で実測)。`enp2s0f0` は `192.168.1.10/24`(MTU 既定、リンク up)で `br0` に収める。`enp2s0f1` は `172.16.0.10/24`(MTU 9000、既定経路なし。リンクは現在 down)で、ブリッジは作らない。`enp2s0f1` は既存の 172.16 のセグメントに結線する(決定 Q-18。配線先は用意済みで、未結線なだけ。発言は「つなげていないだけと言いましたよね？」)。hp-z440 と n100 のネットワークの設定は変えない。PVE ノードの `vmbr1` は `172.16.0.0/16`(MTU 9000)でマスクは食い違うが、利用者はすべて `172.16.0.x` にあり支障は無い。iSCSI(portal の listen も含む)と NFS は `172.16.0.10` で出し、利用者(k3s-agent-z440 の `172.16.0.152`、hp-z440 の `172.16.0.2`、n100 の `172.16.0.3`、移行中の nas の `172.16.0.201`)の 172.16 側のアドレスで許可する。DC の VM と AD・SMB・SSH・管理 UI は `192.168.1.0/24`(`br0`)に置く。
  - 設計の判断(ユーザーの決定ではない): 172.16 は corosync の link1(priority 20 で優先)でもあり、ストレージの通信と同じ網に乗る。PVE の公式文書([Cluster Manager](https://pve.proxmox.com/pve-docs/chapter-pvecm.html))は "do not use a shared network for corosync and storage" と、これを避けるよう勧める。link0(`192.168.1.0/24`)が冗長として残り、link1 が詰まれば knet が link0 に切り替えるので、クラスタは保たれる
  - SMB と SSH の利用者は `192.168.1.0/24` と `192.168.20.0/24` にいる。OPNsense の既存の規則(2026-12-10 に `pfctl -sr` で実測)は、`vlan0.1.30`(192.168.20.0/24)から `vlan0.1.10` のネットワーク(192.168.1.0/24)へプロトコルを限らず pass で、名前解決は OPNsense 自身(53 番)に向かい Query Forwarding が効く。OPNsense の変更は要らない
- ネットワーク: 物理 NIC を収めるブリッジ `br0` に IP を置き、DC の VM の NIC を `br0` に付ける(macvlan ではホストから VM に届かない)。`truenas_network_interface` はロールバック付きで commit する。
- プール: `zfs-pool` は UI で import し(手作業)、`truenas_pool` に `terraform import` する。dataset・zvol の `force_destroy` は false のまま。月次の scrub(`truenas_scrub_task`)。
- DC の VM: 2 vCPU、メモリ 1536 MiB(決定 D-4)、ディスクは zvol `zfs-pool/vm/samba-ad`(32G、VirtIO)、NIC は `br0`(VirtIO)、`autostart = true`。OS(Debian 13)は netinst の ISO からの手作業の導入で、以降は Ansible が構成する。
- メモリの予算: 8 GB から DC の 1536 MiB を除いた分を TrueNAS 本体・winbind・ARC が使う。公式の目安(基本 8 GB、ディレクトリサービス +2 GB、VM の分)を下回ることは受け入れる前提で設計する(research.md)。起動時の自動起動は overcommit なしで、空きが足りないと DC が起動しない。起動直後の ARC は小さいので通常は起動できる。
- サービス: SMB、NFS(v3 と v4)、iSCSI、SSH を有効にする。

**Dependencies**
- External: `truenas/truenas` 1.9.3(P0)。API キーは `TF_VAR_truenas_api_key`

**Contracts**: State [x]

##### State Management
- **State model**: HCP ワークスペース `truenas`。パスワード系の属性は write-only で state に戻らない。
- **Consistency**: 2 回目の plan で差分が出ないことを確かめる。初回の import の直後は write-only の属性を再設定する差分が出るので、その apply の後の plan で確かめる。

**Implementation Notes**
- 初回の構築の順序(README に書く): ネットワーク → プールの import → DC の VM → Ansible の `samba_ad_dc` → AD 参加(`directory.tf`)。AD 参加は DC が無いと失敗するので、初回だけ `-target` で前段を先に適用する。日常の適用は 1 回の `terraform apply`。
- Gen10 の CPU は AMD Opteron X3216(2 コア)、メモリは 7.4GiB で、`vm/supports_virtualization` は true(2026-12-10 に TrueNAS の API で実測)。
- Risks: DC の 2 vCPU は物理コア数と同じで、TrueNAS 本体と CPU を取り合う。

#### TrueNasDirectory(`terraform-truenas/directory.tf`・`services.tf`)

| Field | Detail |
|-------|--------|
| Intent | TrueNAS を AD に参加させ、AD の利用者で SMB と SSH を受ける |
| Requirements | 1.2, 1.3, 2.1, 2.2, 2.3, 3.1, 3.2, 4.3 |

**Responsibilities & Constraints**
- `truenas_directoryservices`: `service_type = ACTIVEDIRECTORY`、`domain = ad.fickledev.com`、`hostname = truenas`、`credential` は `KERBEROS_USER` の `Administrator` と `TF_VAR_samba_ad_admin_password`(write-only)。一般のアカウントでの参加は Samba の DC が拒否する(research.md の実験)。
- `enable_dns_updates = false`: 既定は true で、TrueNAS は内部用以外のすべての NIC のアドレス(`172.16.0.10` も)を AD の DNS に登録する。172.16 に届かない利用者が `truenas.ad.fickledev.com` を引くと 172.16 側のアドレスが返り、SMB・SSH が名前で失敗するため止める。根拠: middleware `TS-25.10.8` の `api/v25_10_0/directory_services.py` L507、`plugins/directoryservices_/connection.py` L132-163、`plugins/network.py` L1747-1830。代わりに A レコードを `samba_ad_dc` role が宣言する(SambaAdDc)
- idmap: `idmap_domain` は `name = FICKLEDEV`、`idmap_backend = AD`、`schema_mode = RFC2307`、`unix_primary_group = true`、`unix_nss_info = false`、範囲 `10000`〜`99999`。`builtin` は既定。範囲の上限を `99999` にするのは、gitea の NFS の写像先(uid `100999`、gid `101000`)と重ねないため。
- 利用者の印: `idmap_ad` は `uidNumber` の無いアカウントを解決しないので、`Administrator` とサービスアカウントは SMB にも SSH にも入れない。`Domain Users` に `gidNumber = 10000` を付ける(SambaAdDc)。
- SSH: `truenas_ssh_config` の `passwordauth = true`、`password_login_groups = ["FICKLEDEV\\domain users"]`(HCL の表記。`use_default_domain` は既定の false のまま。winbind は `DOMAIN\name` で名前を小文字で返し、sshd の `Match Group` は大文字小文字を区別するので、この表記に一致させる。根拠: middleware `TS-25.10.8` の `api/v25_10_0/directory_services.py` L272、`plugins/smb_/util_smbconf.py` L561、`etc_files/local/ssh/sshd_config.mako` L108-109、Samba `winbindd_util.c` L1698)、`kerberosauth = false`。ホームは `/var/empty`、シェルは `/bin/sh`(`unix_nss_info = false` のため)。AD の利用者は公開鍵を使わない。ローカルの `truenas_admin` は公開鍵だけ。
- SMB: NTLMv1 は既定の無効のまま。AD の利用者の NT ハッシュは TrueNAS に置かない(winbind が DC に問い合わせる)。
- SMB と SSH の利用者は `192.168.1.0/24` と `192.168.20.0/24` にいる。`192.168.20.0/24` から `192.168.1.0/24` へは OPNsense の既存の規則でプロトコルを限らず通り、名前解決も OPNsense 自身で Query Forwarding が効くので、OPNsense の変更は要らない(TrueNasHost の 172.16 側の項、research.md)。
- 要件 3 の成立は middleware 25.10.8 のソースで確かめた(research.md)。実機での AD の利用者の SSH ログインは未検証で、Integration Tests の最初の項目で確かめる。成立しなければ要件 3 が満たせないので、その時点で止めて報告する。

**Contracts**: State [x]

### ディレクトリ

#### SambaAdDc(`ansible/roles/samba_ad_dc`、ホスト `samba-ad`)

| Field | Detail |
|-------|--------|
| Intent | AD ドメインを作り、パスワードの方針・TLS・メール用のサービスアカウント・退避を宣言どおりに保つ |
| Requirements | 1.1, 5.5, 6.1, 8.1, 8.3, 8.4 |

**Responsibilities & Constraints**
- ドメイン: DNS ドメイン `ad.fickledev.com`、レルム `AD.FICKLEDEV.COM`、NetBIOS 名 `FICKLEDEV`、DC のホスト名 `dc1.ad.fickledev.com`、DNS バックエンド `SAMBA_INTERNAL`、`--use-rfc2307`。DNS の forwarder は `192.168.1.1`。
- `smb.conf` に `old password allowed period = 0`、`tls enabled = yes`、`tls keyfile` / `tls certfile` / `tls cafile` に certbot の `live/dc1.ad.fickledev.com/` を指定する。`ldap server require strong auth` は既定(`yes`)のまま。
- パスワードの方針: `samba-tool domain passwordsettings set --max-pwd-age=0`。それ以外(複雑性、最短長 7、履歴 24、ロックアウトなし)は Samba の既定。
- 人間の利用者の置き場所として OU `OU=People,DC=ad,DC=fickledev,DC=com` を作る。サービスアカウントと組み込みのアカウント(`Administrator`、`krbtgt`)は `CN=Users` に残す。spec `keycloak-oidc` の `keycloak-ldap` の書き込み権限はこの OU に限る(`CN=Users` に付けると `Administrator` と `krbtgt` にも効く。`keycloak-oidc` の research.md の「Samba AD の継承 ACE が届く範囲」)。
- `Domain Users` に `gidNumber = 10000` を付ける。
- `Administrator` は `uidNumber` を持たない。DC の日常の管理は DC 上の root(Ansible)が `samba-tool` で行う。
- サービスアカウント(`uidNumber` と `mail` を持たない。パスワードは Infisical):
  - `mail-ldap-search`: 既定の Authenticated Users の読み取り権限だけ
  - `noreply` と `mailmaster`: 自分の DN で bind できればよく、特別な権限は無い
- DNS レコード: `truenas.ad.fickledev.com` の A レコード `192.168.1.10`。TrueNAS 側の自動登録は止めてある(TrueNasDirectory の `enable_dns_updates = false`)ので、DC が宣言する。`samba-tool dns query` で確かめ、無ければ `samba-tool dns add`。
- 人間の利用者は宣言しない。
- 退避(決定 D-3): 日次の systemd timer で `samba-tool domain backup offline --targetdir=<一時ディレクトリ>` を作り、`proxmox-backup-client backup samba-ad.pxar:<一時ディレクトリ> --backup-type host --backup-id samba-ad` で PBS(`192.168.1.202`、datastore `zfs-pool`)へ送って一時ディレクトリを消す。PBS の認証は DC 専用の API トークン(datastore の `DatastoreBackup` だけ)で、値は Infisical の `PBS_SAMBA_AD_TOKEN_SECRET`。失敗は `OnFailure=notify-failure@%n.service`(既存の `systemd_failure_notify`)。

**Dependencies**
- Outbound: Cloudflare API — DNS-01(P0)、PBS — 退避(P1)
- External: Debian 13 のパッケージ `samba`、`winbind`、`krb5-user`、`smbclient`、`ldb-tools`、`certbot`、`python3-certbot-dns-cloudflare`(P0)、Proxmox の client リポジトリの `proxmox-backup-client`(P1)

**Contracts**: State [x] / Batch [x]

##### State Management
- **State model**: `sam.ldb`。宣言の対象は、ドメインの存在、方針の値、`OU=People` の存在、`Domain Users` の `gidNumber`、サービスアカウント 3 件の存在とパスワード、`truenas` の A レコード。
- **Idempotency**: provision は `/var/lib/samba/private/sam.ldb` が無いときだけ行う。OU は `samba-tool ou list` に無いときだけ `samba-tool ou create` する。サービスアカウントは `samba-tool user show` で存在を確かめてから作る。パスワードは LDAPS の bind で確かめ、失敗したときだけ `samba-tool user setpassword` する。方針は `samba-tool domain passwordsettings show` の値と比べる。A レコードは `samba-tool dns query` で確かめ、無いときだけ `samba-tool dns add` する。秘密は標準入力か環境変数で渡し、`no_log: true` にする。

##### Batch / Job Contract
- Trigger: 日次の timer(PBS の vzdump の 04:30 と重ねない時刻)
- Output / destination: PBS の datastore `zfs-pool` の host 型の退避 `samba-ad`。世代の整理は PBS 側の prune job が行う: `pbs` role が datastore `zfs-pool` に prune job を宣言し(ルートの namespace 全体、`keep-last = pbs_backup_keep_last`、日次)、`host/samba-ad` を含めて世代を整理する。vzdump の `prune-backups` は vm / ct の自ノードのグループにしか効かず、DC 用のトークンは `DatastoreBackup` だけで自分では prune できないため。prune job は PBS の機能で([Maintenance Tasks](https://pbs.proxmox.com/docs/maintenance.html)の prune jobs。`store`、`ns`、`max-depth`、`schedule`、`keep-*` を持つ)、トークンの権限に依らない。PBS 4.2.14 の CLI は `proxmox-backup-manager prune-job create <id> --store zfs-pool --schedule daily --keep-last <pbs_backup_keep_last>`。`--ns` を省くとルートの namespace、`--max-depth` を省くと全階層になる。冪等には `show` / `update` を使う(`show` で確かめ、無ければ `create`、値が違えば `update`)
- Idempotency & recovery: 毎回新しい一時ディレクトリに作り、終わったら消す。復元は `samba-tool domain backup restore`

**Implementation Notes**
- Integration: `samba-ad-dc.service` を有効にし、`smbd` / `nmbd` / `winbindd` の個別ユニットは無効にする。`/etc/krb5.conf` は provision が生成した `private/krb5.conf` を使う。
- TLS: certbot は `--dns-cloudflare` で `dc1.ad.fickledev.com` を取得する。認証情報ファイルは root:root 0600。更新は Debian の `certbot.timer`、deploy hook が `samba-ad-dc` を再起動する。初回の provision の前に証明書を取得する。更新の失敗は `certbot.service` の `OnFailure=notify-failure@%n.service` で通知する。
- Risks: DC が 1 台だけで、TrueNAS の停止で全経路の認証が止まる。PBS のデータストアも `sdc` にあるので、オフサイトができるまでは DC の退避と DC が同じディスクに残る。

### 記憶領域

#### StorageRelocation

| Field | Detail |
|-------|--------|
| Intent | `sdc` を Gen10 へ移し、zvol を iSCSI で元の消費者に出し直す |
| Requirements | 9.1, 9.2, 9.3 |

**Responsibilities & Constraints**
- 出し直しの一覧(決定 D-1):

| zvol | iSCSI の target | 接続するホスト | ゲストのマウント先 | 退避 |
|------|-----------------|----------------|--------------------|------|
| `zfs-pool/vm-152-disk-1` | `nextcloud` | k3s-agent-z440 | `/var/lib/nextcloud`(ラベル `nextcloud`) | restic(spec `nextcloud-k3s-migration`)。vzdump 対象外は今と同じ |
| `zfs-pool/vm-152-disk-0` | `garage-data` | k3s-agent-z440 | `/var/lib/garage-data`(ラベル `garage-data`) | vzdump から外れる。TrueNAS の日次スナップショット(7 世代)で置き換える(決定 D-1) |
| `zfs-pool/vm-201-disk-0` | `nas-data` | nas(移行の間だけ) | `/srv/nas-data` | 移行の後に消す |
| `zfs-pool/pbs-datastore`(新設、600G) | `pbs-datastore` | hp-z440 | `/mnt/pbs-datastore`(ラベル `pbs-store`) | PbsDatastore |

- iSCSI: portal は `172.16.0.10:3260` で、listen も `172.16.0.10` に限る。target ごとに許可する initiator(IQN)と接続元(`172.16.0.152/32` 等)を絞る。CHAP は使わない(同じセグメントの中で、接続元と IQN で絞る)。
- `iscsi_initiator` role: open-iscsi を入れ、`/etc/iscsi/initiatorname.iscsi` をホストごとの固定の IQN にし、host_vars の target に discovery と login をして `node.startup = automatic` にする。login を再試行する oneshot の service(成功の後に `iscsi_initiator_recover_units` を起動する)と、マウントを前提にする systemd の drop-in(System Flows の「起動の順序」)を置く。
- 既存のディスクは FS のラベルで見つかる(`storage_disk` role は先にラベルで探す)。iSCSI で出すディスクの `agent_data_disks` の各エントリ(k3s-agent-z440 の `nextcloud`・`garage-data`・場合 B の `nc-backup`、移行中の nas の `nas-data`、hp-z440 の `/mnt/pbs-datastore`)に `mount_opts: "_netdev,nofail"` を足す。`provision.yml` は fstab の opts を `disk_item.mount_opts | default('defaults')` で書くので、指定が無いと `defaults` になる。根拠: `_netdev` の無い iSCSI 上の xfs は、ローカルの FS として `local-fs.target` に入る([systemd.mount](https://www.freedesktop.org/software/systemd/man/latest/systemd.mount.html))。
- Terraform(`terraform/`): VM 152 の `zfs_pools` を空にする。PVE の `zfs-pool` のストレージは、export の前に `pvesm set zfs-pool --disable 1` で無効化する(System Flows の「`sdc` の移設」)。登録の削除は移設の後に手作業で行う(`terraform/` が管理していない)。

**Contracts**: State [x]

##### State Management
- **Invariant**: 1 つの zvol は 1 つの extent と 1 つの接続ホストだけに使う。同じ zvol を 2 つのホストに同時に出さない。
- **Idempotency**: role は `iscsiadm -m session` を見て、未接続の target だけに login する。

**Implementation Notes**
- Validation: import の後、各マウント先のファイル数と使用量が移設前の記録と一致することを確かめる(9.3)。
- Risks: Gen10 の 1GbE を全役割で分ける。夜間の PBS と Nextcloud の退避が重なる。

#### PbsDatastore

| Field | Detail |
|-------|--------|
| Intent | PBS のデータストアを、PBS の文書が扱うローカルの FS の上に移す |
| Requirements | 9.2, 9.3 |

**Responsibilities & Constraints**
- 決定 D-2。根拠: PBS の文書はデータストアを ext4・xfs・zfs 上のディレクトリとして説明し、NFS の可否を書かない。
- 新しい zvol `zfs-pool/pbs-datastore` は 600G(今の dataset の上限 500G と使用 313G に余裕を持たせた値。D-2 の推奨案の値として承認済み)。
- 手順は System Flows の「PBS のデータストアの移行」。コンテナ内のパス `/mnt/zfs-pool-0`、PVE のストレージ `pbs-zfs-pool`、`pbs_backup_target_dataset_path` は変えない。`mail_backup` role の `mail-backup/` も同じ FS に移る。
- `mp0` の切り替え(ユーザーの決定。発言は「q11 推奨で」): bpg/proxmox 0.111.1 では `mount_point` の変更が ForceNew で([container.go L746-817](https://github.com/bpg/terraform-provider-proxmox/blob/v0.111.1/proxmoxtf/resource/container/container.go))、`terraform/modules/container/main.tf` は `zfs_pools` と `bind_mounts` を 1 つの `mount_point` のリストにまとめる。宣言だけを先に変えると LXC 202 は destroy と create になる。そのため次の順序にする。
  1. 先に実機を変える。LXC 202 を止めてから(`sdc` の移設で停止済み)、`root@pam` で `pct set 202 -mp0 /mnt/pbs-datastore,mp=/mnt/zfs-pool-0` を実行する。稼働中に実行すると pending に残る(`LXC/Config.pm` `apply_pending_mountpoint` L1972-2027)。bind mount の中身は vzdump に含まれない(`backup` は volume のときだけ。同 `Config.pm` L1024-1030)ので、`backup` と `shared` は付けない。適用すると旧ボリュームは `unusedN: zfs-pool:subvol-202-disk-0` として残る
     - bpg/proxmox v0.111.1 の LXC のリソースは `unusedN` を扱わない。設定の読み取りで解釈するキーは `^mp\d+$`・デバイス・ネットワークだけで([containers_types.go L27-28、L1126-1160](https://github.com/bpg/terraform-provider-proxmox/blob/v0.111.1/proxmox/nodes/containers/containers_types.go#L1126-L1160)。mount point は L1153)、`unused` の語は `container.go` にも API の型にも無い。`unusedN` は state にも plan にも現れず、差分も replace も出ない
  2. Terraform の宣言を実機に合わせる: `containers.pbs.zfs_pools = [500]` を外し、`container_bind_mounts`(既存の仕組み。`backup = false`、`shared = false`)で `/mnt/pbs-datastore` → `/mnt/zfs-pool-0` を宣言する
  3. 適用の前に `terraform plan` を実行し、LXC 202 に replace が出ないことを関門にする。replace が出たら適用せずに止める。実機での plan の結果は未実測で、この関門で確かめる
  - 戻し方: `pct set 202 -mp0` で元の設定に戻す。
  - `ignore_changes` は使わない(このモジュールを gitea の LXC と共用しているため)。

**Contracts**: Batch [x]

##### Batch / Job Contract
- Trigger: `sdc` の移設の後の 1 回
- Input / validation: PBS を止め、旧 dataset と新しい FS のファイル数と合計サイズを突き合わせ、PBS の `verify` を通す
- Idempotency & recovery: rsync は再実行できる。不一致か `verify` の失敗なら、PBS を止めたまま写し直す。旧 dataset は一致と `verify` の成功まで消さない

#### NextcloudBackupTarget

| Field | Detail |
|-------|--------|
| Intent | `sdb` を Gen10 へ移し、Nextcloud の宅内の退避先を保つか用意する |
| Requirements | 9.1, 9.4, 9.5, 10.1, 10.2, 10.3, 10.4, 10.5 |

**Responsibilities & Constraints**
- 前提(9.4): `sdb` は今、保守モードで稼働中の移行元 VM 105 のデータディスク(`/media/hdd0`)として使われている。spec `nextcloud-k3s-migration` のタスク 10(VM 105 の撤去)が完了し、`pvesh get /cluster/resources` に VMID 105 が無いことを確かめてから hp-z440 を止める。場合 A と場合 B のどちらになるかは、同 spec のタスク 11(未着手、着手日は未定)の進み具合で移設の時点に決まる。移設の日時はユーザーの判断事項として未定。
- 場合 A(同 spec のタスク 11 が完了済み): `sdc` の移設と同じ安全手順で `zfs-backup` を移す。根拠は `sdc` の手順と同じ(PVE の `activate_storage` が有効なストレージのプールを pvestatd から import し直す)。順序は次のとおり。
  1. 移設前の記録(各マウント先のファイル数と使用量)
  2. PVE のストレージ `zfs-backup` を無効化する(`pvesm set zfs-backup --disable 1`)
  3. VM 152 から `zfs-backup` の zvol を外す(Terraform の `datastore_disks.restic_local` を消す)。適用の前に `terraform plan` を関門にする: VM は in-place の更新だけで replace と destroy が出ず、差分が対象の `scsiN` の取り外しだけであること。出たら適用せずに止める。適用の後 `qm config 152` に `unusedN` が現れ、`zfs list` に zvol が残ることを確かめる
  4. `zpool export zfs-backup`
  5. pvestatd の周期より長くおいてから、`zpool list` に `zfs-backup` が出ないことを確かめる
  6. hp-z440 を停止し、`sdb` を Gen10 へ移して TrueNAS で import する。zvol を iSCSI の target `nextcloud-backup` で k3s-agent-z440 に出し、同 spec のタスク 11.4 で決めたラベルで `/var/lib/nextcloud-backup` にマウントする
  7. PVE のストレージ `zfs-backup` の登録の削除と、Terraform の `proxmox_storage_zfspool`(spec `nextcloud-k3s-migration` の design で `zfs-backup` を登録しているもの)の宣言の削除は、移設の後に行う。`host_health_zfs_pools` から `zfs-backup` を外す
  - `zpool upgrade` をしない(`sdc` と同じ)。
- 場合 B(タスク 11 が未完了、10.1): 同 spec のタスク 11 と同じ形を TrueNAS の上に作る。
  - `sdb` を移した後、TrueNAS の SMART の long テストの結果を記録してから(同 spec 8.8)、`sdb` をプール `zfs-backup` にする。対象と影響範囲を記録してから初期化する(同 spec 8.7)。暗号化しない(同 spec 8.6)
  - zvol `zfs-backup/nextcloud-backup`(プールの空きの 90% を 100G 単位で切り捨てた値)を iSCSI で k3s-agent-z440 に出し、`agent_data_disks` に `nc-backup`(`by_path` で特定、xfs、`/var/lib/nextcloud-backup`)を足す。名前(FS のラベル)を `nextcloud-backup` にしないのは、xfs のラベルの上限が 12 文字のため。マウント先 `/var/lib/nextcloud-backup` と iSCSI の target 名 `nextcloud-backup` は変えない
  - gitops-apps の退避の CronJob を、同 spec のタスク 11.5 と同じ内容で有効にする(宅内のリポジトリの作成、宅内への取得と宅外への `copy`、`suspend: false`)。Nextcloud 本体の Pod はこの退避先をマウントしない(同 spec 8.6)
  - 使用率の監視(10.5): Beszel の k3s-agent-z440 の追加ファイルシステムに `/var/lib/nextcloud-backup` を足し、既存の `Disk` アラートの閾値で通知する(同 spec のタスク 11.7 と同じ)
- 10.2: Nextcloud の本番データは `sdc`、宅内の退避先は `sdb` で、物理的に異なるディスクになる。

**Contracts**: State [x]

### NAS

#### NasShares

| Field | Detail |
|-------|--------|
| Intent | 現 NAS の共有を TrueNAS の dataset に移し、Nextcloud と gitea の参照先を切り替える |
| Requirements | 1.3, 7.1, 7.2, 7.3, 7.4 |

**Responsibilities & Constraints**
- dataset: `zfs-pool/nas/smb`(ACL は NFSv4)と `zfs-pool/nas/gitea`。
- `smb` の共有:
  - SMB 共有 `smb`(AD の利用者が使う)。ACL は `FICKLEDEV\domain users` に modify、NFS の写像先のローカルのユーザー `nextcloud-nfs` に modify、いずれも継承。今の `force user` の代わりに ACL で、SMB の利用者と Nextcloud の両方が読み書きできるようにする
  - NFS の共有(`172.16.0.152` だけ、Mapall `nextcloud-nfs`。今の `all_squash` と `anonuid=994`・`anongid=992` に揃える)
  - 同じ dataset を SMB と NFS で出す SMB 共有は `purpose = "MULTIPROTOCOL_SHARE"` にする。`purpose` を指定するなら `options` も必須(middleware `TS-25.10.8` の `api/v25_10_0/smb.py` L507-530、L651-663、`plugins/smb_/util_smbconf.py` L195-200)
- `gitea` の共有: NFS(n100 の `172.16.0.3` と hp-z440 の `172.16.0.2`、Mapall `gitea-nfs`。uid `100999`、gid `101000`)。
- NFS の写像先のローカルのユーザー・グループ(`nextcloud-nfs` 994/992、`gitea-nfs` 100999/101000)は、ファイルの所有者の番号を合わせるためだけにあり、ログインも SMB の認証もしない(1.3)。uid `994` と gid `992` は TrueNAS で未使用(2026-12-10 に API で実測)で、`nextcloud-nfs` を作れる。
- 移行用の一時の NFS の共有: 本来の共有は `172.16.0.201` を許可していない(`smb` は `172.16.0.152` だけ、`gitea` は `172.16.0.3` と `172.16.0.2` だけ)ので、移行の間だけ `zfs-pool/nas/smb` と `zfs-pool/nas/gitea` の path それぞれに、`172.16.0.201` だけを許可する共有(Maproot `root`)を `shares.tf` に宣言する。rsync は `--numeric-ids` で所有者の番号を保つ。移行の突き合わせが一致した後、VM 201 の撤去の前に、この共有を宣言から外して適用する。同じ path への 2 つ目の NFS 共有は、hosts / networks が重ならなければ作れる(middleware `TS-25.10.8` の `plugins/nfs.py` L796-、L902-)。`172.16.0.152` と `172.16.0.201` は重ならないので作れる
- 移行(7.1〜7.3): VM 201 が iSCSI で `/srv/nas-data` を持った状態で、rsync で TrueNAS の dataset へ写す(VM 201 から TrueNAS の一時の NFS の共有へ。最終の差分は Nextcloud を保守モードにし、gitea を止めて写す)。移行の前後で、各共有のファイルの件数(`find -type f | wc -l`)と合計サイズ(`du -sb`)を突き合わせ、spec の記録に残す。差異があれば切り替えと撤去をしない。
- 切り替え(7.4): gitops-apps の `apps/nextcloud/deployment.yaml` の NFS を `server: 172.16.0.10`、`path: /mnt/zfs-pool/nas/smb` に変える。gitea は `nfs_client` role の参照先を変え、LXC 200 を再起動する。

**Contracts**: Batch [x]

##### Batch / Job Contract
- Trigger: `sdc` の移設と AD 参加の後の 1 回
- Input / validation: 件数と合計サイズの一致
- Idempotency & recovery: rsync は再実行できる。一時の NFS の共有は一致の確認の後に外す。切り戻しは参照先を VM 201 に戻すこと(VM 201 の撤去の前に限る)

#### Nas201Removal
要約のみ記載する。
- 7.4 と gitea の切り替えの後に、移行用の一時の NFS の共有が外れていることを確かめ、VM 201 を止め、Terraform の `locals.tf` の `nas`、インベントリ、`nas.yml`、`site.yml` の import、`host_vars/nas/`、`ansible/roles/nas/`(同期ジョブ一式)、`scripts/test_nas_smb_sync.py`、CI の ruff の対象、`pbs_backup_targets` の `nas`、Beszel の `nas`、`vault.yml.example` の `nas` 専用の変数を消し、`terraform apply` で VM 201 を削除する。
- 旧 NAS のデータの zvol `zfs-pool/vm-201-disk-0` と iSCSI の target `nas-data` は、VM 201 の削除の後に消す。
- `kanidm_unixd` role と `terraform-kanidm/nas.tf` は残す(spec `keycloak-oidc` が消す)。

### メール

#### MailAuth
要約のみ記載する。設定の値は research.md の実験で確かめたもの。

- **VPS(docker-mailserver)**:
  - `LDAP_SERVER_HOST=ldaps://dc1.ad.fickledev.com`、`LDAP_SEARCH_BASE=OU=People,DC=ad,DC=fickledev,DC=com`、`LDAP_BIND_DN=CN=mail-ldap-search,CN=Users,DC=ad,DC=fickledev,DC=com`、`LDAP_BIND_PW` は `MAIL_AD_SEARCH_PASSWORD`
  - `LDAP_QUERY_FILTER_USER=(&(objectClass=user)(mail=%s)(uidNumber=*))`。エイリアスとグループは `(&(objectClass=group)(mail=%s))`
  - `DOVECOT_PASSDB_LDAP_FILTER=(&(objectClass=user)(sAMAccountName=%{user})(uidNumber=*))`
  - `dovecot.cf`: 既定の `passdb ldap` に `bind = yes` と `username_filter = !{{ mailserver_noreply_address }}` を足し、`fields` の `user = %{ldap:sAMAccountName}` と `password = %{ldap:userPassword | default}` を上書きする。`userdb static` は変えない
  - `noreply`(5.5): passwd-file の `passdb noreply` を `passdb noreply-ldap { driver = ldap; username_filter = {{ mailserver_noreply_address }}; passdb_ldap_bind = yes; passdb_ldap_filter = (&(objectClass=user)(sAMAccountName=%{user | username})); result_failure = return-fail }` に置き換える
  - 既定の `passdb ldap` の否定の `username_filter` は必須(無いと `noreply` の成功で fail2ban の失敗行が出る)
  - master user `mailmaster`(5.5): `passdb master-static` と `import_environment` を、k3s と同じ `passdb master-ldap` に置き換え、compose の `MASTER_PASSWORD` を削る
  - fail2ban: `fail2ban-jail.cf`(`[postfix]`・`mode = normal`)を `tasks/main.yml` の設定ファイルの loop に足し、SASL 認証の失敗を dovecot jail だけが数えるようにする。内容が変わった回は既存の `--force-recreate` の分岐でコンテナを作り直す(`docker restart` では反映されない)
  - 撤去: `user-patches.sh` とその配置、`noreply.passwd` の配置と bind mount、`mailserver_noreply_salt`、`mailserver_dovecot_gid`、`mailserver_master_password`
  - `ldap.conf`(システムの CA バンドル、`TLS_REQCERT demand`)は中身を変えない
- **k3s(`mailbox` の Dovecot)**:
  - `passdb ldap`: `ldap_uris = ldaps://dc1.ad.fickledev.com`、`ldap_base` は上と同じ、`bind = yes`、`passdb_ldap_filter` は VPS と同じ
  - `userdb ldap`: `userdb_ldap_filter = (&(objectClass=user)(uidNumber=*)(|(sAMAccountName=%{user | username})(mail=%{user})))`、`fields { user = %{ldap:sAMAccountName | lower}; uid = vmail; gid = vmail; home = /srv/vmail/%{ldap:sAMAccountName | lower} }`。`userdb static` を置き換える
  - 検索用の資格情報(`ldap_auth_dn`・`ldap_auth_dn_password`、グローバル)は、`InfisicalStaticSecret` のテンプレートで描画した設定ファイルとして `conf.d` へ projected volume で置く
  - `mailmaster`: `passdb master_static` と `import_environment`、Deployment の `MASTER_PASSWORD` と `infisical-mailbox-master-secret.yaml` を削り、`passdb master-ldap { driver = ldap; master = yes; username_filter = mailmaster; passdb_ldap_bind = yes; passdb_ldap_filter = (&(objectClass=user)(sAMAccountName=%{user})); result_success = continue }` に置き換える。`auth_master_user_separator = *` は変えない。`passdb static { password = {CRYPT}* }` は残す
  - メールボックスの home は今と同じ `/srv/vmail/<アカウント名の小文字>`
- 切り替えの前提: 利用者 `tochi` が AD にあり、`mail` が `tochi@fickledev.com`、`uidNumber` があること。

### 名前解決

#### NameResolution
`dc1.ad.fickledev.com` は、OPNsense の `ad.fickledev.com` の Query Forwarding(手作業 1)が無い経路では公開 DNS のワイルドカードに解決される。DC の名前を経路に依らず固定できるものは固定する。

| クライアント | リゾルバ | 対処 |
|--------------|----------|------|
| TrueNAS | `192.168.1.1` | OPNsense の Query Forwarding に依る(AD 参加は SRV レコードも引くので、固定では足りない) |
| k3s の Pod(`mailbox` の Dovecot) | CoreDNS → `192.168.1.1` | `apps/coredns-custom/configmap.yaml` に `samba-ad.server`(`dc1.ad.fickledev.com:53 { hosts { 192.168.1.20 dc1.ad.fickledev.com; fallthrough }; forward . /etc/resolv.conf }`)を足す。既存の `mailbox.server` は spec `keycloak-oidc` が消す |
| VPS のホスト | `/etc/hosts` → tailscale DNS | `vps_proxy_static_dns_overrides` に `dc1.ad.fickledev.com` → `192.168.1.20` を足す |
| VPS の docker-mailserver のコンテナ | `100.100.100.100` | 固定しない(Dovecot が `/etc/hosts` を見ない)。OPNsense の Query Forwarding に依る |

- OPNsense の Query Forwarding は Unbound の type forward。25.7 以降のテンプレートが `domain-insecure` と `private-domain` を自動で出す。2026-12-10 に OPNsense は 26.7.11 に更新されており、実機の 26.7.11 のテンプレート `/usr/local/opnsense/service/templates/OPNsense/Unbound/core/private_domains.conf` L1-22 で、type `forward` の有効なドメインに `domain-insecure` が、`system.webgui.nodnsrebindcheck` が無ければ `private-domain` も出ることを確かめた(実機の `config.xml` にこの設定は無い)。
- 検知は Monitoring の `samba-ad-dns`。

## Data Models

### Domain Model
- **利用者**(Samba AD の `OU=People` の user): `sAMAccountName`(小文字)、`givenName`、`sn`、`mail`(`<アカウント名>@fickledev.com`)、`uidNumber`(利用者の印、`10001` 以降)、パスワード。主グループは `Domain Users`(`gidNumber = 10000`)。`givenName` と `sn` は spec `keycloak-oidc` の Keycloak が要るので、作成の手順で必須にする。
- **サービスアカウント**: `mail-ldap-search`、`noreply`、`mailmaster`。`Administrator` を含め、`uidNumber` と `mail` を持たない。
- **NFS の写像先**(TrueNAS のローカル): `nextcloud-nfs`(994/992)、`gitea-nfs`(100999/101000)。認証に使わない。
- 不変条件: パスワードは Samba AD にしか無い。`uidNumber` を持つアカウントだけが、TrueNAS とメールで利用者として扱われる。AD の `uidNumber` は idmap の範囲 `10000`〜`99999` に収める。

### Data Contracts & Integration

| Infisical のキー | 消費者 | 用途 |
|------------------|--------|------|
| `TF_VAR_truenas_api_key` | `terraform-truenas` | TrueNAS の API キー(`truenas_admin`) |
| `TF_VAR_samba_ad_admin_password` | `samba_ad_dc`、`terraform-truenas` | provision の `--adminpass` と TrueNAS の AD 参加 |
| `MAIL_AD_SEARCH_PASSWORD` | `samba_ad_dc`、`mailserver`、`mailbox` | `mail-ldap-search` のパスワード |
| `NEXTCLOUD_MAIL_SMTP_PASSWORD`(既存) | `samba_ad_dc`、`apps/nextcloud` | `noreply` のパスワード。`mailserver` は使わなくなる |
| `MAIL_MASTER_PASSWORD`(既存) | `samba_ad_dc`、`apps/nextcloud` | `mailmaster` のパスワード。`mailserver` と `apps/mailbox` は使わなくなる |
| `CLOUDFLARE_DNS01_API_TOKEN`(既存) | `vps_proxy`、`samba_ad_dc` | DNS-01 |
| `PBS_SAMBA_AD_TOKEN_SECRET` | `pbs`(作成時に登録)、`samba_ad_dc` | DC の退避の PBS の API トークン |
| `IDTEST_PASSWORD` | 統合テスト | 検証用の利用者 `idtest`。検証の間だけ置く |

- 既存のキーは 2026-12-09 にキー名で実在を確認済み。他は新設。`MAIL_LDAP_SEARCH_PASSWORD`(Kanidm の検索用)は上書きしない。メールの切り替えまで現行の経路が使い、spec `keycloak-oidc` が消す。
- Terraform と他の消費者が同じ値を使うときは、`TF_VAR_` 付きのキーを 1 つだけ持つ。

## Error Handling

### Error Strategy
- 構成の適用は、状態を確かめてから変える。確かめられないとき(DC・TrueNAS に到達できない等)は適用を失敗させる。
- 移行と移設は、件数と合計サイズの突き合わせが一致するまで、元のデータ(旧 zvol、旧 dataset、VM 201)を消さない。`sdc` の移設の間は、代わりの無いデータの `local-lvm` への一時的な複製が 2 つ目の複製になる(System Flows の「`sdc` の移設」)。

### Error Categories and Responses
- **DC に到達できない**: SMB・SSH(AD の利用者)とメールの認証が失敗する。`noreply` と `mailmaster` も AD で認証するので、Nextcloud の通知メールは失われ、Nextcloud Mail の送信は Outbox に残る(research.md「DC の停止中の Nextcloud のメール」)。fail2ban は postfix jail の SASL 認証失敗の群を外してあるので、正しいパスワードでの再試行で送信元が BAN されない。ローカルの `truenas_admin` の SSH と管理 UI は使える。
- **TrueNAS の起動時に DC が未起動**: AD が FAULTED になり、最大約 10 分で自動回復する見込み(未実測、受け入れたリスク)。
- **DC の VM の自動起動のメモリ不足**: ENOMEM で起動しない。TrueNAS のアラートで知らせ、手で `vm.start` する。
- **iSCSI の切断(TrueNAS の停止・再起動)**: k3s-agent-z440 の Nextcloud と Garage、hp-z440 の PBS が I/O エラーになる。起動時はマウントが揃うまで k3s の agent と LXC を起動しない。TrueNAS が遅れて起動したときは、iSCSI の login の再試行の成功の後に k3s の agent を起動し直す(System Flows の「起動の順序」)。
- **属性の欠け**: `uidNumber` が無い → どこにも入れない。`mail` が無い → メールの宛先にならない。

### Monitoring
- Gatus: `samba-ad-dns`(`192.168.10.1` に `dc1.ad.fickledev.com` の A を問い合わせ、`[DNS_RCODE] == NOERROR` と `[BODY] == 192.168.1.20`)を足す。ワイルドカードに吸われた応答は `[BODY]` で失敗する。
- Beszel: `samba-ad` を足し、`nas` を消す。
- TrueNAS のアラート(プールの状態・容量、SMART、scrub、VM の起動の失敗、AD の状態)は、既存の Discord の webhook へ送る。TrueNAS 25.10 のアラートの送り先に Discord は無く、Slack 互換の webhook(Discord の `/slack` の受け口)で送れる、というのが文書の上の結論。Discord の `POST /webhooks/{id}/{token}/slack` は Slack の形式に従い、非対応は `channel`・`icon_emoji`・`mrkdwn`・`mrkdwn_in` だけ([Webhook](https://docs.discord.com/developers/resources/webhook))。TrueNAS の Slack の送り先は `{"text": ...}` を JSON で POST する(middleware `TS-25.10.8` の `alert/service/slack.py`、`api/v25_10_0/alertservice_attributes.py` L76-80)。実際の到達は未確認。
- certbot と DC の退避の失敗は `notify-failure@`。

## Testing Strategy

### Integration Tests(実機、適用後)
利用者の資格情報が要る項目は、実装者が検証用の利用者 `idtest` で行う(作成と削除は本番の変更なので、実施の前に承認を取る)。

- 最初に: AD の利用者が TrueNAS に SSH でパスワードでログインでき、誤ったパスワードとサービスアカウントが拒否されること(3.1)。成立しなければ止めて報告する
- TrueNAS の `wbinfo -u` / `getent passwd` が `uidNumber` を持つ利用者だけを返し、`kanidm_unixd` が無いこと(3.2)
- SMB 共有に AD の利用者で接続でき、誤ったパスワードが拒否されること。TrueNAS に利用者の SMB 用の資格情報が無いこと(2.1〜2.3)
- SMB の利用者が書いたファイルを Nextcloud の `/mnt/smb` から読み書きでき、その逆もできること(7.4)
- IMAP(993)・submission(465)が同じアカウントとパスワードで通り、誤ったパスワードが拒否されること(5.1、5.2)。宛先のメールが同じ利用者のメールボックスに届くこと(5.3)
- `noreply@fickledev.com` が AD のパスワードで送信でき、`<利用者>*mailmaster` で IMAP と submission に入れ、`mailmaster`・`noreply` 単独では IMAP に入れないこと。`noreply` の成功で fail2ban の失敗行が出ないこと(5.5)
- DC の停止中に、正しいパスワードの再試行で BAN されないこと。誤パスワードは dovecot jail が 6 回目で BAN すること
- `sdc` の移設の前後で、各マウント先のファイル数と使用量が一致し、Nextcloud・Garage が動くこと(9.2、9.3)。PBS の移行の後に `verify` が通り、次の vzdump が成功すること
- NAS の移行の件数と合計サイズの記録(7.2)
- 場合 B のとき: 退避の CronJob の毎晩の実行が成功し、宅内と宅外に世代が増えること。`/var/lib/nextcloud-backup` が Beszel に見えること(10.4、10.5)
- DC の退避が PBS に現れ、`samba-tool domain backup restore` で別の場所に展開できること
- `terraform-truenas` の 2 回目の plan で差分が 0、`samba_ad_dc.yml`・`iscsi_initiator.yml`・`vps.yml` の 2 回目で changed が 0(8.4)
- Gen10 の再起動で、DC が自動起動し、AD が回復し、k3s-agent-z440 と PBS がマウントを取り戻すこと
- Gen10 の再起動で、TrueNAS が 90 秒以上遅れて起動した場合(Gen10 の電源を後から入れる)に、k3s-agent-z440 が iSCSI の login の再試行の成功の後に自動で起動し、Nextcloud と Garage が動くこと。hp-z440 の LXC 202 も同じ手順で、`pbs-ct-start.service` が login の成功の後に `pct start 202` を実行して LXC 202 が起動することを確かめる(通常の起動も、`onboot: 0` のため `pbs-ct-start.service` が起動する)

### Static Checks(CI)
- `terraform validate`(`terraform-truenas/` を matrix に追加)、`ansible-lint`(新しい role と変更した role)、`pytest scripts/`

## Security Considerations
- TrueNAS の API キーは全権を持つ。Infisical と HCP の実行環境だけに置く。
- iSCSI は CHAP を使わず、target ごとに initiator の IQN と接続元のアドレスで絞る。iSCSI と NFS は `172.16.0.0/16` の中だけで使う。
- DC の LDAP は simple bind に TLS を要求する(Samba の既定)。メールのクライアントは `ldaps://` と証明書の検証を使う。
- 利用者の印が属性 1 つなので、`uidNumber` を付けるのは利用者だけにする。
- `Administrator` のパスワードは TrueNAS の AD 参加にも使う。TrueNAS は write-only の属性として受け、state に残さない。

## Migration Strategy

```mermaid
graph TD
    P1[1 TrueNAS install on Gen10] --> P2[2 sdc move and iSCSI]
    P2 --> P3[3 PBS datastore move]
    P2 --> P4[4 DC VM and OPNsense forward]
    P4 --> P5[5 Human account in AD]
    P3 --> P6
    P5 --> P6[6 TrueNAS AD join SMB SSH]
    P5 --> P7[7 Switch mail]
    P6 --> P8[8 NAS data move and switch]
    P8 --> P9[9 Remove VM 201]
    NC85[nextcloud-k3s-migration 8.5, 9 and 10.1] --> P2
    NC10[nextcloud-k3s-migration 10] --> P10
    P2 --> P10[10 sdb move after VM 105 removal]
```
- 2 の前提は、spec `nextcloud-k3s-migration` のタスク 8.5・9・10.1 の完了(System Flows の「`sdc` の移設」)。10 の前提は同 spec のタスク 10(VM 105 の撤去)の完了。
- 2 は hp-z440 の停止を伴う。Nextcloud、Garage、PBS、NAS、gitea、hp-z440 の他のゲストが止まる。
- DC の VM の zvol は `zfs-pool` に置くので、4 は 2 の後になる。
- 6 の前提は、3(PBS の移行)の完了と、DC の退避が PBS に現れ `samba-tool domain backup restore` で展開できたこと(Testing Strategy の同じ項目)。根拠: 6 以降は SMB と SSH の認証が DC に依存し、9 の後は AD 以外の経路が残らない。退避の無い間に DC を失うとドメインの作り直しになる。
- 6・7 は互いに依存しない。10 は 2 以降で、VM 105 の撤去の後ならいつでもよい。
- 切り戻し: 7 は変更の revert で Kanidm に戻る。8 は VM 201 の撤去の前なら参照先を戻せる。2 の後に hp-z440 へ `sdc` を戻すことは想定しない(TrueNAS の上で `zpool export` すれば戻せるが、iSCSI の構成を外す必要がある)。

## 手作業(Git 外の操作)
1. OPNsense の Unbound に、`ad.fickledev.com` の問い合わせを `192.168.1.20` へ転送する Query Forwarding(type forward)を足す。
2. Infisical の `prod` に、Data Contracts の新しいキーを登録する(`TF_VAR_truenas_api_key` は 3 の後)。
3. Gen10 に TrueNAS CE 25.10.8 を入れ(`192.168.1.10`)、初期のネットワークとローカルの `truenas_admin` を設定し、API キーを発行する。`enp2s0f1` を既存の 172.16 のセグメントに結線して(配線先は用意済み。決定 Q-18)、iSCSI と NFS の最初の利用の前に、リンクが up であることと、各利用者から MTU 9000 で通ること(`ping -M do -s 8972 172.16.0.10`)を確かめる。HCP Terraform に `truenas` ワークスペースを作る。作業機の `known_hosts` に n100 の旧ホスト鍵が `192.168.1.10` で残っていると、TrueNAS への初回の SSH でホスト鍵の不一致になる。TrueNAS は Ansible の対象ではないので `refresh_known_hosts.yml` は効かない。運用者がその 1 行を消してから接続する。
4. `sdc` の移設: hp-z440 の feature の確認、ゲストの停止、各マウント先の件数とサイズの記録、代わりの無いデータ 3 つの `local-lvm` の一時 LV への複製と一致の確認(Nextcloud 以外。TrueNAS の import の後、突き合わせが一致してから一時 LV とスナップショットを消す)、PVE のストレージ `zfs-pool` の無効化(`pvesm set zfs-pool --disable 1`)、VM 152 と VM 201 のディスクの取り外し(適用の前に `terraform plan` で replace が出ないことを確かめ、適用の後に `unusedN` とボリュームの残りを確かめる)、LXC 202 の停止(`mp0` と `zfs_pools` は 4b まで変えない)、`zpool export`、一定時間(pvestatd の周期より長く)おいてから `zpool list` に `zfs-pool` が出ないことの確認、hp-z440 の停止と HDD の移設、TrueNAS の UI での import、`terraform import`、PVE のストレージ `zfs-pool` の登録の削除。
4b. PBS のデータストアの移行の `mp0` の切り替え(LXC 202 は 4 から停止したまま): 先に実機を `pct set 202 -mp0` で変え、Terraform の宣言を合わせ、適用の前に `terraform plan` で LXC 202 に replace が出ないことを確かめる(出たら適用せず止める)。bpg/proxmox v0.111.1 は Read で `mount_point` を API から読み戻し、`unusedN` を解釈しないので、宣言を実機に合わせれば差分は出ない作り(`proxmoxtf/resource/container/container.go` L3053-3120、`proxmox/nodes/containers/containers_types.go` L1126-1160)。実機での plan はこの関門で確かめる。戻すときは `pct set 202 -mp0` で元の設定に戻す。
5. DC の VM に Debian 13 を netinst の ISO から入れる(TrueNAS の VM の表示から)。
6. 利用者の作成: DC 上で `samba-tool user create <name> --userou=OU=People --given-name --surname --mail-address=<name>@fickledev.com --uid-number=<10001 以降の未使用の値> --gid-number=10000` を実行し、利用者自身がパスワードを設定する。
7. `sdb` の移設: VM 105 の撤去の確認、(場合 A)移設前の記録、PVE のストレージ `zfs-backup` の無効化、VM 152 からの zvol の取り外し(適用の前に `terraform plan` で replace と destroy が出ないことを確かめ、適用の後に `unusedN` と zvol の残りを確かめる)、`zpool export zfs-backup`、一定時間おいてから `zpool list` に出ないことの確認、hp-z440 の停止と HDD の移設、(場合 A)`zfs-backup` の import と `terraform import`、PVE のストレージ `zfs-backup` の登録と Terraform の `proxmox_storage_zfspool` の宣言の削除。
8. 統合テストの `idtest` の作成と削除(本番の変更なので、実施の前に承認を取る)。

## 決定
ユーザーが 2026-12-10 に推奨案で承認したもの:
- D-1: `sdc` の zvol をゲストの iSCSI で出し直す。Garage の `data_dir` は vzdump から外れ、TrueNAS の日次スナップショット(7 世代)で置き換える
- D-2: PBS のデータストアを新しい zvol(600G)+ iSCSI に写す(NFS で既存の dataset を出す案を採らない)
- D-3: DC の退避は `samba-tool domain backup offline` を PBS へ送る
- D-4: DC の VM のメモリは 1536 MiB
- D-6: TrueNAS 自身の構成は Terraform と Infisical から作り直す前提とし、標準の日次の設定 DB の保存以上の退避を足さない

ユーザーが 2026-12-10 に決めたもの:
- D-5: TrueNAS は `192.168.1.10`。発言は「proxmoxノードではないので10か20など別の場所にして」。Proxmox ノードの連番(`.2`〜、`.4` は akishima)とは別の範囲に置く。`.10` は n100 が `.3` へ移って空いた(origin/main の `9a2659d`)。空きは 2026-12-10 に、hp-z440 からの ping(応答なし)と ARP(FAILED)、OPNsense の ARP 表(記載なし)と DHCP の設定(`192.168.1.0/24` に範囲も静的割り当ても無い)、OPNsense の `config.xml`・hp-z440 と n100 の `/etc/hosts`・`corosync.conf`・`storage.cfg`・`/etc/network/interfaces`・両リポジトリの稼働中の構成に記載が無いことで確かめた
- D-5: DC の VM は `192.168.1.20`。発言は「20の方がnasの物理ホストときれいに分かれていると思うのですが」(その前に「proxmoxのゲストでもないしLXCでもないのでは？」)。空きは 2026-12-10 に、作業機と hp-z440 からの ping(応答なし)、hp-z440 の ARP(INCOMPLETE)、OPNsense の ARP 表(記載なし)、リポジトリ(記載なし)で確かめた
- Q-12: `sdc` の移設で hp-z440 と一緒に VM 105 が止まることを、関門 A2 の外の停止として許す。発言は「廃止予定なのにそんなモノ配慮する必要ある？」、続けて案(VM 105 の前提を置かず、`onboot: 0` で停止したまま残す)に「その案で」
- Q-13: `sdc` の移設の前提に、spec `nextcloud-k3s-migration` のタスク 10.1 の完了を足す。発言は「逆に何で足してないんですか？」
- Q-14: `sdc` の移設の前に、PBS のデータストアは複製しない。失うのは退避の過去の世代だけで、取り直しが効く。発言は「a」(推奨の A を選択)
- Q-17: iSCSI と NFS の通信は TrueNAS の 172.16 側(`172.16.0.10`)に通す。DC の VM と AD・SMB・SSH は 192.168.1.0/24 のまま。発言は「a」
- Q-18: `enp2s0f1` は既存の 172.16 のセグメントに結線する(配線先は用意済み)。PVE ノードのネットワークは変えない。発言は「つなげていないだけと言いましたよね？」

設計レビューの指摘を受けて直したもの(ユーザーの発言ではない):
- R3-1: 3 回目の設計レビューの指摘を受け、`sdc` の移設の前に代わりの無いデータを `local-lvm` へ一時的に複製すること、場合 A を `sdc` と同じ手順にすること、P6 の前提に P3 と DC の退避の復元の確認を足すことを決めた
- R4-1: 4 回目の設計レビューを受け、AD の DNS の自動登録を止めて A レコードを DC で宣言すること、LXC 202 を `pbs-ct-start.service` の 1 本の経路で起動すること、未決の事項を一次情報で確定させたことを決めた
