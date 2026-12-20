# Requirements Document

## Project Description (Input)
gitops-apps を my-home-network に統合し、ArgoCD の参照先を GitHub に移して Gitea を廃止する。決定事項: (D-1) gitops-apps を my-home-network(GitHub public)へ取り込む。(D-2) 履歴は持ち込まず現行ファイルのスナップショットを1コミットで取り込む(gitops-apps 履歴には gitleaks 208件、平文疑い5ファイル)。旧履歴の保管先は Gitea 廃止に伴い別途決める。(D-3) ArgoCD は GitHub public リポジトリを直接参照し、リポジトリ認証情報を不要にする。(D-4) Gitea はモノレポ化に伴い廃止する。Gitea 上のリポジトリは giteaadmin/gitops-apps と giteaadmin/network の2つだけ(ユーザー確認済)。devplatform と hermes-agent の values.yaml が git@192.168.1.200 を参照している。

## Introduction
k3s クラスタ上のワークロードは、自宅 Gitea(LXC 200)の `giteaadmin/gitops-apps` を ArgoCD の ApplicationSet `apps` が監視して同期している。Ansible / Terraform を持つ `my-home-network`(GitHub public)とは別リポジトリであり、ApplicationSet 定義の二重管理と、CI の無いマニフェスト変更が生じている。Gitea を使っているのは ArgoCD の同期元、`apps/devplatform` の保護対象リポジトリ指定、`apps/hermes-agent` の PR 操作(Gitea API)であり、Gitea Actions は無効で CI 起点としての実体は無い。

本 spec は `gitops-apps` の現行ファイルを `my-home-network` に取り込み、ArgoCD と Gitea を参照するアプリを GitHub の `my-home-network` へ切り替えたうえで、旧履歴を非公開の保管先へ退避し、Gitea とそれに付随する構成(LXC・MariaDB・NFS 共有・DNS/トンネル・Kanidm クライアント・監視・バックアップ設定・シークレット)を撤去する。

## Boundary Context
- **In scope**:
  - `gitops-apps` の既定ブランチの追跡ファイルを、履歴なしの 1 コミットで `my-home-network` に取り込む
  - 取り込んだマニフェストを `my-home-network` の CI(GitHub Actions)の検査対象にする
  - ArgoCD の同期元を GitHub の `tom1022/my-home-network` に切り替え、リポジトリ認証情報を IaC とクラスタから外す
  - `apps/devplatform` と `apps/hermes-agent` の Gitea 参照を GitHub の `my-home-network` へ切り替える
  - Gitea 上の `giteaadmin/gitops-apps` と `giteaadmin/network` の全履歴を、非公開の保管先へ退避する
  - Gitea と、Gitea のためだけに存在する構成・データ・シークレットの撤去
  - steering・README・コード内コメントなど、現行の仕様として読まれる文書の Gitea / `gitops-apps` 参照を更新する
- **Out of scope**:
  - `gitops-apps` の旧履歴に含まれる認証情報のローテーション
  - クラスタに残る SOPS / ArgoCD Vault Plugin の残骸の撤去
  - 実装済み spec(`.kiro/specs/` 配下)の記述の書き換え
- **Adjacent expectations**:
  - `gitops-apps` 側で進行中の spec(`autonomous-parallel-dev-platform` 等)は、取り込み後は `my-home-network` 側で継続される

## Requirements

### Requirement 1: スナップショットの取り込み
**Objective:** As a ホームラボ運用者, I want gitops-apps の現行ファイルを履歴なしで my-home-network に取り込みたい, so that 旧履歴に含まれる秘密情報を GitHub の公開履歴に持ち込まずにリポジトリを 1 つにできる

#### Acceptance Criteria
1. When 取り込みを実行したとき, the 取り込み作業 shall `gitops-apps` の `origin` 既定ブランチの 1 つのコミットが持つ追跡ファイルのうち、設計の取り込み対応表が取り込むと定めたものを、1 コミットで `my-home-network` に追加する
2. The 取り込みコミット shall 取り込み元のリポジトリ URL とコミットハッシュをコミットメッセージに記録する
3. The 取り込みコミット shall `gitops-apps` のコミット履歴を `my-home-network` の履歴に含めない
4. If 取り込み後に `gitops-apps` の既定ブランチが取り込み元コミットより進んでいたとき, the 取り込み作業 shall 同期元の切り替えに進まず、差分を取り込み直してから再開する
5. If `gitops-apps` の追跡ファイルが `my-home-network` の既存パスと衝突するとき, the 取り込み作業 shall どちらかを上書きせず、衝突したパスを列挙して停止する
6. If `gitops-apps` に取り込み対応表のどの行にも当たらない追跡ファイルがあるとき, the 取り込み作業 shall 取り込まずに停止し、そのパスを列挙する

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
5. The ドリフトチェッカー(`scripts/check_host_address_drift.py`)shall Gitea のリポジトリ URL を前提にせず、切り替え後の宣言に対して成功する

### Requirement 6: Gitea を参照するアプリの切り替え
**Objective:** As a ホームラボ運用者, I want devplatform と hermes-agent が Gitea ではなく GitHub の my-home-network を相手に動くようにしたい, so that Gitea を止めても自律開発の経路が壊れない

#### Acceptance Criteria
1. The `apps/devplatform` shall GitHub の `my-home-network` を保護対象リポジトリとして指定し、そのリポジトリの既定ブランチへの Git 資格情報の払い出しを Workspace に拒否する
2. The `apps/hermes-agent` shall PR の作成・レビュー状態の取得・マージを GitHub の `my-home-network` に対して行う
3. The `apps/hermes-agent` shall マージ可否の判定に、GitHub 上の人間のレビュー承認を使う
4. The `apps/hermes-agent` shall `my-home-network` の既定ブランチへ直接書き込めない資格情報で動く
5. When 切り替えが完了したとき, the `apps/devplatform` と `apps/hermes-agent` shall `192.168.1.200` と Gitea の API・トークン(`HERMES_GITEA_TOKEN`)を参照しない
6. When 切り替えが完了したとき, the `apps/hermes-agent` shall 自身のテスト(`tests/delivery.sh`)を GitHub 前提で成功させる

### Requirement 7: 旧履歴の退避
**Objective:** As a ホームラボ運用者, I want Gitea 上の 2 リポジトリの全履歴を非公開の場所に残したい, so that Gitea を消しても過去の変更を参照でき、秘密情報を含む履歴を公開しない

#### Acceptance Criteria
1. The 退避作業 shall Gitea の停止より前に、`giteaadmin/gitops-apps` と `giteaadmin/network` の全ブランチ・全タグを含む履歴を、公開されない保管先に保存する
2. The 退避した履歴 shall 公開リポジトリ・公開 URL から到達できない
3. When 退避が完了したとき, the 退避作業 shall 退避物から各リポジトリを復元し、全 ref のコミットハッシュが Gitea 上の元リポジトリと一致することを確認する
4. If 退避物の検証が一致しないとき, the 撤去作業 shall Gitea の停止とデータ削除に進まない
5. The `my-home-network` shall 退避した履歴の保管先と復元手順を、秘密値を含めずに文書化する

### Requirement 8: Gitea と付随構成の撤去
**Objective:** As a ホームラボ運用者, I want Gitea とそのためだけにある構成を IaC と実機の両方から消したい, so that 使われない基盤の保守・監視・シークレットを抱えない

#### Acceptance Criteria
1. While 要件 4・6・7 のいずれかが未完了である間, the 撤去作業 shall Gitea を停止しない
2. When 撤去が完了したとき, the Proxmox shall LXC 200 を持たず、`terraform/` の宣言(コンテナ定義・bind mount)にも存在しない
3. When 撤去が完了したとき, the `my-home-network` shall Gitea のためだけに存在する Ansible role・playbook・inventory のホスト定義と変数(`gitea`、`mariadb`、`mariadb_dump`、NAS の Gitea 用 NFS 共有、Proxmox ノードの Gitea 用 NFS マウント)を持たない
4. When 撤去が完了したとき, the Cloudflare shall `gitea` の DNS レコードとトンネルの ingress を持たない
5. When 撤去が完了したとき, the Kanidm shall Gitea の OAuth2 クライアントを持たず、`terraform-kanidm/` の宣言と output にも存在しない
6. When 撤去が完了したとき, the 監視とバックアップの宣言 shall Gitea を対象(Beszel の監視対象)にも明示的除外(`pbs_backup_excluded_targets`)にも含まない
7. When 撤去が完了したとき, the Infisical `prod` shall Gitea のためだけに存在するキーを持たない
8. When 撤去が完了したとき, the 実機 shall Gitea 用 NFS 共有のデータ・Proxmox ノード上のマウント・PBS 上の gitea DB ダンプのタイマーを残さない
9. If Gitea のために存在すると見なした資源(MariaDB、NFS 共有、シークレット等)を Gitea 以外が使っていたとき, the 撤去作業 shall その資源を削除せず、利用者を報告して停止する
10. The 撤去作業 shall Infisical のキー削除を除き、実機の変更を IaC の宣言の変更と適用を通じて行い、宣言に無い手作業の削除を残さない

### Requirement 9: 参照と文書の更新
**Objective:** As a ホームラボ運用者, I want 現行の仕様として読まれる文書とコメントが新しい構成を指すようにしたい, so that Gitea や別リポジトリ前提の記述で判断を誤らない

#### Acceptance Criteria
1. When 撤去が完了したとき, the `my-home-network` shall steering(`product.md`・`structure.md`・`tech.md`)、`README.md`、`.github/instructions/`、コード内コメントから、Gitea の稼働と `gitops-apps` リポジトリを前提とする記述を除き、取り込み先のパスへ更新する
2. The `my-home-network` shall リポジトリ構成の記述から「`gitops-apps` は非公開」とする記述を除き、マニフェストが GitHub public で公開される前提を明記する
3. The `my-home-network` shall 「Gitea から Terraform apply」とする実体の無い記述を除く
4. The `my-home-network` shall `gitops-apps` から取り込んだ steering・`CLAUDE.md`・spec を、`my-home-network` の `.kiro/` と `CLAUDE.md` の体系にまとめ、同じ対象について矛盾する規則を 2 つ持たない
5. The `my-home-network` shall 実装済み spec の本文を書き換えない
