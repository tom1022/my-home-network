# Technical Design

## Overview

**Purpose**: この設計は、単一クラスタ向けに書かれてきた並行ワークスペース基盤を、第三者が自分の Kubernetes クラスタへ導入できる公開パッケージへ作り替える。成果物は、公開レジストリのコンテナイメージ 3 種、環境中立な既定値を持つ Helm chart、それらを再現可能に生成する GitHub Actions の公開経路、および導入に必要な文書である。

**Users**: 第三者の運用者は、公開された chart に自分の環境の値を与えて基盤を配備する。保守者は、変更を既定ブランチへ取り込むだけでテスト・ビルド・公開が行われる状態を得る。既存の稼働環境の運用者は、自分たちの chart から公開 chart の一利用者へ移行する。

**Impact**: リポジトリが 2 つに分かれる。`parallel-workspace-server` (GitHub, public) がアプリケーションと chart の正となり、`gitops-apps` は公開 chart を参照する umbrella chart と環境固有 values だけを持つ。ゲートウェイは自身に利用者とセッションの概念を獲得し、外部 IdP なしでも保護された状態で動作する。カスタムリソースの API グループが提供元ドメインから離れる。

### Goals

- 提供元の環境知識を持たない第三者が、公開物と文書だけで配備でき、配備できない場合は事前に理由が分かる
- ルーティング・秘匿情報・オブジェクトストレージ・識別基盤のいずれについても、提供元と同じ実装を導入せずに配備できる
- 変更から公開までの経路に人手の判断が入らない
- 稼働中の基盤を、作業中のデータを失わずに公開 chart の利用へ移行する

### Non-Goals

- 基盤そのものの機能追加 (ワークスペースの払い出し・退避・セルフヒーリングの挙動は変えない)
- 常駐エージェント (hermes-agent) とブランチ専用データベース実体 (`devplatform-db`) の配布
- 識別基盤 (OIDC プロバイダ、フォワード認証プロキシ) の提供
- 特定 Git ホスティングとの統合実装
- クライアント拡張機能のマーケットプレイス公開
- **ワークスペースのプレビューとレポートに対する認証**。これらの経路はゲートウェイを経由せずワークスペースへ直結する。基盤は保護の実体を持たず、利用者が外部の保護 (Cloudflare Access など) を前段に置けるよう、注釈と参照を値として受け取るにとどめる

## Boundary Commitments

### This Spec Owns

- 配布物の構成: どのリポジトリに何を置き、どの成果物をどこへ公開するか
- Helm chart の値契約: 必須値・省略可能値・依存機能のトグルと、それらの検証
- カスタムリソースの API グループ名とスキーマ既定値
- ゲートウェイにおける呼び出し元の識別: 利用者の保持、初期資格情報の生成、セッションの発行と失効
- ワークスペースが用いる Git 資格情報の受け取り経路と、基盤側が課す制約
- 公開経路 (テスト・静的検証・イメージビルド・chart 公開) の構成
- 稼働環境を公開 chart の利用へ移す手順と復旧手順
- クライアント拡張機能の認証方式・接続先解決・版互換の扱い

### Out of Boundary

- ワークスペースが開発対象とするリポジトリの内容、およびそれを預かる Git ホスティングの種類
- 利用者の識別基盤の実体、および利用者ディレクトリの管理 (作成・棚卸し・失効ポリシー)
- Git ホスティング側のブランチ保護設定
- ブランチ専用データベースの配備と運用
- ワークスペース内で動作する Claude Code の挙動

### Allowed Dependencies

- Kubernetes API (`v1.31` 以上を前提)
- 公開コンテナレジストリ (ghcr.io) と GitHub Pages
- 利用者が用意する S3 互換オブジェクトストレージ、PostgreSQL、Git ホスティング
- 任意依存として Traefik、CNPG、Infisical Operator、外部 OIDC プロバイダ

依存の向きは常に「chart → 利用者が用意した実体」であり、chart が特定製品の存在を前提に必須リソースを生成することを禁じる。

### Revalidation Triggers

- ゲートウェイの認証契約 (トークンの取得方法、提示方法、失効条件) の変更
- ワークスペース API のエンドポイント形状の変更
- カスタムリソースの API グループまたはスキーマの変更
- chart の必須値の増減
- ワークスペースイメージが同梱する CLI の入れ替え

## Architecture

### Existing Architecture Analysis

現行の資産と、それが可搬性に対して課す制約は `research.md` に詳細がある。設計に直接効く事実は次のとおり。

- **特定実装への固定が Go コード側にもある**。ルーティング (`ingress_reconciler.go`)、データベース (`database_reconciler.go`)、オブジェクトストレージのエンドポイント (`resources.go`) がコード内リテラル。chart の値追加だけでは外せない。
- **カスタムリソースのスキーマ既定値に環境固有値が焼かれている** (`crd-workspacetemplate.yaml`)。values では上書きできない。
- **ゲートウェイには利用者・セッションの概念がない**。`auth.go` は外部 IdP の JWT を検証するのみ。
- **クライアントは既に環境中立**。提供元固有の値は既定値・テスト固定値ともに 0 件。認証は OAuth2 認可コード + PKCE で IdP へ直接。
- **既存の Argo CD 運用では、外部 chart は umbrella chart 形式で引く**。`source.chart` 直接指定や OCI 参照の実績はない。
- **`devplatform-workspaces` Namespace に削除保護がない**。prune されると配下ごと失われる。

### Architecture Pattern & Boundary Map

選定パターンは **ポートとアダプタ**。特定製品に依存する箇所をアダプタとして切り出し、中核 (調停ループ、セッション常駐、退避) は製品を知らない。アダプタの選択は設定値で行い、コードの分岐を利用者に見せない。

```mermaid
graph TB
    subgraph PublicRepo[parallel-workspace-server]
        Chart[Helm chart]
        Controller[Workspace Controller]
        Gateway[Terminal Gateway]
        Supervisor[Session Supervisor]
        WorkspaceImage[Workspace image]
        CI[GitHub Actions]
    end

    subgraph Published[公開物]
        GHCR[ghcr.io images]
        Pages[GitHub Pages chart repo]
    end

    subgraph GitOpsRepo[gitops-apps]
        Umbrella[umbrella chart]
        EnvValues[環境固有 values]
    end

    subgraph UserCluster[利用者のクラスタ]
        ArgoCD[Argo CD]
        Runtime[稼働中の基盤]
    end

    subgraph Adapters[差し替え可能な実体]
        Routing[ルーティング]
        Secrets[秘匿情報]
        ObjectStore[オブジェクトストレージ]
        Database[データベース]
        IdP[識別基盤]
        GitHosting[Git ホスティング]
    end

    CI --> GHCR
    CI --> Pages
    Chart --> CI
    Controller --> CI
    Gateway --> CI
    Supervisor --> CI
    WorkspaceImage --> CI

    Umbrella --> Pages
    EnvValues --> Umbrella
    ArgoCD --> Umbrella
    ArgoCD --> Runtime
    Runtime --> GHCR
    Runtime --> Adapters
```

**Architecture Integration**:

- **選定パターン**: ポートとアダプタ。中核はアダプタの実体を知らず、設定値で選ばれた 1 つを受け取る。
- **責務の分離**: 「配布物を作る側」(公開リポジトリと CI) と「配備する側」(GitOps リポジトリ) を分け、両者の接点を公開された chart のバージョンだけにする。
- **維持する既存パターン**: umbrella chart による外部 chart 参照、Argo CD の ApplicationSet 規約 (ディレクトリ名 = Application 名 = Namespace 名)、Infisical を用いる場合の同期定義の置き方。
- **新規要素の理由**: ゲートウェイの利用者・セッション管理は、外部 IdP を必須にしないという要件から不可避。chart の値スキーマは、必須値の欠落を配備前に検出するために必要。
- **依存の向き**: `types → config → adapters → core → runtime`。中核 (core) がアダプタを import することはなく、アダプタの選択は runtime (`main.go` と chart) で行う。

### Technology Stack

| Layer | Choice / Version | Role in Feature | Notes |
|-------|------------------|-----------------|-------|
| CLI / Client | VS Code 拡張 (TypeScript, esbuild, vitest) | 基盤への接続、認証、SSH 経路の構成 | runtime 依存ゼロを維持。認証方式を追加 |
| Backend / Services | Go 1.26, controller-runtime v0.25 | 調停ループ、ゲートウェイ、セッション常駐 | 既存。新規依存は `golang.org/x/crypto` (パスワードハッシュ) のみ |
| Packaging | Helm 3 chart + `values.schema.json` | 配備単位、必須値の検証 | schema は Helm が配備前に検証する |
| Data / Storage | Kubernetes Secret | 利用者資格情報、セッション署名鍵、Git 資格情報 | 外部データストアを増やさない |
| Infrastructure / Runtime | GitHub Actions, ghcr.io, GitHub Pages | テスト・ビルド・公開 | chart は `helm/chart-releaser-action` (cr v1.7.0) で `gh-pages` へ |
| Deployment | Argo CD (利用者側) | 公開 chart の配備 | HTTP chart リポジトリ参照のため Argo CD 側の追加設定は不要 |

OCI レジストリでの chart 配布は採らない。Argo CD は v2.4 以降で対応するが、`enableOCI` を持つ repository Secret の登録が利用者のクラスタに要り、既存の umbrella chart 運用とも噛み合わないため。判断の詳細は `research.md`。

## File Structure Plan

### Directory Structure

```
parallel-workspace-server/                # 公開リポジトリ (GitHub, public)
├── charts/
│   └── parallel-workspace/               # 配布する chart
│       ├── Chart.yaml
│       ├── values.yaml                   # 環境中立な既定値のみ
│       ├── values.schema.json            # 必須値と型の検証
│       ├── README.md                     # 値の一覧と意味
│       ├── crds/                         # CRD は templates から分離
│       └── templates/
│           ├── controller-*.yaml
│           ├── gateway-*.yaml
│           ├── ingress.yaml              # 標準 Ingress
│           ├── ingressroute.yaml         # Traefik を選んだ場合のみ
│           ├── secrets-infisical.yaml    # Infisical を選んだ場合のみ
│           ├── workspace-*.yaml
│           └── NOTES.txt                 # 初期資格情報の取り出し方を案内
├── controller/                           # Go モジュール (既存)
│   ├── api/v1alpha1/                     # API グループ名を変更
│   ├── internal/
│   │   ├── controller/                   # 中核。製品固有の知識を持たない
│   │   └── adapter/                      # 新設。製品固有の実装
│   │       ├── routing/                  # Ingress / IngressRoute
│   │       ├── database/                 # CNPG
│   │       └── gitcredential/            # 利用者提供 / 自動発行
│   └── hack/                             # envtest 用 CRD fixture
├── gateway/
│   └── internal/gateway/
│       ├── identity/                     # 新設。利用者・セッション・初期資格情報
│       └── ...                           # 既存
├── supervisor/
├── image/workspace/
├── .github/workflows/
│   ├── ci.yml
│   └── release.yml
├── LICENSE
└── README.md
```

`gitops-apps` 側は次の形になる。

```
apps/devplatform/
├── Chart.yaml            # dependencies で公開 chart を参照
└── values.yaml           # 環境固有の値のみ
```

### Modified Files

- `controller/api/v1alpha1/groupversion_info.go` — API グループを `workspace.tom1022.github.io` へ変更
- `controller/internal/controller/ingress_reconciler.go` — 生成内容の決定をアダプタへ移し、名前・ドメイン・証明書参照を設定値から受ける
- `controller/internal/controller/resources.go` — オブジェクトストレージのエンドポイント・region・StorageClass を設定値から受ける
- `controller/internal/controller/git_credential_reconciler.go` — 利用者提供の資格情報を既定経路にし、自動発行を任意化
- `controller/main.go` — アダプタの選択と配線
- `gateway/internal/gateway/auth.go` — 識別機構を差し替え可能にする
- `gateway/cmd/gateway/main.go` — 識別機構の選択と初期化
- `controller/internal/controller/suite_test.go` — CNPG CRD の参照先を同梱 fixture へ
- クライアント: `src/services/auth/` に基盤直接認証を追加、`src/api/platformClient.ts` に版の互換確認を追加

## System Flows

### 初回起動時の資格情報生成

```mermaid
sequenceDiagram
    participant Operator as 運用者
    participant Chart as Helm chart
    participant Gateway as Terminal Gateway
    participant K8s as Kubernetes API

    Operator->>Chart: 配備
    Chart->>K8s: Deployment 作成
    Gateway->>K8s: 初期資格情報 Secret を取得
    alt Secret が存在しない
        Gateway->>Gateway: 管理利用者名と乱数パスワードを生成
        Gateway->>K8s: パスワードハッシュを保持する Secret を作成
        Gateway->>K8s: 平文パスワードを初期資格情報 Secret として作成
        Gateway->>K8s: セッション署名鍵 Secret を作成
    else Secret が存在する
        Gateway->>Gateway: 既存の内容を読み込む
    end
    Gateway->>Gateway: 要求受付を開始
    Operator->>K8s: 初期資格情報 Secret を読み出す
```

作成は「存在しなければ作る」で冪等。複数レプリカが同時に起動しても、作成の競合は API サーバが弾き、敗者は勝者の内容を読み直す。既存の SSH 認証局ブートストラップ (`sshca_bootstrap.go`) が同じ形を採っており、その構造を踏襲する。

### 呼び出し元の識別

```mermaid
graph TB
    Request[要求] --> Extract[資格提示の取り出し]
    Extract --> Which{提示の種類}
    Which -->|セッション| VerifySession[署名鍵で検証]
    Which -->|外部 IdP のトークン| VerifyExternal[発行元と鍵で検証]
    Which -->|なし| Reject[拒否]
    VerifySession --> Expired{期限内}
    Expired -->|はい| Accept[受理]
    Expired -->|いいえ| Reject
    VerifyExternal --> Enabled{連携が有効}
    Enabled -->|はい| Accept
    Enabled -->|いいえ| Reject
```

ログインはローカル利用者の資格情報と引き換えにセッションを発行する経路で行う。外部 IdP 連携が有効な場合、その発行トークンも受理する。ローカル利用者による認証を停止する構成を選んだ場合、ログイン経路は要求を受け付けない。

### 稼働環境の移行

```mermaid
graph TB
    S1[Namespace と永続資源に削除保護を付与] --> S2[chart とイメージを公開]
    S2 --> S3[レンダリング結果を現行と突き合わせる]
    S3 --> S4{差分が想定内}
    S4 -->|いいえ| F1[chart の値を調整して再度突き合わせる]
    F1 --> S3
    S4 -->|はい| S5[同一ディレクトリの中身を umbrella chart へ置換]
    S5 --> S6{同期が成功}
    S6 -->|いいえ| R1[直前のコミットへ戻す]
    S6 -->|はい| S7[稼働リソースと prune 対象を確認]
    S7 --> S8{確認が通る}
    S8 -->|いいえ| R1
    S8 -->|はい| S9[完了]
```

**新旧を並行させない**。ApplicationSet は Application 名も配備先 Namespace も `path.basename` に固定するため、別ディレクトリへ置くことは 2 つ目の完全配備を意味する。chart のリソース名とワークスペース用 Namespace は release をまたいで同一であり、並行させれば CRD・ClusterRole・PriorityClass といったクラスタスコープ資源と `devplatform-workspaces` 配下を 2 つの Application が二重所有する。さらにゲートウェイが 2 つ動くと、SSH 認証局の公開鍵を共有 Secret へ書き戻す処理が互いの鍵を上書きし、発行済みの証明書が一斉に失効する。

したがって移行は `apps/devplatform/` の**中身をその場で置き換える**単一のコミットで行う。Application 名・配備先・生成されるリソース名がすべて変わらないため、Argo CD から見れば通常の同期になる。安全性は「置換前にレンダリング結果を突き合わせ、差分が想定内であることを確認する」ことで担保し、失敗時は直前のコミットへ戻す。並行して動かす検証が必要な場合は、同一クラスタではなく使い捨てのクラスタで行う。

## Requirements Traceability

| Requirement | Summary | Components | Interfaces | Flows |
|-------------|---------|------------|------------|-------|
| 1.1–1.5 | 公開物としての成立 | Release Pipeline, Chart Package | イメージ参照, chart バージョン | — |
| 2.1–2.6 | 環境中立な既定値 | Chart Package, Values Schema, CRD Schema | `values.schema.json` | — |
| 3.1–3.2 | ルーティングの差し替え | Routing Adapter, Chart Package | `RoutingAdapter` | — |
| 3.3 | 秘匿情報の与え方 | Chart Package | Secret 参照 | — |
| 3.4 | オブジェクトストレージ | Chart Package, Workspace Runtime Config | 設定値 | — |
| 3.5 | データベース参照 | Database Adapter | `DatabaseAdapter` | — |
| 3.6–3.7 | 依存の無効化と検証 | Chart Package, Values Schema | `values.schema.json` | — |
| 3.8 | 前提の明示 | Documentation Set | — | — |
| 4.1–4.2, 4.8–4.9 | 識別機構 | Identity Service, Authenticator | `Authenticator` | 呼び出し元の識別 |
| 4.3–4.6 | 初期資格情報 | Identity Bootstrap, User Store | `UserStore` | 初回起動時の資格情報生成 |
| 4.7, 4.11 | セッション | Session Issuer | `SessionIssuer` | 呼び出し元の識別 |
| 4.10 | 連携設定の検証 | Values Schema | `values.schema.json` | — |
| 5.1–5.6 | Git 資格情報 | Git Credential Adapter | `GitCredentialSource` | — |
| 5.7–5.8 | 資格情報の文書化 | Documentation Set | — | — |
| 6.1–6.6 | 公開経路 | Release Pipeline | ワークフロー契約 | — |
| 7.1–7.6 | OSS の体裁 | Documentation Set | — | — |
| 8.1–8.5 | 責務分離 | Repository Layout, GitOps Consumer | chart 参照 | — |
| 9.1–9.5 | 稼働環境の移行 | Migration Procedure | — | 稼働環境の移行 |
| 10.1–10.4 | 可搬性の検証 | Portability Gate | 検証条件 | — |
| 11.1–11.6 | クライアントの追随 | Client Auth Adapter, Client Compatibility Check | `AuthMode`, 版ヘッダ | 呼び出し元の識別 |

## Components and Interfaces

| Component | Domain/Layer | Intent | Req Coverage | Key Dependencies (P0/P1) | Contracts |
|-----------|--------------|--------|--------------|--------------------------|-----------|
| Chart Package | Packaging | 環境中立な配備単位 | 1, 2, 3 | Values Schema (P0) | State |
| Values Schema | Packaging | 必須値と依存整合の配備前検証 | 2, 3, 4.10 | — | State |
| Routing Adapter | Controller / Adapter | 到達経路の生成を製品別に分離 | 3.1, 3.2 | Chart Package (P0) | Service |
| Database Adapter | Controller / Adapter | データベース資源の生成を製品別に分離 | 3.5 | — | Service |
| Git Credential Source | Controller / Adapter | 資格情報の取得元を分離 | 5.1–5.6 | — | Service |
| Identity Service | Gateway / Core | 呼び出し元の識別 | 4.1–4.2, 4.8–4.9 | User Store (P0), Session Issuer (P0) | Service, API |
| User Store | Gateway / Repository | 利用者と資格情報の保持 | 4.2, 4.6 | Kubernetes API (P0) | State |
| Identity Bootstrap | Gateway / Runtime | 初期利用者と鍵の生成 | 4.3–4.5, 4.11 | User Store (P0) | Batch |
| Session Issuer | Gateway / Core | セッションの発行と検証 | 4.7, 4.11 | Identity Bootstrap (P0) | Service |
| Release Pipeline | CI | テスト・ビルド・公開 | 1, 6 | Portability Gate (P0) | Batch |
| Portability Gate | CI | 可搬性の自動検証 | 10.1–10.4 | Chart Package (P0) | Batch |
| Documentation Set | Docs | 導入と契約の説明 | 3.8, 5.7–5.8, 7 | — | — |
| Repository Layout | Packaging | 責務分離の物理形 | 8.1–8.4 | — | — |
| GitOps Consumer | Deployment | 公開 chart の利用者 | 8.2, 8.5, 9 | Chart Package (P0) | State |
| Migration Procedure | Deployment | 稼働環境の移行 | 9.1–9.5 | GitOps Consumer (P0) | Batch |
| Client Auth Adapter | Client | 基盤直接認証と IdP 認証の切替 | 11.2, 11.3 | Identity Service (P0) | Service |
| Client Compatibility Check | Client | 版の互換確認 | 11.4, 11.5 | Identity Service (P1) | Service |

### Packaging

#### Values Schema

| Field | Detail |
|-------|--------|
| Intent | 必須値の欠落と依存の不整合を、クラスタへ適用する前に検出する |
| Requirements | 2.2, 2.3, 3.7, 4.10 |

**Responsibilities & Constraints**

- chart の値の型・必須・列挙を宣言し、Helm が配備前に検証する
- 「有効にした機能に必要な値が揃っているか」という条件付き必須を表現する
- 検証の失敗メッセージは、不足している値の名前を含む

**Dependencies**

- Inbound: Chart Package — 配備時に評価される (P0)

**Contracts**: State [x]

##### State Management

- 必須値: ゲートウェイの公開ホスト、ワークスペース用 Namespace、ワークスペースイメージ、退避先のエンドポイントとバケット、データベース参照、同時実行数の上限、保護対象のリポジトリと既定ブランチ名
- 条件付き必須:
  - ルーティングに製品固有を選んだ場合、その製品向けの参照名一式
  - 外部 IdP 連携を有効にした場合、発行元・対象・鍵の取得先
  - 秘匿情報の同期機構を有効にした場合、その参照情報
  - 退避資格情報の自動発行を有効にした場合、発行対象の情報
- 任意値: プレビューとレポートの経路へ透過的に載せる注釈と参照 (外部の保護や一時公開の手段を利用者が組むための口)
- 既定値に含めないもの: ノード名、ドメイン、IP アドレス、外部サービスの発行済み識別子、バケット名、特定の StorageClass、保護対象リポジトリの具体名

**Implementation Notes**

- 統合: 条件付き必須は schema の `allOf` / `if-then` で表す。schema で表せない相互排他はテンプレート側の明示的な失敗で補う
- 検証: 値を与えない状態でのレンダリングが失敗することを、公開前に確認する (Portability Gate)
- リスク: schema が厳しすぎると正当な構成を弾く。列挙は最小限にし、名前の自由度は保つ

#### Chart Package

| Field | Detail |
|-------|--------|
| Intent | 利用者の環境に合わせて生成物が変わる、単一の配備単位 |
| Requirements | 1.2, 2.1, 2.4, 3.1–3.7 |

**Responsibilities & Constraints**

- 到達経路・秘匿情報・オブジェクトストレージ・データベース参照・識別機構のそれぞれについて、利用者の選択に応じた資源のみを生成する
- CRD を `crds/` に置き、通常のテンプレートと生存期間を分ける
- 初期資格情報の取り出し方を配備完了時に案内する

**Dependencies**

- Inbound: GitOps Consumer — 値を与えて利用する (P0)
- Outbound: Values Schema — 値の検証 (P0)

**Contracts**: State [x]

##### State Management

- 生成物の可変点: ルーティング資源の種別、秘匿情報の同期定義の有無、Namespace・ResourceQuota・NetworkPolicy・PriorityClass の生成有無
- 削除保護: ワークスペース用 Namespace、CRD、既定のワークスペース雛形に、GitOps 運用での削除除外を示す注釈を付ける
- CRD の扱い: `crds/` 配下は Helm の upgrade で更新されない。更新が要る版では、その旨と手順を文書に示す

**Implementation Notes**

- 統合: 既存テンプレートのリテラル (証明書名、Middleware 名、Namespace 名、Pod/Service CIDR) をすべて値へ移す
- 検証: 依存を無効にした構成でレンダリングが成立することを Portability Gate で確認する
- リスク: CRD を `crds/` へ移すと Helm での自動更新が失われる。Argo CD 経由では従来どおり同期されるため、素の Helm 利用者向けに手順を明記する

### Controller / Adapter

#### Routing Adapter

| Field | Detail |
|-------|--------|
| Intent | ワークスペースの公開経路を、利用者が選んだ実装で生成する |
| Requirements | 3.1, 3.2 |

**Responsibilities & Constraints**

- 調停ループは「公開経路を用意する」ことだけを要求し、生成される資源の種別を知らない
- アダプタは公開ホスト名・証明書参照・中間処理の参照を設定値から受け取り、コード内にリテラルを持たない
- 生成物の所有者はワークスペースであり、ワークスペースの削除に追随する

**Dependencies**

- Inbound: Workspace Controller — 公開経路の用意を要求 (P0)
- External: Kubernetes API — 資源の生成 (P0)

**Contracts**: Service [x]

##### Service Interface

```go
// RoutingAdapter provisions the externally reachable entry points for one
// workspace. Implementations own the resource kind; callers never see it.
type RoutingAdapter interface {
    Ensure(ctx context.Context, target RoutingTarget) error
    Remove(ctx context.Context, target RoutingTarget) error
}

type RoutingTarget struct {
    WorkspaceName string
    Namespace     string
    ServiceName   string
    Hostnames     RoutingHostnames
    Ports         RoutingPorts
    // Exposure carries what the operator configured for the preview and
    // report entry points. The platform does not protect them itself.
    Exposure RoutingExposure
}

type RoutingExposure struct {
    // Annotations are attached verbatim to the generated entry point, so an
    // external service can pick the route up without the chart knowing it.
    Annotations map[string]string
    // MiddlewareRefs names request-path handlers the operator wants applied,
    // meaningful only to routing implementations that have the concept.
    MiddlewareRefs []string
}
```

- 事前条件: `Hostnames` は空でない。呼び出し側が値の妥当性を保証する
- 事後条件: `Ensure` の後、対象ホスト名への到達に必要な資源が存在する。`Remove` の後、それらが存在しない
- 不変条件: 同じ `RoutingTarget` に対する `Ensure` は繰り返し呼んでも結果が変わらない

**Implementation Notes**

- 統合: 標準実装と製品固有実装の 2 つを用意し、`main.go` が設定値で 1 つを選ぶ
- 検証: 生成される資源の種別と参照名が設定値どおりであることを、実 API サーバを用いた試験で確認する
- リスク: 標準実装では、現在フォワード認証が担っている保護が入口に存在しない。ゲートウェイへの経路については Identity Service がその責務を負う。プレビューとレポートの経路はゲートウェイを通らないため、保護は利用者に委ねる (Non-Goals)
- プレビューの一時公開: `RoutingExposure` は、外部トンネルのような手段でプレビューを一時的に公開する構成を利用者が組めるようにするための口である。基盤は注釈と参照を生成物へ透過的に載せるだけで、公開範囲も認証も判断しない。設定例は文書に置く

#### Git Credential Source

| Field | Detail |
|-------|--------|
| Intent | ワークスペースが用いる Git 資格情報を、ホスティングの種類を前提とせずに得る |
| Requirements | 5.1–5.6 |

**Responsibilities & Constraints**

- 既定は「利用者が用意した資格情報を参照する」。自動発行は任意
- 資格情報の出どころによらず、基盤自身の構成リポジトリを対象とする払い出しと、既定ブランチを対象とする払い出しを拒む
- 到達範囲の限定を強制する責務はホスティング側にあり、基盤はそれを前提条件として文書に示す

**Dependencies**

- Inbound: Workspace Controller — 払い出し時に資格情報を要求 (P0)
- External: 利用者の Git ホスティング — 自動発行を構成した場合のみ (P2)

**Contracts**: Service [x]

##### Service Interface

```go
// GitCredentialSource yields the credential a workspace uses for its target
// repository. The default implementation resolves a Secret the operator
// supplies; issuing implementations are optional and user-provided.
type GitCredentialSource interface {
    Resolve(ctx context.Context, req GitCredentialRequest) (GitCredentialRef, error)
}

type GitCredentialRequest struct {
    WorkspaceName string
    Namespace     string
    Repository    string
    Branch        string
    BaseBranch    string
}

type GitCredentialRef struct {
    SecretName string
}

// GitCredentialGuard holds what the operator declared off limits. It runs
// ahead of every GitCredentialSource, so no implementation can bypass it.
type GitCredentialGuard struct {
    // ProtectedRepositories names repositories a workspace may never target,
    // normalized to owner/repo. Empty means the deployment declared none.
    ProtectedRepositories []string
    // ProtectedBranches names branches a workspace may never be scoped to.
    // Empty falls back to the deployment's declared default branch names.
    ProtectedBranches []string
}
```

- 事前条件: `Repository` と `Branch` は空でない
- 事後条件: 返された参照は、ワークスペースが読み取れる Secret を指す
- 不変条件: `GitCredentialGuard` が拒む対象に対しては常に失敗する。この判定は `GitCredentialSource` の呼び出し前に行われ、どの実装でも迂回できない

保護対象は配備ごとに異なるため、提供元の構成リポジトリ名や特定の既定ブランチ名をコードに持たない。値として受け取り、宣言されていない場合は何も保護しない。ただし宣言がない状態での配備を許すかは値契約側の判断とし、既定では「基盤自身を配備している GitOps リポジトリ」を宣言するよう文書で促す。

**Implementation Notes**

- 統合: 既存の拒否ガードは判定条件を値から受け取る形に変え、資格情報の取得部分を差し替え可能にする。コード内に残っている提供元固有のリポジトリ名と注釈キーを除去する
- 検証: 拒否条件が実装によらず働くこと、および保護対象を宣言しない配備で誤って何かを拒まないことを試験で確認する
- リスク: 利用者提供の資格情報は、対象リポジトリ以外にも到達しうる。文書で前提条件として明示する以上のことは基盤側からはできない

#### Database Adapter

| Field | Detail |
|-------|--------|
| Intent | ブランチ専用データベースの用意を、利用者の実装に委ねる |
| Requirements | 3.5 |

**Responsibilities & Constraints**

- 既定の実装は特定のオペレータ向け資源を生成する。この機能自体を無効にできる
- 無効時、ワークスペースはデータベースなしで払い出される

**Dependencies**

- Inbound: Workspace Controller (P0)

**Contracts**: Service [x]

##### Service Interface

```go
// DatabaseAdapter provisions and releases the per-branch database for one
// workspace. A no-op implementation satisfies deployments without one.
type DatabaseAdapter interface {
    Ensure(ctx context.Context, target DatabaseTarget) (DatabaseRef, error)
    Release(ctx context.Context, target DatabaseTarget) error
}
```

**Implementation Notes**

- 統合: 無効時は何も生成しない実装を配線する
- 検証: 無効構成でワークスペースが `Ready` に到達することを確認する
- リスク: データベースを前提とする既存の受入基準 (退避時の保持など) は、この機能が有効な場合にのみ適用される

### Gateway / Identity

#### Identity Service

| Field | Detail |
|-------|--------|
| Intent | 到達したすべての要求について呼び出し元を識別する |
| Requirements | 4.1, 4.2, 4.8, 4.9 |

**Responsibilities & Constraints**

- 識別できない要求を拒む。これは構成によらない
- 識別機構を 1 つ以上保持し、いずれも成立しない場合は拒否する
- 識別の結果として得られる主体の表現は、機構によらず同一

**Dependencies**

- Inbound: HTTP ハンドラ — すべての要求 (P0)
- Outbound: User Store (P0), Session Issuer (P0)

**Contracts**: Service [x] / API [x]

##### Service Interface

```go
// Authenticator identifies the caller behind one request. The gateway holds
// one or more; a request is accepted when exactly one accepts it.
type Authenticator interface {
    // Name identifies the mechanism in logs and in the failure surfaced to
    // the caller.
    Name() string
    // Identify returns the authenticated subject, or an error when this
    // mechanism does not accept the request.
    Identify(ctx context.Context, r *http.Request) (Subject, error)
}

type Subject struct {
    ID     string
    Name   string
    Source string
}
```

- 事前条件: なし
- 事後条件: 受理された要求は空でない `Subject.ID` を持つ
- 不変条件: 識別機構が 1 つも構成されていない状態で要求受付を開始しない

##### API Contract

| Method | Endpoint | Request | Response | Errors |
|--------|----------|---------|----------|--------|
| POST | /auth/login | 利用者名と資格情報 | セッションと有効期限 | 400, 401, 429, 503 |
| POST | /auth/logout | セッション | 空 | 401 |
| GET | /auth/me | セッション | 主体の情報 | 401 |
| POST | /auth/password | 現在と新規の資格情報 | 空 | 400, 401 |
| GET | /version | 空 | 基盤の版と対応クライアント版の範囲 | — |

`/version` と `/healthz` は識別を要さない。ローカル利用者による認証を停止した構成では、`/auth/login` と `/auth/password` は 503 を返す。

**識別が適用される範囲**: ゲートウェイが受けるすべての経路。現状 `RequireBearer` は `/api/` にしか掛かっておらず、端末画面 (`GET /{$}`)、セッション中継 (`GET /ws`)、引き継ぎ (`POST /handover`) は前段のフォワード認証だけに保護を委ねている。これらを識別配下へ移す。

| 経路 | 資格提示の方法 | 識別できない場合 |
|---|---|---|
| `/api/` 配下 | 要求ヘッダのセッション | 拒否 |
| `GET /{$}` (端末画面) | 画面の読み込み後にセッションを要求 | 資格提示を求める画面のみ返し、基盤の情報を一切返さない |
| `GET /ws` (セッション中継) | 接続時の副プロトコル | 接続を確立しない |
| `POST /handover` (引き継ぎ) | 要求ヘッダのセッション | 拒否 |

ブラウザ経路に Cookie を導入しない。ログインで得たセッションを、クライアント拡張機能と同じ方法 (要求ヘッダ、および WebSocket の副プロトコル) で提示する。端末画面は静的な資産のみを返し、セッションの取得と保持は画面側で行う。これにより資格提示の経路が 1 本に保たれ、既存の SSH プロキシ中継の提示方法をそのまま再利用できる。

**Implementation Notes**

- 統合: 既存の外部 IdP 検証は `Authenticator` の 1 実装として残す。既存の Bearer 提示方法を変えないため、クライアントの提示経路 (HTTP ヘッダおよび WebSocket の副プロトコル) は据え置く
- 検証: 機構ごとに、受理と拒否の双方を試験する。停止した機構が受理しないことも試験する
- リスク: 複数機構が同時に受理しうる提示を作らない。セッションと外部トークンは形式で区別できるようにする

#### User Store

| Field | Detail |
|-------|--------|
| Intent | 利用者と、その資格情報の検証材料を保持する |
| Requirements | 4.2, 4.6 |

**Responsibilities & Constraints**

- 資格情報を復元可能な形で保持しない
- 資格情報の変更後、変更前の値での検証が失敗する
- 保持先はクラスタの Secret であり、外部データストアを増やさない

**Dependencies**

- External: Kubernetes API (P0)

**Contracts**: State [x]

##### State Management

- 状態モデル: 利用者名を鍵とし、資格情報の検証材料と最終更新時刻を値とする
- 永続性: 単一の Secret。ゲートウェイの再起動をまたいで保持される
- 並行性: 更新は読み取り・検証・条件付き書き込みで行い、競合時は再試行する

**Implementation Notes**

- 統合: 資格情報の検証材料は、計算コストを設定できる一方向関数で作る
- 検証: 変更後に旧資格情報が拒否されること、再起動後も新資格情報で認証できることを試験する
- リスク: Secret を読める者は検証材料を得る。復元困難性は一方向関数の強度に依存する

#### Identity Bootstrap

| Field | Detail |
|-------|--------|
| Intent | 初回起動時に管理利用者・初期資格情報・セッション署名鍵を用意する |
| Requirements | 4.3, 4.4, 4.5, 4.11 |

**Responsibilities & Constraints**

- 既に存在する場合は作り直さない
- 生成する初期資格情報は配備ごとに異なり、推測できない
- 平文の初期資格情報は、運用者が読み出せる場所に置き、配布物にも chart の値にも含めない
- セッション署名鍵は配備時に生成し、固定値を配布物に含めない

**Dependencies**

- Outbound: User Store (P0)
- External: Kubernetes API (P0)

**Contracts**: Batch [x]

##### Batch / Job Contract

- 契機: ゲートウェイの起動時、要求受付の開始前
- 入力と検証: 既存の Secret の有無。内容が壊れている場合は起動を失敗させる
- 出力: 利用者を保持する Secret、初期資格情報を保持する Secret、署名鍵を保持する Secret
- 冪等性と回復: 作成は「存在しなければ作る」。競合した側は勝者の内容を読み直す。生成物には GitOps 運用での削除除外を示す注釈を付ける

**Implementation Notes**

- 統合: 既存の SSH 認証局ブートストラップと同じ構造を採り、注釈と失敗時の扱いを揃える
- 検証: 二重起動で内容が変わらないこと、初期資格情報が配備ごとに異なることを試験する
- リスク: 初期資格情報の Secret を残し続けると漏洩面が広がる。変更後に削除してよい旨を文書に示す

#### Session Issuer

| Field | Detail |
|-------|--------|
| Intent | 認証した呼び出し元に有効期限付きのセッションを与える |
| Requirements | 4.7, 4.11 |

**Contracts**: Service [x]

##### Service Interface

```go
// SessionIssuer mints and verifies the gateway's own sessions.
type SessionIssuer interface {
    Issue(subject Subject, ttl time.Duration) (string, time.Time, error)
    Verify(token string) (Subject, error)
}
```

- 事前条件: `Issue` は空でない `Subject.ID` を要求する
- 事後条件: `Verify` は期限内かつ自身が発行したセッションに対してのみ主体を返す
- 不変条件: 署名鍵を持たない状態で発行しない

**Implementation Notes**

- 統合: 有効期限は設定値。既定は運用に耐える短さとし、クライアントの再認証で更新する
- 検証: 期限切れ・改竄・別鍵での署名がいずれも拒否されることを試験する
- リスク: 鍵を失うと既存セッションが一斉に無効になる。運用上は再ログインで回復する

### CI

#### Release Pipeline

| Field | Detail |
|-------|--------|
| Intent | 変更から公開までを人手の判断なしに進める |
| Requirements | 1.1, 1.3, 1.4, 1.5, 6.1–6.6 |

**Contracts**: Batch [x]

##### Batch / Job Contract

- 契機: 既定ブランチへの取り込み (検証のみ)、およびリリースの指示 (公開を伴う)
- 入力と検証: Go の各モジュールの試験、chart の静的検証、可搬性の検証。いずれかが失敗した場合は後続を実行しない
- 出力: 公開レジストリのイメージ 3 種と、chart リポジトリの索引
- 冪等性と回復: 同一のリリース指示を繰り返しても、既に公開済みの内容を書き換えない。途中で失敗した場合、利用者から見えるリリースを作らない

**Implementation Notes**

- 統合: 実 API サーバを要する試験のため、CI に対応する実行環境を用意する。データベースのカスタムリソース定義は同梱の fixture を用い、外部リポジトリへの依存を断つ
- 検証: chart の版とイメージの参照が、同一のリリースで整合することを公開前に確認する
- リスク: ワークスペースイメージが取得する外部成分の版が固定されていない。固定した上で、取得元の変化を検知できるようにする

#### Portability Gate

| Field | Detail |
|-------|--------|
| Intent | 「提供元の環境でしか動かない」状態への逆戻りを公開前に検出する |
| Requirements | 10.1–10.4 |

**Contracts**: Batch [x]

##### Batch / Job Contract

- 契機: Release Pipeline の一部として毎回
- 入力と検証:
  1. 必須値のみを与えた最小構成でレンダリングが成立する
  2. 任意依存をすべて無効にした構成でレンダリングが成立する
  3. 生成物および chart の既定値に、提供元の環境に由来する識別子が現れない
  4. 必須値を欠いた構成でレンダリングが失敗する
- 出力: 判定結果
- 冪等性と回復: 純粋な検査であり、副作用を持たない

**Implementation Notes**

- 統合: 検知対象の識別子は一覧として保持し、追加できる形にする
- 検証: 検査自体が働くことを、意図的に混入させた入力で確認する
- リスク: 一覧に載らない識別子は見逃す。網羅ではなく既知の再発防止と位置づける

### Client

#### Client Auth Adapter

| Field | Detail |
|-------|--------|
| Intent | 基盤直接の認証と外部 IdP の認証を、同じ内部契約で扱う |
| Requirements | 11.2, 11.3 |

**Responsibilities & Constraints**

- 接続先の基盤が備える識別機構に応じて認証方式を選ぶ
- 資格情報の保管先は既存と同じ秘匿保管を用いる
- 提供元固有の値を既定値にも試験の固定値にも持たない

**Dependencies**

- Outbound: Identity Service (P0)

**Contracts**: Service [x]

##### Service Interface

```typescript
type AuthMode = "platform" | "oidc";

interface AuthAdapter {
  readonly mode: AuthMode;
  signIn(): Promise<AuthSession>;
  currentSession(): Promise<AuthSession | undefined>;
  signOut(): Promise<void>;
}

interface AuthSession {
  readonly token: string;
  readonly expiresAt: string;
  readonly accountLabel: string;
}
```

- 事前条件: 接続先の所在が設定されている
- 事後条件: 返されるセッションは、要求へ付与できる資格提示を持つ
- 不変条件: 資格提示の付与方法は方式によらず同一

**Implementation Notes**

- 統合: 既存の認可コード + PKCE 実装は `oidc` 方式として残す。`platform` 方式は利用者名と資格情報の入力を受け、ログイン経路でセッションを得る
- 検証: 両方式で一覧取得・証明書発行・接続が成立することを試験する。資格提示の付与経路 (HTTP と WebSocket の双方) を試験に含める
- リスク: 利用者名と資格情報の入力を扱うため、入力値を記録に残さない

#### Client Compatibility Check

| Field | Detail |
|-------|--------|
| Intent | 接続先の基盤との版の食い違いを、利用者に見える形で示す |
| Requirements | 11.4, 11.5 |

**Contracts**: Service [x]

##### Service Interface

```typescript
interface CompatibilityCheck {
  verify(): Promise<CompatibilityResult>;
}

type CompatibilityResult =
  | { readonly kind: "compatible"; readonly serverVersion: string }
  | { readonly kind: "incompatible"; readonly serverVersion: string; readonly reason: string }
  | { readonly kind: "unknown"; readonly reason: string };
```

- 事前条件: 接続先の所在が設定されている
- 事後条件: 判定は活性化時と、接続先の変更時に行われる
- 不変条件: 判定が `unknown` の場合でも操作は妨げない

**Implementation Notes**

- 統合: 基盤が版を返す経路を新設し、クライアントは対応範囲と突き合わせる
- 検証: 互換・非互換・応答なしの 3 通りを試験する
- リスク: 古い基盤は版を返さない。その場合は `unknown` として扱い、機能を止めない

## Data Models

### Domain Model

この設計が新たに所有するデータは、ゲートウェイの識別に関するものだけである。

- **利用者** (集約): 利用者名を同一性とし、資格情報の検証材料と最終更新時刻を持つ。管理利用者は初回起動時に 1 件生成される
- **セッション**: 主体・発行時刻・有効期限を持つ。保持されるのは署名鍵のみで、発行済みセッションは基盤側に保存しない
- **不変則**: 資格情報の検証材料は復元可能な形で保持しない。資格情報の更新は最終更新時刻を必ず進め、それ以前に発行されたセッションを無効とみなす

ワークスペース・ワークスペース雛形・依頼のスキーマは変更しない。変更されるのは API グループ名と、スキーマに含まれていた環境固有の既定値の除去のみ。

### Physical Data Model

保持先はいずれも Kubernetes Secret とする。

| 用途 | 内容 | 生存期間 |
|---|---|---|
| 利用者 | 利用者ごとの検証材料と最終更新時刻 | 配備の生存期間。削除保護の注釈を付す |
| 初期資格情報 | 生成された平文の資格情報 | 運用者が読み出し、資格情報を変更した後は削除してよい |
| セッション署名鍵 | 署名鍵 | 配備の生存期間。削除保護の注釈を付す |
| Git 資格情報 | 利用者が用意した内容、または自動発行の結果 | ワークスペースの生存期間 |

### Data Contracts & Integration

- ログインの要求と応答、および版の応答は JSON。応答は既知フィールドのみを契約とし、未知フィールドの追加を後方互換な変更として扱う
- カスタムリソースの API グループ変更は、群全体の名前が変わるため後方互換ではない。現時点でカスタムリソースの実体が存在しないため移行データは発生しない

## Error Handling

### Error Strategy

配備前に検出できる誤りは配備前に落とす。実行時にしか判明しない誤りは、状態と理由を利用者が読める場所に残す。

### Error Categories and Responses

- **利用者の誤り (4xx)**: 資格提示の欠落・失効・不正 → 拒否し、再認証を促す。ログイン試行の失敗 → 資格情報の当否を区別しない応答
- **構成の誤り (配備時)**: 必須値の欠落、有効化した機能に対する依存の欠落 → レンダリングの失敗として、不足している値の名前を示す
- **構成の誤り (起動時)**: 識別機構が 1 つも構成されていない、初期化した状態が壊れている → 起動を失敗させる。要求受付を開始しない
- **実行時の失敗 (5xx)**: 資格情報の取得失敗、経路生成の失敗 → 払い出しを失敗させ、状態に理由を記録する。再試行可能なものは再試行する

### Monitoring

- 識別の失敗は、機構名と失敗理由の分類を記録する。資格提示そのものは記録しない
- 初期化の実行結果 (生成したか、既存を読んだか) を起動時に 1 度記録する
- 公開経路の各段の成否は、実行の記録として保持される

## Testing Strategy

### Unit Tests

- 資格情報の検証: 正しい資格情報の受理、誤った資格情報の拒否、変更後の旧資格情報の拒否
- セッション: 発行と検証の往復、期限切れの拒否、改竄と別鍵の拒否
- 資格情報の取得: 基盤自身の構成リポジトリの拒否、既定ブランチの拒否が実装によらず働くこと
- 値の検証: 必須値の欠落、条件付き必須の欠落、依存無効時の整合
- クライアント: 認証方式ごとの資格提示の付与、版の判定 3 通り

### Integration Tests

- 実 API サーバを用いた初期化: 初回生成、二回目以降の非再生成、競合時の収束
- 識別機構の切替: ローカルのみ、外部のみ、併用、ローカル停止の 4 構成での受理と拒否
- 経路生成: 選択した実装に応じた資源の生成と、ワークスペース削除時の追随
- 依存無効化: データベースなし・秘匿情報同期なし・製品固有ルーティングなしの構成で `Ready` に到達する

### E2E Tests

- 最小構成での配備から、ログイン、ワークスペースの払い出し、接続、破棄まで
- 公開された chart とイメージだけを用いた導入 (提供元の資産を参照しない)
- 移行手順の実行と、各段での確認項目の充足

### Performance / Load

- 資格情報の検証にかかる時間が、想定同時接続数で応答時間の要件を損なわないこと

## Security Considerations

- **初期資格情報**: 配備ごとに異なる乱数から生成し、平文は運用者が読み出す場所にのみ置く。chart の値としても配布物としても持たない。資格情報の変更後に削除できる
- **資格情報の保持**: 復元可能な形で保持しない。検証材料の生成には計算コストを設定できる一方向関数を用いる
- **セッション**: 署名鍵は配備時に生成する。固定値を配布物に含めない。有効期限を必須とする
- **公開リポジトリ**: 秘匿情報の値を含めない。提供元の環境に由来する識別子 (外部サービスの発行済み識別子、ノード名、内部ホスト名) を、例示と明示しない形で含めない。この検査を公開前に自動で行う
- **既定で保護された状態**: 識別機構が 1 つも構成されていない状態では要求受付を開始しない。設定漏れが「誰でも到達できる基盤」にならないようにする
- **入口の保護の移動**: 標準の到達経路を選んだ場合、これまで前段のフォワード認証が担っていた保護はゲートウェイ自身が負う。ゲートウェイの識別が唯一の防壁になるため、識別を経由しない経路を作らない

## Migration Strategy

段階と巻き戻しの経路は「System Flows > 稼働環境の移行」の図に示す。ここでは判断の根拠だけを述べる。

- **段階の分割**: 準備 (削除保護の付与) → 公開 → 事前検証 (レンダリング結果の突き合わせ) → 置換。並行稼働の段階を置かない
- **置換が安全である理由**: Application 名・配備先 Namespace・生成されるリソース名が移行の前後で変わらないため、Argo CD にとっては通常の同期になる。ディレクトリを消さないので、保護のない Namespace が prune される経路が生じない
- **事前検証の内容**: 置換後の chart をレンダリングし、現行の生成物と突き合わせる。想定される差分はイメージ参照・値の出所・API グループ名に限られ、それ以外の差分が出たら値を調整して再度突き合わせる
- **巻き戻しの契機**: 同期の失敗、コンポーネントの停止、想定外の prune 対象の出現。いずれも直前のコミットへ戻すことで復旧する
- **確認点**: 置換の前後で、稼働中のワークスペース数・永続ボリューム・データベース・コンポーネントの稼働状態を確認する
- **前提**: API グループ名の変更を伴うため、カスタムリソースの実体が存在しない状態で行う。存在する場合は、退避の完了を確認してから実体を削除し、移行後に再作成する

## Supporting References

- 現状の棚卸し (環境固有値の一覧、依存の固定箇所、削除保護の有無、実クラスタの現況) は `research.md` の Research Log
- 選択肢の比較と却下理由 (chart の配布形式、API グループの扱い、認証の位置づけ) は `research.md` の Architecture Pattern Evaluation および Design Decisions
