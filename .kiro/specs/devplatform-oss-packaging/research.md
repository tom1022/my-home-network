# Research & Design Decisions

## Summary

- **Feature**: `devplatform-oss-packaging`
- **Discovery Scope**: Complex Integration（既存実装の再パッケージ化 + 稼働環境の移行）
- **Key Findings**:
  - 可搬性の阻害は chart の値だけの問題ではない。Traefik / CNPG / Garage / Infisical / Tailscale への固定は **Go コード側にも埋まっており**、values 上書きでは外せない。
  - CRD の API group が `devplatform.fickledev.com` で、提供元ドメインを含む。group 名はクラスタ一意で values 化できず、改名は CRD 再作成（既存 CR の移行）を伴う。
  - `GitCredentialIssuer` が本番未配線のため、**現時点ではどのクラスタでも Workspace が Ready に到達しない**。可搬性以前に「配布物として動かない」状態。
  - values の必須検証が事実上存在しない（`required` は 1 箇所のみ、`values.schema.json` なし）。空値でもレンダリングが通り、壊れたマニフェストが出る。
  - 移行の破壊リスクは**今なら低い**（Workspace CR 0 件、devplatform 側 PVC 0 件）。ただし `devplatform-workspaces` Namespace に削除保護がなく、prune されると配下ごと失われる。

## Research Log

### 1. chart の環境固有値と依存固定

- **Context**: 要件 2（環境中立な既定値）と要件 3（依存の差し替え）の対象範囲を確定する。
- **Sources Consulted**: `apps/devplatform/values.yaml`、`apps/devplatform/templates/*.yaml`、`apps/devplatform/Chart.yaml`
- **Findings**:
  - ノード名 `k3s-agent-z440`: `values.yaml:25`（controller）、`:78`（gateway）、`:116`（workspaceTemplate）、および **CRD スキーマの default** `templates/crd-workspacetemplate.yaml:105`
  - ドメイン・ホスト: `values.yaml:47` `fickledev.com`、`:50` `apiHost: devworkspaces`、`templates/gateway-ingressroute.yaml:33,65` の `tls-fickledev-com`（テンプレート変数化されていないリテラル）
  - 外部サービスの発行済み識別子: `values.yaml:54-56`（Kanidm の issuer / audience / JWKS URL）、`:181` Infisical プロジェクト UUID、`templates/gateway-ingressroute.yaml:28,58-60` の Traefik Middleware 名 4 種（すべてリテラル）
  - ネームスペース名: `values.yaml:86,91,164,186` は値化されているが、`templates/workspace-networkpolicy.yaml:65,78,85,92` の `kube-system` / `devplatform-db` / `garage` はリテラル
  - k3s 前提: `values.yaml:29` `storageClass: local-path`、`templates/workspace-networkpolicy.yaml:104-105` の Pod/Service CIDR `10.42.0.0/16` / `10.43.0.0/16`
  - CRD default にも環境固有値と寸法が焼かれている（`crd-workspacetemplate.yaml:87,92,99,105,109`）。values 上書きでは変更できない。
  - 既に任意化済み: `controller.persistence.enabled`（`values.yaml:27`）、`evacuationCredentials.autoProvision.enabled`（`:159`）、`infisical.sshCa.enabled`（`:197`）、`infisical.evacuation.enabled`（`:201`）、nodeSelector の `with` ガード、image digest の `if` ガード
- **Implications**: 要件 2 の作業は values の書き換えにとどまらず、CRD スキーマの default 除去と、テンプレート内リテラルの値化を含む。

### 2. Go コード側の依存固定

- **Context**: 要件 3 が chart だけで達成できるかを判定する。
- **Sources Consulted**: `controller/internal/controller/*.go`、`gateway/`、`supervisor/`、各 `Dockerfile`
- **Findings**:
  - Traefik: `ingress_reconciler.go:19-20`（`traefik.io/v1alpha1` / `IngressRoute`）、`:29` Middleware 名、`:34` 証明書 Secret 名、`:38-41` ドメイン、`:45` entryPoint がいずれもコード内リテラル
  - CNPG: `database_reconciler.go:19-21,46-63,71-81` が `postgresql.cnpg.io/v1` の `Database` / `DatabaseRole` を直接生成。Secret 名規約は `resources.go:93`
  - S3: SDK 非使用の SigV4 自前実装（`supervisor/internal/evacuation/s3.go:20-49`）。エンドポイントは controller が Pod env へ固定注入（`resources.go:79-80`）、supervisor の既定 region も `garage`（`supervisor/cmd/supervisor/main.go:211,441`）
  - API group 固定: `controller/api/v1alpha1/groupversion_info.go:15`
  - プラットフォーム自身のリポジトリ名固定: `git_credential_reconciler.go:31` `giteaadmin/gitops-apps`
  - StorageClass 固定: `resources.go:73` `local-path`
  - ワークスペースイメージの前提: tmux（`session/tmux.go:30,106`）、`/usr/sbin/sshd`（`session/sshd.go:18-19`）、git、Claude Code CLI と `.claude.json` の内部形式（`session/usage.go:32-69`）
- **Implications**: 要件 3-1（ルーティング）と 3-4（オブジェクトストレージ）は **Go の変更を伴う**。chart の値追加だけでは達成できない。

### 3. 拡張点の配線状況

- **Context**: 要件 5（Git 資格情報）と要件 4（呼び出し元の識別）の現状確認。
- **Findings**:
  - `controller/main.go:53-77` が配線しているのは `NodeReader` / `EvacuationRequester` / `EvacuationConfirmer` / `SSHSessionCounter` / `ChangedFilesReporter` / `Notify`、および TaskQueue 側の `UsageObserver`。
  - `GitCredentialIssuer` は宣言（`git_credential_reconciler.go:84`）とフィールド（`workspace_controller.go:62`）はあるが**配線されていない**。未設定時は `git_credential_reconciler.go:119-120` が `no GitCredentialIssuer configured` を返し、`workspace_controller.go:263-265` が `GitCredentialUnavailable` として払い出しを失敗させる。実装は fake のみ（`git_credential_reconciler_test.go:18`）。
  - gateway / supervisor には差し替え用 interface がなく、構造体フィールドへの直接注入（`gateway/cmd/gateway/main.go:43-55`）。
- **Implications**: 要件 5-2（利用者提供の資格情報を受け取る）は新規実装。要件 5-3（不足を判別できる形で示す）は既に満たされている（無言の誤動作ではなく明示的失敗）。

### 4. イメージとテストの再現性

- **Findings**:
  - `controller/Dockerfile` / `gateway/Dockerfile`: `golang:1.26-alpine` → distroless。`ARG` なし、`TARGETPLATFORM` / `GOARCH` 指定なしで**マルチアーキ非対応**。
  - `image/workspace/Dockerfile`: apt パッケージ（`git tmux curl ca-certificates gnupg openssh-server python3 python3-pip`）**バージョン非固定**、`deb.nodesource.com/setup_20.x` を `curl | bash`、`npm install -g @anthropic-ai/claude-code` **バージョン非固定**、`npx playwright install chromium` **バージョン非固定**。ビルドコンテキストは `apps/devplatform`。
  - controller のテストは envtest 必須。CRD の読み込み元に **devplatform 外の `apps/cnpg-operator/cnpg-operator.yaml` を `ErrorIfPathMissing: true` で参照**（`suite_test.go:41-60`）。分離後はこのパスが存在しない。
  - gateway / supervisor は外部依存なしで pass。supervisor は `git` / `tmux` / `script(1)` 不在時に該当テストを skip するが、`evacuation/integration_evacuation_test.go:18-22` は skip ガードなしで `git` を要求。
- **Implications**: 要件 6（公開経路）は、CI で envtest を用意すること、workspace イメージのバージョン固定、マルチアーキ対応の要否判断を含む。**リポジトリ分離により controller のテストが即座に壊れる**（CNPG CRD の参照先喪失）。

### 5. GitOps 側の移行制約

- **Findings**:
  - ApplicationSet は git directory generator 1 つ（`apps/argocd/applicationset.yaml:18-37`）、`repoURL` は Gitea（`:20`）。**`exclude` は実在する**（`:27-28` `apps/base`、`:36-37` `apps/tailscale-operator`）。steering の `tech.md` / `structure.md` の「exclude は設定されていない」は現物と食い違う。同様に `argocd/*-application.yaml` の置き場も**存在しない**。
  - prune / selfHeal は `applicationset.yaml:50-55` で全 Application 一律。個別上書きなし。
  - 削除保護あり: CRD 3 種（`crd-workspace.yaml:9` ほか）、WorkspaceTemplate `default`（`workspacetemplate.yaml:14`）、`devplatform-db` の CNPG Cluster（`apps/devplatform-db/cluster.yaml:10`）
  - **削除保護なし**: `workspace-namespace.yaml:8-13` の Namespace、PriorityClass、ResourceQuota、NetworkPolicy、InfisicalStaticSecret 4 件、controller / gateway の Deployment・RBAC、IngressRoute。Namespace が prune されると配下（実行時生成の Workspace StatefulSet / PVC / Secret を含む）が巻き込まれる。
  - 外部 chart 参照の既存慣習は **umbrella chart 形式**（自前 `Chart.yaml` の `dependencies` で外部 HTTP Helm リポジトリを引く）。`apps/cert-manager/Chart.yaml:8-11`、`apps/infisical-operator/Chart.yaml:8-11` ほか計 6 件。`source.chart` 直接指定や OCI 参照の実績は 0 件。
  - 実クラスタ現況: Application `devplatform` は Synced/Healthy、rev `e4e10cc`。**Workspace CR 0 件、TaskRequest 0 件、devplatform 側 PVC 0 件**。`devplatform-db` は Pod 1・PVC 1（50Gi、PV の reclaim policy は `Delete`）。
- **Implications**: 移行は「Workspace が 0 件の今」が最も安全。umbrella chart 形式なら既存慣習に沿い、GitOps 側の変更は `Chart.yaml` の dependencies と `values.yaml` だけで済む。

### 6. クライアント側の現状

- **Context**: 要件 11（クライアントの追随）の範囲を確定する。
- **Sources Consulted**: `/home/musashi/Documents/develop/parallel-workspace-client` の `src/`、`bin/`、`package.json`
- **Findings**:
  - 認証は OAuth2 認可コード + PKCE を外部 IdP へ直接（`src/services/auth/provider.ts:138-206`）。エンドポイントは `${authServerUrl}/oauth2/authorize` と `/oauth2/token`。トークンは VS Code の SecretStorage に保管（`provider.ts:39-47`）
  - 資格提示は `authorization: Bearer <token>` 固定（`src/api/httpTransport.ts:33`）。SSH プロキシは WebSocket の副プロトコル `bearer.<base64url>` で伝える（`bin/ssh-proxy.js:14-20,48-50`）
  - 401 で 1 回だけ更新して再試行、再度 401 なら `Unauthorized`（`src/api/platformClient.ts:152-196`）
  - 接続先は VS Code 設定から。`platformUrl` / `authServerUrl` / `clientId` はいずれも既定値が空で、空なら活性化を中止（`src/config/settings.ts:3-7,16`）。**提供元固有のドメイン・ホスト名・IP はソースにも試験の固定値にも 0 件**
  - サーバ API: `GET|POST /workspaces`、`DELETE /workspaces/{id}`、`GET /workspaces/{id}/session`、`POST /workspaces/{id}/certificate`、WebSocket `/api/ssh/proxy`
  - **版の互換確認は存在しない**。応答は既知フィールドの形状だけを検証し、未知フィールドは無視する
  - 規模: 実装 24 ファイル 2419 行、試験 22 ファイル 3273 行、vitest 173 件。**runtime 依存ゼロ**（Node 標準と外部コマンド `ssh` / `ssh-keygen` / `git` のみ）。依存方向は dependency-cruiser で強制
  - 証明書の principal がワークスペース識別子と一致することを検証（`src/services/ssh/keys.ts:72-77`）。一方 **`~/.ssh/config` に known_hosts / StrictHostKeyChecking / HostKeyAlias を書いていない**
  - `src/services/ssh/renew.ts` は実装されているが `composition.ts` から配線されていない。`platformClient.ts:21` の `platformUrl` は受け取るだけで未使用
- **Implications**: 要件 11-1 と 11-6（環境中立）は既に満たされている。追随が要るのは認証方式の追加（11-2, 11-3）と版の互換確認（11-4, 11-5）。資格提示の付与経路（HTTP ヘッダと WebSocket 副プロトコル）を変えなければ、セッションを Bearer として載せるだけで既存経路を再利用できる。


## Requirement-to-Asset Map

| 要件 | 既存資産 | ギャップ | 種別 |
|---|---|---|---|
| 1 配布物としての成立 | 3 Dockerfile、`values.yaml` の image 参照 | 公開レジストリへの自動 push、chart 公開先、SemVer 運用 | Missing |
| 2 環境中立な既定値 | values の一部が既に任意化 | 環境固有値の除去、CRD default の除去、`required` / `values.schema.json` による必須検証 | Missing / Constraint（CRD default は values で上書き不可） |
| 3-1 ルーティング差し替え | `ingress_reconciler.go`、`gateway-ingressroute.yaml` | 標準 Ingress 経路、Middleware 名・証明書名・ドメインの値化。**Go 変更を伴う** | Missing |
| 3-3 秘匿情報 | `infisical-secret.yaml`、`*.enabled` 2 件 | 先頭 2 つの `InfisicalStaticSecret` が無条件レンダリング。利用者持参 Secret の経路なし | Missing |
| 3-4 オブジェクトストレージ | `s3.go` の SigV4 自前実装、`autoProvision.enabled` | エンドポイント・region がコード固定。Garage CLI 依存の Job | Missing |
| 3-5 データベース参照 | `database_reconciler.go`、`clusterRef` | CNPG CR 直接生成。無効化トグルなし | Constraint |
| 3-6 依存の無効化 | `persistence` / `autoProvision` / `infisical.*` | PriorityClass・ResourceQuota・NetworkPolicy・Namespace・ClusterRole にトグルなし | Missing |
| 4 呼び出し元の識別 | `gateway/internal/gateway/auth.go`（OIDC 検証のみ） | ローカル利用者の保持、初期管理者と初期資格情報の生成・保管、セッション発行と署名鍵の生成。**全体が新規** | Missing |
| 5 Git 資格情報 | interface 宣言、fake 実装、失敗経路、既定ブランチ拒否ガード | 利用者提供の資格情報を受け取る経路。自動発行は任意化 | Missing |
| 6 公開経路 | なし | CI 全体（テスト・lint・ビルド・公開）。envtest の用意 | Missing |
| 7 OSS の体裁 | `README.md`（配備手順は自環境前提） | LICENSE、導入手順、values 文書、動作要件 | Missing |
| 8 責務分離 | `devplatform-split` ブランチ（履歴 23 コミット、作成済み） | 公開リポジトリへの push、GitOps 側の参照差し替え | Missing |
| 9 稼働環境の移行 | 削除保護注釈（CRD・WorkspaceTemplate のみ） | Namespace 等に保護なし。移行順序と復旧手順が未定義 | Constraint |
| 10 可搬性の検証 | `scripts/validate-manifests.sh`（gitops-apps 側） | 環境固有値の混入検知、依存無効化構成でのレンダリング検証 | Missing |
| 11 クライアントの追随 | 環境中立は達成済み（提供元固有値 0 件）、SecretStorage、`AuthProvider` | 基盤直接認証の追加、版の互換確認。資格提示の付与経路は再利用可 | Missing |
| — | `suite_test.go:41-60` の CNPG CRD 参照 | **分離により参照先が消え、controller のテストが壊れる** | Constraint |
| — | API group `devplatform.fickledev.com` | 提供元ドメインを含む。values 化不可、改名は CRD 再作成 | Constraint |

## Architecture Pattern Evaluation

| 論点 | Option A | Option B | Option C |
|---|---|---|---|
| **API group** | 現状維持（`devplatform.fickledev.com`）。可搬性の穴を文書で明示 | 中立な group へ改名（例 `parallelworkspace.io`）。CRD 再作成と CR 移行を伴う | ビルド時に group 名を差し替え可能にする（コード生成 / ldflags） |
| **ルーティング** | Traefik 固定を維持し、IngressRoute 生成を chart 側トグルにする | 標準 `Ingress` へ寄せ、Traefik 版は values で選択 | controller が到達経路を生成せず、利用者が用意した経路へ委ねる |
| **秘匿情報** | Infisical テンプレートを `.enabled` で任意化し、既定は「利用者持参 Secret を参照」 | 両対応（Infisical / 素の Secret / External Secrets）を values で選択 | Secret 供給を chart の責務から外し、名前だけ受け取る |
| **Git 資格情報** | GitHub / Gitea 向けの実装を 1 つ同梱 | 外部 HTTP エンドポイントへ委譲する汎用 issuer（利用者が実装） | 検証用の no-op issuer を既定にし、本番実装は利用者に任せる |
| **配布形式** | umbrella chart（GitOps 側の `Chart.yaml` に `dependencies`）+ HTTP chart リポジトリ（gh-pages） | OCI chart を ghcr へ push し、Argo CD の `source.chart` で参照 | chart を GitOps 側に残し、公開はイメージのみ |
| **移行順序** | 新 Application を追加 → 同期確認 → 旧ディレクトリ削除 | 旧ディレクトリ削除 → 新 Application 追加 | 一時的に prune を無効化して入れ替え |

**評価メモ**:
- 配布形式の Option A は既存慣習（6 件の umbrella chart）と一致し、GitOps 側の変更が最小。Option B は Argo CD の対応は問題ないが、このリポジトリに実績がなく規約から外れる。
- 移行順序の Option B は Namespace が保護なしで prune されるため、`devplatform-workspaces` 配下が消える。**採用しない前提で設計する**。
- ルーティングの Option C は controller から `ingress_reconciler.go` を削ることになり、要件 11 系（プレビュー公開）の既存受入基準と衝突する可能性がある。

## Design Decisions

> 以下 4 件のうち、上 3 件は要件フェーズで決着した。決定内容は `requirements.md` の「要件確定時の決定事項」に記載し、ここには検討の経緯を残す。

### 決定済み: API group を改名する

`github.io` 配下のプロジェクト自身のドメインに由来する名前へ改める。カスタムリソースの実体が 0 件の今なら CRD の削除・再作成だけで済み、移行スクリプトは不要。

### 決定済み: 認証は必須、識別機構が任意

当初「OIDC を任意にする」を「認証を任意にする」と取り違えた。認証は基盤の必須の責務。基盤自身がローカル利用者を持ち、初回起動時に管理利用者と初期資格情報を生成する（Argo CD の初期管理者パスワードに相当する形）。OIDC 連携はその上の任意機能。これにより、ルーティングの差し替えは認証設計と切り離され、当初 Risk High と見積もった論点は解消した。代わりに、ゲートウェイ自身が利用者・セッション・署名鍵を扱う新規実装が加わる。

### 決定済み: Git ホスティングとの統合を持たない

ワークスペースの開発対象リポジトリとそのホスティングはスコープ外。したがって Gitea 向け／GitHub 向けの発行実装を同梱するという方針は取らない。利用者が用意した資格情報を受け取るのが既定で、自動発行は任意の拡張点。基盤自身の構成リポジトリと既定ブランチを拒むガードは、資格情報の出どころによらず基盤側が負う。

改名の影響は CRD・Go の型・RBAC・テンプレートに及ぶが、いずれも機械的な置換で済む。group 名は values 化できないため、「chart の利用者は group を変えられない」ことを文書に明示する必要がある。

### 決定済み: controller のテストが参照する CNPG CRD は fixture を同梱する

`suite_test.go:41-60` が `apps/cnpg-operator/cnpg-operator.yaml` を `ErrorIfPathMissing: true` で読んでおり、分離後この相対パスは消える。既存の `controller/hack/traefik-ingressroute-crd.yaml` と同じく、必要なフィールドだけを持つ fixture を `hack/` へ置く。CI で外部リリース成果物を取得する案は、公開経路が外部の可用性に依存するため採らない。

### 決定済み: chart は gh-pages の HTTP リポジトリで配布する

`helm/chart-releaser-action`（cr v1.7.0）で `gh-pages` ブランチに索引を置く。GitOps 側は既存 6 件の umbrella chart と同じ `dependencies` の書き方で引ける。OCI 配布は Argo CD v2.4 以降が対応するものの、`enableOCI: "true"` を持つ repository Secret の登録が利用者のクラスタに要り、既存慣習にも実績がないため採らない。

### 決定済み: 移行は同一ディレクトリの置換で行う

ApplicationSet は Application 名も配備先 Namespace も `path.basename` に固定する (`apps/argocd/applicationset.yaml:40,49`)。別ディレクトリへ umbrella chart を置くことは 2 つ目の完全配備を意味し、CRD・ClusterRole・PriorityClass と `devplatform-workspaces` 配下を 2 つの Application が二重所有する。さらにゲートウェイが 2 つ動くと、SSH 認証局の公開鍵を共有 Secret へ書き戻す処理 (`gateway/internal/gateway/sshca_bootstrap.go:133-139` の Update) が互いの鍵を上書きし、発行済み証明書が一斉失効する。よって新旧の並行稼働は行わず、`apps/devplatform/` の中身をその場で置き換える。並行検証が要る場合は使い捨てのクラスタで行う。

### 決定済み: ブラウザ経路も同じセッションで識別する

現状 `RequireBearer` が掛かるのは `/api/` だけで (`gateway/internal/gateway/handler.go:59`)、端末画面・セッション中継・引き継ぎ (`handler.go:49-51`) は前段のフォワード認証に保護を委ねている。標準 Ingress を選べるようにする以上、これらをゲートウェイ自身の識別配下へ移す必要がある。Cookie は導入せず、ログインで得たセッションを要求ヘッダと WebSocket の副プロトコルで提示する。クライアント拡張機能と SSH プロキシ中継が既に使っている提示方法をそのまま再利用でき、資格提示の経路が 1 本に保たれる。

### 決定済み: プレビューの保護はスコープ外、外部手段の口だけ設ける

プレビューとレポートの経路はゲートウェイを通らずワークスペースへ直結する。基盤は保護の実体を持たず、生成する入口へ注釈と参照を透過的に載せる口 (`RoutingExposure`) だけを提供する。外部トンネルによる一時公開のような使い方を利用者が組めるようにするためであり、公開範囲も認証も基盤は判断しない。

### 決定済み: 保護対象リポジトリと既定ブランチ名を値として受け取る

現物は `platformRepository = "giteaadmin/gitops-apps"` と `defaultBranchNames = {main, master}` をコードに持つ (`controller/internal/controller/git_credential_reconciler.go:31,43`)。第三者環境ではこのガードが何も守らず、同時に提供元固有識別子として可搬性検査に引っかかる。保護対象を値として受け取り、`GitCredentialSource` の呼び出し前に評価する。

## Implementation Complexity & Risk

| 領域 | Effort | Risk | 根拠 |
|---|---|---|---|
| リポジトリ分離と履歴移送 | S | Low | subtree split 済み。push と GitOps 側の参照差し替えのみ |
| CI（テスト・lint・ビルド・公開） | M | Medium | envtest の用意とマルチアーキ判断が要る。既存 CI 資産ゼロ |
| chart の環境中立化 | M | Medium | 値化そのものは機械的。CRD default の除去と必須検証の追加が新規 |
| 依存の差し替え（chart 範囲） | M | Medium | トグル追加は定型。無効化時のレンダリング検証が要る |
| 依存の差し替え（Go 範囲） | M | Medium | ルーティングの生成種別切替と、オブジェクトストレージのエンドポイント値化。認証と切り離されたため当初見積もりより低い |
| 呼び出し元の識別（新規） | L | High | 利用者の保持・初期資格情報の生成と保管・セッション発行・署名鍵の管理が丸ごと新規。認証の実装は誤ると保護が破れる |
| Git 資格情報の受け取り | S | Low | 利用者提供の Secret を参照する経路。ガードは実装済み |
| クライアントの追随 | S | Low | 環境中立は達成済み。認証方式の追加と版確認のみ。資格提示の付与経路は不変 |
| API group の改名 | M | Medium | 影響範囲は広いが機械的。CR 0 件の今なら移行不要 |
| 稼働環境の移行 | S | Medium | 手順次第。Namespace の prune を踏むと影響大 |
| OSS 文書一式 | S | Low | 執筆作業 |
| 可搬性の検証手段 | S | Medium | 検知条件の定義が難所（何を「環境固有」と判定するか） |

## Risks & Mitigations

- **Namespace の prune で作業中データが消える** — 移行は「新 Application を先に同期し、旧ディレクトリ削除は最後」の順序に固定する。`devplatform-workspaces` に削除保護注釈を先行して追加する案も検討する。
- **分離直後に controller のテストが壊れる** — 分離と同じ変更で CNPG CRD fixture を持ち込む。CI の初回実行で検知できる。
- **workspace イメージの非固定な依存**（apt / npm / playwright）**でビルドが再現しない** — バージョン固定と、公開前にイメージが起動することの確認を CI に入れる。
- **公開リポジトリに提供元の識別子が残る** — Infisical プロジェクト UUID（`values.yaml:181`）、Kanidm の issuer / audience、Traefik Middleware 名、ノード名。公開前に検査を通す。
- **steering の記述が現物とずれている** — `tech.md:7` と `structure.md:21,35` の「ApplicationSet に exclude は無い」は誤り (`applicationset.yaml:27-28,36-37` に実在)。`structure.md:19-22` が説明する `argocd/*-application.yaml` の置き場も存在しない。本 spec の作業とは独立に steering を現物へ合わせる。
- **利用者提供の資格情報を受け取る経路が未実装** — 現状は `GitCredentialIssuer` が唯一の入口で、未配線なら必ず失敗する。既定を「利用者提供」に変える実装が要る。
- **ゲートウェイ自身が認証を担う実装が丸ごと新規** — 利用者の保管、初期資格情報の生成と保管、セッション発行と署名鍵の生成が加わる。現状の `auth.go` は OIDC 検証のみ。

## Research Needed（設計フェーズへ持ち越す調査）

- Helm chart の公開方式（gh-pages の HTTP リポジトリ vs OCI）と、Argo CD 側での参照方法の比較。既存 6 件の umbrella chart はすべて HTTP。
- ghcr のパッケージ可視性設定（リポジトリが public でもパッケージは別設定）。現在クラスタが pull できている理由の確認。
- workspace イメージのマルチアーキ対応の要否（現行クラスタは単一アーキか）。
- ゲートウェイのローカル利用者と初期資格情報の保管先（Kubernetes Secret への書き出し、パスワードのハッシュ方式、セッション署名鍵の生成と再起動をまたいだ保持）。Argo CD の `argocd-initial-admin-secret` 相当の形が妥当か。
- クライアントを公開するか（現状 remote 未設定のローカルリポジトリ。`vsce` の設定も publisher も無い）。本 spec では配布を Non-Goal とした。
- クライアントが `~/.ssh/config` にホスト鍵検証の設定を書いていない点（`keys.ts` は principal を検証するが、`config-block.ts` は known_hosts 系を書かない）。可搬性とは別の懸念として、対応するかを判断する。
- CRD の API group 改名時に、Argo CD の削除保護と既存 CR がどう振る舞うか（現状 CR 0 件のため実害は小さいが手順の確認は要る）。
