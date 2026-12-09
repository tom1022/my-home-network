# Requirements Document

## Project Description (Input)
Samba AD DC を全サービスのアカウントの源とし、HPE MicroServer Gen10 の TrueNAS Community Edition 上の VM で動かす。TrueNAS を Samba AD に参加させ、NAS の SMB 認証と POSIX ログイン、メール基盤(VPS の docker-mailserver と k3s の Dovecot)の認証を Samba AD に移す。現 NAS(Proxmox VM 201)のデータを TrueNAS へ移し、Nextcloud の NAS 共有の参照先を切り替えたうえで VM 201 を撤去する。TrueNAS 本体の導入と宣言、hp-z440 の HDD 2 台(`sdc`、`sdb`)の Gen10 への移設、PBS のデータストアの移行、Nextcloud の宅内の退避先は spec `truenas-storage-consolidation` が扱う。Keycloak による OIDC と Passkey、Kanidm の撤去は spec `keycloak-oidc` が扱う。

## Introduction
ホームラボのすべてのサービス・アプリケーションのアカウントを、1 つの統合アカウントに揃える。サービスごとの独自アカウントは認めない。

現在の IdP である Kanidm は Kerberos・NT ハッシュ・LDAP 書き込みを持たず、LDAP は bind と search だけを提供する。そのため SMB はログインパスワードで認証できず、メールは Kanidm のアプリケーションパスワードで LDAP bind する経路になっている。これらはログインパスワードとは別の資格情報であり、統一の要件を満たさない。

本 spec は統合アカウントの源を Samba AD DC とし、SMB・LDAP・Kerberos を Samba AD が担う。Proxmox クラスタには新しい VM を置く余裕が無いため、DC は HPE MicroServer Gen10 の TrueNAS 上の VM に置き、NAS と DC を TrueNAS でまとめて管理する。Gen10 はメモリ 8GB、NIC 2 つ(LAN 側とストレージ側)である。NAS は TrueNAS に移り、Samba AD のアカウントで SMB と SSH を受ける。メール基盤は Samba AD に LDAPS で直接つなぐ。OIDC と Passkey(Keycloak)は spec `keycloak-oidc` が扱い、それまでは Kanidm が OIDC を担う。

## Boundary Context
- **In scope**:
  - Samba AD DC の構築(TrueNAS 上の VM、ブリッジ接続)と、統合アカウントの源を Samba AD にすること
  - TrueNAS の AD 参加と、NAS の SMB の認証・POSIX ログイン(SSH)
  - 現 NAS(Proxmox VM 201)から TrueNAS へのデータ移行、Nextcloud の NAS 共有の参照先の切り替え、VM 201 の撤去
  - メール基盤の認証の Samba AD への切り替え: VPS の docker-mailserver の Postfix / Dovecot と k3s の `mailbox` の Dovecot が Samba AD に LDAPS で直接つなぐ。Kanidm の検索用サービスアカウント `mail-ldap-search` の置き換えを含む
  - メール基盤のシステム用アカウントの、Samba AD のサービスアカウントへの置き換え: VPS の docker-mailserver の `noreply`(通知送信専用)と、Dovecot の master user `mailmaster`(Nextcloud Mail の代理接続用。k3s の `mailbox` と VPS の両方)
- **Out of scope**:
  - spec `truenas-storage-consolidation` が扱うもの: Gen10 の TrueNAS 本体の導入と、その構成(ネットワーク、プール、NFS、iSCSI、scrub、SSH のサービス)の宣言、hp-z440 の HDD 2 台(`sdc`、`sdb`)の Gen10 への移設と移設後の各役割の消費者への出し直し、PBS のデータストアの移行、Nextcloud の宅内の退避先
  - spec `keycloak-oidc` が扱うもの: Keycloak(k3s)の構築と Samba AD への LDAP federation、OIDC と Passkey、Web の連携先の移し替え、Home Assistant の OIDC 化、Proxmox VE の OIDC realm とシステム用アカウント、ArgoCD のローカル `admin` の無効化、ArgoCD と Cloudflare Access のグループによる認可の撤去、Kanidm とその連携のための構成の撤去、全経路でのパスワードの一元性の確認
  - TrueNAS の管理 UI へのログイン。ローカル admin を使う(AD 利用者の Web UI ログインが Enterprise 限定のため。steering `product.md` の例外)
  - ホストの OS ログイン(k3s・VPS・console-pi・PVE ノード)
- **Adjacent expectations**:
  - spec `keycloak-oidc` は、本 spec の Samba AD を LDAP federation で参照する。Kanidm の撤去は、本 spec の NAS の移行とメール認証の切り替えの完了後に `keycloak-oidc` が行う。本 spec の期間中、Web サービスの OIDC は Kanidm のまま
  - 本 spec は spec `truenas-storage-consolidation` に依存する。DC の VM の zvol を `zfs-pool` に置くため、DC の構築は同 spec による `sdc` の移設の後に行う。依存は一方向で、同 spec は本 spec に依存しない
  - spec `nas-smb-kanidm-auth`(RADIUS 秘密を Samba tdbsam へ同期する計画)は、本 spec の採用により不要になる。本 spec はその spec を変更しない
  - 人間の利用者を公開リポジトリで宣言しない現行の境界(`terraform-kanidm/identities.tf` 冒頭)は、移行先でも保つ

## Requirements

### Requirement 1: アカウントの単一の源
**Objective:** As a 管理者, I want すべてのサービス・アプリケーションのアカウントが 1 つの統合アカウントであること, so that サービスごとにアカウントや資格情報を持たずに済む

#### Acceptance Criteria
1. The 統合アカウント基盤 shall 利用者のアカウントを Samba AD だけに持つ
2. The 統合アカウント基盤 shall 本 spec の対象のすべての連携先で、同じアカウント名と同じログインパスワードによる認証を成立させる
3. The 統合アカウント基盤 shall サービスごとの独自アカウント(連携先のローカルユーザー)を利用者の認証に使わない
4. The 統合アカウント基盤 shall ログインパスワードとは別の資格情報(RADIUS 秘密・アプリケーションパスワード等)を利用者の認証に使わない。統合アカウントでのログインを経て発行され、そのアカウントに紐づき失効できるトークン(Nextcloud の Login Flow v2 で発行されるアプリパスワード、Home Assistant の長期アクセストークン等)は、ログインパスワードとは別の資格情報に当たらない

### Requirement 2: SMB の認証
**Objective:** As a 利用者, I want NAS の SMB 共有に統合アカウントのログインパスワードで接続できること, so that NAS 専用の資格情報を持たずに済む

#### Acceptance Criteria
1. When 利用者が統合アカウントのアカウント名とログインパスワードで NAS(TrueNAS)の SMB 共有に接続する, the NAS SMB サービス shall NT ハッシュまたは Kerberos による認証で接続を許可する
2. If 利用者が誤ったパスワードで接続する, then the NAS SMB サービス shall 接続を拒否する
3. The NAS SMB サービス shall NAS 上に利用者ごとの SMB 用資格情報を別に登録・同期することなく、Samba AD のアカウントで認証する

### Requirement 3: POSIX ログイン
**Objective:** As a 利用者, I want NAS への SSH ログインを統合アカウントで行えること, so that Kanidm の撤去後もホストへのログイン経路が保たれる

#### Acceptance Criteria
1. When 利用者が統合アカウントで NAS(TrueNAS)に SSH ログインする, the NAS shall Samba AD のアカウントでユーザー・グループを解決し、ログインを許可する
2. The NAS shall Kanidm(`kanidm_unixd`)に依存せずにユーザー・グループを解決する

### Requirement 4: TrueNAS の AD 参加
**Objective:** As a 管理者, I want TrueNAS を Samba AD に参加させること, so that NAS と DC を TrueNAS でまとめて管理できる

#### Acceptance Criteria
1. The TrueNAS shall Samba AD のドメインに参加する

### Requirement 5: メールの認証
**Objective:** As a 利用者, I want メールクライアントを統合アカウントのログインパスワードで使えること, so that アプリケーションパスワードを別に発行せずに済む

#### Acceptance Criteria
1. When 利用者がメールクライアントから統合アカウントのアカウント名とログインパスワードで IMAP・SMTP 送信に認証する, the メール基盤 shall 認証を許可する
2. If 利用者が誤ったパスワードで認証する, then the メール基盤 shall 認証を拒否する
3. The メール基盤 shall 宛先アドレスと利用者の対応を、Samba AD のアカウントから解決する
4. The メール基盤 shall Kanidm のアプリケーションパスワード(`spn=%{user},app=mail` による bind)と、それを成立させるための docker-mailserver 既定設定の打ち消しに依存しない
5. The メール基盤 shall `noreply`(VPS の docker-mailserver の通知送信用)と master user `mailmaster`(k3s の `mailbox` と VPS の両方)を、Samba AD のサービスアカウントとして Samba AD で認証する

### Requirement 6: Samba AD DC の置き場
**Objective:** As a 管理者, I want Samba AD DC を Gen10 の TrueNAS 上で動かすこと, so that Proxmox クラスタに新しい VM を置かずに統合アカウントの源を持てる

#### Acceptance Criteria
1. The Samba AD DC shall Gen10 の TrueNAS 上の VM で稼働する
2. The Samba AD DC の VM shall ブリッジ接続で LAN につながる

### Requirement 7: NAS のデータ移行と旧 NAS の撤去
**Objective:** As a 管理者, I want 現 NAS のデータを TrueNAS へ移して旧 NAS を撤去すること, so that NAS が TrueNAS の 1 台に定まる

#### Acceptance Criteria
1. The 移行作業 shall 現 NAS(Proxmox VM 201)の共有のデータを TrueNAS へ移す
2. The 移行作業 shall 移行の前後で、共有のファイルの件数と合計サイズを突き合わせ、結果を記録する
3. If 突き合わせで差異が見つかる, then the 移行作業 shall Nextcloud の参照先の切り替えと VM 201 の撤去を行わない
4. When データの移行が完了する, the Nextcloud shall NAS の共有の参照先を TrueNAS に切り替える
5. When Nextcloud の参照先の切り替えが完了する, the 構成 shall VM 201 を Proxmox と宣言の両方から撤去する

### Requirement 8: 宣言的な管理
**Objective:** As a 管理者, I want 統合アカウント基盤の構成を IaC で再現できること, so that 作り直しても同じ状態に戻せる

#### Acceptance Criteria
1. The 構成 shall Samba AD DC と、TrueNAS のうち本 spec が扱う構成(DC の VM、AD 参加、共有)を、本リポジトリまたは `gitops-apps` のコードで宣言する
2. The 構成 shall 人間の利用者を公開リポジトリで宣言しない
3. The 構成 shall シークレットを Infisical から供給し、リポジトリに平文で置かない
4. When 構成の適用を繰り返す, the 構成 shall 2 回目以降に変更を生じさせない
