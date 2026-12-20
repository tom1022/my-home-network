# Research & Design Decisions

## Summary
- **Feature**: `gitops-monorepo-gitea-retirement`
- **Discovery Scope**: Complex Integration(2 リポジトリの統合、ArgoCD の同期元切り替え、稼働中ホストの撤去)
- **Key Findings**:
  - Gitea の 2 リポジトリは非 private で、`https://gitea.fickledev.com/` から匿名で閲覧・clone できる(2026-12-20 実測: `info/refs?service=git-upload-pack` が 200)。「`gitops-apps` は非公開」という前提は実態と異なる
  - Gitea に push / pull mirror は存在しない(`push_mirror`・`mirror` テーブルとも 0 行)。PBS の除外理由「GitHub へのオフサイトミラー」は実体が無い
  - `gitops-apps` の `apps/` と `components/` を `my-home-network` の `gitops/` 配下へ同じ相対配置で置けば、kustomization の相対参照(`../../components/infisical-common`)とパスの衝突をどちらも解消できる

## Research Log

### Gitea の実態
- **Context**: 撤去範囲と退避対象の確定
- **Sources Consulted**: LXC 200 上の Gitea DB・リポジトリディレクトリ(読み取りのみ)、`curl` による外部からの到達確認
- **Findings**:
  - リポジトリは `giteaadmin/gitops-apps`(refs: `heads/main`、`heads/feat/autonomous-parallel-dev-platform`、`pull/1/head`。タグ無し)と `giteaadmin/network`(refs: `heads/main` のみ。2026-04-23 で停止)の 2 つ
  - `network` は `my-home-network` と root commit が同一だが、`network` の `main` 先端のコミットは `my-home-network` に存在しない。`my-home-network` は履歴を書き換えた後の系譜であり、`network` は書き換え前の履歴を持つ
  - Gitea のユーザーは `giteaadmin` のみ。認証ソースは Kanidm(OAuth2)1 件。webhook・deploy key・runner は 0 件
  - MariaDB には `gitea` 以外の業務 DB は無い
  - `/var/lib/gitea` は NAS の `/srv/nas-data/shares/gitea` を n100 の `/mnt/pve/nas-gitea` 経由で bind mount したもの。これを参照するゲストは LXC 200 のみ。Proxmox の `storage.cfg` には登録されておらず、両ノードの `/etc/fstab` の automount 定義
  - PBS の `mariadb-dump-gitea` は 2026-11-28 以降、TLS 要求で接続に失敗し続けている(最終成功 2026-11-27)
- **Implications**: 退避対象は 2 リポジトリの全 ref。MariaDB・NFS 共有・ダンプは Gitea 専用で、撤去時に他の利用者を壊さない

### ArgoCD の現状
- **Sources Consulted**: `kubectl get applications,applicationsets -n argocd`(読み取りのみ)、`ansible/roles/argocd/`
- **Findings**:
  - ApplicationSet `apps` 1 つから 24 の Application を生成。`devplatform` だけが templatePatch で自動同期を外され OutOfSync、残りは Synced / Healthy
  - generator は git directories(`apps/*`、`apps/base` と `apps/tailscale-operator` を除外)。Application 名と namespace は `.path.basename`。repoURL は YAML アンカー 1 か所
  - `apps/argocd` が ApplicationSet 自身を持ち、ApplicationSet は自己管理されている。ArgoCD 本体は Ansible が k3s の auto-deploy manifests に置く HelmChart
  - `my-home-network` の `gitops/apps/gitops-apps-set.yaml` は `gitops-apps` 版より古い(`tailscale-operator` の除外と `devplatform` の templatePatch が無い)
  - リポジトリ Secret は `repo-gitops-apps` 1 つ。Ansible が auto-deploy manifests に置いたもの(`objectset.rio.cattle.io/hash` ラベル)
- **Implications**: ApplicationSet の repoURL と generator の path を書き換えれば、Application 名は変わらず source だけが更新される。切り替えのコミットは、ArgoCD が現に読んでいる Gitea 側にも入れる必要がある

### k3s auto-deploy manifests の削除挙動
- **Sources Consulted**: k3s docs「Auto-Deploying Manifests (AddOns)」
- **Findings**: manifests ディレクトリからファイルを消しても、対応するリソースはクラスタから削除されない
- **Implications**: `repo-gitops-apps` Secret の除去は、テンプレートの削除とは別に、明示的な削除を `argocd` role に持たせる

### `gitops-apps` の内容と検査
- **Sources Consulted**: `gitops-apps` origin/main のツリー、`.pre-commit-config.yaml`、`scripts/validate-manifests.sh`、`my-home-network` の CI 定義
- **Findings**:
  - 追跡ファイルの規模は小さい(最大は上流の cnpg-operator manifest)
  - ルート直下に置いた場合に衝突するパスは、`CLAUDE.md`・`README.md`・`.gitignore`・`.gitattributes`・`.infisical.json`(内容は同一)・`.pre-commit-config.yaml`・`.yamllint`・`.kiro/steering/*`・`.kiro/settings/**`・`.claude/commands/kiro/*`
  - `gitops-apps` の steering と README は陳腐化している(authentik・mailu の記述、ApplicationSet の除外が無いという記述など)
  - pre-commit の検査は `scripts/validate-manifests.sh` 1 本: kustomize のレンダリング、Helm の `dependency build` + `template`、ApplicationSet 生成名と `kind: Application` の名前重複検出。必要ツールは kubectl・helm・yq
  - `my-home-network` の `.yamllint` をそのまま `apps/` に掛けると、Helm の `templates/` と nextcloud の暗黙 8 進数(`0755`)3 か所でエラーになる
  - `my-home-network` の gitleaks 設定で `gitops-apps` の作業ツリーを検査した結果は 0 件。平文の `kind: Secret` も 0 件
- **Implications**: 取り込み先は `gitops/` 配下。陳腐化した steering・README と、`my-home-network` に同種があるリポジトリ設定は取り込まない。CI に manifests 検査ジョブを足し、`.yamllint` の除外を統合する

### devplatform と hermes-agent
- **Sources Consulted**: devplatform chart 0.1.11 のソース(`git_credential_reconciler.go`)、`apps/hermes-agent/`
- **Findings**:
  - devplatform の `protectedRepositories` は `owner/repo` に正規化して照合する(ホスト名は無視、`.git` 除去、小文字化)。`tom1022/my-home-network` と書けば SSH・HTTPS のどちらの形式とも一致する
  - devplatform は現在 `gateway.replicas: 0` で自動同期も外れており、停止中
  - hermes-agent は PR の作成・レビュー取得・マージ・状態取得を Gitea API で行う。GitHub REST の対応は、作成 `POST /repos/{o}/{r}/pulls`、レビュー `GET .../pulls/{n}/reviews`(`state == "APPROVED"`)、マージ `PUT .../pulls/{n}/merge`(`merge_method`)、状態 `GET .../pulls/{n}`(`.state`・`.merged`)。認証は `Authorization: Bearer`
  - hermes 自身は push しない。push は Workspace 内で、Workspace の `gitCredentialSecretRef` を使う
- **Implications**: devplatform は値 1 行の変更。hermes は API 呼び出し・環境変数・Secret 名・テストを GitHub に合わせる。既定ブランチへの書き込みを禁じる仕組みは、Gitea のブランチ保護から GitHub の ruleset に移る

### GitHub 側の状態
- **Findings**: `tom1022/my-home-network` は public、既定ブランチ `main`、ruleset 0 件、ブランチ保護なし。`CLAUDE.md` の運用は main への直接 push
- **Implications**: hermes の資格情報に既定ブランチを書かせないには ruleset が要る。所有者の直接 push を保つには、ruleset の bypass にリポジトリ管理者を入れる。hermes の資格情報が所有者のものだと bypass が効いてしまうため、所有者とは別の主体が要る

## Architecture Pattern Evaluation

| Option | Description | Strengths | Risks / Limitations |
|--------|-------------|-----------|---------------------|
| ルート直下へ取り込み | `apps/` 等をそのままルートへ | ApplicationSet の path が変わらない | 衝突 50 件弱。トップレベルの責務分離(`structure.md`)に反する |
| `gitops/` 配下へ取り込み(採用) | `apps/`→`gitops/apps/`、`components/`→`gitops/components/` | 衝突なし。既存の `gitops/` の責務と一致。相対参照が保たれる | ApplicationSet の generator path の変更が要る |
| 新規 `kubernetes/` 配下 | 新しいトップレベル | 衝突なし | `gitops/` と責務が重複する |

## Design Decisions

### Decision: 取り込み対象の選別
- **Context**: 要件 1.5(衝突時は上書きしない)と 9.4(矛盾する規則を 2 つ持たない)
- **Selected Approach**: 取り込み対象を対応表で固定する。`apps/`・`components/`・`scripts/validate-manifests.sh`・`docs/disaster-recovery-postgres.md`・3 本の spec を取り込み、`gitops-apps` の steering・`CLAUDE.md`・`README.md`・`.kiro/settings`・`.claude/commands`・`.pre-commit-config.yaml`・`.infisical.json`・`.gitignore`・`.gitattributes`・`.yamllint` は取り込まず、必要な規則だけを `my-home-network` の既存ファイルへ統合する
- **Rationale**: 取り込まないファイルは、`my-home-network` に同種があるか、陳腐化している
- **Trade-offs**: 「全追跡ファイルの取り込み」ではなくなる。要件 1.1・1.5 を対応表前提の文言に直した

### Decision: 同期元の切り替え順序
- **Context**: ArgoCD は今 Gitea の ApplicationSet を読んでいる。要件 4.7 で直接書き換えは禁止
- **Selected Approach**: 先に `my-home-network` へ GitHub 版の ApplicationSet を含むスナップショットを push し、最後のコミットとして同じ ApplicationSet の変更を Gitea の `gitops-apps` に入れる。ArgoCD の `argocd` Application がそれを同期した時点で、以後の読み先が GitHub になる
- **Rationale**: Git へのコミットと同期だけで切り替わる。Application 名が同一なので、管理対象のリソースは削除されない

### Decision: Infisical のキー削除
- **Context**: 要件 8.10(IaC 経由)。Infisical のキーは IaC で宣言しない設計(`vault.yml.example` は名前の一覧)
- **Selected Approach**: キーは Infisical CLI で削除し、`vault.yml.example` から名前を消す。要件 8.10 を、Infisical のキー削除を除く文言に直した

### Decision: 撤去後に残る実機の痕跡の削除
- **Selected Approach**: NFS export・データディレクトリ・Proxmox ノードの fstab とマウント・PBS のダンプのタイマーとファイルを、一度だけ実行する Ansible playbook(`state: absent`)で消す。適用を確認したら playbook ごと削除する
- **Rationale**: role から宣言を消すだけでは実機の痕跡は消えない。恒常的な role に撤去用のタスクを残さない

### Decision: 旧履歴の保管先
- **Alternatives Considered**: 1. GitHub private リポジトリへ `push --mirror` 2. `git bundle` を宅内に置き宅外へ暗号化して置く
- **Selected Approach**: 1(ユーザー決定)

### Decision: hermes-agent の GitHub 上の主体
- **Alternatives Considered**: 1. GitHub App 2. 機械用アカウント + classic PAT
- **Selected Approach**: 1。所有者のトークンは ruleset の bypass が効く。機械用アカウントは統合アカウントの方針の例外になる
- **Trade-offs**: hermes に installation token の発行処理が要る

## Risks & Mitigations
- 切り替え後に gitops-apps へ新しいコミットが入る — 退避時に Gitea の全 ref と退避物を照合し、取り込み元コミット以降の差分があれば撤去へ進まない
- `my-home-network` の main への直接 push が ArgoCD の即時反映になる — 現行の Gitea 運用と同じ。CI の manifests 検査を push 時に走らせる
- 旧履歴の秘密情報は、Gitea の匿名公開により既に外部から読めた — ローテーションは本 spec の対象外。判断はユーザーに委ねる

## References
- [K3s: Auto-Deploying Manifests](https://docs.k3s.io/installation/packaged-components) — ファイル削除でリソースは消えない
- [GitHub REST: Pulls](https://docs.github.com/en/rest/pulls) — PR の作成・マージ・レビュー
- [GitHub: About rulesets](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets) — bypass と PR 必須
