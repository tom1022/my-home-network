# Requirements Document

## Project Description (Input)
gitops-apps(自宅 Gitea)を my-home-network(GitHub public)に統合してモノレポ化し、ArgoCD の参照先を GitHub に移す。決定済み: 取り込み先は my-home-network、履歴は持ち込まず現行スナップショットを 1 コミットで取り込む、ArgoCD は GitHub public リポジトリを直接参照する(リポジトリ認証情報を不要にする)。Gitea の廃止は本 spec の対象外。

## Introduction
k3s クラスタ上のワークロードは、自宅 Gitea の `giteaadmin/gitops-apps` を ArgoCD の ApplicationSet `apps` が監視して同期している。Ansible / Terraform を持つ `my-home-network`(GitHub public)とは別リポジトリであり、`gitops/apps/gitops-apps-set.yaml` のような二重管理と、CI の無いマニフェスト変更が生じている。

本 spec は `gitops-apps` の現行ファイルを `my-home-network` に取り込み、ArgoCD の同期元を `my-home-network` の GitHub public リポジトリへ切り替えて、マニフェストの正を 1 リポジトリにまとめる。

## Boundary Context
- **In scope**:
  - `gitops-apps` の既定ブランチの追跡ファイルを、履歴なしの 1 コミットで `my-home-network` に取り込む
  - 取り込んだマニフェストを `my-home-network` の CI(GitHub Actions)の検査対象にする
  - ArgoCD の同期元を GitHub の `tom1022/my-home-network` に切り替え、リポジトリ認証情報を IaC とクラスタから外す
  - ArgoCD の初回投入経路(Ansible の `argocd` role、`gitops/` の初期投入定義)を新しい配置に合わせる
  - steering・README・コード内コメントなど、現行の仕様として読まれる文書の `gitops-apps` 参照を更新する
- **Out of scope**:
  - Gitea の廃止(VM・Ansible role・DNS/トンネル・バックアップ除外設定を含む)
  - Gitea 上の `giteaadmin/gitops-apps` と `giteaadmin/network` の公開設定の変更と削除
  - `apps/devplatform` と `apps/hermes-agent` が自身の機能として `git@192.168.1.200` を参照する設定
  - `gitops-apps` の旧履歴に含まれる認証情報のローテーション
  - クラスタに残る SOPS / ArgoCD Vault Plugin の残骸の撤去
  - 実装済み spec(`.kiro/specs/` 配下)の記述の書き換え
- **Adjacent expectations**:
  - Gitea は本 spec 完了後も稼働を続け、`giteaadmin/gitops-apps` は旧履歴の参照先として残る
  - `gitops-apps` 側で進行中の spec(`autonomous-parallel-dev-platform` 等)は、取り込み後は `my-home-network` 側で継続される

## Requirements

### Requirement 1: スナップショットの取り込み
**Objective:** As a ホームラボ運用者, I want gitops-apps の現行ファイルを履歴なしで my-home-network に取り込みたい, so that 旧履歴に含まれる秘密情報を GitHub の公開履歴に持ち込まずにリポジトリを 1 つにできる

#### Acceptance Criteria
1. When 取り込みを実行したとき, the 取り込み作業 shall `gitops-apps` の `origin` 既定ブランチの 1 つのコミットが持つ追跡ファイルを、1 コミットで `my-home-network` に追加する
2. The 取り込みコミット shall 取り込み元のリポジトリ URL とコミットハッシュをコミットメッセージに記録する
3. The 取り込みコミット shall `gitops-apps` のコミット履歴を `my-home-network` の履歴に含めない
4. If 取り込み後に `gitops-apps` の既定ブランチが取り込み元コミットより進んでいたとき, the 取り込み作業 shall 同期元の切り替えに進まず、差分を取り込み直してから再開する
5. If `gitops-apps` の追跡ファイルが `my-home-network` の既存パスと衝突するとき, the 取り込み作業 shall どちらかを上書きせず、衝突したパスを列挙して停止する

### Requirement 2: 公開リポジトリとしての安全性
**Objective:** As a ホームラボ運用者, I want 取り込んだ内容が公開されても問題ないことを push 前に確かめたい, so that 秘密情報を GitHub の公開履歴に残さない

#### Acceptance Criteria
1. When 取り込みコミットを push する前, the 取り込み作業 shall `my-home-network` の gitleaks 設定で取り込み後の作業ツリーと未 push のコミットを検査し、検出 0 件であることを確認する
2. If gitleaks が 1 件以上を検出したとき, the 取り込み作業 shall push せずに停止し、検出したファイルとルール名を値を伏せて報告する
3. The 取り込み後の `my-home-network` shall 平文の Kubernetes `Secret` マニフェストを持たず、秘密値を Infisical Operator 経由でのみ供給する
4. When 取り込みコミットを push したとき, the `secret-scan` workflow shall 差分と全履歴の両方の検査で成功する

### Requirement 3: マニフェストの CI 検査
**Objective:** As a ホームラボ運用者, I want 取り込んだマニフェストの変更が GitHub Actions で検査されるようにしたい, so that ArgoCD が同期できないマニフェストを main に入れない

#### Acceptance Criteria
1. When マニフェストを変更したコミットが push されたとき, the CI workflow shall 各アプリのディレクトリを kustomize / Helm でレンダリングし、失敗したアプリ名を示して失敗する
2. When マニフェストを変更したコミットが push されたとき, the CI workflow shall ArgoCD の Application 名の重複を検出して失敗する
3. The CI workflow shall 取り込んだ YAML を既存の yamllint ジョブの検査対象に含める
4. The `my-home-network` shall 取り込み前に `gitops-apps` の pre-commit hook が行っていた検査を、すべて CI で同等以上に行う

### Requirement 4: ArgoCD の同期元の切り替え
**Objective:** As a ホームラボ運用者, I want ArgoCD が認証なしで GitHub の my-home-network から同期するようにしたい, so that マニフェストの正が 1 か所になり、リポジトリ認証情報の管理が不要になる

#### Acceptance Criteria
1. When 切り替えが完了したとき, the ApplicationSet `apps` shall `https://github.com/tom1022/my-home-network` の既定ブランチ上の取り込み先ディレクトリから、切り替え前と同じ集合の Application を生成する
2. When 切り替えが完了したとき, the ArgoCD shall 切り替え前に存在した Application を、名前・同期先 namespace・同期オプション(自動同期の有無を含む)を変えずに保つ
3. While 切り替えを行っている間, the ArgoCD shall 管理対象のリソースを削除・再作成しない
4. When 切り替えが完了したとき, the ArgoCD shall 切り替え前に Synced / Healthy だった Application をすべて Synced / Healthy で保ち、切り替え前の状態と差を報告できる
5. The ArgoCD shall `my-home-network` の取得にリポジトリ認証情報を使わない
6. The ArgoCD shall 切り替え後に Gitea の `giteaadmin/gitops-apps` を同期元として参照しない
7. The 切り替え作業 shall クラスタへの変更を Git へのコミットと ArgoCD の同期を通じて行い、ArgoCD 管理下のリソースを `kubectl` / `argocd` で直接書き換えない

### Requirement 5: 初回投入経路と認証情報の整理
**Objective:** As a ホームラボ運用者, I want ArgoCD を作り直したときも新しい配置から同期が始まるようにしたい, so that IaC だけで GitOps の構成を再現できる

#### Acceptance Criteria
1. The Ansible の `argocd` role shall ArgoCD の初回構築時に、`my-home-network` の取り込み先ディレクトリを同期元とする ApplicationSet を投入できる
2. The `my-home-network` shall ApplicationSet の定義を 1 か所にだけ持つ
3. When 切り替えが完了したとき, the `my-home-network` shall Gitea 向けのリポジトリ認証情報(`repo-gitops-apps` の Secret テンプレートと、それが参照する変数・環境変数名)を IaC から除く
4. When 切り替えが完了したとき, the クラスタ shall `argocd` namespace に Gitea 向けのリポジトリ Secret を残さない

### Requirement 6: 参照と文書の更新
**Objective:** As a ホームラボ運用者, I want 現行の仕様として読まれる文書とコメントが新しい配置を指すようにしたい, so that 別リポジトリ前提の記述で判断を誤らない

#### Acceptance Criteria
1. When 切り替えが完了したとき, the `my-home-network` shall steering(`product.md`・`structure.md`・`tech.md`)、`README.md`、コード内コメントにおける `gitops-apps` リポジトリおよびそのパスへの参照を、取り込み先のパスへ更新する
2. The `my-home-network` shall リポジトリ構成の記述から「`gitops-apps` は非公開」とする記述を除き、マニフェストが GitHub public で公開される前提を明記する
3. The `my-home-network` shall `gitops-apps` から取り込んだ steering・`CLAUDE.md`・spec を、`my-home-network` の `.kiro/` と `CLAUDE.md` の体系にまとめ、同じ対象について矛盾する規則を 2 つ持たない
4. The `my-home-network` shall 実装済み spec の本文を書き換えない
