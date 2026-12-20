# Design Document

## Overview
**Purpose**: k8s マニフェストの正を GitHub public の `my-home-network` 1 リポジトリにまとめ、自宅 Gitea(LXC 200)とそのためだけにある構成を撤去する。
**Users**: ホームラボ運用者(1 名)と、運用者の代わりに PR を作る hermes-agent。
**Impact**: ArgoCD の同期元が `http://192.168.1.200:3000/giteaadmin/gitops-apps.git` から `https://github.com/tom1022/my-home-network.git` の `gitops/apps/*` に変わる。LXC 200、MariaDB、NAS の Gitea 用 NFS 共有、Cloudflare の `gitea` レコードとトンネル経路、Kanidm の `gitea` クライアント、Gitea 用の Infisical キーが消える。

### Goals
- `gitops-apps` の現行内容を履歴なしで `my-home-network/gitops/` へ取り込み、CI で検査する
- 24 の Application を名前・同期設定を変えずに GitHub から同期させる
- Gitea の 2 リポジトリの全履歴を非公開の保管先へ退避し、検証してから Gitea を撤去する

### Non-Goals
- 旧履歴に含まれる認証情報のローテーション
- devplatform の Workspace に払い出す Git 資格情報の発行経路(利用者が用意する Secret のまま)
- SOPS / ArgoCD Vault Plugin の残骸の撤去

## Boundary Commitments

### This Spec Owns
- `my-home-network/gitops/` 配下の配置と、ApplicationSet `apps` の定義(唯一の定義)
- CI の manifests 検査ジョブ
- ArgoCD のリポジトリ認証情報の除去
- `apps/devplatform` の保護対象リポジトリ指定と、`apps/hermes-agent` の PR 操作の接続先
- `tom1022/my-home-network` の `main` に対する ruleset
- 旧履歴の退避物と、その保管先・復元手順の文書
- Gitea・MariaDB・`mariadb_dump`・Gitea 用 NFS 共有・マウントの宣言と実機からの撤去

### Out of Boundary
- 取り込んだ各アプリのマニフェストの内容変更(パスの都合で必要なものと、要件 6 の 2 アプリを除く)
- `gitops-apps` から取り込む 3 本の spec の内容(配置だけ移す)
- PBS の他のバックアップ対象と保持設定

### Allowed Dependencies
- GitHub(リポジトリ・ruleset・REST API)、HCP Terraform(`my-home-network`・`kanidm-identity`)、Infisical `prod`、既存の Ansible role 群
- ArgoCD は匿名 HTTPS で GitHub から取得する。GitHub への認証情報をクラスタに置かない

### Revalidation Triggers
- `gitops/apps/*` の配置規則(generator の path)を変えるとき
- `my-home-network` の可視性や既定ブランチ名を変えるとき
- ruleset の bypass 対象を変えるとき(hermes の書き込み制限が崩れる)

## Architecture

### Existing Architecture Analysis
- ApplicationSet `apps`(git directories generator、`apps/*` から `apps/base` と `apps/tailscale-operator` を除外、名前と namespace は `.path.basename`)は、`apps/argocd` に置かれて自分自身を管理している
- ArgoCD 本体とリポジトリ Secret は、Ansible の `argocd` role が k3s の auto-deploy manifests に置く。このディレクトリからファイルを消しても、リソースはクラスタから消えない
- `my-home-network/gitops/apps/gitops-apps-set.yaml` は `gitops-apps` 版より古い複製で、どこからも適用されていない
- Gitea への依存は、ArgoCD・devplatform・hermes-agent の 3 系統だけ。Gitea Actions は無効で、Terraform apply の起点にはなっていない
- Gitea に mirror は無い。PBS の除外理由「GitHub へのオフサイトミラー」には実体が無い

### Architecture Pattern & Boundary Map

```mermaid
graph LR
  subgraph GitHub
    MHN[tom1022/my-home-network public]
    ARC[旧履歴の保管先 private]
  end
  subgraph k3s
    AS[ApplicationSet apps]
    APPS[24 Applications]
    HER[hermes-agent]
    DP[devplatform]
  end
  CI[GitHub Actions] --> MHN
  AS -->|匿名 HTTPS| MHN
  AS --> APPS
  HER -->|REST PR 作成 レビュー取得 マージ| MHN
  DP -->|protectedRepositories tom1022/my-home-network| MHN
  GITEA[Gitea LXC 200 撤去] -.->|退避のみ| ARC
```

- 採用する配置: `gitops-apps` の `apps/` を `gitops/apps/`、`components/` を `gitops/components/` に置く。kustomization の相対参照 `../../components/infisical-common` はそのまま成り立つ
- 既存のトップレベル責務(`gitops/` = ArgoCD の定義)を保つ。新しいトップレベルディレクトリは作らない

### Technology Stack

| Layer | Choice / Version | Role in Feature | Notes |
|-------|------------------|-----------------|-------|
| GitOps | ArgoCD(chart 7.4.4、既存) | 同期元の切り替え | リポジトリ Secret を持たない |
| CI | GitHub Actions(既存 `ci.yml`) | manifests 検査ジョブの追加 | kubectl(kustomize)・helm・yq を使う |
| リポジトリ保護 | GitHub ruleset | `main` への PR 必須、管理者は bypass | public リポジトリで利用できる |
| IaC | Terraform(`terraform/`・`terraform-kanidm/`)、Ansible | 撤去の宣言と適用 | 既存 |
| シークレット | Infisical `prod` | Gitea 用キーの削除、hermes 用キーの差し替え | 既存 |

## File Structure Plan

### Directory Structure
```
gitops/
├── apps/                        # gitops-apps の apps/ をそのまま(25 ディレクトリ)
│   └── argocd/applicationset.yaml   # ApplicationSet apps の唯一の定義
└── components/infisical-common/ # gitops-apps の components/
scripts/validate-manifests.sh    # gitops-apps から取り込み、gitops/ 前提に直す
docs/
├── disaster-recovery-postgres.md    # gitops-apps から取り込み
└── gitea-history-archive.md         # 旧履歴の保管先と復元手順(新規)
.kiro/specs/
├── autonomous-parallel-dev-platform/ # gitops-apps から配置だけ移す
├── devplatform-oss-packaging/
└── parallel-workspace-client/
ansible/playbooks/gitea_decommission.yml  # 一度だけ実行する撤去 playbook。適用確認後に削除
```

### 取り込み対応表

| `gitops-apps` のパス | 扱い |
|---|---|
| `apps/**` | `gitops/apps/**` へ |
| `components/**` | `gitops/components/**` へ |
| `scripts/validate-manifests.sh` | `scripts/validate-manifests.sh` へ(パスを `gitops/apps` に直す) |
| `docs/disaster-recovery-postgres.md` | `docs/` へ |
| `.kiro/specs/{autonomous-parallel-dev-platform,devplatform-oss-packaging,parallel-workspace-client}` | `.kiro/specs/` へ |
| `.yamllint` | 取り込まない。除外規則(Helm の `templates/`、`cnpg-operator.yaml`、`apps/*/charts/`)を `my-home-network/.yamllint` に統合 |
| `.gitattributes` | 取り込まない。`cnpg-operator.yaml -text` を統合 |
| `.gitignore` | 取り込まない。`apps/*/charts/` と home-assistant の `Chart.lock` の規則を `gitops/` 前提で統合 |
| `.pre-commit-config.yaml` | 取り込まない。検査は CI へ移す |
| `.infisical.json` | 取り込まない(内容が同一) |
| `.kiro/steering/*`、`CLAUDE.md`、`README.md`、`.kiro/settings/**`、`.claude/commands/kiro/*` | 取り込まない。陳腐化しているか、`my-home-network` に同一物がある。現行の事実は `my-home-network` の steering に書く |

対応表に無いパスが `gitops-apps` に現れた場合、取り込み作業は停止して報告する(要件 1.5)。

### Modified Files
- `gitops/apps/argocd/applicationset.yaml` — repoURL を `https://github.com/tom1022/my-home-network.git`、generator の path を `gitops/apps/*`、除外を `gitops/apps/base`・`gitops/apps/tailscale-operator` に変える
- `gitops/apps/gitops-apps-set.yaml` — 削除(古い複製)
- `gitops/apps/devplatform/values.yaml` — `protectedRepositories: [tom1022/my-home-network]`
- `gitops/apps/hermes-agent/**` — 後述の hermes-agent の節
- `.github/workflows/ci.yml` — `manifests` ジョブを追加
- `.yamllint`・`.gitattributes`・`.gitignore` — 対応表の統合
- `ansible/roles/argocd/` — リポジトリ Secret のテンプレートを削除し、既存 Secret・manifests ファイルの削除タスクを持つ。ApplicationSet の初回投入元を `gitops/apps/argocd/applicationset.yaml` にする
- `ansible/inventory/group_vars/k3s/main.yml`、`host_vars/k3s-server/argocd_gitea_vault.yml.example` — `argocd_gitea_*` を削除
- `scripts/check_host_address_drift.py` とテスト — `argocd_gitea_repo_url` 依存と gitea の検査データを削除
- `terraform/locals.tf`・`terraform.tfvars`・`cloudflare_dns.tf`・`cloudflare_zero_trust.tf` — gitea のコンテナ・bind mount・DNS・ingress を削除
- `terraform-kanidm/oauth2_clients.tf`・`outputs.tf` — `gitea` クライアントと output を削除
- `ansible/roles/{gitea,mariadb,mariadb_dump}/`、`ansible/playbooks/gitea.yml`、`host_vars/gitea/` — 削除
- `ansible/playbooks/site.yml`・`pbs.yml`・`nas.yml`、`inventory.yml`、`roles/nas/`(`gitea_share`)、`roles/nfs_client/defaults` — Gitea 関連を削除
- `host_vars/pbs/main.yml`(`pbs_backup_excluded_targets`)、`group_vars/console/main.yml`(`beszel_systems`)、`playbooks/host_health.yml` のコメント — gitea を削除
- `.kiro/steering/*`、`README.md`、`.github/instructions/afternetwork.instructions.md` — 要件 9

## System Flows

### 移行の段階

```mermaid
flowchart TD
  P1[1 取り込みと CI] --> P2[2 GitHub 側の準備 ruleset と hermes の主体]
  P2 --> P3[3 同期元の切り替え Gitea へ最後のコミット]
  P3 --> P4[4 devplatform と hermes の切り替え]
  P4 --> P5[5 旧履歴の退避と照合]
  P5 -->|全 ref 一致| P6[6 Gitea と付随構成の撤去]
  P5 -->|不一致| STOP[停止して報告]
  P6 --> P7[7 文書の更新]
```

- **段階 1**: `gitops-apps` の origin/main の 1 コミットを対応表どおりに置き、取り込み元 URL とコミットハッシュをメッセージに書いた 1 コミットにする。push 前に gitleaks(`--redact`)で 0 件、`validate-manifests.sh` と `yamllint` の成功を確かめる。ApplicationSet はこのコミットの時点で GitHub 版にする
- **段階 3**: `gitops-apps` の main が取り込み元コミットのままであることを確かめてから、同じ ApplicationSet の変更を Gitea の `gitops-apps` に 1 コミットで入れる。`argocd` Application がそれを同期すると、ApplicationSet が GitHub を読む。切り替え前後で 24 の Application の名前・namespace・syncPolicy と Sync / Health を記録して比べる(要件 4.4)。`devplatform` は切り替え前から手動同期で OutOfSync のため、比較では「同じ状態のまま」を確かめる
- **段階 3 の後**: `argocd` role を適用して `repo-gitops-apps` Secret と manifests ファイルを削除する
- **段階 5**: 両リポジトリを `git clone --mirror` で取り、保管先へ push する。保管先から改めて clone し、`git for-each-ref` の全 ref とハッシュを Gitea 上の結果と突き合わせる。`gitops-apps` の `refs/pull/*` も対象にする
- **段階 6**: 撤去の順序は、利用者側の参照(Cloudflare・Kanidm・監視・PBS 除外)→ LXC 200(Terraform)→ 実機の痕跡(撤去 playbook)→ Ansible の宣言 → Infisical のキー。Terraform の apply は各回ユーザーの確認を取ってから実行する

## Requirements Traceability

| Requirement | Summary | Components | Flows |
|-------------|---------|------------|-------|
| 1.1–1.5 | スナップショットの取り込み | 取り込み対応表 | 段階 1 |
| 2.1–2.4 | 公開リポジトリとしての安全性 | gitleaks、`secret-scan.yml` | 段階 1 |
| 3.1–3.4 | CI 検査 | `manifests` ジョブ、`.yamllint` | 段階 1 |
| 4.1–4.7 | 同期元の切り替え | ApplicationSet `apps` | 段階 3 |
| 5.1–5.5 | 初回投入経路と認証情報 | `argocd` role、ドリフトチェッカー | 段階 3 の後 |
| 6.1–6.6 | devplatform と hermes-agent | devplatform values、hermes-agent、ruleset | 段階 2・4 |
| 7.1–7.5 | 旧履歴の退避 | 退避物、`docs/gitea-history-archive.md` | 段階 5 |
| 8.1–8.10 | 撤去 | Terraform、Ansible、撤去 playbook、Infisical | 段階 6 |
| 9.1–9.5 | 文書 | steering、README | 段階 7 |

## Components and Interfaces

| Component | Intent | Req Coverage |
|-----------|--------|--------------|
| ApplicationSet `apps` | GitHub の `gitops/apps/*` から Application を生成 | 4, 5.2 |
| CI `manifests` ジョブ | レンダリングと名前重複の検査 | 3 |
| `argocd` role | ArgoCD 本体の投入、Gitea 向け Secret の除去 | 5 |
| devplatform values | 保護対象リポジトリの指定 | 6.1 |
| hermes-agent | GitHub での PR 操作 | 6.2–6.6 |
| `main` ruleset | 既定ブランチへの書き込み制限 | 6.3, 6.4 |
| 旧履歴の退避物 | 2 リポジトリの全 ref | 7 |
| 撤去 playbook | 実機に残る Gitea の痕跡の削除 | 8.8 |

### ApplicationSet `apps`
- 変更は repoURL(YAML アンカー 1 か所)と generator の `directories` の path 3 つだけ。`template.source.path` は `{{.path.path}}` のため自動的に `gitops/apps/<name>` になる
- `targetRevision: HEAD` を保つ(GitHub の既定ブランチ `main`)
- 不変条件: 生成される Application の名前・namespace・project・syncPolicy・templatePatch(cert-manager と cnpg-operator の `Replace=true`、devplatform の自動同期なし)は切り替え前と同一

### CI `manifests` ジョブ
- トリガは既存 `ci.yml` と同じ(push・pull_request)。kubectl・helm・yq を入れて `scripts/validate-manifests.sh` を実行する
- 検査内容は `gitops-apps` の pre-commit と同じ: kustomization を持つアプリの `kubectl kustomize`、Chart.yaml を持つアプリの `helm dependency build` と `helm template`、ApplicationSet 生成名と `kind: Application` の名前重複。失敗したアプリ名を出力する
- 既存の `python` ジョブの `yamllint .` は、統合した `.yamllint` で `gitops/` を含めて通る。nextcloud の暗黙 8 進数 3 か所はクォートする(値は変えない)

### `argocd` role
- `argocd-repo.yaml.j2` と `argocd_gitea_*` 変数を削除する
- 削除タスク: control plane の manifests ディレクトリの repo Secret ファイル、`argocd` namespace の Secret `repo-gitops-apps`、対応する AddOn を `state: absent` で消す。冪等で、2 回目以降は変更なし
- ApplicationSet は今までどおり role から投入しない(二重所有を避ける既存方針)。完全新規構築時の手順(README)は `gitops/apps/argocd/applicationset.yaml` を `kubectl apply` する

### hermes-agent

| 項目 | Gitea(現行) | GitHub(変更後) |
|---|---|---|
| Base URL | `codingSkills.gitea.baseUrl: http://192.168.1.200` | `codingSkills.github.apiUrl: https://api.github.com`、`codingSkills.github.repository: tom1022/my-home-network` |
| 認証 | `Authorization: token $GITEA_TOKEN` | `Authorization: Bearer <installation token>`、`X-GitHub-Api-Version` |
| 環境変数 / Secret | `GITEA_BASE_URL`、`GITEA_TOKEN`(key `gitea-token` ← `HERMES_GITEA_TOKEN`) | `GITHUB_API_URL`、`GITHUB_APP_ID`、`GITHUB_APP_INSTALLATION_ID`、App 秘密鍵(key `github-app-private-key` ← `HERMES_GITHUB_APP_PRIVATE_KEY`)。呼び出しごとに installation token を発行する |
| PR 作成 | `POST /api/v1/repos/{o}/{r}/pulls` | `POST /repos/{o}/{r}/pulls`(head・base・title・body。応答の `number`・`html_url` は同じ) |
| レビュー取得 | `GET .../pulls/{n}/reviews`、`state == APPROVED` | 同じパスと値 |
| マージ | `POST .../pulls/{n}/merge`、`{"Do":"merge"}` | `PUT .../pulls/{n}/merge`、`{"merge_method":"merge"}` |
| 状態 | `GET .../pulls/{n}` の `.state`・`.merged` | 同じ |

- 変更対象: `skills/devplatform-git/SKILL.md`、`skills/devplatform-notify/SKILL.md`、`templates/statefulset.yaml`、`templates/infisical-secret.yaml`、`values.yaml`、`README.md`、`tests/delivery.sh`
- マージ可否は、GitHub 上の人間の `APPROVED` レビューで判定する(要件 6.3)。ruleset も PR 必須・承認 1 件を課すため、承認のない PR はサーバ側でもマージできない

### `main` ruleset
- 対象: `tom1022/my-home-network` の既定ブランチ
- 規則: PR 必須(承認 1 件)、強制 push 禁止、削除禁止
- bypass: Repository admin(常時)。所有者の main への直接 push(`CLAUDE.md` の運用)はこれで保たれる
- hermes の主体(GitHub App)は bypass 対象外のため、ruleset の対象になる
- 宣言の置き場: `terraform/` に `integrations/github` provider と `github_repository_ruleset` を追加して宣言する。provider の認証トークンは `TF_VAR_` 規則で Infisical から供給する

### 旧履歴の退避物
- 内容: `giteaadmin/gitops-apps` と `giteaadmin/network` の `--mirror` clone(全 ref)
- 保管先: GitHub の private リポジトリ `tom1022/gitops-apps-archive`・`tom1022/network-archive`
- 文書: `docs/gitea-history-archive.md` に保管先・リポジトリ名・照合時の ref 一覧の取り方・復元コマンドを書く。秘密値は書かない

### 撤去 playbook(`ansible/playbooks/gitea_decommission.yml`)

| 対象ホスト | 消すもの |
|---|---|
| nas | `/etc/exports.d/gitea.exports`(再 export を伴う)、`/srv/nas-data/shares/gitea`、gitea ユーザー |
| proxmox_nodes(n100・hp-z440) | `/etc/fstab` の `nas-gitea` 行、`/mnt/pve/nas-gitea` のマウントとディレクトリ |
| pbs | `mariadb-dump-gitea.{service,timer}`、スクリプト、`/var/backups/mariadb-gitea/` |

- 実行条件: LXC 200 が Terraform で削除済み。NFS 共有のデータ削除は退避の照合(段階 5)が一致した後に限る
- NFS 共有には Gitea のリポジトリ実体が入っている。データを消す前に、そのデータを参照するゲストが LXC 200 以外に無いことを `pct config` で再確認する(要件 8.9)
- 適用を確認した後、playbook を削除するコミットを入れる

### Infisical
- 削除するキー: `ARGOCD_GITEA_USERNAME`、`ARGOCD_GITEA_PASSWORD`、`GITEA_ADMIN_PASSWORD`、`GITEA_DB_HOST`、`GITEA_DB_NAME`、`GITEA_DB_USER`、`GITEA_DB_PASSWORD`、`GITEA_SECURITY_INTERNAL_TOKEN`、`GITEA_SECURITY_SECRET_KEY`、`KANIDM_OIDC_GITEA_CLIENT_SECRET`、`MARIADB_DUMP_USER`、`MARIADB_DUMP_PASSWORD`、`HERMES_GITEA_TOKEN`
- 追加するキー: `HERMES_GITHUB_APP_PRIVATE_KEY`(hermes 用 GitHub App の秘密鍵)
- 削除は、参照する IaC を消したコミットの適用後に行う。`vault.yml.example` からも名前を消す

## Error Handling
- 取り込み時に対応表に無いパスがあれば停止する。gitleaks が 1 件以上検出したら push しない
- 段階 3 の前に `gitops-apps` の main が取り込み元コミットより進んでいたら、差分を取り込み直してから進む
- 切り替え後に Application の数・名前・Sync / Health が切り替え前と食い違えば、Gitea への最後のコミットを revert して(Git 経由で)元に戻し、原因を調べる
- 退避の照合が一致しなければ段階 6 に進まない
- 撤去対象に Gitea 以外の利用者が見つかったら、その資源を残して停止する

## Testing Strategy
- **CI**: `manifests` ジョブが全アプリをレンダリングして成功すること。意図的に壊したアプリ名(ローカルの一時ブランチ)で失敗し、アプリ名を出すこと
- **切り替え**: 切り替え前後の `kubectl get applications -n argocd` の名前・namespace・syncPolicy・Sync / Health の差が無いこと。全 Application の source が GitHub であること。`argocd` namespace に `secret-type=repository` の Secret が無いこと
- **hermes-agent**: `tests/delivery.sh` が GitHub 前提で通ること。テスト用の PR を 1 本作り、承認前はマージが拒否され、承認後にマージできること。App の installation token で `main` へ直接 push すると拒否されること
- **ruleset**: 所有者の main への直接 push が bypass で通ること
- **退避**: 保管先から clone した全 ref のハッシュが Gitea と一致すること
- **撤去**: `terraform plan`(両ワークスペース)が差分なし。`ansible-playbook --check`(site.yml)が差分なし。`check_host_address_drift.py` と pytest が成功。撤去 playbook の 2 回目の実行が変更なし。`gitea.fickledev.com` が名前解決できないこと

## Security Considerations
- Gitea の 2 リポジトリは現在、`https://gitea.fickledev.com/` から匿名で閲覧・clone できる。旧履歴は既に外部から読めた前提で扱う(ローテーションは対象外)
- 取り込む作業ツリーは gitleaks 0 件で、平文の Secret は無い。Infisical の projectId とホスト名が公開されるが、`my-home-network` は既に同種の値を公開している
- ArgoCD はリポジトリ認証情報を持たない。hermes は `main` に書けない GitHub App の installation token だけを使う

## 決定事項

### 旧履歴の保管先
- GitHub の private リポジトリ `tom1022/gitops-apps-archive` と `tom1022/network-archive` へ `push --mirror` する(ユーザー決定)
- 秘密情報を含む履歴を GitHub(非公開)に置くが、その履歴は Gitea の匿名公開で既に外部から読めた

### hermes-agent が GitHub で使う主体
- GitHub App を作り、`my-home-network` にだけ install する(権限: Contents・Pull requests の read/write)。App は ruleset の bypass 対象外なので `main` に書けない
- hermes は App の秘密鍵(Infisical `HERMES_GITHUB_APP_PRIVATE_KEY`)と App ID・Installation ID から、1 時間有効の installation token を発行して使う
- 所有者 `tom1022` のトークンは bypass が効くため使わない
- 1 エージェントに 1 App を割り当てる形にすると、エージェントごとに分離して失効できる。`agent-sandbox-node` の要件(エージェントごとの到達手段の分離と個別失効)と矛盾しない
