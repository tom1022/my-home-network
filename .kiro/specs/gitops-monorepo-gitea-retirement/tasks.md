# Implementation Plan

- [ ] 1. gitops-apps の取り込みと CI
- [ ] 1.1 取り込み対応表どおりのスナップショットコミットを作る
  - `gitops-apps` の origin/main を fetch し、取り込み元のコミットハッシュを確定する
  - 対応表のどの行にも当たらない追跡ファイルがあれば、取り込まずに停止してパスを列挙する
  - 取り込むファイルの置き先が `my-home-network` の既存パスと衝突したら、上書きせずに停止してパスを列挙する
  - 対応表で取り込むと定めたファイルだけを、内容を変えずに置き先へ置く
  - 取り込み元のリポジトリ URL とコミットハッシュをメッセージに書いた 1 コミットにする。`gitops-apps` の履歴は含めない
  - 完了状態: ローカルの main に取り込みコミットが 1 つあり、その差分が対応表の取り込み対象だけからなる
  - _Requirements: 1.1, 1.2, 1.3, 1.5, 1.6_

- [ ] 1.2 取り込んだ内容を `my-home-network` の配置に合わせる
  - ApplicationSet の repoURL を GitHub の `my-home-network` にし、generator の path と除外を `gitops/apps/` 配下に直す
  - 古い複製の ApplicationSet 定義を削除し、定義を 1 か所にする
  - manifests 検査スクリプトの走査パスと除外パターンを `gitops/apps/` に直す
  - nextcloud の暗黙 8 進数 3 か所を、値を変えずにクォートする
  - yamllint・ansible-lint・gitattributes・gitignore の設定に、対応表の統合規則を入れる
  - 完了状態: ローカルで manifests 検査スクリプト・`yamllint .`・`ansible-lint` がすべて成功する
  - _Requirements: 3.3, 4.1, 5.2_

- [ ] 1.3 CI に manifests 検査ジョブを足す
  - push と pull_request で、kubectl・helm・yq を用意して manifests 検査スクリプトを実行するジョブを足す
  - kustomize と Helm のレンダリング、Application 名の重複検出が、取り込み前の pre-commit hook と同じ範囲で行われるようにする
  - 完了状態: 意図的に壊したアプリを含めたローカルの一時ブランチで、検査スクリプトが失敗してアプリ名を出し、元に戻すと成功する
  - _Requirements: 3.1, 3.2, 3.4_

- [ ] 1.4 公開前の検査をして push する
  - 取り込み後の作業ツリーと未 push のコミットに `my-home-network` の gitleaks 設定(`--redact`)を掛け、0 件を確かめる。1 件以上なら push せず、ファイル名とルール名だけを報告して停止する
  - 平文の `kind: Secret` マニフェストが無いことを確かめる
  - main へ push し、CI の全ジョブと `secret-scan` の差分検査が成功することを確かめる
  - `secret-scan` を `workflow_dispatch` で起動し、全履歴の検査が成功することを確かめる
  - 完了状態: GitHub の main に取り込みが入り、CI と `secret-scan`(差分・全履歴)がすべて成功している
  - _Requirements: 2.1, 2.2, 2.3, 2.4_

- [ ] 2. ArgoCD の同期元の切り替え
- [ ] 2.1 切り替え前の状態を記録し、取り込み元が最新であることを確かめる
  - 24 の Application の名前・namespace・syncPolicy・Sync / Health・source を記録する
  - `gitops-apps` の origin/main が取り込み元コミットのままであることを確かめる。進んでいたら、差分を `my-home-network` に取り込み直してから進む
  - 完了状態: 切り替え前の状態の記録があり、`gitops-apps` の main と取り込み元コミットが一致している
  - _Requirements: 1.4, 4.4_

- [ ] 2.2 Gitea の `gitops-apps` に最後のコミットを入れて同期元を切り替える
  - `my-home-network` と同じ ApplicationSet の変更を、Gitea の `gitops-apps` に 1 コミットで入れて push する
  - `argocd` Application の同期で ApplicationSet が GitHub を読むようになるのを待つ。`kubectl` / `argocd` で ArgoCD 管理下のリソースを直接書き換えない
  - 切り替え中に管理対象のリソースの削除・再作成が起きていないことを、ArgoCD のイベントとリソースの作成時刻で確かめる
  - 完了状態: 全 Application の source が GitHub の `gitops/apps/<name>` で、名前・namespace・syncPolicy・Sync / Health が 2.1 の記録と一致する(`devplatform` は記録どおり手動同期のまま)
  - _Requirements: 4.1, 4.2, 4.3, 4.4, 4.5, 4.6, 4.7_

- [ ] 3. リポジトリ認証情報と初回投入経路の整理
- [ ] 3.1 `argocd` role から Gitea 向けの認証情報を除く
  - リポジトリ Secret のテンプレート、`argocd_gitea_*` 変数、対応する vault 例示ファイルを削除する
  - control plane の manifests ディレクトリの repo Secret ファイル、`argocd` namespace の `repo-gitops-apps`、対応する AddOn を消すタスクを足す
  - role 内の旧配置への言及コメントを直す
  - role を適用し、2 回目の適用が変更なしで終わることを確かめる
  - 完了状態: `argocd` namespace に `secret-type=repository` の Secret が無く、全 Application が引き続き Synced / Healthy
  - _Requirements: 5.3, 5.4_

- [ ] 3.2 (P) ドリフトチェッカーを Gitea のリポジトリ URL から切り離す
  - リポジトリ URL からホストを取り出す検査と、gitea のテストデータを削除する
  - 完了状態: ドリフトチェッカーと pytest が、切り替え後の宣言に対してローカルと CI の両方で成功する
  - _Requirements: 5.5_
  - _Boundary: ドリフトチェッカー_

- [ ] 3.3 (P) README に ApplicationSet の初回投入手順を書く
  - ArgoCD を新規構築したときに `gitops/apps/argocd/applicationset.yaml` を投入する手順を書く
  - 完了状態: README の手順どおりのコマンドが、現在のリポジトリのパスで成り立つ
  - _Requirements: 5.1_
  - _Boundary: README_

- [ ] 4. devplatform と hermes-agent の GitHub への切り替え
- [ ] 4.1 (P) devplatform の保護対象リポジトリを GitHub の `my-home-network` にする
  - 保護対象リポジトリを `tom1022/my-home-network` に変え、保護対象ブランチは `main` のまま保つ
  - push 後、ArgoCD で devplatform を手動同期する運用(自動同期なし)を変えずに、値が反映されたことを確かめる
  - 完了状態: devplatform の values に `192.168.1.200` が無く、マニフェスト検査が成功する
  - _Requirements: 6.1, 6.3_
  - _Boundary: devplatform values_

- [ ] 4.2 (P) hermes-agent の PR 操作を GitHub に置き換える
  - スキルの PR 作成・レビュー取得・マージ・状態取得の呼び出しを、設計の対応表どおり GitHub REST に置き換える。判定の流れは変えない
  - 環境変数・values・InfisicalStaticSecret の参照を GitHub 用(`GITHUB_API_URL`、`GITHUB_TOKEN` ← `HERMES_GITHUB_TOKEN`)に置き換え、README と通知スキルの Gitea 言及を直す
  - `tests/delivery.sh` を GitHub 前提に直す
  - `HERMES_GITHUB_TOKEN`(`tom1022` の fine-grained PAT。対象は `my-home-network` のみ、Contents・Pull requests の read/write)を Infisical `prod` に登録する。PAT の発行は GitHub の画面操作が要る
  - 完了状態: `tests/delivery.sh` が成功し、hermes-agent が Synced / Healthy で、hermes のトークンで `my-home-network` の PR を作成・取得できる
  - _Requirements: 6.2, 6.3, 6.4_
  - _Boundary: hermes-agent_

- [ ] 5. 旧履歴の退避
- [ ] 5.1 2 リポジトリの全履歴を GitHub の private リポジトリへ mirror する
  - `tom1022/gitops-apps-archive` と `tom1022/network-archive` を private で作る
  - Gitea の 2 リポジトリを `--mirror` で clone し、それぞれへ `push --mirror` する(`refs/pull/*` を含む)
  - 完了状態: 2 つの private リポジトリに全 ref があり、未認証のアクセスでは到達できない
  - _Requirements: 7.1, 7.2_

- [ ] 5.2 退避物を照合し、撤去に進めるかを判定する
  - 保管先から改めて clone した全 ref とハッシュを、Gitea 上の `git for-each-ref` の結果と突き合わせる
  - 要件 4・6 の完了(タスク 2・4)と照合の一致を、撤去へ進む条件として確かめる。1 つでも満たさなければ停止して報告する
  - 完了状態: 両リポジトリの全 ref のハッシュが一致した照合結果がある
  - _Depends: 2.2, 4.1, 4.2_
  - _Requirements: 7.3, 7.4, 8.1_

- [ ] 5.3 退避の保管先と復元手順を文書にする
  - 保管先・リポジトリ名・照合の手順・復元コマンドを、秘密値を含めずに書く
  - 完了状態: 文書の手順どおりに、保管先から 2 リポジトリを復元できる
  - _Requirements: 7.5_

- [ ] 6. Gitea と付随構成の撤去
- [ ] 6.1 (P) Kanidm の Gitea 用 OAuth2 クライアントを撤去する
  - `terraform-kanidm/` から `gitea` クライアントと output を削除し、plan を示してユーザーの確認を取ってから apply する
  - 完了状態: Kanidm に `gitea` クライアントが無く、`terraform-kanidm/` の plan が差分なし
  - _Requirements: 8.5, 8.10_
  - _Boundary: terraform-kanidm_

- [ ] 6.2 (P) 監視とバックアップの宣言から Gitea を外す
  - Beszel の監視対象と PBS の明示的除外から gitea を削除し、食い違っていたコメントも直す
  - 該当する playbook を適用し、Beszel と PBS のジョブ定義から gitea が消えたことを確かめる
  - 完了状態: 監視とバックアップの宣言・実機のどちらにも gitea が現れない
  - _Requirements: 8.6, 8.10_
  - _Boundary: 監視とバックアップの宣言_

- [ ] 6.3 Terraform から Gitea の DNS・トンネル経路・LXC 200 を撤去する
  - `terraform/` から gitea のコンテナ定義・bind mount・DNS レコード・トンネルの ingress を削除する
  - plan を示してユーザーの確認を取ってから apply する
  - 完了状態: Proxmox に LXC 200 が無く、`gitea.fickledev.com` が名前解決できず、`terraform/` の plan が差分なし
  - _Depends: 5.2_
  - _Requirements: 8.1, 8.2, 8.4, 8.10_

- [ ] 6.4 Ansible から Gitea のためだけにある宣言を削除する
  - `gitea`・`mariadb`・`mariadb_dump` の role と playbook、inventory のホスト定義と host_vars、NAS の Gitea 用 NFS 共有、Proxmox ノードの Gitea 用 NFS マウント、`site.yml`・`pbs.yml`・`nas.yml` の関連箇所、vault 例示の Gitea 系変数名を削除する
  - 完了状態: `ansible-playbook --syntax-check` と `ansible-lint` が全 playbook で成功し、リポジトリ内に Gitea を前提とする Ansible の宣言が無い
  - _Requirements: 8.3_

- [ ] 6.5 撤去 playbook で実機に残る Gitea の痕跡を消す
  - NFS 共有を参照するゲストが LXC 200 以外に無いことを、両ノードの `pct config` / `qm config` で再確認する。他の利用者がいれば停止して報告する
  - NAS の export とデータディレクトリと gitea ユーザー、両 Proxmox ノードの fstab 行とマウント、PBS のダンプのタイマー・スクリプト・出力を `state: absent` で消す一度限りの playbook を作って適用する
  - 2 回目の適用が変更なしで終わることを確かめてから、playbook を削除するコミットを入れる
  - 完了状態: 実機に Gitea 用 NFS 共有のデータ・マウント・ダンプのタイマーが無く、撤去 playbook がリポジトリに残っていない
  - _Requirements: 8.8, 8.9, 8.10_

- [ ] 6.6 Infisical から Gitea のためだけにあるキーを削除する
  - 設計の一覧のキー 13 件を、参照する IaC が消えたことを確かめてから削除する。値は表示しない
  - 完了状態: Infisical `prod` のキー名一覧に、一覧のキーが 1 件も無い
  - _Requirements: 8.7_

- [ ] 7. 文書の更新
- [ ] 7.1 steering を現在の構成に合わせる
  - Gitea の稼働、`gitops-apps` の別リポジトリ・非公開、Gitea からの Terraform apply、GitHub へのオフサイトミラーの記述を除き、マニフェストが `gitops/` で GitHub public に置かれることを書く
  - 取り込んだ 3 本の spec を Active Specifications に反映し、`gitops-apps` 側の steering にあった現行の事実のうち `my-home-network` に無いものだけを足す
  - 実装済み spec の本文は書き換えない
  - 完了状態: steering に Gitea と `gitops-apps` リポジトリを前提とする記述が無く、同じ対象について矛盾する規則が無い
  - _Requirements: 9.1, 9.2, 9.3, 9.4, 9.5_

- [ ] 7.2 (P) README・`.github/instructions/`・コード内コメントを現在の構成に合わせる
  - 構成図と本文から Gitea と `gitops-apps` を除き、設計に列挙したコード内コメントを直す
  - 完了状態: steering と実装済み spec を除くリポジトリ全体で `gitea`・`gitops-apps`・`192.168.1.200` を検索し、残る箇所が退避の文書と取り込みコミットのメッセージだけである
  - _Requirements: 9.1, 9.3_
  - _Boundary: README・instructions・コメント_

- [ ] 8. 撤去後の全体検証
  - `terraform/` と `terraform-kanidm/` の plan が差分なし、`site.yml` の `--check` が差分なし
  - CI の全ジョブと `secret-scan` が成功
  - 全 Application が GitHub から同期され、切り替え前の記録と同じ Sync / Health
  - `gitea.fickledev.com` が名前解決できず、`192.168.1.200` が応答しない
  - 完了状態: 上記がすべて成り立つことの実測結果がある
  - _Requirements: 4.4, 4.6, 8.2, 8.3, 8.4, 8.6, 8.8_
