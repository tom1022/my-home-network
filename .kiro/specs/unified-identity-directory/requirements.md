# Requirements Document

## Project Description (Input)
Kanidm を Samba AD DC + Keycloak に置き換え、全サービスのアカウントを統一する。アカウントの源は Samba AD とし、SMB(NT ハッシュ/Kerberos)・LDAP・Kerberos を Samba AD が、OIDC と Passkey を Keycloak(Samba AD を LDAP federation で参照)が担う。サービスごとの独自アカウントや、ログインパスワードとは別の資格情報(Kanidm の RADIUS 秘密・アプリケーションパスワード)は使わない。

## Introduction
ホームラボのすべてのサービス・アプリケーションのアカウントを、1 つの統合アカウントに揃える。サービスごとの独自アカウントは認めない。

現在の IdP である Kanidm は Kerberos・NT ハッシュ・LDAP 書き込みを持たず、LDAP は bind と search だけを提供する。そのため SMB はログインパスワードで認証できず、メールは Kanidm のアプリケーションパスワードで LDAP bind する経路になっている。これらはログインパスワードとは別の資格情報であり、統一の要件を満たさない。

本 spec は Kanidm を Samba AD DC と Keycloak に置き換える。アカウントの源は Samba AD とし、SMB・LDAP・Kerberos を Samba AD が、OIDC と Passkey を Keycloak が担う。Keycloak は Samba AD を LDAP federation で参照し、アカウントを独自に持たない。

## Boundary Context
- **In scope**:
  - Samba AD DC と Keycloak の構築と、統合アカウントの源を Samba AD にすること
  - Kanidm に依存する現行の連携すべての移し替え
    - OIDC クライアント(`terraform-kanidm/oauth2_clients.tf`): argocd, gitea, nextcloud, hermes-dashboard, forward-auth(oauth2-proxy。背後に Home Assistant・Garage 等)
    - Cloudflare Access の識別提供元(`terraform/cloudflare_zero_trust.tf`。console-pi の管理画面群)
    - LDAP: メール基盤(VPS の docker-mailserver の Postfix / Dovecot と k3s の `mailbox` の Dovecot。検索用サービスアカウント `mail-ldap-search` を含む)
    - POSIX ログイン: NAS(`ansible/roles/kanidm_unixd`)
    - SMB: NAS(インベントリの `nas`)の共有
  - Kanidm を介さない独自アカウントの統合アカウントへの置き換え: Home Assistant の独自ユーザー、Gitea のローカル管理者 `gitea_admin`
  - Kanidm とその連携のための構成(`terraform-kanidm/`、`kanidm_unixd`、k3s 上の `kanidm`、`ldaps.kanidm.fickledev.com` の名前解決と公開経路)の撤去
- **Out of scope**:
  - HPE MicroServer Gen10 の新 NAS の導入(別 spec)
  - Guacamole(廃止済み)。`terraform/cloudflare_zero_trust.tf` の Access アプリ・ポリシー・トンネルと、それらが参照する Kanidm の識別提供元リソースを含む
  - dev-platform 系(devplatform-gateway, dev-platform-services, dev-platform-workspace。廃止予定)。oauth2-proxy の `--extra-jwt-issuers` 等、dev-platform 系に残る Kanidm への参照を含む
  - TrueNAS の採用(管理 UI がローカル admin しか使えず、統一の要件に反する)
- **Adjacent expectations**:
  - spec `nas-smb-kanidm-auth`(RADIUS 秘密を Samba tdbsam へ同期する計画)は、本 spec の採用により不要になる。本 spec はその spec を変更しない
  - console-pi の Beszel は Cloudflare Access が渡すメールアドレス(`beszel_hub_trusted_user_email`)で利用者を照合しており、統合アカウントのメールアドレスの形式に追従する必要がある
  - 人間の利用者を公開リポジトリで宣言しない現行の境界(`terraform-kanidm/identities.tf` 冒頭)は、移行先でも保つ

## Requirements

### Requirement 1: アカウントの単一の源
**Objective:** As a 管理者, I want すべてのサービス・アプリケーションのアカウントが 1 つの統合アカウントであること, so that サービスごとにアカウントや資格情報を持たずに済む

#### Acceptance Criteria
1. The 統合アカウント基盤 shall 利用者のアカウントを Samba AD だけに持つ
2. The 統合アカウント基盤 shall 本 spec の対象のすべての連携先で、同じアカウント名と同じログインパスワードによる認証を成立させる
3. The 統合アカウント基盤 shall サービスごとの独自アカウント(連携先のローカルユーザー)を利用者の認証に使わない
4. The 統合アカウント基盤 shall ログインパスワードとは別の資格情報(RADIUS 秘密・アプリケーションパスワード等)を利用者の認証に使わない
5. The Keycloak shall 利用者のアカウントを Samba AD から LDAP federation で参照し、Keycloak 独自の利用者アカウントで認証しない

### Requirement 2: SMB の認証
**Objective:** As a 利用者, I want NAS の SMB 共有に統合アカウントのログインパスワードで接続できること, so that NAS 専用の資格情報を持たずに済む

#### Acceptance Criteria
1. When 利用者が統合アカウントのアカウント名とログインパスワードで NAS(インベントリの `nas`)の SMB 共有に接続する, the NAS SMB サービス shall NT ハッシュまたは Kerberos による認証で接続を許可する
2. If 利用者が誤ったパスワードで接続する, then the NAS SMB サービス shall 接続を拒否する
3. The NAS SMB サービス shall NAS 上に利用者ごとの SMB 用資格情報を別に登録・同期することなく、Samba AD のアカウントで認証する

### Requirement 3: POSIX ログイン
**Objective:** As a 利用者, I want NAS への SSH ログインを統合アカウントで行えること, so that Kanidm の撤去後もホストへのログイン経路が保たれる

#### Acceptance Criteria
1. When 利用者が統合アカウントで NAS に SSH ログインする, the NAS shall Samba AD のアカウントでユーザー・グループを解決し、ログインを許可する
2. The NAS shall `kanidm_unixd`(kanidm-unixd と PAM/NSS)に依存せずにユーザー・グループを解決する

### Requirement 4: OIDC と Passkey
**Objective:** As a 利用者, I want Web サービスに統合アカウントで OIDC ログインでき、Passkey も使えること, so that ブラウザ経由のサービスを同じアカウントで使える

#### Acceptance Criteria
1. The Keycloak shall Boundary Context に列挙した OIDC クライアントと Cloudflare Access の識別提供元を、Kanidm の代わりに受け持つ
2. When 利用者が各連携先へ統合アカウントでログインする, the Keycloak shall Samba AD のアカウントとログインパスワードで認証し、連携先へ ID トークンを発行する
3. Where 利用者が Passkey を登録している, the Keycloak shall Passkey による認証を受け付ける
4. When 利用者が移し替え後の各連携先にログインする, the 各連携先 shall 移し替え前と同じ利用者を同じ利用者として扱う(Nextcloud の uid、Gitea・ArgoCD の利用者等)
5. The 統合アカウント基盤 shall 統合アカウントを持つ利用者に、すべての連携先へのアクセスを許可し、グループによる連携先ごとの認可を持たない
6. The Keycloak shall 現在の Kanidm(ドメイン既定 `credential_type_minimum = mfa`)と同じく、すべての連携先へのログインでパスワード単体での認証を受け付けない

### Requirement 5: メールの認証
**Objective:** As a 利用者, I want メールクライアントを統合アカウントのログインパスワードで使えること, so that アプリケーションパスワードを別に発行せずに済む

#### Acceptance Criteria
1. When 利用者がメールクライアントから統合アカウントのアカウント名とログインパスワードで IMAP・SMTP 送信に認証する, the メール基盤 shall 認証を許可する
2. If 利用者が誤ったパスワードで認証する, then the メール基盤 shall 認証を拒否する
3. The メール基盤 shall 宛先アドレスと利用者の対応を、Samba AD のアカウントから解決する
4. The メール基盤 shall Kanidm のアプリケーションパスワード(`spn=%{user},app=mail` による bind)と、それを成立させるための docker-mailserver 既定設定の打ち消しに依存しない

### Requirement 6: パスワードの一元的な変更
**Objective:** As a 利用者, I want ログインパスワードを 1 か所で変更すればすべての連携先に反映されること, so that 連携先ごとにパスワードを変更せずに済む

#### Acceptance Criteria
1. When 利用者がログインパスワードを変更する, the 統合アカウント基盤 shall 変更後のパスワードを SMB・LDAP・Kerberos・OIDC・メールのすべての認証に反映する
2. When 利用者がログインパスワードを変更する, the 統合アカウント基盤 shall 変更前のパスワードでの認証をすべての連携先で拒否する

### Requirement 7: Kanidm の撤去
**Objective:** As a 管理者, I want 移し替えの完了後に Kanidm とその連携のための構成が残らないこと, so that 認証基盤が 1 系統に定まる

#### Acceptance Criteria
1. When すべての連携先の移し替えが完了する, the 構成 shall Kanidm(k3s 上の `kanidm`)とその公開経路・名前解決(`kanidm.fickledev.com`、`ldaps.kanidm.fickledev.com`)を撤去する
2. When すべての連携先の移し替えが完了する, the 構成 shall `terraform-kanidm/`(HCP Terraform ワークスペース `kanidm-identity` を含む)と `ansible/roles/kanidm_unixd` を撤去する
3. When Kanidm を撤去する, the 構成 shall Kanidm にだけ使っていたシークレット(OIDC クライアント秘密・API トークン等)を Infisical から削除する
4. The 構成 shall 撤去後に、リポジトリと稼働中の構成に Kanidm への参照を残さない。ただし Out of scope に挙げた Guacamole・dev-platform 系の構成と、過去の spec 文書に残る参照は除く

### Requirement 8: 宣言的な管理
**Objective:** As a 管理者, I want 統合アカウント基盤の構成を IaC で再現できること, so that 作り直しても同じ状態に戻せる

#### Acceptance Criteria
1. The 構成 shall Samba AD DC と Keycloak の構成(LDAP federation・OIDC クライアント)を、本リポジトリまたは `gitops-apps` のコードで宣言する
2. The 構成 shall 人間の利用者を公開リポジトリで宣言しない
3. The 構成 shall シークレットを Infisical から供給し、リポジトリに平文で置かない
4. When 構成の適用を繰り返す, the 構成 shall 2 回目以降に変更を生じさせない
