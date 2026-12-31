# Design Document

## Overview
**Purpose**: ホームラボの利用者のアカウントを Samba AD の 1 つに揃え、NAS の SMB・SSH とメール基盤の認証を Samba AD のログインパスワードで成立させる。DC は HPE MicroServer Gen10 の TrueNAS Community Edition 25.10.8 の VM に置き、NAS は TrueNAS に移す。

**Users**: 利用者は、同じアカウント名とログインパスワードで、TrueNAS の SMB 共有・SSH と、メールクライアント(IMAP・SMTP 送信)に入る。管理者は Samba AD に利用者を作るだけで、連携先ごとの登録をしない。

**Impact**: spec `truenas-storage-consolidation` が構築する Gen10 の TrueNAS(`terraform-truenas/`、`sdc` の `zfs-pool`、iSCSI)の上に、`br0`・DC の VM・AD 参加・SMB・NAS の dataset と共有を足す。現 NAS(VM 201)のデータを TrueNAS の dataset へ移し、Nextcloud の NFS の参照先を TrueNAS に切り替えて VM 201 を撤去する。メール基盤 2 系統の LDAP の接続先を Kanidm から Samba AD に変え、`noreply` と `mailmaster` を AD のサービスアカウントにする。Web の OIDC は Kanidm のまま変えない。

### Goals
- TrueNAS の SMB と SSH、メールの IMAP・SMTP で、Samba AD の同じアカウント名とログインパスワードの認証が成立する(1.2、2.1、3.1、5.1)
- 利用者のアカウントが Samba AD だけにあり、別の資格情報(RADIUS 秘密、アプリケーションパスワード)を使わない(1.1、1.3、1.4、2.3、5.4)
- 現 NAS のデータを件数と合計サイズの一致を確かめて TrueNAS へ移し、VM 201 を撤去する(7.1〜7.5)
- DC と、TrueNAS のうち本 spec が扱う構成(DC の VM、AD 参加、共有)をコードで宣言し、2 回目の適用で変更が出ない(8.1〜8.4)

### Non-Goals
- spec `truenas-storage-consolidation` の範囲(TrueNAS 本体の導入と、ネットワーク・プール・NFS・iSCSI・scrub・SSH のサービス・アラートの宣言、`sdc` と `sdb` の移設と消費者への出し直し、`iscsi_initiator` role、PBS のデータストアの移行、Nextcloud の宅内の退避先)
- spec `keycloak-oidc` の範囲(Keycloak、OIDC と Passkey、Web の連携先の移し替え、Kanidm の撤去、`terraform-kanidm/` と `kanidm_unixd` role の削除、Kanidm 由来の Infisical のキーの削除)
- TrueNAS の管理 UI への AD の利用者のログイン(Enterprise 限定。ローカル admin を使う)
- ホストの OS ログイン(k3s・VPS・console-pi・PVE ノード)
- spec `nextcloud-k3s-migration` の文書の変更と、同 spec の退避の CronJob の中身の変更
- Kanidm の利用者のパスワードの移行(Kanidm からはハッシュを取り出せない。利用者は Samba AD で新しいパスワードを設定する)

## Boundary Commitments

### This Spec Owns
- Gen10 の TrueNAS に本 spec が足す構成と、既存の `terraform-truenas/` へのその宣言: `enp2s0f0` を収める `br0`(既存の `truenas_network_interface` の変更)、DC の zvol と VM、AD 参加と idmap(`directory.tf`)、AD の利用者の SSH のパスワード認証(既存の `truenas_ssh_config` の変更)、SMB、NAS の dataset と NFS・SMB の共有
- Samba AD DC の構成(Ansible role `samba_ad_dc`。ドメイン、TLS、パスワードの方針、メール用のサービスアカウント、退避)
- 現 NAS のデータの TrueNAS への移行、Nextcloud(`gitops/apps/nextcloud` の NFS の `server`)の参照先の切り替え、VM 201 とその宣言(`nas` role、`nas.yml`、インベントリ、Terraform、PBS の対象、監視の対象)の撤去と、VM 201 とともに不要になる `nas-data` の iSCSI の target・zvol の削除(hp-z440 の一時 LV は、NAS の dataset の退避が別に用意されるまで残す)
- メール基盤 2 系統の LDAP 認証とアドレス解決、`noreply` と `mailmaster` の AD のサービスアカウント化
- DC の名前解決(CoreDNS の固定、VPS の `/etc/hosts`、OPNsense の Query Forwarding の宣言、Gatus の DNS 監視)

### Out of Boundary
- spec `truenas-storage-consolidation` が作るもの(本 spec はその完了を前提にする): TrueNAS の導入の確認(同 spec のタスク 1.1)、`enp2s0f1` の結線(1.2)、API キーと HCP のワークスペース(1.3)、`terraform-truenas/` の土台・ネットワーク・SSH・NFS・iSCSI のサービス(2.1〜2.3)、アラートの送り先(2.4)、`storage_disk` の `by_path`・`nas` role の mount の opts・iSCSI の initiator の role `iscsi_initiator`・LXC の `start_on_boot`(3.1〜3.4)、`sdc` の移設と消費者への iSCSI での出し直し(VM 201 の `nas-data` を含む。4.1〜4.7)、PBS のデータストアの移行(5.1〜5.4)、`sdb` の移設と Nextcloud の宅内の退避先(6.1〜6.4)
- 人間の利用者の作成とその属性・パスワード(DC 上で運用者が行う。コードは宣言しない)
- Keycloak の bind 用のサービスアカウント(`keycloak-ldap`)とその権限。spec `keycloak-oidc` が `samba_ad_dc` role に足す
- OPNsense の Unbound の設定の宣言化(spec `opnsense-iac`)
- spec `nas-smb-kanidm-auth` の文書。その spec の実装物のうち `nas` role の中にあるもの(同期ジョブ一式)は VM 201 の撤去とともに消える。`terraform-kanidm/nas.tf` と Infisical の `NAS_SMB_SYNC_KANIDM_TOKEN` は spec `keycloak-oidc` が消す
- 退避のオフサイトへの複製(spec `backup-durability-and-alerting`)

### Allowed Dependencies
- spec `truenas-storage-consolidation` の成果物(`terraform-truenas/` の既存のリソース、`zfs-pool`、iSCSI の target `nas-data`、`iscsi_initiators` グループ)
- Proxmox(`terraform/` の `vms`)、PBS(LXC 202、`pbs_backup_targets`)
- k3s の CoreDNS(`coredns-custom`)、Infisical Operator、`gitops/apps/nextcloud`・`gitops/apps/mailbox`
- Cloudflare の DNS-01(`CLOUDFLARE_DNS01_API_TOKEN`)
- OPNsense の Unbound による `ad.fickledev.com` の転送(spec `opnsense-iac` の適用経路)
- Tailscale(VPS → `192.168.1.0/24` の経路)
- 既存の通知経路(`systemd_failure_notify`、Beszel、Gatus)

### Revalidation Triggers
- TrueNAS のメジャー更新(26 系)。idmap の API、`ssh.config` の `password_login_groups`、REST の廃止(27)が変わりうる
- terraform-provider-truenas の更新(完全一致で固定する)
- spec `truenas-storage-consolidation` による `network.tf` の `truenas_network_interface.lan` と `services.tf` の `truenas_ssh_config` の変更(本 spec が同じリソースを書き換える)
- docker-mailserver の更新。既定の `auth-ldap.conf.ext` の `fields` の形が変わると、`dovecot.cf` の上書きが合わなくなる
- 利用者の印(`uidNumber`)の規則を変える変更
- DC のホスト名・ドメイン名・アドレスの変更(証明書、メールの接続先、OPNsense の転送、CoreDNS と VPS の固定、TrueNAS の AD 参加が連動する)
- TrueNAS のアドレスの変更(Nextcloud の NFS の参照先、`truenas` の A レコードが連動する)

## Architecture

### Existing Architecture Analysis
- 認証基盤は k3s の Kanidm。メールは VPS の docker-mailserver と k3s の `mailbox`(Dovecot)が `ldaps.kanidm.fickledev.com` にアプリケーションパスワードで bind する。NAS(VM 201)は `kanidm_unixd` で SSH を受け、SMB は Kanidm の RADIUS 秘密を tdbsam へ写す同期ジョブで受ける。
- 記憶領域は spec `truenas-storage-consolidation` が TrueNAS に集める。同 spec は `sdc` の `zfs-pool` を TrueNAS で import し、現 NAS のデータ(`zfs-pool/vm-201-disk-0`、ext4)を iSCSI の target `nas-data` で VM 201 に出し直す。VM 201 は移設の前と同じ `/srv/nas-data` にマウントする。
- `terraform-truenas/` の既存の宣言(同 spec が作ったもの): `network.tf` は `truenas_network_interface.lan`(`enp2s0f0` に `192.168.1.10/24` を直接置く)、`truenas_network_interface.storage`(`enp2s0f1`、`172.16.0.10/24`、MTU 9000)、`truenas_network_config`。`services.tf` は `truenas_ssh_config`(`passwordauth = false`、`kerberosauth = false`)、SSH・NFS・iSCSI の `truenas_service`、`truenas_user.truenas_admin`。`nfs.tf` は `truenas_nfs_config`(`bindip = ["172.16.0.10"]`)。ほかに `iscsi.tf`(portal は `172.16.0.10`)、`alerts.tf`。プール・zvol・target は同 spec のタスク 4.5・4.6 で足される。
- NAS の共有の消費者は k3s の Nextcloud だけで、`/srv/nas-data/smb` を NFS で `/mnt/smb` にマウントする。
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
    end
    SambaAD --> ZfsPool
    TrueNAS --> ZfsPool
    Nextcloud -->|NFS 172.16| TrueNAS
```

- **Selected pattern**: ディレクトリ 1 つ(Samba AD)に、SMB・SSH(TrueNAS の winbind)とメール(LDAPS)が直接つながる。NAS の共有は TrueNAS の dataset から、Nextcloud へは NFS、利用者へは SMB で出す。
- **Domain boundaries**: パスワードを検証するのは Samba AD だけ(LDAP bind、NTLM、Kerberos)。TrueNAS は AD のメンバーで、利用者を独自に持たない。
- **利用者の印**: 利用者は `uidNumber` を持ち、サービスアカウントは持たない。TrueNAS の `idmap_ad` は `uidNumber` の無いアカウントを解決せず、Dovecot / Postfix はフィルタ `(uidNumber=*)` で除く。
- **Existing patterns preserved**: IdP 相当の宣言は独立した Terraform ルートモジュールと HCP ワークスペース(`terraform-kanidm/` と同じ形)。ホストの構成は Ansible role。シークレットは Infisical(Ansible は `lookup('env')`、Terraform は `TF_VAR_`、k8s は `InfisicalStaticSecret`)。人間の利用者は宣言しない。
- **Steering compliance**: `192.168.1.200` 番台は Proxmox のゲスト用で、TrueNAS(`.10`)と TrueNAS の上の DC の VM(`.20`)には使わない(決定 D-5)。DC の VM の zvol と NAS の dataset は HDD(`zfs-pool`)に置く。継続的な退避の保存先を、守る対象と同じ記憶装置に置かない。例外は DC の退避(退避先の PBS のデータストアが DC の VM の zvol と同じ `sdc` 上にある。D-3 で受け入れた例外で、オフサイトの複製ができるまで続く。research.md の「Decision: DC の退避は `samba-tool domain backup offline` を PBS へ」)。

### Technology Stack

| Layer | Choice / Version | Role in Feature | Notes |
|-------|------------------|-----------------|-------|
| NAS / 仮想化 | TrueNAS Community Edition 25.10.8 "Goldeye"(OpenZFS 2.3.9) | SMB・NFS の共有、DC の VM(libvirt)、AD メンバー | 導入と本体の構成は spec `truenas-storage-consolidation` |
| ディレクトリ | Samba 4.22 系(Debian 13 のパッケージ、AD DC) | アカウント・パスワード・LDAP・Kerberos・NTLM | 4.22.11 の DC で実験済み |
| TrueNAS の宣言 | Terraform >= 1.11 + `truenas/truenas` 1.9.3(完全一致で固定) | `br0`、dataset、DC の zvol、共有、VM、AD 参加、SSH の AD の利用者の許可 | 既存の `terraform-truenas/`(HCP ワークスペース `truenas`)に足す |
| LDAPS の証明書 | certbot + `python3-certbot-dns-cloudflare`(Debian パッケージ) | `dc1.ad.fickledev.com` の公開 CA 証明書 | DNS-01 |
| DC の退避 | `samba-tool domain backup offline` + `proxmox-backup-client` | DC の日次の退避を PBS へ | Proxmox の client リポジトリ |
| メール | docker-mailserver v16.0.0(既存)、Dovecot(`apps/mailbox` の既存のダイジェスト) | LDAP の検索 + bind で認証、`mail` 属性で宛先を解決 | ダイジェストは変えない |

## File Structure Plan

### Directory Structure
```
terraform-truenas/                       # spec truenas-storage-consolidation が作った既存のルートモジュールに足す
├── variables.tf                         # 既存。AD の管理者パスワード(samba_ad_admin_password、sensitive)を足す
├── network.tf                           # 既存。truenas_network_interface.lan(enp2s0f0)の aliases を空にし、手作業で作った br0 を import して truenas_network_interface.br0 として宣言する。storage(enp2s0f1)と truenas_network_config は変えない
├── services.tf                          # 既存。truenas_ssh_config の passwordauth と password_login_groups を変え、SMB の truenas_service を足す
├── shares.tf                            # 新設。dataset zfs-pool/nas と zfs-pool/nas/smb、smb の ACL(truenas_filesystem_acl)、NFS の共有(Nextcloud の smb、移行の間だけの一時の共有)、SMB の共有、NFS 用のローカルのユーザー・グループ
├── dc_vm.tf                             # 新設。DC の zvol zfs-pool/vm/samba-ad と VM(CPU、メモリ、ディスク、NIC、autostart)
├── directory.tf                         # 新設。AD 参加と idmap
├── iscsi.tf、storage.tf                 # 同 spec が足す nas-data の target・extent と zvol zfs-pool/vm-201-disk-0 を、VM 201 の撤去の後に消す
└── README.md                            # 既存。初回の構築の順序に本 spec の段(br0 → DC の VM → samba_ad_dc → AD 参加)を足す
ansible/roles/samba_ad_dc/
├── defaults/main.yml                    # レルム、ドメイン、ホスト名、サービスアカウント名
├── tasks/main.yml                       # provision、smb.conf、TLS、方針、サービスアカウント、TrueNAS の A レコード、退避
├── templates/smb.conf.j2
├── templates/certbot-deploy-hook.sh.j2  # 証明書の更新後に samba-ad-dc を再起動する
├── templates/samba-ad-backup.{service,timer}.j2
└── handlers/main.yml
ansible/playbooks/samba_ad_dc.yml
ansible/inventory/host_vars/samba-ad/main.yml
```

### Modified Files
- `ansible/inventory/inventory.yml` — `samba-ad`(`192.168.1.20`)を `target_hosts` と専用グループに足す。撤去の段階で `nas` を消す(`iscsi_initiators` グループからも)
- `ansible/inventory/host_vars/pbs/main.yml` — `nas` を撤去の段階で消す
- `ansible/roles/pbs/`(または `host_vars/pbs`) — DC 用の API トークンと datastore の権限、`host/samba-ad` の世代整理の prune job(`keep-last` は `pbs_backup_keep_last`)
- `ansible/roles/mailserver/{defaults/main.yml,tasks/main.yml,templates/compose.yaml.j2,templates/dovecot.cf.j2,templates/ldap.conf.j2,templates/fail2ban-jail.cf.j2}`、`ansible/inventory/host_vars/vps/main.yml` — 接続先とフィルタを Samba AD に変える。`noreply` と `mailmaster` を AD の passdb にする。`templates/user-patches.sh.j2` とその配置、`noreply.passwd` の配置、`MASTER_PASSWORD` を削る
- `ansible/roles/vps_proxy/defaults/main.yml` — `vps_proxy_static_dns_overrides` に `dc1.ad.fickledev.com` → `192.168.1.20` を足す(`ldaps.kanidm` の固定は spec `keycloak-oidc` が消す)
- `ansible/inventory/group_vars/opnsense/main.yml`、`ansible/roles/opnsense/tasks/stage_unbound.yml` — `ad.fickledev.com` の Query Forwarding の宣言と適用
- `ansible/inventory/group_vars/console/main.yml` — Beszel の `beszel_systems` に `samba-ad` を足し、`nas` を消す。Gatus に `samba-ad-dns` を足す
- `ansible/inventory/group_vars/all/vault.yml.example` — 新しい変数名を足し、`nas` だけが使う変数名を消す
- `ansible/playbooks/site.yml` — `samba_ad_dc.yml` を import し、`nas.yml` を消す
- `terraform/locals.tf` — VM 201 の撤去の段階で `nas` を消す
- `.github/workflows/ci.yml` — ruff の対象から `ansible/roles/nas/files/nas-smb-sync.py` を外す
- `scripts/check_host_address_drift.py` とそのテスト — `samba-ad` が Terraform の `locals` に無いホストとして扱われることを確かめ、必要なら `STATIC_UNMANAGED_HOSTS` に足す
- `docs/mail-client-setup.md` — アプリケーションパスワードの手順を、ログインパスワードでの設定に書き換える
- `gitops/apps/nextcloud/deployment.yaml`(NFS の `server` と `path` を TrueNAS に)、`gitops/apps/mailbox/{configmap,deployment,kustomization}.yaml`(`infisical-mailbox-master-secret.yaml` を削除、検索用の資格情報の Secret を足す)、`gitops/apps/coredns-custom/configmap.yaml`(`samba-ad.server` を足す)
- 削除: `ansible/roles/nas/`(同期ジョブ一式を含む)、`ansible/playbooks/nas.yml`、`ansible/inventory/host_vars/nas/`、`scripts/test_nas_smb_sync.py`、`ansible/roles/mailserver/templates/user-patches.sh.j2`

## System Flows

### 起動の順序
```mermaid
graph TD
    Gen10Boot[Gen10 boot] --> SystemReady[TrueNAS system ready]
    SystemReady --> DcStart[DC VM autostart]
    SystemReady --> AdInit[AD init may FAULT]
    DcStart --> AdRecover[AD recover within about 10 min]
```
- iSCSI の消費者(k3s-agent-z440、VM 201、hp-z440 の LXC 202)の起動と回復は spec `truenas-storage-consolidation` の「起動の順序」(`iscsi_initiator` role)による。
- AD の FAULTED は受け入れたリスク(research.md の Decision)。
- winbind は DC の VM より先に起動する。DC に届くようになった後も SID から uid への変換だけが失敗し続け、AD のアカウントの SMB と SSH のログインが通らないことがある。このとき directoryservices の状態は `HEALTHY` のままなので、状態の表示では検知できない。`truenas_cronjob.winbind_idmap_recover` が毎分 `FICKLEDEV\domain users` の変換を確かめ、DC に届くのに変換が失敗するときだけ winbind を再起動する。

### メールの認証と配送
- submission(VPS): Postfix → Dovecot の `passdb ldap` が `mail-ldap-search` で `(&(objectClass=user)(|(sAMAccountName=%{user})(mail=%{user}))(uidNumber=*))` を検索し、見つかった DN と利用者のパスワードで bind する。
- 宛先の照合(VPS): Postfix が `(&(objectClass=user)(mail=%s)(uidNumber=*))` で検索する。
- IMAP・LMTP(k3s): `passdb ldap` は VPS と同じ方式(ログイン名はアカウント名とメールアドレスのどちらでもよい)。`userdb ldap` は `sAMAccountName` と `mail` のどちらでも引き、`sAMAccountName` の小文字を利用者名と home にする。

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
| 4.1 | AD 参加 | TrueNasDirectory, NameResolution | `truenas_directoryservices`、OPNsense の Query Forwarding | 起動の順序 |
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

## Components and Interfaces

| Component | Domain/Layer | Intent | Req Coverage | Key Dependencies | Contracts |
|-----------|--------------|--------|--------------|------------------|-----------|
| TrueNasHost | Gen10 / Terraform | 既存の TrueNAS の宣言に `br0`・DC の VM・SMB のサービスを足す | 6.1, 6.2, 8.1, 8.4 | spec `truenas-storage-consolidation` (P0) | State |
| SambaAdDc | DC の VM / Ansible | ドメイン、方針、サービスアカウント、TLS、退避 | 1.1, 5.5, 6.1, 8.1, 8.3, 8.4 | TrueNasHost (P0), Cloudflare DNS-01 (P0), PBS (P1) | State, Batch |
| TrueNasDirectory | Terraform | AD 参加、idmap、SSH、SMB の認証 | 1.2, 1.3, 2.1〜2.3, 3.1, 3.2, 4.1 | SambaAdDc (P0) | State |
| NasShares | Terraform / gitops / Ansible | NAS の dataset・共有、データの移行、参照先の切り替え | 1.3, 7.1〜7.4 | TrueNasDirectory (P0), spec `truenas-storage-consolidation` (P0) | Batch |
| MailAuth | Ansible / gitops | メールの認証と宛先解決 | 1.2〜1.4, 5.1〜5.5 | SambaAdDc (P0), NameResolution (P0) | — |
| NameResolution | gitops / Ansible | `dc1.ad.fickledev.com` の解決 | 4.1, 5.1 | OPNsense (P0) | — |
| Nas201Removal | 全リポジトリ | VM 201 とその宣言の撤去 | 1.4, 7.5 | NasShares (P0) | — |

### Gen10

#### TrueNasHost(`terraform-truenas/`)

| Field | Detail |
|-------|--------|
| Intent | spec `truenas-storage-consolidation` の `terraform-truenas/` に、`br0`・DC の VM・SMB のサービスを足して宣言どおりに保つ |
| Requirements | 6.1, 6.2, 8.1, 8.4 |

**Responsibilities & Constraints**
- 前提: TrueNAS の導入、`enp2s0f0`・`enp2s0f1` のアドレス、SSH・NFS・iSCSI のサービス、`zfs-pool` の import と宣言は spec `truenas-storage-consolidation` が行う(同 spec のタスク 1.1、2.2、2.3、4.5)。管理 UI はローカルの `truenas_admin` で使う。
- アドレス(決定 D-5): TrueNAS は `192.168.1.10/24`、ゲートウェイと DNS は `192.168.1.1`。ユーザーの決定で、発言は「proxmoxノードではないので10か20など別の場所にして」。Proxmox ノードの連番(hp-z440 `.2`、n100 `.3`、akishima `.4`)とは別の範囲に置き、空いている `.10` を使う。DC の VM は `192.168.1.20`(決定 D-5。ユーザーの発言は「20の方がnasの物理ホストときれいに分かれていると思うのですが」。TrueNAS の VM は Proxmox のゲストでも LXC でもないので、Proxmox のゲスト用の 200 番台に入れず、TrueNAS 本体の `.10` と分ける)。`192.168.1.0/24` に DHCP の範囲と静的割り当ては無い。
- 172.16 側(決定 Q-17): `enp2s0f1`(`172.16.0.10/24`、MTU 9000、既定経路なし)は spec `truenas-storage-consolidation` が宣言し、本 spec は変えない。本 spec の NFS の共有は `172.16.0.10` で出し、利用者(k3s-agent-z440 の `172.16.0.152`、移行中の nas の `172.16.0.201`)の 172.16 側のアドレスで許可する。DC の VM と AD・SMB・SSH・管理 UI は `192.168.1.0/24`(`br0`)に置く。
  - SMB と SSH の利用者は `192.168.1.0/24` と `192.168.20.0/24` にいる。OPNsense の既存の規則(2026-12-10 に `pfctl -sr` で実測)は、`vlan0.1.30`(192.168.20.0/24)から `vlan0.1.10` のネットワーク(192.168.1.0/24)へプロトコルを限らず pass で、名前解決は OPNsense 自身(53 番)に向かい Query Forwarding が効く。OPNsense の変更は要らない
- `br0`(既存の `network.tf` の変更): 既存の `truenas_network_interface.lan`(`enp2s0f0` に `192.168.1.10/24` を直接置く)から alias を外し、`enp2s0f0` を収めるブリッジ `br0` の `truenas_network_interface` を足して `192.168.1.10/24` を置く。spec `truenas-storage-consolidation` はブリッジを作らず、この書き換えを本 spec のものとしている(同 spec の Revalidation Triggers)。DC の VM の NIC を `br0` に付ける(macvlan ではホストから VM に届かない)。`truenas_network_interface.storage` と `truenas_network_config` は変えない。
  - 初回の作り方: provider 1.9.3 は `truenas_network_interface` のリソースごとに `interface.commit`(`rollback = true`、`checkin_timeout = 60`)と、同じ WebSocket での `interface.checkin` を呼ぶ(`internal/resources/network_interface/resource.go` の `commitAndCheckin`)。`lan` から alias を外す適用は `192.168.1.10` を一時的に失って checkin が届かず自動で戻り、`br0` を先に作る適用は middleware が同じネットワークの重複として拒否する(`TS-25.10.8` の `plugins/network.py` の `__validate_aliases`)。`depends_on` で順序を付けても成立しない。そこで初回だけ TrueNAS の UI で、`enp2s0f0` の alias の削除と `br0`(members `enp2s0f0`、`192.168.1.10/24`)の作成を 1 回の変更として Test Changes → Save で確定し(手作業 1)、`terraform import truenas_network_interface.br0 br0` で取り込む。`lan` は `aliases = []` に変える。以降は 2 回目の plan で差分が出ないことを確かめる。
- zvol と dataset: DC の zvol `zfs-pool/vm/samba-ad` と NAS の dataset は、spec `truenas-storage-consolidation` が import した `zfs-pool` に作る。`force_destroy` は false のまま。
- DC の VM: 2 vCPU、メモリ 1536 MiB(決定 D-4)、ディスクは zvol `zfs-pool/vm/samba-ad`(32G、VirtIO)、NIC は `br0`(VirtIO)、`autostart = true`。OS(Debian 13)は netinst の ISO からの手作業の導入で、以降は Ansible が構成する。
- メモリの予算: 8 GB から DC の 1536 MiB を除いた分を TrueNAS 本体・winbind・ARC が使う。公式の目安(基本 8 GB、ディレクトリサービス +2 GB、VM の分)を下回ることは受け入れる前提で設計する(research.md)。起動時の自動起動は overcommit なしで、空きが足りないと DC が起動しない。起動直後の ARC は小さいので通常は起動できる。
- サービス: SMB の `truenas_service` を `services.tf` に足す(SSH・NFS・iSCSI は spec `truenas-storage-consolidation` が有効にしてある)。

**Dependencies**
- External: `truenas/truenas` 1.9.3(P0)。API キーは `TF_VAR_truenas_api_key`
- Outbound: spec `truenas-storage-consolidation` の `terraform-truenas/` と `zfs-pool`(P0)

**Contracts**: State [x]

##### State Management
- **State model**: HCP ワークスペース `truenas`。パスワード系の属性は write-only で state に戻らない。
- **Consistency**: 2 回目の plan で差分が出ないことを確かめる。初回の import の直後は write-only の属性を再設定する差分が出るので、その apply の後の plan で確かめる。

**Implementation Notes**
- 初回の構築の順序(README に書く): spec `truenas-storage-consolidation` のタスク 4.5(`zfs-pool` の import と宣言)の後に、`br0`(手作業 1 と import)→ DC の VM → Ansible の `samba_ad_dc` → AD 参加(`directory.tf`)。AD 参加は DC が無いと失敗するので、初回だけ `-target` で前段を先に適用する。日常の適用は 1 回の `terraform apply`。
- Gen10 の CPU は AMD Opteron X3216(2 コア)、メモリは 7.4GiB で、`vm/supports_virtualization` は true(2026-12-10 に TrueNAS の API で実測)。
- Risks: DC の 2 vCPU は物理コア数と同じで、TrueNAS 本体と CPU を取り合う。

#### TrueNasDirectory(`terraform-truenas/directory.tf`・`services.tf`)

| Field | Detail |
|-------|--------|
| Intent | TrueNAS を AD に参加させ、AD の利用者で SMB と SSH を受ける |
| Requirements | 1.2, 1.3, 2.1, 2.2, 2.3, 3.1, 3.2, 4.1 |

**Responsibilities & Constraints**
- `truenas_directoryservices`: `service_type = ACTIVEDIRECTORY`、`domain = AD.FICKLEDEV.COM`(middleware が大文字に正規化して返すので、小文字で書くと provider が不整合エラーになる)、`hostname = truenas`、`credential` は `KERBEROS_USER` の `Administrator` と `TF_VAR_samba_ad_admin_password`(write-only)。一般のアカウントでの参加は Samba の DC が拒否する(research.md の実験)。
- `enable_dns_updates = false`: 既定は true で、TrueNAS は内部用以外のすべての NIC のアドレス(`172.16.0.10` も)を AD の DNS に登録する。172.16 に届かない利用者が `truenas.ad.fickledev.com` を引くと 172.16 側のアドレスが返り、SMB・SSH が名前で失敗するため止める。根拠: middleware `TS-25.10.8` の `api/v25_10_0/directory_services.py` L507、`plugins/directoryservices_/connection.py` L132-163、`plugins/network.py` L1747-1830。代わりに A レコードを `samba_ad_dc` role が宣言する(SambaAdDc)
- idmap: `idmap_domain` は `name = FICKLEDEV`、`idmap_backend = AD`、`schema_mode = RFC2307`、`unix_primary_group = true`、`unix_nss_info = false`、範囲 `10000`〜`99999`。`builtin` は既定。範囲は `Domain Users` の `gidNumber = 10000` と利用者の `uidNumber`(`10001` 以降)を含み、TrueNAS のローカルの NFS の写像先(`nextcloud-nfs` の uid `994`、gid `992`)と重ならない。幅は 25.10 の idmap が求める 10,000 以上を満たす(research.md)。
- 利用者の印: `idmap_ad` は `uidNumber` の無いアカウントを解決しないので、`Administrator` とサービスアカウントは SMB にも SSH にも入れない。`Domain Users` に `gidNumber = 10000` を付ける(SambaAdDc)。
- SSH(既存の `services.tf` の変更): spec `truenas-storage-consolidation` が宣言した `truenas_ssh_config`(`passwordauth = false`、`kerberosauth = false`)を、`passwordauth = true`、`password_login_groups = ["FICKLEDEV\\domain users"]`(HCL の表記。`use_default_domain` は既定の false のまま。winbind は `DOMAIN\name` で名前を小文字で返し、sshd の `Match Group` は大文字小文字を区別するので、この表記に一致させる。根拠: middleware `TS-25.10.8` の `api/v25_10_0/directory_services.py` L272、`plugins/smb_/util_smbconf.py` L561、`etc_files/local/ssh/sshd_config.mako` L108-109、Samba `winbindd_util.c` L1698)に変える。`kerberosauth = false` は変えない。ホームは `/var/empty`、シェルは `/bin/sh`(`unix_nss_info = false` のため)。AD の利用者は公開鍵を使わない。ローカルの `truenas_admin` は公開鍵だけ。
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
- パスワードの方針: `samba-tool domain passwordsettings set --max-pwd-age=0`。それ以外(複雑性、最短長 7、履歴 24、ロックアウトなし)は Samba の既定。複雑性は英大文字・英小文字・数字・記号のうち 3 種以上を求め、満たさない値は `samba-tool user create`・`setpassword` が拒否する。新設の `TF_VAR_samba_ad_admin_password` と `MAIL_AD_SEARCH_PASSWORD` は英大文字・英小文字・数字で生成する(記号は docker-mailserver の `ldap.sh` が sed で設定へ埋め込むので使わない)。既存の `NEXTCLOUD_MAIL_SMTP_PASSWORD` と `MAIL_MASTER_PASSWORD` が複雑性を満たさない場合は、同じ生成規則で値を作り直して Infisical を更新する(`apps/nextcloud` は Infisical から読むので追従する)。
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
- External: Debian 13 のパッケージ `samba`、`winbind`、`krb5-user`、`smbclient`、`ldb-tools`、`bind9-dnsutils`(`nsupdate`)、`certbot`、`python3-certbot-dns-cloudflare`(P0)、Proxmox の client リポジトリの `proxmox-backup-client`(P1)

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

### NAS

#### NasShares

| Field | Detail |
|-------|--------|
| Intent | 現 NAS の共有を TrueNAS の dataset に移し、Nextcloud の参照先を切り替える |
| Requirements | 1.3, 7.1, 7.2, 7.3, 7.4 |

**Responsibilities & Constraints**
- 前提: spec `truenas-storage-consolidation` のタスク 4.6 で、VM 201 が iSCSI の target `nas-data` で `/srv/nas-data` をマウントしていること。
- dataset: 親の `zfs-pool/nas` と `zfs-pool/nas/smb` を宣言する。`zfs-pool` のルートは `acltype=off`(research.md)なので、継承のままでは NFSv4 の ACL を付けられない。`zfs-pool/nas/smb` は `share_type = "MULTIPROTOCOL"` にして `acltype = NFSV4`、`aclmode = PASSTHROUGH` を得る(middleware `TS-25.10.8` の `plugins/pool_/dataset.py` L284-288 は NFSv4 と `DISCARD` の組み合わせを拒否し、L440-449 で `SMB` は `RESTRICTED`、`MULTIPROTOCOL` は `PASSTHROUGH` になる。`RESTRICTED` では継承 ACL の付いたファイルへの chmod が拒否される)。
- ACL: 下の `smb` の ACL を `truenas_filesystem_acl` で宣言する。`FICKLEDEV\domain users` を解決できるのは AD 参加の後なので、`truenas_directoryservices` への `depends_on` を付ける。
- `smb` の共有:
  - SMB 共有 `smb`(AD の利用者が使う)。ACL は `owner@`、`FICKLEDEV\domain users`、NFS の写像先のローカルのユーザー `nextcloud-nfs` のそれぞれに modify、いずれも継承。`owner@` が無いと最上位のモードが `000` になり、モードで権限を判定する Nextcloud の外部ストレージが読み取り不可と記録する。今の `force user` の代わりに ACL で、SMB の利用者と Nextcloud の両方が読み書きできるようにする
  - NFS の共有(`172.16.0.152` だけ、Mapall `nextcloud-nfs`。今の `all_squash` と `anonuid=994`・`anongid=992` に揃える)
  - 同じ dataset を SMB と NFS で出す SMB 共有は `purpose = "MULTIPROTOCOL_SHARE"` にする。`purpose` を指定するなら `options` も必須(middleware `TS-25.10.8` の `api/v25_10_0/smb.py` L507-530、L651-663、`plugins/smb_/util_smbconf.py` L195-200)
- NFS の写像先のローカルのユーザー・グループ(`nextcloud-nfs` 994/992)は、ファイルの所有者の番号を合わせるためだけにあり、ログインも SMB の認証もしない(1.3)。uid `994` と gid `992` は TrueNAS で未使用(2026-12-10 に API で実測)で、`nextcloud-nfs` を作れる。
- 移行用の一時の NFS の共有: 本来の共有は `172.16.0.201` を許可していない(`172.16.0.152` だけ)ので、移行の間だけ `zfs-pool/nas/smb` の path に、`172.16.0.201` だけを許可する共有(Maproot `root`)を `shares.tf` に宣言する。rsync は `-rltog --numeric-ids` で所有者の番号を保ち、パーミッション(`-p`)は写さない(dataset の継承 ACL を保つため)。移行の突き合わせが一致した後、VM 201 の撤去の前に、この共有を宣言から外して適用する。同じ path への 2 つ目の NFS 共有は、hosts / networks が重ならなければ作れる(middleware `TS-25.10.8` の `plugins/nfs.py` L796-、L902-)。`172.16.0.152` と `172.16.0.201` は重ならないので作れる
- 移行(7.1〜7.3): VM 201 が iSCSI で `/srv/nas-data` を持った状態で、rsync で TrueNAS の dataset へ写す(VM 201 から TrueNAS の一時の NFS の共有へ。最終の差分は Nextcloud を保守モードにして写す)。移行の前後で、各共有のファイルの件数(`find -type f | wc -l`)と合計サイズ(`du -sb`)を突き合わせ、spec の記録に残す。差異があれば切り替えと撤去をしない。
- 切り替え(7.4): `gitops/apps/nextcloud/deployment.yaml` の NFS を `server: 172.16.0.10`、`path: /mnt/zfs-pool/nas/smb` に変える。

**Contracts**: Batch [x]

##### Batch / Job Contract
- Trigger: spec `truenas-storage-consolidation` の `sdc` の移設(同 spec のタスク 4.6)と AD 参加の後の 1 回
- Input / validation: 件数と合計サイズの一致
- Idempotency & recovery: rsync は再実行できる。一時の NFS の共有は一致の確認の後に外す。切り戻しは参照先を VM 201 に戻すこと(VM 201 の撤去の前に限る)

#### Nas201Removal
要約のみ記載する。
- 7.4 の後に、移行用の一時の NFS の共有が外れていることを確かめ、VM 201 を止め、Terraform の `locals.tf` の `nas`、インベントリ(`iscsi_initiators` グループの `nas` を含む)、`nas.yml`、`site.yml` の import、`host_vars/nas/`、`ansible/roles/nas/`(同期ジョブ一式)、`scripts/test_nas_smb_sync.py`、CI の ruff の対象、`pbs_backup_targets` の `nas`、Beszel の `nas`、`vault.yml.example` の `nas` 専用の変数を消し、`terraform apply` で VM 201 を削除する。
- 旧 NAS のデータの zvol `zfs-pool/vm-201-disk-0`(`storage.tf`)と iSCSI の target `nas-data` と extent(`iscsi.tf`)は、spec `truenas-storage-consolidation` が宣言したもので、VM 201 の削除の後に宣言から外して消す。
- spec `truenas-storage-consolidation` のタスク 4.3 で hp-z440 の `local-lvm` に作った一時 LV のうち NAS の分(同 spec のタスク 4.7 が本 spec の NAS の移行まで残すもの)は、NAS の dataset の退避が別に用意されるまで残す。
- `kanidm_unixd` role と `terraform-kanidm/nas.tf` は残す(spec `keycloak-oidc` が消す)。

### メール

#### MailAuth
要約のみ記載する。設定の値は research.md の実験で確かめたもの。

- **VPS(docker-mailserver)**:
  - `LDAP_SERVER_HOST=ldaps://dc1.ad.fickledev.com`、`LDAP_SEARCH_BASE=OU=People,DC=ad,DC=fickledev,DC=com`、`LDAP_BIND_DN=CN=mail-ldap-search,CN=Users,DC=ad,DC=fickledev,DC=com`、`LDAP_BIND_PW` は `MAIL_AD_SEARCH_PASSWORD`
  - `LDAP_QUERY_FILTER_USER=(&(objectClass=user)(mail=%s)(uidNumber=*))`。エイリアスとグループは `(&(objectClass=group)(mail=%s))`
  - `DOVECOT_PASSDB_LDAP_FILTER=(&(objectClass=user)(|(sAMAccountName=%{user})(mail=%{user}))(uidNumber=*))`
  - `dovecot.cf`: 既定の `passdb ldap` に `bind = yes` と `username_filter = !{{ mailserver_noreply_address }}` を足し、`fields` の `user = %{ldap:sAMAccountName}` と `password = %{ldap:userPassword | default}` を上書きする。`userdb static` は変えない
  - `noreply`(5.5): passwd-file の `passdb noreply` を `passdb noreply-ldap { driver = ldap; ldap_base = CN=Users,DC=ad,DC=fickledev,DC=com; username_filter = {{ mailserver_noreply_address }}; passdb_ldap_bind = yes; passdb_ldap_filter = (&(objectClass=user)(sAMAccountName=%{user | username})); result_failure = return-fail }` に置き換える
  - 既定の `passdb ldap` の否定の `username_filter` は必須(無いと `noreply` の成功で fail2ban の失敗行が出る)
  - master user `mailmaster`(5.5): `passdb master-static` と `import_environment` を、k3s と同じ `passdb master-ldap` に置き換え、compose の `MASTER_PASSWORD` を削る
  - fail2ban: `fail2ban-jail.cf`(`[postfix]`・`mode = normal`)を `tasks/main.yml` の設定ファイルの loop に足し、SASL 認証の失敗を dovecot jail だけが数えるようにする。内容が変わった回は既存の `--force-recreate` の分岐でコンテナを作り直す(`docker restart` では反映されない)
  - 撤去: `user-patches.sh` とその配置、`noreply.passwd` の配置と bind mount、`mailserver_noreply_salt`、`mailserver_dovecot_gid`、`mailserver_master_password`
  - `ldap.conf`(システムの CA バンドル、`TLS_REQCERT demand`)は中身を変えない
- **k3s(`mailbox` の Dovecot)**:
  - グローバルに `ldap_uris = ldaps://dc1.ad.fickledev.com` と `ldap_base`(上と同じ)を置く。`userdb ldap` も同じ接続先を使うため、passdb のブロックの中には置かない
  - `passdb ldap`: `bind = yes`、`passdb_ldap_filter` は VPS と同じ
  - `userdb ldap`: `userdb_ldap_filter = (&(objectClass=user)(uidNumber=*)(|(sAMAccountName=%{user | username})(mail=%{user})))`、`fields { user = %{ldap:sAMAccountName | lower}; uid = vmail; gid = vmail; home = /srv/vmail/%{ldap:sAMAccountName | lower} }`。`userdb static` を置き換える
  - 検索用の資格情報(`ldap_auth_dn`・`ldap_auth_dn_password`、グローバル)は、`InfisicalStaticSecret` のテンプレートで描画した設定ファイルとして `conf.d` へ projected volume で置く
  - `mailmaster`: `passdb master_static` と `import_environment`、Deployment の `MASTER_PASSWORD` と `infisical-mailbox-master-secret.yaml` を削り、`passdb master-ldap { driver = ldap; ldap_base = CN=Users,DC=ad,DC=fickledev,DC=com; master = yes; username_filter = mailmaster; passdb_ldap_bind = yes; passdb_ldap_filter = (&(objectClass=user)(sAMAccountName=%{user})); result_success = continue }` に置き換える。`auth_master_user_separator = *` は変えない。`passdb static { password = {CRYPT}* }` は残す
  - メールボックスの home は今と同じ `/srv/vmail/<アカウント名の小文字>`
- 切り替えの前提: 利用者 `tochi` が AD にあり、`mail` が `tochi@fickledev.com`、`uidNumber` があること。

### 名前解決

#### NameResolution
`dc1.ad.fickledev.com` は、OPNsense の `ad.fickledev.com` の Query Forwarding(`opnsense_unbound_forwards`)が無い経路では公開 DNS のワイルドカードに解決される。DC の名前を経路に依らず固定できるものは固定する。

| クライアント | リゾルバ | 対処 |
|--------------|----------|------|
| TrueNAS | `192.168.1.1` | OPNsense の Query Forwarding に依る(AD 参加は SRV レコードも引くので、固定では足りない) |
| k3s の Pod(`mailbox` の Dovecot) | CoreDNS → `192.168.1.1` | `apps/coredns-custom/configmap.yaml` に `samba-ad.server`(`dc1.ad.fickledev.com:53 { hosts { 192.168.1.20 dc1.ad.fickledev.com; fallthrough }; forward . /etc/resolv.conf }`)を足す。既存の `mailbox.server` は spec `keycloak-oidc` が消す |
| VPS のホスト | `/etc/hosts` → tailscale DNS | `vps_proxy_static_dns_overrides` に `dc1.ad.fickledev.com` → `192.168.1.20` を足す |
| VPS の docker-mailserver のコンテナ | `100.100.100.100` | 固定しない(Dovecot が `/etc/hosts` を見ない)。OPNsense の Query Forwarding に依る |

- OPNsense の Query Forwarding は Unbound の type forward で、`ansible/inventory/group_vars/opnsense/main.yml` の `opnsense_unbound_forwards` に宣言し、`playbooks/opnsense.yml` の `stage_unbound` が適用する。25.7 以降のテンプレートが `domain-insecure` と `private-domain` を自動で出す。2026-12-10 に OPNsense は 26.7.11 に更新されており、実機の 26.7.11 のテンプレート `/usr/local/opnsense/service/templates/OPNsense/Unbound/core/private_domains.conf` L1-22 で、type `forward` の有効なドメインに `domain-insecure` が、`system.webgui.nodnsrebindcheck` が無ければ `private-domain` も出ることを確かめた(実機の `config.xml` にこの設定は無い)。
- 検知は Monitoring の `samba-ad-dns`。

## Data Models

### Domain Model
- **利用者**(Samba AD の `OU=People` の user): `sAMAccountName`(小文字)、`givenName`、`sn`、`mail`(`<アカウント名>@fickledev.com`)、`uidNumber`(利用者の印、`10001` 以降)、パスワード。主グループは `Domain Users`(`gidNumber = 10000`)。`givenName` と `sn` は spec `keycloak-oidc` の Keycloak が要るので、作成の手順で必須にする。
- **サービスアカウント**: `mail-ldap-search`、`noreply`、`mailmaster`。`Administrator` を含め、`uidNumber` と `mail` を持たない。
- **NFS の写像先**(TrueNAS のローカル): `nextcloud-nfs`(994/992)。認証に使わない。
- 不変条件: パスワードは Samba AD にしか無い。`uidNumber` を持つアカウントだけが、TrueNAS とメールで利用者として扱われる。AD の `uidNumber` は idmap の範囲 `10000`〜`99999` に収める。

### Data Contracts & Integration

| Infisical のキー | 消費者 | 用途 |
|------------------|--------|------|
| `TF_VAR_truenas_api_key`(spec `truenas-storage-consolidation` が登録) | `terraform-truenas` | TrueNAS の API キー(`truenas_admin`) |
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
- NAS の移行は、件数と合計サイズの突き合わせが一致するまで、元のデータ(VM 201、zvol `zfs-pool/vm-201-disk-0`、一時 LV の NAS の分)を消さない。

### Error Categories and Responses
- **DC に到達できない**: SMB・SSH(AD の利用者)とメールの認証が失敗する。`noreply` と `mailmaster` も AD で認証するので、Nextcloud の通知メールは失われ、Nextcloud Mail の送信は Outbox に残る(research.md「DC の停止中の Nextcloud のメール」)。fail2ban は postfix jail の SASL 認証失敗の群を外してあるので、正しいパスワードでの再試行で送信元が BAN されない。ローカルの `truenas_admin` の SSH と管理 UI は使える。
- **TrueNAS の起動時に DC が未起動**: AD が FAULTED になり、最大約 10 分で自動回復する見込み(未実測、受け入れたリスク)。
- **DC の VM の自動起動のメモリ不足**: ENOMEM で起動しない。TrueNAS のアラートで知らせ、手で `vm.start` する。
- **属性の欠け**: `uidNumber` が無い → どこにも入れない。`mail` が無い → メールの宛先にならない。

### Monitoring
- Gatus: `samba-ad-dns`(`192.168.10.1` に `dc1.ad.fickledev.com` の A を問い合わせ、`[DNS_RCODE] == NOERROR` と `[BODY] == 192.168.1.20`)を足す。ワイルドカードに吸われた応答は `[BODY]` で失敗する。
- Beszel: `samba-ad` を足し、`nas` を消す。
- TrueNAS のアラートの送り先(既存の Discord の webhook)は spec `truenas-storage-consolidation` が宣言する(同 spec のタスク 2.4)。VM の起動の失敗と AD の状態のアラートも同じ送り先に届く。
- certbot と DC の退避の失敗は `notify-failure@`。

## Testing Strategy

### Integration Tests(実機、適用後)
利用者の資格情報が要る項目は、実装者が検証用の利用者 `idtest` で行う(作成と削除は本番の変更なので、実施の前に承認を取る)。

- 最初に: AD の利用者が TrueNAS に SSH でパスワードでログインでき、誤ったパスワードとサービスアカウントが拒否されること(3.1)。成立しなければ止めて報告する
- TrueNAS の `getent passwd` が `uidNumber` を持つ利用者だけを返し(`wbinfo -u` は idmap を通さず DC の全アカウントを列挙するので判定に使わない)、`kanidm_unixd` が無いこと(3.2)
- SMB 共有に AD の利用者で接続でき、誤ったパスワードが拒否されること。TrueNAS に利用者の SMB 用の資格情報が無いこと(2.1〜2.3)
- SMB の利用者が書いたファイルを Nextcloud の `/mnt/smb` から読み書きでき、その逆もできること(7.4)
- IMAP(993)・submission(465)が同じアカウントとパスワードで通り、誤ったパスワードが拒否されること(5.1、5.2)。宛先のメールが同じ利用者のメールボックスに届くこと(5.3)
- 利用者を `OU=People`、`noreply`・`mailmaster` を `CN=Users` に置いた状態で、`noreply@fickledev.com` が AD のパスワードで送信でき、`<利用者>*mailmaster` で IMAP と submission に入れ、`mailmaster`・`noreply` 単独では IMAP に入れないこと。`noreply` の成功で fail2ban の失敗行が出ないこと(5.5)
- DC の停止中に、正しいパスワードの再試行で BAN されないこと。誤パスワードは dovecot jail が 6 回目で BAN すること
- NAS の移行の件数と合計サイズの記録(7.2)
- DC の退避が PBS に現れ、`samba-tool domain backup restore` で別の場所に展開できること
- `terraform-truenas` の 2 回目の plan で差分が 0、`samba_ad_dc.yml`・`vps.yml`・`mailserver.yml` の 2 回目で changed が 0(8.4)
- Gen10 の再起動で、DC が自動起動し、AD が回復すること

### Static Checks(CI)
- `terraform validate`(`terraform-truenas/` は matrix に追加済み)、`ansible-lint`(新しい role と変更した role)、`pytest scripts/`

## Security Considerations
- TrueNAS の API キーは全権を持つ。Infisical と HCP の実行環境だけに置く。
- NFS の共有は `172.16.0.10` で出し、172.16 の利用者のアドレス(`172.16.0.152`、移行の間だけ `172.16.0.201`)だけに許可する。
- DC の LDAP は simple bind に TLS を要求する(Samba の既定)。メールのクライアントは `ldaps://` と証明書の検証を使う。
- 利用者の印が属性 1 つなので、`uidNumber` を付けるのは利用者だけにする。
- `Administrator` のパスワードは TrueNAS の AD 参加にも使う。TrueNAS は write-only の属性として受け、state に残さない。

## Migration Strategy

```mermaid
graph TD
    TSC45[truenas-storage-consolidation 4.5] --> P1[1 br0 DC VM and OPNsense forward]
    P1 --> P2[2 Human account in AD]
    TSC5[truenas-storage-consolidation 5] --> P3
    P2 --> P3[3 TrueNAS AD join SMB SSH]
    P2 --> P4[4 Switch mail]
    TSC46[truenas-storage-consolidation 4.6] --> P5
    P3 --> P5[5 NAS data move and switch]
    P5 --> P6[6 Remove VM 201]
```
- 1 の前提は、spec `truenas-storage-consolidation` のタスク 4.5(`zfs-pool` の import と宣言)の完了。DC の VM の zvol を `zfs-pool` に置くため。
- 3 の前提は、spec `truenas-storage-consolidation` のタスク 5(PBS のデータストアの移行、5.1〜5.4)の完了と、DC の退避が PBS に現れ `samba-tool domain backup restore` で展開できたこと(Testing Strategy の同じ項目)。根拠: 3 以降は SMB と SSH の認証が DC に依存し、6 の後は AD 以外の経路が残らない。退避の無い間に DC を失うとドメインの作り直しになる。
- 5 の前提は、spec `truenas-storage-consolidation` のタスク 4.6(VM 201 が iSCSI の `nas-data` で `/srv/nas-data` をマウントしていること)の完了。
- 3・4 は互いに依存しない。
- 切り戻し: 4 は変更の revert で Kanidm に戻る。5 は VM 201 の撤去の前なら参照先を戻せる。

## 手作業(Git 外の操作)
1. TrueNAS の UI で、`enp2s0f0` の alias の削除と `br0`(members `enp2s0f0`、`192.168.1.10/24`)の作成を 1 回の変更として Test Changes → Save で確定する。その後 `terraform import truenas_network_interface.br0 br0`。
2. Infisical の `prod` に、Data Contracts の新設のキーを登録する。
3. DC の VM に Debian 13 を netinst の ISO から入れる(TrueNAS の VM の表示から)。
4. 利用者の作成: DC 上で `samba-tool user create <name> --userou=OU=People --given-name --surname --mail-address=<name>@fickledev.com --uid-number=<10001 以降の未使用の値> --gid-number=10000` を実行し、利用者自身がパスワードを設定する。
5. 統合テストの `idtest` の作成と削除(本番の変更なので、実施の前に承認を取る)。削除では AD のアカウントと `IDTEST_PASSWORD` に加え、k3s の Dovecot に残るメールボックス `/srv/vmail/idtest` も消す。

## 決定
ユーザーが 2026-12-10 に推奨案で承認したもの:
- D-3: DC の退避は `samba-tool domain backup offline` を PBS へ送る
- D-4: DC の VM のメモリは 1536 MiB
- D-6: TrueNAS 自身の構成は Terraform と Infisical から作り直す前提とし、標準の日次の設定 DB の保存以上の退避を足さない

ユーザーが 2026-12-10 に決めたもの:
- D-5: TrueNAS は `192.168.1.10`。発言は「proxmoxノードではないので10か20など別の場所にして」。Proxmox ノードの連番(`.2`〜、`.4` は akishima)とは別の範囲に置く。`.10` は n100 が `.3` へ移って空いた(origin/main の `9a2659d`)。空きは 2026-12-10 に、hp-z440 からの ping(応答なし)と ARP(FAILED)、OPNsense の ARP 表(記載なし)と DHCP の設定(`192.168.1.0/24` に範囲も静的割り当ても無い)、OPNsense の `config.xml`・hp-z440 と n100 の `/etc/hosts`・`corosync.conf`・`storage.cfg`・`/etc/network/interfaces`・両リポジトリの稼働中の構成に記載が無いことで確かめた
- D-5: DC の VM は `192.168.1.20`。発言は「20の方がnasの物理ホストときれいに分かれていると思うのですが」(その前に「proxmoxのゲストでもないしLXCでもないのでは？」)。空きは 2026-12-10 に、作業機と hp-z440 からの ping(応答なし)、hp-z440 の ARP(INCOMPLETE)、OPNsense の ARP 表(記載なし)、リポジトリ(記載なし)で確かめた
- Q-17: iSCSI と NFS の通信は TrueNAS の 172.16 側(`172.16.0.10`)に通す。DC の VM と AD・SMB・SSH は 192.168.1.0/24 のまま。発言は「a」

`sdc`・`sdb`・PBS に関わる決定(D-1、D-2、Q-12、Q-13、Q-14、Q-18)は spec `truenas-storage-consolidation` の設計に記録する。

設計レビューの指摘を受けて直したもの(ユーザーの発言ではない):
- R3-1: 3 回目の設計レビューの指摘を受け、AD 参加(Migration Strategy の 3)の前提に、PBS のデータストアの移行の完了と DC の退避の復元の確認を置くことを決めた
- R4-1: 4 回目の設計レビューを受け、AD の DNS の自動登録を止めて A レコードを DC で宣言すること、未決の事項を一次情報で確定させたことを決めた
