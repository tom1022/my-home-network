# Requirements Document

## Project Description (Input)
opnsense、proxmox、pbs、truenasその他の管理画面で統一され、証明書のインストールの必要がない証明書を使うようにしたい

## Introduction

宅内機器の管理画面は、機器ごとに自己署名またはクラスタ内部 CA の証明書を提示している。ブラウザは警告を出し、
自動化の利用側 (Terraform provider、Ansible、console-pi の Caddy と設定の控え、PVE から PBS への接続) は
検証の無効化や fingerprint・PEM の個別固定で回避している。

本 spec は、対象の管理画面すべてを、一つの命名体系に属する名前と、クライアントへの CA インストールを要しない
公的に信頼される証明書に揃える。

## Boundary Context

- **In scope**:
  - 対象の管理画面: OPNsense の Web GUI、Proxmox VE 3 ノード (n100・hp-z440・akishima) の Web UI / API、
    PBS (LXC 202) の Web UI / API、TrueNAS (HPE MicroServer Gen10) の Web UI / API
  - 対象の管理画面に到達するための名前と、その名前の宅内・tailnet での名前解決
  - 証明書の取得・更新・期限監視
  - 対象の管理画面を検証付きで呼ぶよう、既存の利用側を追従させること
- **Out of scope**:
  - 管理画面をインターネットへ公開すること。到達範囲は現状 (宅内・tailnet・console-pi のトンネル経由) から広げない
  - k3s 上のサービスと console-pi の公開名。これらはすでに Let's Encrypt の証明書を提示している
  - IP アドレス直打ちでの警告の解消 (公的 CA は IP アドレス宛てに発行しない)
- **Adjacent expectations**:
  - cert-manager (`*.fickledev.com`) と VPS の certbot (メール基盤と共用) の既存の発行系統は、本 spec の失敗の影響を受けない
  - `opnsense-iac` が OPNsense の宣言 (`opnsense_system.webgui` 等) を持つ。OPNsense 側の変更はその宣言に載せる
  - `keycloak-oidc` の PVE OIDC 化では、本 spec で定める PVE の名前が redirect URI になる

## Requirements

### Requirement 1: 公的に信頼される証明書
**Objective:** 管理者として、管理画面を開いたときに証明書の警告が出ないようにしたい。各端末に CA を入れる手間を無くすため。

#### Acceptance Criteria
1. The 管理画面証明書基盤 shall 対象の各管理画面に、主要 OS・ブラウザの標準の信頼ストアで検証できる公的 CA の証明書を提示させる
2. When 管理者が CA の追加インストールをしていない端末から、対象の管理画面を所定の名前で開いたとき, the 管理画面証明書基盤 shall 証明書の警告なしに TLS 接続を成立させる
3. The 管理画面証明書基盤 shall 各管理画面の証明書の対象名に、その管理画面の所定の名前を含める

### Requirement 2: 統一された命名
**Objective:** 管理者として、管理画面を一つの命名体系の名前で開きたい。IP アドレスを覚えずに済むようにし、OIDC 等の名前に依存する連携の基盤にするため。

#### Acceptance Criteria
1. The 管理画面証明書基盤 shall 対象の各管理画面に、`fickledev.com` 配下の一つの命名体系に従う名前を 1 つずつ割り当てる
2. When 宅内のクライアントが所定の名前を引いたとき, the 管理画面証明書基盤 shall その管理画面の宅内アドレスを返す
3. When tailnet に参加したクライアントが宅外から所定の名前を引いたとき, the 管理画面証明書基盤 shall その管理画面へ tailnet 経由で到達できるアドレスを返す
4. The 管理画面証明書基盤 shall 公開ゾーンにプライベートアドレスのレコードを置かない
5. The 管理画面証明書基盤 shall 所定の名前と宛先の対応を、リポジトリ上の一か所で宣言する

### Requirement 3: 自動更新と期限監視
**Objective:** 管理者として、証明書の更新を手作業なしで続けたい。期限切れで管理画面や自動化が止まるのを防ぐため。

#### Acceptance Criteria
1. While 証明書の有効期限まで所定の日数を切ったとき, the 管理画面証明書基盤 shall 人手を介さずに証明書を更新し、管理画面に新しい証明書を提示させる
2. The 管理画面証明書基盤 shall 対象の各管理画面の証明書を、既存の期限監視 (`host_health_cert_checks`) の対象に含める
3. If 証明書の残り有効期間が監視の閾値を下回ったとき, then the 管理画面証明書基盤 shall 既存のアラート経路で管理者に通知する
4. If 1 つの管理画面で更新が失敗したとき, then the 管理画面証明書基盤 shall 他の管理画面と既存の発行系統 (cert-manager、VPS の certbot) の証明書に影響を与えない

### Requirement 4: 宣言的な管理
**Objective:** 管理者として、証明書の構成をコードで再現したい。機器を作り直したときにも同じ状態へ戻せるようにするため。

#### Acceptance Criteria
1. The 管理画面証明書基盤 shall 証明書の取得・更新に必要な各機器の設定を、リポジトリの Terraform または Ansible の宣言で適用する
2. When 同じ宣言を再適用したとき, the 管理画面証明書基盤 shall 変更なしで完了し、証明書を不必要に再発行しない
3. When 対象の機器を作り直して宣言を適用したとき, the 管理画面証明書基盤 shall 手作業なしで公的 CA の証明書を提示する状態に戻す

### Requirement 5: 既存の利用側の追従
**Objective:** 管理者として、管理画面を呼ぶ自動化を検証付きで動かしたい。検証の無効化や個別の固定を無くし、証明書の更新で自動化が壊れないようにするため。

#### Acceptance Criteria
1. The 管理画面証明書基盤 shall 対象の管理画面を呼ぶリポジトリ内の利用側 (Terraform provider、Ansible のモジュール呼び出し、console-pi の Caddy と設定の控え、PVE の PBS ストレージ) を、標準の信頼ストアによる証明書検証を有効にした状態で動作させる
2. The 管理画面証明書基盤 shall 対象の管理画面について、証明書検証の無効化 (`insecure`、`validate_certs: false`、`tls_insecure_skip_verify`、`verify_ssl=False` 等) と、証明書の PEM・fingerprint の個別固定をリポジトリから除く
3. When 管理画面の証明書が更新されたとき, the 管理画面証明書基盤 shall 利用側の設定変更なしに利用側の接続を継続させる

### Requirement 6: 発行用の認証情報の扱い
**Objective:** 管理者として、発行に使う認証情報を安全に扱いたい。漏洩したときの被害を小さくするため。

#### Acceptance Criteria
1. The 管理画面証明書基盤 shall 発行に使う DNS の API 認証情報を Infisical から供給し、リポジトリにコミットしない
2. The 管理画面証明書基盤 shall 発行に使う DNS の API 認証情報に、発行に必要な最小の権限だけを与える
3. The 管理画面証明書基盤 shall 発行に使う認証情報を置く機器を、リポジトリ上で列挙できる状態に保つ
