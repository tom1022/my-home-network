# Requirements Document

## Project Description (Input)
Keycloak を k3s に構築し、spec `unified-identity-directory` の Samba AD を LDAP federation で参照させて、Web サービスの OIDC と Passkey を担わせる。範囲は次のとおり。

- Keycloak(k3s)の構築と、Samba AD への LDAP federation
- OIDC と Passkey
- Web の連携先の移し替え(Kanidm の OIDC クライアントと Cloudflare Access の識別提供元)
- Home Assistant の OIDC 化
- Proxmox VE の OIDC realm
- Proxmox VE のシステム用アカウント
- ArgoCD のローカル `admin` の無効化
- ArgoCD と Cloudflare Access のグループによる認可の撤去
- Kanidm の撤去(最後に行う)
- 全経路でのパスワードの一元性の確認(最後に行う)

前提: `unified-identity-directory` の Samba AD が稼働していること。Kanidm の撤去は、`unified-identity-directory` の NAS の移行とメール認証の切り替えの完了後に行う。

旧条文の参照先: origin/main の commit e7b40f7 時点の `unified-identity-directory` の requirements.md 要件 4・6・7・9 と design.md。

## Introduction
ホームラボのアカウントの源は、spec `unified-identity-directory` により Samba AD に移った。NAS とメールは Samba AD で認証しているが、Web サービスの OIDC は Kanidm が担い続けており、認証基盤が 2 系統に分かれている。

本 spec は Keycloak を k3s に構築し、Samba AD のアカウントで Web サービスの OIDC と Passkey を担わせる。Kanidm に依存する Web の連携先を Keycloak に移し替え、Home Assistant・Proxmox VE・PBS・OPNsense・ArgoCD に残る独自アカウントでのログインを統合アカウントに揃えたうえで、Kanidm を撤去する。

## Boundary Context
- **In scope**:
  - Keycloak(k3s)の構築と、Samba AD への LDAP federation
  - OIDC と Passkey
  - Web の連携先の移し替え
    - OIDC クライアント: ArgoCD、Nextcloud、Hermes のダッシュボード、forward auth(oauth2-proxy。背後に Garage の管理画面・code-server・Hermes のダッシュボード等)
    - Cloudflare Access の識別提供元(`console` のアプリケーション。console-pi の管理画面群)
  - Home Assistant の OIDC 化と、ローカルアカウントでのログインの廃止
  - Proxmox VE(クラスタ `cluster0` の n100・hp-z440・akishima)の OIDC realm
  - Proxmox VE のシステム用アカウント: Home Assistant の `proxmoxve` 連携、`terraform@pve`、`ansible@pve`
  - PBS の管理画面の OIDC ログイン
  - OPNsense の管理画面の Samba AD によるログイン(OPNsense の OIDC は Business Edition 限定のため、LDAP で Samba AD に照合する)
  - ArgoCD のローカル `admin` の無効化
  - ArgoCD と Cloudflare Access のグループによる認可の撤去
  - Kanidm とその連携のための構成の撤去
  - 全経路(SMB・LDAP・Kerberos・メール・OIDC)でのパスワードの一元性の確認
- **Out of scope**:
  - Samba AD DC の構築、NAS とメール基盤の認証(spec `unified-identity-directory`)
  - ホストの OS ログイン(k3s・VPS・console-pi・Proxmox VE ノード)
  - TrueNAS の管理 UI(steering `product.md` の例外)
  - Guacamole(廃止済み)。`terraform/cloudflare_zero_trust.tf` に残る Guacamole の Access アプリケーション・ポリシー・トンネルを含む
  - dev-platform 系(`devplatform-gateway`・`dev-platform-services`・`dev-platform-workspace`。廃止予定)の Keycloak への移し替え
  - Crafty Controller のローカル admin、code-server の VS Code tunnel(GitHub アカウント経由)
- **Adjacent expectations**:
  - Samba AD が稼働し、人間の利用者のアカウントが Samba AD にあること(`unified-identity-directory`)
  - Kanidm の撤去は、`unified-identity-directory` の NAS の移行とメール認証の切り替えの完了を前提とする
  - console-pi の Beszel は、Cloudflare Access が渡すメールアドレスで利用者を照合する。Keycloak が渡すメールアドレスと一致している必要がある
  - dev-platform 系は Kanidm で認証しているため、Kanidm の撤去後はログインできなくなる。これを許容し、dev-platform 系の廃止の完了を待たずに Kanidm を撤去する

## Requirements

### Requirement 1: Samba AD のアカウントによる認証
**Objective:** As a 利用者, I want Web サービスに Samba AD のアカウントでログインできること, so that NAS やメールと同じアカウントとパスワードを使える

#### Acceptance Criteria
1. When 利用者が Samba AD のアカウント名とログインパスワードを入力する, the Keycloak shall Samba AD に照合して認証する
2. If 利用者が誤ったパスワードを入力する, then the Keycloak shall 認証を拒否する
3. The Keycloak shall 人間の利用者のアカウントを Samba AD からの参照だけで扱い、Keycloak 独自の利用者アカウントを持たない
4. If Samba AD のサービスアカウント(メール基盤の `noreply`・`mailmaster` 等)でログインが試みられる, then the Keycloak shall 認証を拒否する

### Requirement 2: Passkey と多要素認証
**Objective:** As a 利用者, I want Passkey でログインでき、パスワード単体ではログインできないこと, so that パスワードが漏れても Web サービスに入られない

#### Acceptance Criteria
1. Where 利用者が Passkey を登録している, the Keycloak shall Passkey だけでの認証を受け付ける
2. When 利用者がパスワードで認証する, the Keycloak shall 第 2 要素の認証を求める
3. If 利用者が第 2 要素を登録していない, then the Keycloak shall パスワードの照合の後に第 2 要素の登録を求め、登録が終わるまでログインを完了させない
4. The Keycloak shall すべての連携先へのログインで、パスワード単体での認証を受け付けない
5. The Keycloak shall 利用者が自分の Passkey と第 2 要素を登録・削除できる画面を提供する

### Requirement 3: Web の連携先の移し替え
**Objective:** As a 利用者, I want Kanidm でログインしていた Web サービスに Keycloak でログインできること, so that 移し替えの後も同じサービスを同じ利用者として使い続けられる

#### Acceptance Criteria
1. When 利用者が ArgoCD・Nextcloud・Hermes のダッシュボードにログインする, the 各連携先 shall Keycloak の OIDC で認証する
2. When 未認証の利用者が forward auth の背後のサービスを開く, the forward auth shall Keycloak での認証を求める
3. When 利用者が `console` の Cloudflare Access のアプリケーションを開く, the Cloudflare Access shall Keycloak を識別提供元として認証する
4. When 利用者が移し替えの後の Nextcloud に初めてログインする, the Nextcloud shall 既存の利用者として扱い、ファイルと設定を引き継ぐ
5. When 利用者が Cloudflare Access を経て Beszel を開く, the Beszel shall 移し替えの前と同じ利用者として扱う
6. When 利用者が ArgoCD の CLI で SSO ログインする, the ArgoCD shall Keycloak の OIDC で認証する

### Requirement 4: グループによる認可の撤去
**Objective:** As a 管理者, I want 連携先の利用可否をグループで分けないこと, so that 利用者が 1 人の環境に不要な所属の管理をしなくて済む

#### Acceptance Criteria
1. When 統合アカウントで認証された利用者が連携先を開く, the 連携先 shall グループの所属を条件にせずアクセスを許可する
2. The ArgoCD shall 統合アカウントで認証された利用者に、グループの所属によらず管理者の権限を与える
3. The Cloudflare Access shall `console` のアプリケーションの許可の条件にグループの claim を使わない

### Requirement 5: Home Assistant の OIDC 化
**Objective:** As a 利用者, I want Home Assistant に統合アカウントでログインできること, so that Home Assistant 専用のアカウントを持たずに済む

#### Acceptance Criteria
1. When 利用者が Home Assistant にログインする, the Home Assistant shall Keycloak の OIDC で認証する
2. When 既存の owner の利用者が OIDC で初めてログインする, the Home Assistant shall その owner と同じ利用者として扱い、owner の権限と設定を引き継ぐ
3. If ローカルアカウントのパスワードでログインが試みられる, then the Home Assistant shall 認証を拒否する
4. The Home Assistant shall 人が使うローカルアカウント(`kiosk` を含む)を、OIDC に結び付いた owner のほかに持たない
5. When 利用者が Home Assistant の画面を開く, the Home Assistant shall 認証を 1 回だけ求め、forward auth との二重の認証を求めない
6. While ローカルアカウントでのログインが無効である, the Home Assistant shall 発行済みの長期アクセストークンによる API の利用を受け付ける

### Requirement 6: Proxmox VE の OIDC ログイン
**Objective:** As a 管理者, I want Proxmox VE の Web UI に統合アカウントでログインできること, so that `root@pam` を日常のログインに使わずに済む

#### Acceptance Criteria
1. When 利用者が n100・hp-z440・akishima のいずれかの Proxmox VE の Web UI で OIDC realm を選んでログインする, the Proxmox VE shall Keycloak で認証する
2. When 統合アカウントの利用者が Proxmox VE にログインする, the Proxmox VE shall 管理者の権限を与える
3. The Proxmox VE shall Web UI のログイン画面で OIDC realm を既定の選択にする
4. While Keycloak が停止している, the Proxmox VE shall `root@pam` でのログインを受け付ける

### Requirement 7: Proxmox VE のシステム用アカウント
**Objective:** As a 管理者, I want Proxmox VE に接続するシステムが API トークンだけを使うこと, so that パスワードで Proxmox VE に入れるシステム用アカウントが残らない

#### Acceptance Criteria
1. The Home Assistant の `proxmoxve` 連携 shall `root@pam` のパスワードではなく API トークンで Proxmox VE に接続する
2. When `proxmoxve` 連携の接続方法を切り替える, the Home Assistant shall 監視用のエンティティの ID を切り替えの前と同じに保つ
3. The Proxmox VE shall `terraform@pve` にパスワードを持たせず、API トークンだけで認証させる
4. The Proxmox VE shall `ansible@pve` を持たない
5. When システム用アカウントの変更が完了する, the Terraform と Ansible shall 変更の前と同じ操作を Proxmox VE に対して行える

### Requirement 8: ArgoCD のローカル admin の無効化
**Objective:** As a 管理者, I want ArgoCD のローカル `admin` を無効にすること, so that ArgoCD に独自アカウントでのログイン経路が残らない

#### Acceptance Criteria
1. If ローカルの `admin` でログインが試みられる, then the ArgoCD shall 認証を拒否する
2. The ArgoCD shall Keycloak でのログインが成立することを確認した後に、ローカルの `admin` を無効にする

### Requirement 9: パスワードの一元性
**Objective:** As a 利用者, I want ログインパスワードを 1 か所で変更すればすべての経路に反映されること, so that 連携先ごとにパスワードを変更せずに済む

#### Acceptance Criteria
1. The Keycloak shall 利用者が自分のログインパスワードを変更できる画面を提供する
2. When 利用者が Keycloak でログインパスワードを変更する, the Keycloak shall 変更を Samba AD のアカウントに反映する
3. When ログインパスワードが変更される, the 統合アカウント基盤 shall 変更後のパスワードによる SMB・LDAP・Kerberos・メール・OIDC の認証をすべて許可する
4. When ログインパスワードが変更される, the 統合アカウント基盤 shall 変更前のパスワードによる SMB・LDAP・Kerberos・メール・OIDC の認証をすべて拒否する
5. The Keycloak が Samba AD への接続に使うアカウント shall 人間の利用者以外のアカウント(`Administrator`・`krbtgt`・サービスアカウント)のパスワードを変更できない

### Requirement 10: Kanidm の撤去
**Objective:** As a 管理者, I want 移し替えの完了後に Kanidm とその連携のための構成が残らないこと, so that 認証基盤が 1 系統に定まる

#### Acceptance Criteria
1. If 要件 3 の連携先のいずれかで Keycloak によるログインが確認できていない, then the 撤去作業 shall Kanidm を撤去しない
2. When すべての連携先の移し替えが完了する, the 構成 shall k3s 上の Kanidm と、その公開経路・名前解決(`kanidm.fickledev.com`、`ldaps.kanidm.fickledev.com`)を撤去する
3. When Kanidm を撤去する, the 構成 shall `terraform-kanidm/`(HCP Terraform のワークスペース `kanidm-identity` を含む)と `ansible/roles/kanidm_unixd` を撤去する
4. When Kanidm を撤去する, the 構成 shall Kanidm にだけ使っていたシークレットを Infisical から削除する
5. The 構成 shall 撤去の後に、リポジトリと稼働中の構成に Kanidm への参照を残さない。ただし Out of scope の構成(Guacamole・dev-platform 系)と過去の spec 文書に残る参照は除く
6. When Kanidm の撤去が完了する, the steering shall 認証基盤の記述を Samba AD と Keycloak の構成に合わせる

### Requirement 11: 宣言的な管理
**Objective:** As a 管理者, I want Keycloak と連携先の構成を IaC で再現できること, so that 作り直しても同じ状態に戻せる

#### Acceptance Criteria
1. The 構成 shall Keycloak の構成(LDAP federation・認証の方式・OIDC クライアント)と、連携先の OIDC の設定を、本リポジトリのコードで宣言する
2. The 構成 shall Proxmox VE の OIDC realm・権限・システム用アカウントと、PBS・OPNsense の認証の設定を、本リポジトリのコードで宣言する
3. The 構成 shall 人間の利用者を公開リポジトリで宣言しない
4. The 構成 shall シークレットを Infisical から供給し、リポジトリに平文で置かない
5. When 構成の適用を繰り返す, the 構成 shall 2 回目以降に変更を生じさせない

### Requirement 12: PBS の OIDC ログイン
**Objective:** As a 管理者, I want PBS の管理画面に統合アカウントでログインできること, so that `root@pam` を日常のログインに使わずに済む

#### Acceptance Criteria
1. When 利用者が PBS の管理画面で OIDC realm を選んでログインする, the PBS shall Keycloak で認証する
2. When 統合アカウントの利用者が PBS にログインする, the PBS shall 管理者の権限を与える
3. While Keycloak が停止している, the PBS shall `root@pam` でのログインを受け付ける
4. While OIDC realm が有効である, the PBS shall 既存のバックアップ用アカウントと API トークンによるバックアップを受け付ける

### Requirement 13: OPNsense の統合アカウントによるログイン
**Objective:** As a 管理者, I want OPNsense の管理画面に統合アカウントでログインできること, so that ローカルの `root` を日常のログインに使わずに済む

#### Acceptance Criteria
1. When 利用者が統合アカウントのアカウント名とログインパスワードで OPNsense の管理画面にログインする, the OPNsense shall Samba AD に照合して認証する
2. When 統合アカウントの利用者が OPNsense にログインする, the OPNsense shall 管理者の権限を与える
3. If 利用者が誤ったパスワードを入力する, then the OPNsense shall 認証を拒否する
4. While Samba AD が停止している, the OPNsense shall ローカルの `root` でのログインを受け付ける
5. While 統合アカウントでのログインが有効である, the OPNsense shall 既存の API キーによる構成の適用と設定の退避を受け付ける
