# Research & Design Decisions

## Summary
- **Feature**: `unified-identity-directory`
- **Discovery Scope**: Complex Integration(Samba AD DC と TrueNAS の構築、NAS とメール基盤の認証の移し替え、HDD の移設と NAS のデータ移行)
- **Key Findings**:
  - TrueNAS 本体は AD DC の機能を持たない。DC は TrueNAS 25.10 の VM(libvirt)に置ける。Gen10 の NIC は 2 つ(2026-12-10 に実測)で、DC の VM をつなぐ LAN 側の `enp2s0f0` では、ホストの IP をブリッジへ移し、VM をブリッジ接続にする。TrueNAS を自身の上の DC に参加させる構成は循環依存で、起動時に AD が一時的に FAULTED になる
  - docker-mailserver v16.0.0 は Samba AD を相手にしても、既定の `auth-ldap.conf.ext` を空にする `user-patches.sh` が要らない。公式の上書き経路 `dovecot.cf`(→ `local.conf`)で、既定の `passdb ldap` に `bind = yes` を足し、`fields` の `user` と `password` の 2 値を上書きすれば、認証が成立し、エラーも出ない
  - 「利用者」と「サービスアカウント」の区別は、グループではなく RFC2307 の `uidNumber` 属性の有無で付けられる。Keycloak の `customUserSearchFilter`、Dovecot / Postfix のフィルタ、NAS の winbind(`idmap_ad`)のすべてで同じ規則が効くことを実験で確かめた
  - TrueNAS CE 25.10.8 は、AD 参加中の SSH を `pam_winbind` で受ける。AD の利用者のパスワードでの SSH は、AD のグループを SSH の `password_login_groups` に入れると許される(middleware のソースで確認、実機では未検証)。Enterprise に限る分岐は SSH には無く、Enterprise に限られるのは Web UI と API へのログイン(`ds_auth`)だけ
  - `zfs-pool` は OpenZFS 2.4 で増えた feature flag がすべて disabled のまま(2026-12-10 実測)なので、OpenZFS 2.3.9 の TrueNAS 25.10.8 で読み書きできる形で import できる。既存の zvol は複製せずに iSCSI の extent にできる。`sdc` 上の zvol は iSCSI、dataset はファイル共有として、各役割の消費者へ TrueNAS から出し直す
  - TrueNAS 25.10 の公式のメモリの目安(基本 8 GB、ディレクトリサービスに +2 GB、VM の分を加算、iSCSI で VM を載せるなら 16 GB 以上)は、Gen10 の 8 GB を上回る。VM の起動時に ARC の上限を下げる仕組みはあるが、起動時の自動起動は overcommit なしで、空きが足りないと DC が起動しない

## Research Log

### 現行構成(コードベース上で確認できる範囲)
- **Context**: 初版は、origin/main より 60 コミット以上古い作業ツリーを前提に書かれていた。改訂では、本リポジトリの origin/main と gitops-apps の `main`(`5cf1feb`)を読み直し、実機の読み取り調査(2026-12-09)の結果を加えた。
- **Sources Consulted**: `terraform-kanidm/*.tf`、`terraform/cloudflare_zero_trust.tf`、`terraform/cloudflare_dns.tf`、`ansible/roles/{mailserver,kanidm_unixd,nas,argocd,console_proxy,vps_proxy}`、`ansible/inventory/{group_vars/console,host_vars/{nas,vps}}`、`gitops-apps/apps/{kanidm,mailbox,oauth2-proxy,nextcloud,hermes-agent,coredns-custom,common,postgres}`
- **Findings**:
  - Kanidm に依存する連携は、OIDC 5 件(argocd、nextcloud、hermes-dashboard、forward-auth、Cloudflare Access 用の `guacamole`)、LDAPS 2 件(VPS の docker-mailserver、k3s の `mailbox` の Dovecot)、POSIX 1 件(NAS の `kanidm_unixd`)。dev-platform 系の 3 クライアントは対象外。
  - k3s の Dovecot は `userdb static` で、メールボックスの位置を `%{user | username | lower}`(宛先アドレスのローカル部またはログイン名)から作っている。アドレスと利用者の対応は「ローカル部 = アカウント名」という運用上の約束に依っている。
  - NAS の SMB は spec `nas-smb-kanidm-auth` の実装済み(NAS に適用済み): `ansible/roles/nas/tasks/smb_kanidm_sync.yml`、`files/nas-smb-sync.py`、`nas-smb-sync` の service と timer(15 分ごと、`OnFailure=notify-failure@%n.service`。そのために `nas.yml` が `systemd_failure_notify` を置く)、`terraform-kanidm/nas.tf` の `nas_smb_sync`(`idm_radius_servers` 所属)、Infisical の `NAS_SMB_SYNC_KANIDM_TOKEN`、`vault.yml.example` の `vault_nas_smb_sync_kanidm_token`、CI の ruff の対象と `scripts/test_nas_smb_sync.py`。`smb.conf` は `force user` / `force group = nextcloud` で `valid users` を持たない。tdbsam の登録は `nextcloud` と `tochi`(同期ジョブが登録)。NFS は `all_squash` で同じ `nextcloud` に潰す。
  - Cloudflare の `*.fickledev.com` はトンネル経由で Traefik へ向いているが、このワイルドカードは dev-platform のワークスペース用として宣言されている。
- **Implications**(続く「実機の読み取り調査」も参照): メールのアドレス解決は Samba AD の `mail` 属性で引くようにして、ローカル部の約束に依らない形にする。

### 実機の読み取り調査(2026-12-09)
- **Context**: 初版の前提を実機で確かめた。稼働中の構成を読んだだけで、変更はしていない。
- **Findings**:
  - NAS: Kanidm の人間の利用者のファイル・ホームは無い。ローカル管理者 `tochi`(uid 1001、`sudo` 所属、Ansible の接続ユーザー)があり、AD に作る `tochi` と同名になる。`nextcloud` の SMB 資格情報の消費者は無い(k3s の Nextcloud は NFS 経由で SMB を使わない。`smbstatus` は 0 件)。
  - 名前解決(`192.168.1.1` への問い合わせ): `ldaps.kanidm.fickledev.com` → `192.168.1.151`(host override)。`ad.fickledev.com` の Query Forwarding は未設定で、`dc1.ad.fickledev.com` は公開 DNS の `*.fickledev.com` ワイルドカード(Cloudflare)に解決される。k3s の 3 ノードと NAS は `192.168.1.1` を参照する。53 番は AdGuard Home(upstream は `127.0.0.1:5353` だけ、rewrites と user_rules は空)、OPNsense の Unbound は 5353(再帰、転送なし、DNSSEC 有効)。CoreDNS の `coredns-custom` が `mailbox` のために `ldaps.kanidm.fickledev.com` を kanidm の Service に固定している。VPS は tailscale の DNS(`100.100.100.100`、Resolver `192.168.1.1`)と `/etc/hosts` の固定を使う。
- **Implications**:
  - NAS の同期ジョブ一式は Kanidm のためだけにある構成である。現 NAS(VM 201)はこの同期ジョブと `kanidm_unixd` で Kanidm に依存しているので、Kanidm の撤去(spec `keycloak-oidc`)は、本 spec で NAS を TrueNAS へ移して VM 201 を撤去した後になる。
  - ワイルドカードがあるため、OPNsense の転送を通らない経路では DC の名前が誤って解決される。CoreDNS と VPS の `/etc/hosts` で固定し、Gatus は応答の値で判定する。

### TrueNAS Community Edition 25.10 と Samba AD DC の置き場
- **Context**: 要件 4・6。Proxmox クラスタには新しい VM を置く余裕が無い。DC を Gen10 の TrueNAS Community Edition 25.10.8 "Goldeye" の上で動かせるか、どの形で動かすか。
- **Sources Consulted**:
  - [FreeNAS 11.3-RC1 Release Notes](https://www.truenas.com/docs/_archive/corereleasenotes/freenas/11.3/11.3rc1)、[Kerberos KDC on TrueNAS(フォーラム)](https://forums.truenas.com/t/kerberos-kdc-on-truenas/66146)
  - [TrueNAS 25.10 Creating a Network Bridge](https://www.truenas.com/docs/scale/25.10/scaletutorials/network/containernasbridge/)
  - [TrueNAS 25.10 Containers](https://www.truenas.com/docs/scale/25.10/scaletutorials/containers/)
  - [Samba ML 2020-02(コンテナでの DC と xattr)](https://lists.samba.org/archive/samba/2020-February/228653.html)
  - [truenas/terraform-provider-truenas](https://github.com/truenas/terraform-provider-truenas)、[公式 Terraform プロバイダの公開の告知(フォーラム)](https://forums.truenas.com/t/the-official-truenas-terraform-provider-now-available-for-deployment/67959)
  - [NAS-108823(Jira)](https://ixsystems.atlassian.net/browse/NAS-108823)、[How to configure a Domain Controller / Active Directory(フォーラム)](https://www.truenas.com/community/threads/how-to-configure-a-domain-controller-active-directory.88283/)
  - TrueNAS の middleware のディレクトリサービスとアラートのソース
- **Findings**:
  - TrueNAS 本体に AD DC の機能は無い。FreeNAS 11.3 で削除され、現行版の Samba は DC のロールなしでビルドされている。
  - VM(libvirt)は 25.10 で正式な機能。NIC はブリッジか macvlan で、macvlan ではホストから VM に届かない。VM をつなぐ NIC では、ホストの IP を外してブリッジを作り、IP をブリッジへ移す(Gen10 は NIC が 2 つで、ブリッジにするのは LAN 側の `enp2s0f0` だけ)。
  - 25.10 の Containers(Incus)は実験的な機能で、本番での利用は推奨されていない。
  - Apps(Docker)で DC を動かすには特権コンテナが要る。ZFS への `security.*` xattr の書き込みは確認できていない。
  - 公式の Terraform プロバイダ `truenas/truenas`(v1.0、25.10 以降に対応)に `truenas_vm`、`truenas_vm_device`、`truenas_app` がある。
  - iX の社員はフォーラムと Jira で、NAS の上にだけある DC にその NAS を参加させる構成を循環依存として避けるよう述べ、DC を 2 台以上にして 1 台は NAS の外に置くことを勧めている。
  - 起動時は AD の初期化と VM の起動が `system.ready` で並行して走り、DC が未起動なら AD は FAULTED になる。アラートソースが 10 分間隔で health.check → recover を試みるので、最大約 10 分で自動で回復する見込み。ソースを読んだだけで、実測していない。
- **Implications**: DC は TrueNAS の VM(ブリッジ接続)に置く。Proxmox クラスタに余裕が無いため、DC を NAS の外にも置く推奨には従わない。起動時の AD の FAULTED は受け入れたリスクとする(下の Decision)。VM は公式の Terraform プロバイダで宣言できる。

### docker-mailserver v16.0.0 の LDAP 認証と Samba AD(実験)
- **Context**: Kanidm 向けに入れた `user-patches.sh`(既定の `auth-ldap.conf.ext` を空にする)が、Samba AD 相手なら不要になるか。
- **Sources Consulted**:
  - docker-mailserver v16.0.0 の `target/dovecot/auth-ldap.conf.ext`、`target/scripts/startup/setup.d/ldap.sh`、`docs/content/config/account-management/provisioner/ldap.md`(タグ `v16.0.0`)
  - 実験: `mailserver/docker-mailserver@sha256:5961d794...`(`ansible/roles/mailserver/defaults/main.yml` の固定値と同じダイジェスト)を Samba 4.22 の DC と同じ docker ネットワークで起動
- **Findings**:
  - v16.0.0 の既定の `passdb ldap` は `fields { user = %{ldap:uniqueIdentifier}; password = %{ldap:userPassword} }` を持つパスワード比較方式で、`ldap.sh` は `LDAP_SERVER_HOST` 等を `ldap_uris` / `ldap_base` / `ldap_auth_dn` / `ldap_auth_dn_password`(グローバル)と、`DOVECOT_PASSDB_LDAP_FILTER` / `DOVECOT_USERDB_LDAP_FILTER` に流し込むだけ。ドキュメントにある `DOVECOT_AUTH_BIND` は `ldap.sh` に処理が無く、v16 では効かない。
  - `dovecot.cf` に `passdb ldap { bind = yes; fields { user = %{ldap:sAMAccountName} } }` だけを置くと、認証は成功するが、毎回 `Failed to expand passdb_fields/password setting variables: ldap: No such attribute userPassword` がエラーとして出る。
  - `fields` の `password` も `%{ldap:userPassword | default}` で上書きすると、エラーが消え、正しいパスワードは成功、誤ったパスワードは `Password mismatch (for LDAP bind)` で失敗した。コンテナを再起動した後(`dovecot.cf` が起動処理で `local.conf` になる経路)でも同じで、`service=smtp` / `service=imap` の両方で成立した。
  - `uidNumber` の無いアカウントは `DOVECOT_PASSDB_LDAP_FILTER` の `(uidNumber=*)` で `unknown user` になった。
  - Postfix の `virtual_mailbox_maps`(`LDAP_QUERY_FILTER_USER=(&(objectClass=user)(mail=%s)(uidNumber=*))`)は、利用者のアドレスで 1 件、サービスアカウントで 0 件を返した。
- **Implications**: `user-patches.sh` は撤去する。`dovecot.cf` で既定ブロックの 2 値を上書きする形は、ファイルの打ち消しではなく上流の公式の上書き経路の範囲なので、要件 5.4 を満たす。

### k3s の Dovecot の LDAP 認証とアドレス解決(実験。2.4.0 と 2.4.5)
- **Context**: `mailbox` は docker-mailserver ではなく素の Dovecot。要件 5.3 のアドレス解決を Samba AD で行えるか。
- **Sources Consulted**: 実験: `docker.io/dovecot/dovecot@sha256:d37fe58e...`(2.4.0。`gitops-apps/apps/mailbox/deployment.yaml` の当時の固定値)。再実験: 同じファイルの現在のイメージ(gitops-apps の origin/main `8c885f6`、`apps/mailbox/deployment.yaml` L53)`dovecot@sha256:6b9904b2…`(`dovecot --version` は `2.4.5 (0cbb641)`)
- **Findings**:
  - `passdb ldap { ldap_auth_dn; ldap_auth_dn_password; bind = yes; passdb_ldap_filter = (&(objectClass=user)(sAMAccountName=%{user})(uidNumber=*)) }` で、検索してから bind する方式が成立した(誤パスワードは拒否、サービスアカウントは拒否)。
  - `userdb ldap` を `userdb_ldap_filter = (&(objectClass=user)(uidNumber=*)(|(sAMAccountName=%{user | username})(mail=%{user})))`、`fields { user = %{ldap:sAMAccountName | lower}; home = /srv/vmail/%{ldap:sAMAccountName | lower} }` にすると、`bob`・`bob@exp.test`・`BOB` のいずれも利用者 `bob` と同じ home に解決し、存在しないアドレスとサービスアカウントは `doesn't exist` になった。
  - 2.4.5 での再実験: 上の実験を Samba 4.22.11 の DC と再現し、結果は 2.4.0 と同じだった。`doveadm user` で `bob`・`bob@exp.test`・`BOB` は `user=bob`、存在しないアドレスと `uidNumber` の無いサービスアカウントは not found。`doveadm auth test` は正しいパスワードで成功、誤りは `Password mismatch (for LDAP bind)`、サービスアカウントは失敗。差分: 平文の LDAP で、DC 側に `ldap server require strong auth = no` を足して行った。
  - docker-mailserver の実験では `ldap_auth_dn_password` をグローバル(トップレベル)に置いて `passdb ldap` の検索に使われたので、グローバルの値はブロックへ継承される。
- **Implications**: k3s 側は、LMTP の宛先アドレスと IMAP のログイン名の両方を、Samba AD の `sAMAccountName` に正規化してから home を決める。「ローカル部 = アカウント名」の約束は不要になる。検索用の資格情報は、Secret から描画した設定ファイルとして `conf.d` に置く。

### NAS の AD メンバー化(実験)
- **Context**: 要件 2・3 の前提として、`uidNumber` を利用者の印にする規則が winbind でも効くかを確かめた。実験は Debian の winbind で行い、TrueNAS の上では確かめていない。
- **Sources Consulted**: 実験: `debian:bookworm-slim` に samba / winbind / libnss-winbind / libpam-winbind(4.17.12)を入れ、`security = ADS`、`idmap config <DOMAIN> : backend = ad`、`schema_mode = rfc2307`、`unix_nss_info = yes` で `net ads join` した
- **Findings**:
  - `Domain Users` に `gidNumber` を付けると(`samba-tool group addunixattrs`)、`uidNumber` を持つ利用者だけが `getent passwd` で解決し、持たないサービスアカウントは解決しなかった。
  - 共有への `smbclient` 接続は、現在のパスワードで成功し、旧パスワードとサービスアカウントで拒否された。`wbinfo -a` は NTLM の両方式で成功した。
  - `pamtester`(pam-auth-update が winbind を組み込んだ `common-*`)で、現在のパスワードは authenticate と acct_mgmt が成功し、旧パスワードとサービスアカウントは失敗した。
  - 管理者でない一般のアカウントで `net ads join` すると、`ms-DS-MachineAccountQuota` が既定の 10 のままでも、4.17.12 の DC は `User specified does not have administrator privileges` で拒否した。
- **Implications**: NAS への SSH と SMB の許可は、グループを条件にせず、「NAS で解決できる = `uidNumber` を持つ利用者」で決まる。

### バージョン
- Samba: 実験で 4.17.12(Debian 12)と 4.22.11(Debian 13)の DC を確認済み。TrueNAS の VM に置く DC の OS と Samba の版は設計で決める。

### メールのシステム用アカウントを AD で認証する(実験)
- **Context**: 要件 5.5。`noreply`(VPS の docker-mailserver の通知送信用、現在は passwd-file)と master user `mailmaster`(Nextcloud Mail の代理接続用、現在は `passdb static` + 環境変数 `MASTER_PASSWORD`。k3s の `mailbox` と VPS の両方)を、`uidNumber` を持たない AD のサービスアカウントにする。
- **Sources Consulted**: Dovecot 2.4.2 の文書 [Master users](https://doc.dovecot.org/2.4.2/core/config/auth/master_users.html)・[LDAP](https://doc.dovecot.org/2.4.2/core/config/auth/databases/ldap.html)。docker-mailserver v16.0.0 の `master.cf` と `spoofing.sh`。実験: debian:12 の Samba 4.17.12 の DC(`--use-rfc2307`、LDAPS は Samba の CA を `TLS_REQCERT demand` で検証)、`dovecot/dovecot@sha256:6b9904b2...`(2.4.5、k3s と同じ)、`mailserver/docker-mailserver@sha256:5961d794...`(v16.0.0、同梱の Dovecot 2.4.1、Postfix 3.10.13)。終了後にコンテナ・ネットワーク・自作イメージ・匿名ボリュームを削除済み。
- **Findings**:
  - master 用の passdb を `driver = ldap; master = yes; username_filter = mailmaster; passdb_ldap_bind = yes; passdb_ldap_filter = (&(objectClass=user)(sAMAccountName=%{user})); result_success = continue` にすると、`alice*mailmaster` は mailmaster の AD のパスワードで alice として入れた(`doveadm auth login` と IMAPS)。誤パスワードは `AUTHENTICATIONFAILED`、存在しない利用者と `noreply*mailmaster` は `AUTHORIZATIONFAILED`、`mailmaster`・`noreply`・`mail-ldap-search` 単独のログインは `uidNumber` の条件で拒否された。利用者の通常ログインは変わらず成立した。
  - `result_success = continue` の続きの `passdb ldap`(bind 方式)は、代理先の利用者を検索するだけで bind しない。2.4 の文書は、LDAP で continue が働くのは `passdb_ldap_bind = yes` のときだけとしている。
  - 名前付きの ldap passdb で短い名前の `bind` を書くと `Unknown setting: bind ... Did you mean passdb_ldap_bind?` で起動に失敗する。
  - k3s の `passdb static { password = {CRYPT}* }` を残すと、master の continue 先で static が照合を省いて成功するが、`userdb ldap` が `user not found from any userdbs` で拒否する。
  - docker-mailserver で passwd-file の `passdb noreply` を `passdb noreply-ldap`(`passdb_ldap_bind = yes`、`passdb_ldap_filter = (&(objectClass=user)(sAMAccountName=%{user | username}))`、`username_filter = noreply@fickledev.com`、`result_failure = return-fail`)にすると、465 と 587 で `noreply@fickledev.com` の AUTH から送信(`250 2.0.0 queued`)まで通った。`alice*mailmaster` と `alice` の AUTH も通り、誤パスワードは `535 5.7.8`。
  - `user-patches.sh` を撤去した構成では、既定の `passdb ldap` が先に並ぶ。否定の `username_filter = !noreply@fickledev.com` を付けないと、`noreply` の成功で 1 件、誤パスワードで 2 件が `fail2ban-regex` の失敗に一致した。付けると成功で 0 件、誤パスワードで 1 件。
  - 利用者を `OU=People`、`noreply`・`mailmaster`・検索用アカウントを `CN=Users` に置き、グローバルの `ldap_base` を `OU=People` にした構成(Samba 4.17.12、`dovecot/dovecot:2.4.5`)では、名前付きの ldap passdb の中に書いた `ldap_base = CN=Users,...` がそのブロックの検索だけを置き換えた。`noreply` の認証と `alice*mailmaster` は `base=CN=Users` で検索して成功し、`alice` は `base=OU=People` で成功した。両ブロックから `ldap_base` を外すと `noreply` と `mailmaster` は `base=OU=People` を検索して `unknown user` で失敗した。`doveconf -n` はどちらの構成も警告なしで受理した。
  - `SPOOF_PROTECTION` は未設定(既定 0)で、`spoofing.sh` が送信者とログイン名の照合を外す。`noreply@fickledev.com*mailmaster` の AUTH も成功するが、照合が無いので master にとって新しい権限ではない。
  - DC が接続を拒否すると、k3s の Dovecot は `NO [UNAVAILABLE] Temporary authentication failure`、docker-mailserver の submission は毎回 `535 5.7.8`。DC が応答しないと submission は 10 秒後に `454 4.7.0 Connection lost to authentication server`、IMAP は約 180 秒で切断。DC が戻ると自動で再接続した。dovecot jail の `fail2ban-regex` の一致は 0 件(失敗行が出ない)。Dovecot は `code=temp_fail` を返すが、Postfix 3.10.13 の `xsasl_dovecot_server.c` L607-612 が code を読まずに 535 にする。Dovecot の設定で 454 にはできない(`result_internalfail = return-ok` は照合せずに通すので使わない)。
  - docker-mailserver は `docker restart` では `local.conf` を作り直さない。
  - fail2ban(ローカル実測、docker-mailserver v16.0.0 同梱。`jail.local` は maxretry = 6、findtime = 1w、bantime = 1w、banaction = nftables-allports、`ignoreip = 127.0.0.1/8`。jail は dovecot、postfix〔`mode = extra`〕、custom):
    - 誤パスワードは dovecot jail と postfix jail の両方が 1 回 1 件で数え、6 回目で BAN。
    - DC が接続を拒否している間の 535(`SASL PLAIN authentication failed: (reason unavailable)`)は、dovecot jail は数えず(失敗行を出さない)、postfix jail が数える。正しいパスワードでも 6 件で送信元が全ポート BAN される。postfix の行では誤パスワードと DC の停止を区別できない。
    - Nextcloud(k3s)の submission は `mail.fickledev.com` の公開 IP 宛てで、VPS からは自宅の WAN の IP に見える。自宅のメールクライアントも同じ IP。この IP は動的で `ignoreip` では除外できない。
    - `noreply` の正しいパスワードは数えられない。`<利用者>*mailmaster` の成功は失敗行を出さない。
    - 対策: `fail2ban-jail.cf`(`/tmp/docker-mailserver/` 直下。`/usr/local/bin/setup.d/security/misc.sh` L185-197 が `/etc/fail2ban/jail.d/user-jail.local` にコピーし、`jail.local` より後に読まれる)に `[postfix]`・`mode = normal` を書く。`filter.d/postfix.conf` の `extra` = `mdre-auth` + `mdre-normal`、`normal` = `mdre-normal` で、SASL 認証失敗の群 `mdre-auth` だけが外れる。反映は起動時のコピーだけ(`start-mailserver.sh` L178-192 の `/CONTAINER_START` の判定)で、`docker restart` では反映されない。
    - 上書き後の実測: DC の停止中に正しいパスワードで 10 回認証しても、どちらの jail も 0 件で BAN なし。誤パスワード(利用者・`noreply`)と存在しない利用者名では、dovecot jail が 6 回目で BAN し、BAN 後は接続できない。postfix の `mode = normal` の群(`Relay access denied` 等)は、`fail2ban-regex` と行の追記で、上書き後も postfix jail が数えることを確認した。`filter.d/postfix.conf` では `mode = extra` が `mdre-auth` と `mdre-normal`、`mode = normal` が `mdre-normal` だけなので、SASL 以外の行の数え方は上書きの前後で同じ。
- **Implications**: 両方とも AD のサービスアカウントで成立する。fail2ban は postfix jail の認証失敗の群を外し、dovecot jail だけが認証失敗を数える。VPS の既定の `passdb ldap` に否定の `username_filter` が要る。DC の停止中は通知メールと Nextcloud Mail が止まる。

### DC の停止中の Nextcloud のメール
- **Context**: 要件 5.5。`noreply` と `mailmaster` が AD の認証になるので、DC の停止中に Nextcloud が送れなかったメールの扱いを確かめた。
- **Sources Consulted**: 稼働版は Nextcloud 35.0.2、activity 8.0.0、notifications 8.0.1、mail 5.13.1、docker-mailserver v16.0.0(Dovecot 2.4.1、Postfix 3.10.13)。Nextcloud の `lib/private/Mail/Mailer.php`、activity の `MailQueueHandler`、mail の `MailTransmission.php`・`OutboxWorkerJob`。Postfix 3.10.13 の `xsasl_dovecot_server.c`。ローカルの nextcloud:35.0.2 での実測。
- **Findings**:
  - Nextcloud 本体の通知とアクティビティのメールは、送れなかった分が再送されずに失われる(`Mailer.php` L174-237 が例外を投げない。activity の `MailQueueHandler::deleteSentItems` L415 が行を消す)。ローカルの nextcloud:35.0.2 で、535 と 454 のどちらも再送は 0 回だった。
  - Mail アプリ 5.13.1 の送信は Outbox に「Mail server error」(status 13)で残り、利用者が開いて送り直すまで送られない(Horde_Smtp は 535・454 のどちらも例外 101 で、`MailTransmission.php` L57-61 の `RETRIABLE_CODES` の外)。送信済みフォルダへの保存だけが失敗した場合(status 11)は `OutboxWorkerJob` が 5 分ごとに再試行し、二重送信にはならない。1 回の送信の失敗で、submission の認証の失敗は 6 回に見える。
  - submission の応答: DC が接続を拒否すると毎回 `535 5.7.8`、DC が応答しないと 10 秒後に `454 4.7.0 Connection lost to authentication server`。Dovecot は `code=temp_fail` を返すが、Postfix 3.10.13 の `xsasl_dovecot_server.c` L607-612 が code を読まずに 535 にするので、Dovecot の設定では 454 にできない。
- **Implications**: DC の停止中は、Nextcloud 本体の通知メールが失われ、Mail アプリの送信は利用者が送り直すまで Outbox に残る。

### OPNsense の DNS の経路と `ad.fickledev.com` の転送
- **Context**: `dc1.ad.fickledev.com` を DC のアドレスに解決させる手段。
- **Sources Consulted**: OPNsense 25.7 の Unbound の設定(Query Forwarding、host override)、テンプレート `private_domains.conf`、AdGuard Home の設定(upstream、rewrites、user_rules)。
- **Findings**:
  - 経路は AdGuard Home(53)→ Unbound(5353)。Unbound は再帰で、転送なし、DNSSEC 有効。
  - `ad.fickledev.com` の DC への転送は、25.7 の Unbound の「Query Forwarding」(type forward)として足せる。既存の host override 7 件は個別名の local-data で、`fickledev.com` の local-zone は無いので衝突しない。
  - 25.7 のテンプレート `private_domains.conf` が forward のエントリに `domain-insecure` と `private-domain` を自動で出すので、リバインディングの保護と DNSSEC で落ちない。
  - 追加の直後は、AdGuard Home のキャッシュにワイルドカードの応答が TTL 300 秒まで残りうる。
- **Implications**: `ad.fickledev.com` の解決は Query Forwarding の追加だけで足り、private domain の別設定は要らない。

### 実機の読み取り調査(2026-12-10、HDD の移設の前提)
- **Context**: 要件 7・9・10。`sdc` と `sdb` の上にあるものと、その消費者を確かめた。読み取りだけで、変更はしていない。
- **Sources Consulted**: hp-z440 の `zfs version`・`zpool get all`・`zfs list`・`pvesm status`・`/etc/pve/storage.cfg`・`qm config 152/201`・`pct config 202`・`lsblk`、k3s-agent-z440 と nas の `df`・`lsblk`・`exportfs -v`・`testparm -s`、OPNsense の DHCP の設定と ARP 表、hp-z440 からの `192.168.1.0/24` への ping、`pvesh get /cluster/resources`、gitops-apps の `main`(`8c885f6`)
- **Findings**:
  - hp-z440 は PVE 9.3.1、OpenZFS 2.4.4。`zfs-pool`(`sdc`、ST4000VN006、3.62T)は ALLOC 935G。2.4 で増えた feature(`dynamic_gang_header`・`block_cloning_endian`・`physical_rewrite` 等)はすべて disabled。2.3 以前の feature だけが enabled / active。プールのルートの mountpoint は `/zfs-pool`、`compression=on`、`xattr=sa`、`acltype=off`。
  - `zfs-pool` の中身:
    | 名前 | 種別 | 使用 | 消費者 | 中の FS |
    |------|------|------|--------|---------|
    | `vm-152-disk-1` | zvol 1000G | 375G | VM 152 の `scsi2`(`backup=0`)→ `/var/lib/nextcloud`(静的 hostPath PV) | xfs、339G 使用 |
    | `vm-152-disk-0` | zvol 200G | 36M | VM 152 の `scsi3`(`backup=1`)→ `/var/lib/garage-data`(Garage の `data_dir`) | xfs、1.5G 使用 |
    | `vm-201-disk-0` | zvol 1000G | 246G | VM 201 の `scsi1`(`backup=1`)→ `/srv/nas-data` | ext4、212G 使用 |
    | `subvol-202-disk-0` | dataset(上限 500G) | 313G | LXC 202(PBS、非特権)の `mp0` → `/mnt/zfs-pool-0` | ZFS。`ct/`・`vm/`・`.chunks` は uid 100034、`mail-backup/` は 100000 |
  - `vm-152-disk-0` と `vm-152-disk-1` に `@pre-token-rotation-20260903` のスナップショットがある。
  - PBS のデータストア(`/mnt/zfs-pool-0`)には、vzdump の退避と、`mail_backup` role が VPS から取る `mail-backup/` がある。
  - PVE のストレージ `zfs-pool` は hp-z440 だけ。`pbs-zfs-pool`(PBS、`192.168.1.202`)は両ノード。
  - `sdb`(ST2000VN004、1.8T)は ext4 の 1 パーティションで、VM 105 の領域のまま。
  - NAS(VM 201)の共有は 2 つで、どちらも `/srv/nas-data` の下。
    - `smb/`(212G): SMB の `[smb]`(`force user` / `force group = nextcloud`)と、k3s-agent-z440 への NFS(`all_squash`、`anonuid=994`、`anongid=992`)。k3s の Nextcloud が `/mnt/smb` に NFS(`server: 192.168.1.201`)でマウントし、files_external の `/SMB` として見せる。
    - `shares/gitea`(8.8M): n100 と hp-z440 への NFS(`all_squash`、`anonuid=100999`、`anongid=101000`)。`nfs_client` role が PVE ノードの `/mnt/pve/nas-gitea` にマウントし、Terraform の `container_bind_mounts` が LXC 200(gitea)の `/var/lib/gitea` へ渡す。
  - hp-z440 のメモリは 31G 中 29G を使用中。`local-lvm`(SSD)は 794G 中 約 472G が空き。
  - `192.168.1.0/24` に DHCP の範囲も静的割り当ても無い(OPNsense の DHCP の範囲は `192.168.20.0/24` と `192.168.40.0/24` だけ)。
  - 物理ホストのアドレス(origin/main の `9a2659d` 以降): hp-z440 `192.168.1.2` / `172.16.0.2`、n100 `192.168.1.3` / `172.16.0.3`(`.10` から移った)。`192.168.1.4` / `172.16.0.4` は akishima(将来の Proxmox のノード)用に確定している(リポジトリに記録は無い)。`172.16.0.0/16` は PVE ノードの別の物理 NIC(hp-z440 の `nic0`、MTU 9000)の `vmbr1` にある。
  - ARP の実測(OPNsense と hp-z440): `.11` は VM 105 の MAC(`bc:24:11:3b:60:ef`)、`.12` は VM 110(tv)の MAC(`bc:24:11:9d:66:90`)。`ansible/inventory/host_vars/pbs/main.yml` の `pbs_backup_excluded_targets` にある VM 110 の `ip: 192.168.1.11` とは食い違っている。
  - TrueNAS のインターフェース(2026-12-10、API の `GET /api/v2.0/interface`): `enp2s0f0` は `192.168.1.10/24`、MTU 既定、リンク up、ブリッジ未作成。`enp2s0f1` は `172.16.0.10/24`、MTU 9000、リンク down(未結線)。172.16 側の利用者は k3s-agent-z440 `172.16.0.152`、nas(VM 201)`172.16.0.201`、PBS(LXC 202)`172.16.0.202`、hp-z440 `172.16.0.2`、n100 `172.16.0.3`。
  - `192.168.1.5`・`192.168.1.10`・`172.16.0.5` は、hp-z440 からの ping に応答せず ARP は FAILED、OPNsense の ARP 表に無い。`192.168.1.10` は OPNsense の `config.xml`、hp-z440 と n100 の `/etc/hosts`・`corosync.conf`・`storage.cfg`・`/etc/network/interfaces`、両リポジトリの稼働中の構成のどこにも無い(過去の spec の記録にだけ残る)。`192.168.1.20` はリポジトリに無く、作業機と hp-z440 からの ping に応答せず、hp-z440 の ARP は INCOMPLETE、OPNsense の ARP 表にも無い。
  - Gen10 の TrueNAS の実測(2026-12-10、API): uid 994 と gid 992 は未使用で、`nextcloud-nfs` を作れる。CPU は AMD Opteron X3216(2 コア)、メモリは 7.4GiB、`vm/supports_virtualization` は true。
  - VM 201 の `/srv/nas-data`(2026-12-10、`lsblk`): `sdb1`(ext4)で、FS のラベルが無い。`ansible/roles/nas/tasks/main.yml` L2-12 は `storage_disk_items` を固定で渡し、`mount_opts` の経路が無く、ラベルが無いときの代わりの探し方は SCSI アドレス(iSCSI のディスクには当たらない)。
  - SMB と SSH の利用者の所在: `192.168.1.0/24` と `192.168.20.0/24`。OPNsense の既存の規則(2026-12-10 に `pfctl -sr` で実測)は、`vlan0.1.30`(192.168.20.0/24)から `vlan0.1.10` のネットワーク(192.168.1.0/24)へプロトコルを限らず pass。名前解決は OPNsense 自身(53 番)で、Query Forwarding が効く。OPNsense の変更は要らない。
- **Implications**:
  - `sdc` には Nextcloud・Garage・PBS のほかに、現 NAS のデータ(`vm-201-disk-0`)がある。`sdc` を移すと VM 201 は hp-z440 で自分のデータを失うので、`sdc` の移設で `vm-201-disk-0` も iSCSI で VM 201 に出し直す(spec `truenas-storage-consolidation`)。NAS のデータの移行(要件 7)はその後に行う。
  - `sdc` の移設には hp-z440 の停止が要る(HDD の抜き取り)。

### TrueNAS 25.10 の AD 利用者の SSH・SMB・idmap
- **Context**: 要件 2・3・4.3。
- **Sources Consulted**: `truenas/middleware` のタグ `TS-25.10.8`: `src/middlewared/middlewared/utils/pam.py`(L127-150、L193-214、L256-280)、`etc_files/pam.d/common-auth.mako`・`common-account.mako`・`sshd_linux.mako`、`etc_files/local/ssh/sshd_config.mako`(L90-113)、`api/v25_10_0/ssh.py`(L16-21)、`plugins/smb_/util_smbconf.py`(L36-37、L372-383、L455、L550-595)、`plugins/account_/constants.py`(L14)、`api/v25_10_0/directory_services.py`(L96-114、L183-197、L245-293、L449-629)、`plugins/system_general/update.py`(L95-101)。[SSH Service(25.10)](https://www.truenas.com/docs/scale/25.10/scaletutorials/systemsettings/services/sshservicescale/)、[Admin Roles(25.10)](https://www.truenas.com/docs/scale/25.10/scaletutorials/credentials/adminroles/)、[25.10 Release Notes](https://www.truenas.com/docs/scale/25.10/gettingstarted/versionnotes/)
- **Findings**:
  - AD 参加中は common-auth / common-account に `pam_winbind.so` が入り、SSH の PAM はこれを include する。session には `pam_winbind mkhomedir` が入る。
  - `sshd_config` は全体で `PasswordAuthentication no`。`ssh.config` の `passwordauth = true` のとき、`password_login_groups` の各グループに `Match Group` でパスワード認証を許す。AD の利用者は個人単位のフラグを持たないので、AD のグループを `password_login_groups` に入れる。SSH に privilege(Web UI / API 用の権限)の条件は無い。
  - AD 参加時の smb.conf は `template shell = /bin/sh`、`template homedir` は homes 共有が無ければ `/var/empty`。`idmap` の `unix_nss_info`(既定 false)を true にすると AD の `loginShell` / `unixHomeDirectory` を使う。`AuthorizedKeysCommand` は無く、AD の利用者の公開鍵認証には実在のホームが要る。
  - Web UI / API への AD の利用者のログイン(`ds_auth`)は Enterprise でないと拒否される。
  - SMB は `security = ADS`、`server role = member server`。NTLMv2 と Kerberos は winbind 経由で DC が検証する。NTLMv1 は既定で無効。
  - 25.10 の idmap のバックエンドは `AD`・`LDAP`・`RFC2307`・`RID` の 4 つ(既定 RID)。AUTORID は 25.10 で廃止され RID へ移される。`AD` は `schema_mode`(`RFC2307` 等)、`unix_primary_group`、`unix_nss_info` を持ち、AD 側に `uidNumber` / `gidNumber` の付与を求める。範囲は幅 10,000 以上。25.10.3 で「idmap_ad + RFC2307 で AD の利用者・グループが見つからない」不具合が直っている(NAS-140077)。
  - 設定 API は `directoryservices.update`(`service_type = ACTIVEDIRECTORY`、`credential`、`configuration.idmap.builtin` / `idmap_domain`)。
- **Implications**:
  - 要件 3 は、AD の `Domain Users` を `password_login_groups` に入れ、`passwordauth = true` にすれば成立する作り(実機では未検証)。`idmap_ad` は `uidNumber` の無いアカウントを解決しないので、SSH と SMB の許可は既存の「利用者の印は `uidNumber`」の規則に揃う。
  - `unix_nss_info` は既定の false のままにする。ホームは `/var/empty`、シェルは `/bin/sh` になり、AD の `unixHomeDirectory` が TrueNAS 上に存在しないことで `mkhomedir` が失敗する経路を作らない。AD の利用者の SSH はパスワード認証だけで、公開鍵は使わない。
  - Ansible の接続とホストの管理はローカルの `truenas_admin`(公開鍵)で行い、AD に依らない。

### TrueNAS 25.10 のハードウェア要件とメモリ
- **Context**: 要件 4.1・4.2・6。Gen10 はメモリ 8 GB。
- **Sources Consulted**: [Hardware Guide(25.10)](https://www.truenas.com/docs/scale/25.10/gettingstarted/scalehardwareguide/)、`truenas/truenas-installer` `TS-25.10.8` の `truenas_installer/disks.py`(L9、L44-45)、middleware の `plugins/vm/vm_memory_info.py`(L37-121)、`plugins/vm/memory.py`(L13-57)、`plugins/vm/lifecycle.py`(L65-70、L129-142)、`plugins/vm/vm_lifecycle.py`(L20-30、L54、L115)、[Virtual Machines(25.10)](https://www.truenas.com/docs/scale/25.10/scaletutorials/virtualmachines/)
- **Findings**:
  - 最小構成は 2 コア / 8 GB / 16 GB の SSD の起動デバイス。メモリはディレクトリサービスに +2 GB、VM はゲストの分を加算、iSCSI で VM を載せるなら 16 GB 以上(32 GB 以上が最適)が目安。
  - 起動デバイスに SSD は必須でなく、HDD は非推奨だが使える。インストーラーは 8,000,000,000 バイト未満のディスクを候補から外す。
  - VM の起動時、必要量(`min_memory` か `memory`)と空き(available × 0.9)を比べ、足りなければ overcommit のときだけ ARC の上限を下げて起動する。停止時に ARC の上限を戻す。
  - 起動時の自動起動(`start_on_boot`)は `system.ready` で走り、overcommit を指定しないので、空きが足りないと ENOMEM で起動に失敗してログに残るだけ。ディレクトリサービスの初期化も同じ `system.ready` で走り、順序の保証は無い。
- **Implications**:
  - 公式の目安では 8 GB に DC の VM と AD 参加は収まらない。DC の VM のメモリは小さく取り、起動直後(ARC が育つ前)に自動起動する形で起動の失敗を避ける。自動起動に失敗したら TrueNAS のアラートに出る(下の Monitoring)。
  - iSCSI の 16 GB の目安は VM のディスクを TrueNAS に置く負荷を想定した値で、本設計の iSCSI は Nextcloud・Garage・PBS のデータディスクに使う。ARC が小さくなる分、読み出しの多くは HDD に落ちる。

### `zfs-pool` の TrueNAS への移設
- **Context**: 要件 9.1〜9.3。
- **Sources Consulted**: [OpenZFS 2.4.0 Release](https://github.com/openzfs/zfs/releases/tag/zfs-2.4.0)、[zpool-features(7)](https://openzfs.github.io/openzfs-docs/man/master/7/zpool-features.7.html)、[25.10 Release Notes](https://www.truenas.com/docs/scale/25.10/gettingstarted/versionnotes/)(25.10.7 で ZFS 2.3.9)、[Importing a Pool(25.10)](https://www.truenas.com/docs/scale/25.10/scaletutorials/storage/importpoolscale/)、middleware `TS-25.10.8` の `plugins/pool_/import_pool.py`(L90-93、L109-141、L245-270、L284-288)
- **Findings**:
  - TrueNAS 25.10.8 の OpenZFS は 2.3.9。2.4 で増えた feature は、enabled(未使用)なら非対応のソフトでも import でき、active なら読み書きの import ができない。`zfs-pool` では 2.4 の feature は disabled(実測)。
  - TrueNAS の import は export 済みか disconnect 済みのプールに限り、元のシステムで `zpool export` してから移す。WebUI か API で行い、CLI の import は避けるよう docs が書いている。
  - import は `altroot=/mnt`、hostid が違っても通す。ルート直下より下の dataset の `mountpoint` を一律に継承へ戻す(`/mnt/zfs-pool/<dataset>`)。ルートの `sharenfs` / `sharesmb` を off にし、`aclmode` / `aclinherit` を `acltype` に合わせる。zvol のプロパティは変えない。
- **Implications**:
  - hp-z440 で `zpool upgrade` をしない。export 前に feature の状態を再確認する。
  - zvol と dataset はそのまま TrueNAS の下に現れる。中身の複製は要らない。
  - export の前に PVE のストレージ `zfs-pool` を無効化する。PVE の `ZFSPoolPlugin::activate_storage` は、プールが import されていないと `zpool import` を実行し、pvestatd の `storage_info` から定期的に呼ばれるので、登録が有効なまま export すると import し直される。手順は、件数とサイズの記録 → `pvesm set zfs-pool --disable 1` → VM 152・VM 201 のディスクを外す(plan で replace が出ないことを確かめる)→ LXC 202 を停止する(`mp0` は変えない。`mount_point` は ForceNew で、`zfs_pools` を外すと LXC 202 が replace され rootfs が消える)→ `zpool export` → pvestatd の周期より長くおいて `zpool list` に出ないことを確認 → hp-z440 を停止。

### TrueNAS から各役割の消費者へ出し直す手段
- **Context**: 要件 9.2・9.5。移設後も、VM 152 の Nextcloud と Garage、LXC 202 の PBS、移行中の VM 201 がそれぞれのデータを使う。Gen10 の LAN は 1 本(1GbE)。
- **Sources Consulted**: middleware `TS-25.10.8` の `plugins/iscsi_/extents.py`(L132-140、L318-325、L461-494)、`plugins/nfs.py`、[NFS Shares Screens(25.10)](https://www.truenas.com/docs/scale/25.10/scaleuireference/shares/nfssharesscreens/)、[PVE Storage](https://pve.proxmox.com/pve-docs/chapter-pvesm.html)、[ZFS over iSCSI](https://pve.proxmox.com/wiki/Storage:_ZFS_over_ISCSI)、[truenas-proxmox-plugin](https://github.com/truenas/truenas-proxmox-plugin)、[PBS Storage](https://pbs.proxmox.com/docs/storage.html)、[PBS Installation](https://pbs.proxmox.com/docs/installation.html)、bpg/proxmox の `docs/resources`(`main`)と `virtual_environment_vm.md`、[Proxmox フォーラム(PBS の NFS のデータストア、補足扱い)](https://forum.proxmox.com/threads/adding-nfs-share-as-datastore-in-proxmox-backup-server.89433/latest)
- **Findings**:
  - 既存の zvol は、extent の type を DISK、path を `zvol/<pool>/<zvol>` にすれば複製せずに iSCSI の LUN になる。extent を作ると zvol に `volthreading=off` を設定する。1 つの zvol は 1 つの extent にしか使えない。
  - NFS の共有は Maproot / Mapall(全要求を 1 つのユーザー・グループとして扱う)と、許可するネットワーク・ホストを持つ。
  - PVE の ZFS over iSCSI の provider は LIO・IET・istgt・comstar で、TrueNAS(SCST)に対応しない。TrueNAS 公式の Proxmox プラグインは zvol をディスクごとに新しく作る方式で、既存の zvol の取り込みは未確認。
  - bpg/proxmox に iSCSI のストレージのリソースは無い(`storage_{cephfs,cifs,directory,lvm,lvmthin,nfs,pbs,rbd,zfspool}` だけ)。既存の LUN を VM へ渡す `path_in_datastore` は Experimental。
  - PBS の文書はデータストアを ext4・xfs・zfs 上のディレクトリとして説明し、NFS と iSCSI に触れない。推奨は高 IOPS のローカルストレージ。NFS について公式の可否の文言は見つからなかった(未確認)。フォーラムの利用者は NFS の `.chunks` の性能を否定的に述べている(補足)。
- **Implications**:
  - zvol(Nextcloud、Garage、現 NAS のデータ、将来の `sdb` の退避先)は iSCSI で、消費者の VM のゲストの中から接続する(open-iscsi)。中の xfs / ext4 とマウント先は変わらず、gitops-apps の hostPath も変わらない。PVE を介さないので Terraform の VM の宣言からはディスクを外すだけになる。
  - ゲストの中の iSCSI のディスクは vzdump の対象にならない。今 `backup=1` の Garage の `data_dir` は PBS の退避から外れる。
  - PBS のデータストアは、PBS の文書が扱う「ローカルの FS」に揃えるため、新しい zvol を iSCSI で hp-z440 に出し、hp-z440 で xfs としてマウントして LXC 202 へ bind mount する(下の Decision)。

### TrueNAS の宣言的な管理
- **Context**: 要件 8。
- **Sources Consulted**: [truenas/terraform-provider-truenas](https://github.com/truenas/terraform-provider-truenas)(README、`docs/resources`)、[arensb/ansible-truenas](https://github.com/arensb/ansible-truenas)
- **Findings**:
  - 公式の Terraform プロバイダ `truenas/truenas` の最新は v1.9.3(2026-11-16)。25.10 と 26.0 を「fully tested」としている。JSON-RPC 2.0 over WebSocket、API キーで認証する。Terraform 1.11 以上が要る。
  - リソースは 85 個で、`pool`・`dataset`・`zvol`・`periodic_snapshot_task`・`scrub_task`・`nfs_share`・`nfs_config`・`smb_share`・`smb_config`・`iscsi_{target,extent,portal,initiator,targetextent,global}`・`vm`・`vm_device`・`vm_power`・`directoryservices`・`network_interface`・`network_config`・`ssh_config`・`service`・`user`・`group`・`cronjob` 等がある。
  - パスワード・AD 参加の `credential.password` は write-only(Sensitive、state に戻さない)。`terraform import` に対応し、pool は既存の `zfs-pool` を import しても作り直さない。dataset / zvol / pool の `force_destroy` は既定 false。`directoryservices` の destroy はドメインから抜けない。`network_interface` の変更はロールバック付きで commit する。
  - 公式の Ansible collection は無い。コミュニティの `arensb.truenas` v2.0.3 は 25.10 の網羅的な動作保証を書いていない。
- **Implications**: TrueNAS は公式の Terraform プロバイダで、`terraform-kanidm/` と同じ形の独立したルートモジュールとして宣言する。DC の VM の中(Debian と Samba)は Ansible の role で構成する。

### DC の退避と TrueNAS 自身の構成の退避
- **Context**: DC の VM は Proxmox のゲストではなく、PBS の vzdump の対象にならない。
- **Sources Consulted**: middleware `TS-25.10.8` の `plugins/config.py`(L21-26、L45-86、L257-285)、`etc_files/cron.d/middlewared.mako`(L13)、[Backing Up TrueNAS(25.10)](https://www.truenas.com/docs/scale/25.10/gettingstarted/configure/setupbackupscale/)、[Advanced Replication(25.10)](https://www.truenas.com/docs/scale/25.10/scaletutorials/dataprotection/replication/advancedreplication/)
- **Findings**:
  - TrueNAS は毎日 03:45 に `config.backup` で設定 DB を system dataset の `configs-<uuid>/` に保存する。secret seed は含まない。保存先はデータ用のプールで、同じディスクの中にある。
  - 手動の `config.save` は secret seed を含められる。seed が無い復元では、ローカルの SMB 認証、Kerberos keytab、SSH の鍵束等が失われる。
  - 定期スナップショットとレプリケーションは TrueNAS の標準機能。TrueNAS でない Linux の ZFS への複製の公式の可否は未確認。
- **Implications**:
  - DC は Samba の公式の手段 `samba-tool domain backup offline` で整合した退避を作り、`proxmox-backup-client` で既存の PBS へ送る。既存の退避の基盤(世代、検証、spec `backup-durability-and-alerting` のオフサイト)に乗せる。
  - TrueNAS 自身の構成は Terraform と Infisical から作り直せる。AD 参加は作り直しで再実行できる。標準の日次の設定 DB の保存以上のものは足さない。

### 本 spec の DC の版
- DC の OS は Debian 13、Samba は Debian 13 のパッケージ(4.22 系。実験で 4.22.11 の DC を確認済み)。TrueNAS の VM は Proxmox のテンプレートに縛られないので、Debian 12 に合わせる理由が無い。

## Architecture Pattern Evaluation

| Option | Description | Strengths | Risks / Limitations | Notes |
|--------|-------------|-----------|---------------------|-------|
| Samba AD DC を TrueNAS の VM に置く | Gen10 の TrueNAS 25.10 の VM(libvirt)、ブリッジ接続 | NAS と DC を TrueNAS でまとめて管理できる。Proxmox クラスタの資源を使わない。DC が要求する xattr・特権・固定アドレス・DNS/Kerberos のポートを VM で満たす | TrueNAS が自身の上の DC に参加する循環依存(起動時の AD の FAULTED)。DC が 1 台で、NAS の外に無い | 採用 |
| Samba AD DC を Proxmox VM に置く | `terraform/locals.tf` の `vms` に 1 台足し、Ansible role で構成する | nas と同じ作り方 | Proxmox クラスタに新しい VM を置く余裕が無い | 不採用 |
| TrueNAS 本体の Samba を DC にする | — | 追加の VM が要らない | 現行の TrueNAS は DC の機能を持たない | 不採用 |
| Samba AD DC を TrueNAS の Containers(Incus)に置く | 25.10 の Containers | VM より軽い | 25.10 では実験的な機能で、本番での利用は推奨されていない | 不採用 |
| Samba AD DC を TrueNAS の Apps(Docker)に置く | 特権コンテナ | Apps として管理できる | 特権コンテナが要る。ZFS への `security.*` xattr の書き込みが未確認 | 不採用 |
| Samba AD DC を k3s に置く | StatefulSet + hostNetwork 等 | GitOps に揃う | 特権コンテナ、固定 IP、53/88/389/445/636 等の公開、sysvol の xattr が要る。k3s の障害で認証が全滅する | 不採用 |
| Samba AD DC を LXC に置く | pbs と同じ LXC | 軽い | 非特権 LXC では `security.*` xattr を書けず、特権 LXC はホストとの分離が弱い | 不採用 |

### `sdc` の各役割の移設後の提供手段

| Option | Description | Strengths | Risks / Limitations | Notes |
|--------|-------------|-----------|---------------------|-------|
| zvol を iSCSI でゲストへ | `zfs-pool` を TrueNAS で import し、既存の zvol を extent にして、VM 152 / VM 201 のゲストが open-iscsi で接続する | 複製なし。中の FS・マウント先・hostPath が変わらない。Terraform の VM からディスクを外すだけ | ゲストの中のディスクは vzdump の対象外。Gen10 の 1GbE を全役割で分ける。TrueNAS の停止でディスクが消える | Nextcloud・Garage・移行中の NAS に採用 |
| zvol を iSCSI で PVE のストレージへ | hp-z440 が iSCSI のストレージとして LUN を持ち、VM のディスクにする | vzdump の対象に残せる | bpg/proxmox に iSCSI のストレージのリソースが無い。既存の LUN の割り当ては Experimental の `path_in_datastore` | 不採用 |
| ZFS over iSCSI / TrueNAS の Proxmox プラグイン | PVE が TrueNAS に zvol を作らせる | PVE の標準の操作に乗る | 標準の provider は TrueNAS(SCST)に非対応。プラグインは新しい zvol を作る方式で、既存の zvol の取り込みは未確認 | 不採用 |
| ファイルへ写して NFS | 各 zvol の中身を TrueNAS の dataset へ写し、NFS で出す | ARC と ZFS のスナップショットがファイル単位で効く | Nextcloud 339G の複製と gitops-apps の volume の変更が要る | 不採用(NAS の共有にだけ使う) |
| Nextcloud を hp-z440 の SSD(`local-lvm`)へ | 約 472G の空きに 339G を写す | ネットワークを通らない | steering の役割別の使い分け(実体は HDD)に反する。SSD の空きを使い切る | 不採用 |
| PBS のデータストアを NFS で | `subvol-202-disk-0` の dataset を NFS で hp-z440 に出し、LXC 202 へ bind mount | 複製なし | PBS の文書が扱わない置き場。`.chunks` の多数の小さいファイルを NFS で扱う。公式の可否は未確認 | 不採用(D-2) |
| PBS のデータストアを新しい zvol + iSCSI で | 新しい zvol を hp-z440 に iSCSI で出し、xfs でマウントして LXC 202 へ bind mount。313G を写す | PBS の文書が扱う「ローカルの FS」になる | 313G の複製と、PBS の停止の時間が要る | 採用(D-2) |
| PBS を TrueNAS の VM に移す | — | データストアがローカルになる | Gen10 の 8 GB に収まらない | 不採用 |

## Design Decisions

### Decision: Samba AD DC は TrueNAS の VM に置く
- **Context**: 要件 6。Proxmox クラスタには新しい VM を置く余裕が無い。NAS と DC を TrueNAS でまとめて管理したい(ユーザーの判断)。
- **Alternatives Considered**:
  1. Proxmox の VM
  2. TrueNAS 本体の Samba
  3. TrueNAS の Containers(Incus)
  4. TrueNAS の Apps(Docker)
  5. TrueNAS の VM
- **Selected Approach**: 5。ブリッジ接続。Gen10 の LAN ポートは 1 本なので、ホストの IP をブリッジへ移す。
- **Rationale**: 1 は資源が無い。2 は機能が無い。3 は 25.10 では実験的。4 は特権が要り、xattr の書き込みが未確認。
- **Trade-offs**: TrueNAS が自身の上の DC に AD 参加する循環依存になる。起動時に AD が FAULTED になり、最大約 10 分で自動で回復する見込み(未実測)。DC は 1 台で NAS の外に無い。ユーザーはこのリスクを受け入れている。

### Decision: 利用者の印は `uidNumber`
- **Context**: Samba AD には利用者とサービスアカウント(Keycloak の bind 用、メールの検索用)が同居する。グループによる Web の連携先ごとの認可は spec `keycloak-oidc` で撤去し、グループで連携先ごとの認可は持たない。
- **Alternatives Considered**:
  1. グループ(例: 利用者グループ)で区別する
  2. OU で区別する(検索ベースを分ける)
  3. 属性 `uidNumber` の有無で区別する
- **Selected Approach**: 3。利用者は必ず `uidNumber` を持ち、サービスアカウントは持たない。
- **Rationale**: winbind はグループか属性でしか利用者を絞れず、OU では絞れない。`idmap_ad` は `uidNumber` の無いアカウントを解決しないので、NAS では設定なしで効く。Keycloak・Dovecot・Postfix はフィルタに同じ条件を書くだけで済む。
- **Trade-offs**: 利用者を作るときに `uidNumber` を付け忘れると、その利用者はどこにも入れない(安全側に倒れる)。

### Decision: DC の LDAPS 証明書は Let's Encrypt(DNS-01)
- **Context**: Keycloak(k3s)、VPS の docker-mailserver、k3s の Dovecot が LDAPS で DC に接続する。既存の `ldap.conf`(両メール基盤)はシステムの CA バンドルを使う。
- **Alternatives Considered**:
  1. Samba の自己署名 CA を各クライアントへ配る
  2. 公開 CA の証明書を DC で取得する
- **Selected Approach**: 2。DC 上の certbot(Debian パッケージ、`python3-certbot-dns-cloudflare`)で `dc1.ad.fickledev.com` の証明書を取り、Cloudflare の DNS-01 は既存の `CLOUDFLARE_DNS01_API_TOKEN` を使う。
- **Rationale**: 自己署名 CA は DC を作り直すたびに変わり、gitops-apps と VPS に手で配り直す必要がある(要件 8.4 の再現性に反する)。公開 CA なら既存の `ldap.conf` をそのまま使え、Keycloak にも truststore が要らない。
- **Trade-offs**: DC が Cloudflare の DNS を書き換えられるトークンを持つ(VPS と同じトークン)。

### Decision: TrueNAS のアドレスは `192.168.1.10`
- **Context**: Gen10 は物理ホストで、Proxmox のノードではない。Proxmox ノードは `.2`(hp-z440)、`.3`(n100)、`.4`(akishima、将来のノード)。
- **Selected Approach**: `192.168.1.10`。ユーザーの決定で、発言は「proxmoxノードではないので10か20など別の場所にして」。`.10` は 2026-12-10 の読み取りで空いていた(上の「実機の読み取り調査」)。iSCSI と NFS は 172.16 側の `172.16.0.10`(`enp2s0f1`)で出す(決定 Q-17)。

### Decision: `sdc` の zvol はゲストの iSCSI で出し直す
- **Context**: 要件 9.2・9.3。移設後も Nextcloud・Garage・移行中の NAS が同じデータを使う。
- **Alternatives Considered**: 上の「`sdc` の各役割の移設後の提供手段」の表
- **Selected Approach**: `zfs-pool` を TrueNAS で import し、既存の zvol を iSCSI の extent にして、VM 152 と VM 201 のゲストの中から open-iscsi で接続する。
- **Rationale**: 中身を写さないので要件 9.3 の失う経路が最も少ない。ゲストの FS とマウント先が変わらないので、gitops-apps の hostPath と `agent_data_disks` が変わらない。PVE の iSCSI は Terraform で宣言できない。
- **Trade-offs**: Garage の `data_dir` が vzdump の退避から外れ、TrueNAS の日次スナップショット(7 世代)で置き換える。TrueNAS の停止・再起動で Nextcloud と Garage のディスクが消える。ユーザーが 2026-12-10 に推奨案で承認した(D-1)。

### Decision: PBS のデータストアは新しい zvol を iSCSI で hp-z440 に出す
- **Context**: 要件 9.2。PBS は hp-z440 の非特権 LXC 202 に残る。
- **Alternatives Considered**: NFS で既存の dataset を出す / 新しい zvol + iSCSI / PBS を TrueNAS へ移す
- **Selected Approach**: 新しい zvol `zfs-pool/pbs-datastore` を iSCSI で hp-z440 に出し、hp-z440 が xfs で `/mnt/pbs-datastore` にマウントし、LXC 202 の `mp0` を host の bind mount にする。中身(`ct/`・`vm/`・`.chunks`・`mail-backup/`)は PBS を止めて uid を保って写す。コンテナ内のパス `/mnt/zfs-pool-0` は変えない。
- **Rationale**: PBS の文書が扱うのはローカルの FS で、NFS は可否が書かれていない。
- **`mp0` の切り替え**(ユーザーの決定。発言は「q11 推奨で」): bpg/proxmox 0.111.1 では `mount_point` の変更が ForceNew で、`terraform/modules/container/main.tf` は `zfs_pools` と `bind_mounts` を 1 つの `mount_point` のリストにまとめるので、宣言だけを変えると LXC 202 は destroy と create になる([container.go L746-817](https://github.com/bpg/terraform-provider-proxmox/blob/v0.111.1/proxmoxtf/resource/container/container.go))。先に実機を `pct set 202 -mp0` で変え、その後に Terraform の宣言(`containers.pbs` の `container_bind_mounts`)を実機に合わせる。適用の前の `terraform plan` で replace が出ないことを関門にし、出たら適用しない(plan で replace が出ないかどうかは未検証)。戻し方は `pct set 202 -mp0` で元の設定に戻す。`ignore_changes` はモジュールを gitea の LXC と共用しているため使わない。
- **Trade-offs**: 313G の複製と PBS の停止が要る。ユーザーが 2026-12-10 に推奨案で承認した(D-2)。

### Decision: DC の退避は `samba-tool domain backup offline` を PBS へ
- **Context**: DC の VM は vzdump の対象外。
- **Alternatives Considered**: 1. TrueNAS の zvol の定期スナップショット 2. `samba-tool domain backup offline` の tar を `proxmox-backup-client` で PBS へ
- **Selected Approach**: 2。日次の systemd timer、失敗は `notify-failure@`。
- **Rationale**: Samba の公式の退避で整合が取れる。PBS の世代・検証と、spec `backup-durability-and-alerting` のオフサイトに乗る。1 は DC と同じディスクに残り、宅外に出る経路が無い。
- **世代の整理**: vzdump の `prune-backups` は vm / ct の自ノードのグループにしか効かず、host 型の `host/samba-ad` には効かない。DC 用のトークンは `DatastoreBackup` だけで自分では prune できないので、PBS 側の prune job(`store`・`ns`・`max-depth`・`schedule`・`keep-*`。[Maintenance Tasks](https://pbs.proxmox.com/docs/maintenance.html))を `pbs` role で宣言し、`keep-last` を `pbs_backup_keep_last` に揃える。
- **Trade-offs**: PBS に DC 用の API トークンが要る。PBS のデータストアも `sdc` にあるので、オフサイトができるまでは DC と同じディスクに残る。ユーザーが 2026-12-10 に推奨案で承認した(D-3)。

### Decision: `sdb` は TrueNAS でも `zfs-backup` プールの zvol を VM 152 に出す
- **Context**: 要件 9.5・10。spec `nextcloud-k3s-migration` のタスク 11 は `sdb` を ZFS プール `zfs-backup` にし、zvol を VM 152 の `/var/lib/nextcloud-backup`(xfs)に渡す。
- **Selected Approach**: タスク 11 が完了済みなら、`zfs-backup` を import して zvol を iSCSI で VM 152 に出す。未完了なら、TrueNAS 上に同じ形(プール `zfs-backup`、zvol、VM 152 の xfs の `/var/lib/nextcloud-backup`)を作る。
- **Rationale**: どちらの順で進んでも、gitops-apps の退避の CronJob(hostPath `/var/lib/nextcloud-backup/restic`)と同 spec の要件 8 の条件がそのまま使える。

## Risks & Mitigations
- DC の停止でメールと NAS の認証が止まる — Kanidm と同じ単一障害点。spec `keycloak-oidc` の完了後は OIDC の認証も止まる。DC の VM は Proxmox のゲストではないので、PBS の vzdump(`pbs_backup_targets`)の対象にならない。退避の方法は設計で決める。
- TrueNAS の起動時に DC が未起動だと AD が FAULTED になる — 受け入れたリスク。最大約 10 分で自動で回復する見込み(未実測)。
- 利用者に `givenName` / `sn` / `mail` / `uidNumber` が欠けると、Keycloak・メールのいずれかで入れない — 利用者を作る手順で 4 属性を必須にする。
- Samba の既定の最長パスワード有効期間(42 日)で、パスワードが期限切れになる — `samba-tool domain passwordsettings set --max-pwd-age=0` で Kanidm と同じ「期限なし」にする。
- OPNsense の Query Forwarding(手作業)が失われると、AD のドメインが解決できない — Gatus の DNS 監視を置き換えて検知する。
- Gen10 の 8 GB は TrueNAS の公式の目安を下回る — DC の VM のメモリを小さく取る。ARC が小さくなり、iSCSI と NFS の読み出しは HDD に落ちやすい。
- TrueNAS の停止で、Nextcloud・Garage(CNPG の WAL の退避先)・PBS・NAS・DC が同時に止まる — hp-z440 側はマウントを前提に k3s と LXC 202 を起動させ、マウントが無いまま起動ディスクへ書き込む経路を作らない。
- hp-z440 で `zpool upgrade` を実行すると、TrueNAS 25.10 で import できなくなりうる — export の直前に 2.4 の feature が disabled であることを確かめる。
- Gen10 の 1GbE を、iSCSI(Nextcloud・Garage・PBS)、NFS(Nextcloud の `/mnt/smb`)、SMB、DC が分け合う — 夜間の PBS(04:30)と Nextcloud の退避が重なる。

### Infisical の `prod` のキー(2026-12-09、キー名だけを取得。全 102 キー)
- 本 spec に関係する実在のキー: `MAIL_LDAP_SEARCH_PASSWORD`(Kanidm の検索用トークン。AD 用は新設の `MAIL_AD_SEARCH_PASSWORD` に置き、メールの切り替えまで上書きしない。Kanidm の撤去の段階で消す)、`NAS_SMB_SYNC_KANIDM_TOKEN`、`NEXTCLOUD_SMB_PASSWORD`、`NEXTCLOUD_SMB_USER`、`CLOUDFLARE_DNS01_API_TOKEN`、`NEXTCLOUD_MAIL_SMTP_SALT`、`NEXTCLOUD_MAIL_SMTP_PASSWORD`、`MAIL_MASTER_PASSWORD`。
- 新設を予定するキー(`TF_VAR_samba_ad_admin_password`、`MAIL_AD_SEARCH_PASSWORD`)は未登録。`samba_ad_dc`(Ansible、`lookup('env')`)と `terraform-truenas` が同じ値を使うので、`TF_VAR_` 付きのキーを 1 つだけ持つ(design.md の Data Contracts)。

## References
- [TrueNAS 25.10 Creating a Network Bridge](https://www.truenas.com/docs/scale/25.10/scaletutorials/network/containernasbridge/) — NIC 1 本でのブリッジの作成
- [TrueNAS 25.10 Containers](https://www.truenas.com/docs/scale/25.10/scaletutorials/containers/) — Containers は実験的
- [FreeNAS 11.3-RC1 Release Notes](https://www.truenas.com/docs/_archive/corereleasenotes/freenas/11.3/11.3rc1) — DC 機能の削除
- [Kerberos KDC on TrueNAS](https://forums.truenas.com/t/kerberos-kdc-on-truenas/66146)
- [NAS-108823](https://ixsystems.atlassian.net/browse/NAS-108823)、[How to configure a Domain Controller / Active Directory](https://www.truenas.com/community/threads/how-to-configure-a-domain-controller-active-directory.88283/) — NAS 上の DC の循環依存
- [Samba ML 2020-02](https://lists.samba.org/archive/samba/2020-February/228653.html) — コンテナでの DC
- [truenas/terraform-provider-truenas](https://github.com/truenas/terraform-provider-truenas)、[公開の告知](https://forums.truenas.com/t/the-official-truenas-terraform-provider-now-available-for-deployment/67959)
- [docker-mailserver v16.0.0 auth-ldap.conf.ext](https://github.com/docker-mailserver/docker-mailserver/blob/v16.0.0/target/dovecot/auth-ldap.conf.ext)、[ldap.sh](https://github.com/docker-mailserver/docker-mailserver/blob/v16.0.0/target/scripts/startup/setup.d/ldap.sh)、[LDAP provisioner docs](https://github.com/docker-mailserver/docker-mailserver/blob/v16.0.0/docs/content/config/account-management/provisioner/ldap.md)
- [Dovecot Config File Syntax (2.4)](https://doc.dovecot.org/main/core/settings/syntax.html)
- [truenas/middleware TS-25.10.8](https://github.com/truenas/middleware/tree/TS-25.10.8) — PAM・sshd・smb.conf・idmap・VM のメモリ・pool の import・iSCSI の extent・設定の退避
- [TrueNAS 25.10 Hardware Guide](https://www.truenas.com/docs/scale/25.10/gettingstarted/scalehardwareguide/)、[25.10 Release Notes](https://www.truenas.com/docs/scale/25.10/gettingstarted/versionnotes/)、[Importing a Pool](https://www.truenas.com/docs/scale/25.10/scaletutorials/storage/importpoolscale/)、[SSH Service](https://www.truenas.com/docs/scale/25.10/scaletutorials/systemsettings/services/sshservicescale/)、[Backing Up TrueNAS](https://www.truenas.com/docs/scale/25.10/gettingstarted/configure/setupbackupscale/)
- [pve-storage の ZFSPoolPlugin.pm](https://git.proxmox.com/?p=pve-storage.git;a=blob_plain;f=src/PVE/Storage/ZFSPoolPlugin.pm;hb=HEAD) — `activate_storage`
- [systemd.mount](https://www.freedesktop.org/software/systemd/man/latest/systemd.mount.html) — `_netdev` の有無と `local-fs.target` / `remote-fs.target`
- [OpenZFS 2.4.0](https://github.com/openzfs/zfs/releases/tag/zfs-2.4.0)、[zpool-features(7)](https://openzfs.github.io/openzfs-docs/man/master/7/zpool-features.7.html)
- [PVE Storage](https://pve.proxmox.com/pve-docs/chapter-pvesm.html)、[PBS Storage](https://pbs.proxmox.com/docs/storage.html)、[PBS Installation](https://pbs.proxmox.com/docs/installation.html)
- [truenas/terraform-provider-truenas](https://github.com/truenas/terraform-provider-truenas)、[truenas-proxmox-plugin](https://github.com/truenas/truenas-proxmox-plugin)

## NAS のデータ移行の記録

移行元は VM 201 の `/srv/nas-data`、移行先は TrueNAS の `zfs-pool/nas/smb`。

### 移行前の構成(2026-12-30)

共有している `/srv/nas-data/smb`(SMB・NFS)と、共有していない空の `/srv/nas-data/shares` がある。

- 共有は `smb` だけ。`/home` にあるのは SSH の鍵とシェルの初期ファイルで、利用者のデータは無い。
- シンボリックリンク・ハードリンク・特殊ファイルは無い。TrueNAS と SMB で扱えない名前と、大文字小文字だけが違う名前は無い。
- 拡張属性は Samba の `user.DOSATTRIB` だけで、属性は無し・アーカイブ・ディレクトリのみ(隠し・読み取り専用・システムは無い)。写さない。
- 初回の写しの後の移行先は、件数と合計サイズが移行元と一致した。

### 最終の差分と突き合わせ(2026-12-30)

Nextcloud を保守モードにし、VM 201 の `smbd` を止めて無効にした状態で最終の差分を写した。

- ファイル・ディレクトリの件数とファイルの合計サイズが一致した。`du -sb` の差はディレクトリ自体の大きさが ext4 と ZFS で違う分。
- `rsync -rn --checksum`(移行元 → 移行先)は終了コード 0、標準エラー出力なし、差分 0 行。
- 移行先だけにあるファイルは、突き合わせの時点で無かった。

### 切り替え後の読み書き

- AD の利用者と Nextcloud は、互いが作ったファイルを読み書きできる。
- Nextcloud のコンテナから、AD の利用者が所有するファイルに任意の更新日時を設定する操作(`touch -d`)は `Operation not permitted` になる。`occ files:put` による上書きは成功する。
