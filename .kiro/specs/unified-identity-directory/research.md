# Research & Design Decisions

## Summary
- **Feature**: `unified-identity-directory`
- **Discovery Scope**: Complex Integration(Samba AD DC と TrueNAS の構築、NAS とメール基盤の認証の移し替え、HDD の移設と NAS のデータ移行)
- **Key Findings**:
  - TrueNAS 本体は AD DC の機能を持たない。DC は TrueNAS 25.10 の VM(libvirt)に置ける。LAN ポートが 1 本の Gen10 では、ホストの IP をブリッジへ移し、VM をブリッジ接続にする。TrueNAS を自身の上の DC に参加させる構成は循環依存で、起動時に AD が一時的に FAULTED になる
  - docker-mailserver v16.0.0 は Samba AD を相手にしても、既定の `auth-ldap.conf.ext` を空にする `user-patches.sh` が要らない。公式の上書き経路 `dovecot.cf`(→ `local.conf`)で、既定の `passdb ldap` に `bind = yes` を足し、`fields` の `user` と `password` の 2 値を上書きすれば、認証が成立し、エラーも出ない
  - 「利用者」と「サービスアカウント」の区別は、グループではなく RFC2307 の `uidNumber` 属性の有無で付けられる。Keycloak の `customUserSearchFilter`、Dovecot / Postfix のフィルタ、NAS の winbind(`idmap_ad`)のすべてで同じ規則が効くことを実験で確かめた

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
  - VM(libvirt)は 25.10 で正式な機能。NIC はブリッジか macvlan で、macvlan ではホストから VM に届かない。NIC が 1 本の場合は、ホストの IP を外してブリッジを作り、IP をブリッジへ移す。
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

### k3s の Dovecot 2.4.0 の LDAP 認証とアドレス解決(実験)
- **Context**: `mailbox` は docker-mailserver ではなく素の Dovecot。要件 5.3 のアドレス解決を Samba AD で行えるか。
- **Sources Consulted**: 実験: `docker.io/dovecot/dovecot@sha256:d37fe58e...`(`gitops-apps/apps/mailbox/deployment.yaml` の固定値と同じダイジェスト、2.4.0)
- **Findings**:
  - `passdb ldap { ldap_auth_dn; ldap_auth_dn_password; bind = yes; passdb_ldap_filter = (&(objectClass=user)(sAMAccountName=%{user})(uidNumber=*)) }` で、検索してから bind する方式が成立した(誤パスワードは拒否、サービスアカウントは拒否)。
  - `userdb ldap` を `userdb_ldap_filter = (&(objectClass=user)(uidNumber=*)(|(sAMAccountName=%{user | username})(mail=%{user})))`、`fields { user = %{ldap:sAMAccountName | lower}; home = /srv/vmail/%{ldap:sAMAccountName | lower} }` にすると、`bob`・`bob@exp.test`・`BOB` のいずれも利用者 `bob` と同じ home に解決し、存在しないアドレスとサービスアカウントは `doesn't exist` になった。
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

## Risks & Mitigations
- DC の停止でメールと NAS の認証が止まる — Kanidm と同じ単一障害点。spec `keycloak-oidc` の完了後は OIDC の認証も止まる。DC の VM は Proxmox のゲストではないので、PBS の vzdump(`pbs_backup_targets`)の対象にならない。退避の方法は設計で決める。
- TrueNAS の起動時に DC が未起動だと AD が FAULTED になる — 受け入れたリスク。最大約 10 分で自動で回復する見込み(未実測)。
- 利用者に `givenName` / `sn` / `mail` / `uidNumber` が欠けると、Keycloak・メールのいずれかで入れない — 利用者を作る手順で 4 属性を必須にする。
- Samba の既定の最長パスワード有効期間(42 日)で、パスワードが期限切れになる — `samba-tool domain passwordsettings set --max-pwd-age=0` で Kanidm と同じ「期限なし」にする。
- OPNsense の Query Forwarding(手作業)が失われると、AD のドメインが解決できない — Gatus の DNS 監視を置き換えて検知する。

### Infisical の `prod` のキー(2026-12-09、キー名だけを取得。全 102 キー)
- 本 spec に関係する実在のキー: `MAIL_LDAP_SEARCH_PASSWORD`(Kanidm の検索用トークン。AD 用は新設の `MAIL_AD_SEARCH_PASSWORD` に置き、メールの切り替えまで上書きしない。Kanidm の撤去の段階で消す)、`NAS_SMB_SYNC_KANIDM_TOKEN`、`NEXTCLOUD_SMB_PASSWORD`、`NEXTCLOUD_SMB_USER`、`CLOUDFLARE_DNS01_API_TOKEN`、`NEXTCLOUD_MAIL_SMTP_SALT`、`NEXTCLOUD_MAIL_SMTP_PASSWORD`、`MAIL_MASTER_PASSWORD`。
- 新設を予定するキー(`SAMBA_AD_ADMIN_PASSWORD`、`MAIL_AD_SEARCH_PASSWORD`)は未登録。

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
