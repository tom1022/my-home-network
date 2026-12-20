# Technical Design Document

## Overview

本基盤は、自宅 k3s クラスタ上でブランチ単位の隔離された開発ワークスペースを動的に払い出し、その中で稼働する Claude Code の実行セッションを、常駐エージェント（Hermes Agent）と開発者の双方が駆動できる状態を提供する。開発者は自然言語の依頼を投入するだけで、対象ブランチの作業環境・専用データベース・外部到達経路が揃い、実装からテスト・自己修復までが自律的に進む。

**Users**: 開発者はチャットまたはブラウザから依頼を投入し、必要なときだけ実行中のセッションへ割り込んで方向を修正する。プラットフォーム運用者は利用枠と本番クラスタのリソースが枯渇しないことを保証する。

**Impact**: 本番稼働中の k3s クラスタへ、制御プレーン 1 組・共有ゲートウェイ 1 台・ブランチ専用データベースインスタンス 1 つ・常駐エージェント 1 つを新規に追加する。ワークスペースは専用ネームスペース内に動的生成され、既存アプリより低い優先度で動作する。既存アプリのマニフェストは一切変更しない。

### Goals

- ブランチ単位のワークスペースを D-1 以内に払い出し、破棄まで宣言的に管理する
- 1 つの実行セッションを開発者と Hermes Agent の双方から駆動し、両者の書き込みを排他制御する
- 必須の到達経路を、ワークスペースごとに常駐物・外部登録を増やさない形で提供する
- 作業内容をノード外へ退避し、ノード喪失時に再構成可能にする
- 既存アプリより低い優先度でワークスペースを稼働させ、資源の上限を運用者が設定できる形にする

### Non-Goals

- 本基盤自体の観測性基盤（ログ集約・メトリクス収集・可視化）の構築
- エージェント実行内容の監査記録の保存と参照
- ワークスペース内で開発される個々のアプリケーションの機能設計
- 信頼できないコードに対するカーネルレベルの分離
- マルチテナント対応
- クラスタの容量見積もりと、ワークスペースへ配分する計算資源の値の決定
- 事前起動プールによる払い出し高速化（ベースイメージの事前配置で D-1 を満たす方針を採る）

## Boundary Commitments

### This Spec Owns

- `Workspace` / `WorkspaceTemplate` カスタムリソースのスキーマと、その調停ロジック
- ワークスペースの状態機械（Provisioning / Ready / Suspended / Failed / Terminating）と遷移条件
- ワークスペース付帯リソース（永続ボリューム・ブランチ専用データベース・ルーティング・Git 資格情報・ネットワーク制限）の生成と削除
- Claude Code タスクのディスパッチ制御と利用枠の判定
- ブランチ間コンテキスト（Blackboard）の記録と `CLAUDE.md` の生成
- ワークスペース内の実行セッションの起動・多重化・外部からの読み書き
- 作業内容のノード外退避と再構成
- 共有端末ゲートウェイによるブラウザからの到達と、統合開発環境向けの制御面・SSH 認証局
- Workspace Pod の SSH 受け口（信頼する認証局と許可する principal の定義）
- Hermes Agent の配置と、コーディング環境操作能力のスキルとしての供給

### Out of Boundary

- Claude Code 自身の仕様駆動ワークフロー（要件・設計・タスク分解）— ワークスペース内の Claude Code が担う
- Hermes Agent の本基盤以外の用途に関するスキル・権限設計
- トンネルの ingress ルールと公開ホスト名の DNS レコード — インフラ用リポジトリ (`my-home-network`) の Terraform が管理する。本設計はそこへ必要な変更内容を規定するが、変更自体は当該リポジトリ側の作業
- 既存の forward auth 経路（oauth2-proxy + Kanidm + Traefik Middleware）の設計。Terminal Gateway のホスト名に対する Bearer JWT の素通し設定のみを規定し、経路そのものの構成は変更しない
- 既存の本番データベースクラスタの構成
- `.kiro/steering/` の是正

### Allowed Dependencies

- Kubernetes API（k3s v1.35）— 調停ループの唯一の状態ストア
- CNPG オペレータ 1.30.0 — `Database` / `DatabaseRole` による宣言的データベース払い出し
- Traefik / k3s — `IngressRoute` と既存 Middleware チェーン `forward-auth-chain`
- cert-manager 発行済みワイルドカード証明書 `tls-fickledev-com` — 対象は `*.fickledev.com` のみ
- cloudflared トンネル（既存）— クラスタ側はトークンのみで起動し、ingress ルールと DNS レコードはインフラ用リポジトリ `my-home-network` の `terraform/cloudflare_zero_trust.tf` および `terraform/cloudflare_dns.tf` が唯一の定義元。本設計の外部公開経路は当該リポジトリへの変更を前提とする
- Garage オブジェクトストレージ — 退避先およびテストレポート保管先
- Infisical Kubernetes Operator — 秘匿情報の同期
- Argo CD ApplicationSet — 恒常稼働コンポーネントの同期

依存の向きは **Agent Layer → Control Plane → Kubernetes API → Workspace Runtime** の一方向とし、逆流を禁じる。Access Layer は Workspace Runtime へのデータ経路のみを持ち、Control Plane へ依存しない。ただし Terminal Gateway は Kubernetes API を介して `Workspace` カスタムリソースを操作してよい。この経路は Control Plane のコンポーネントへの依存を生じさせない。

### Revalidation Triggers

- `Workspace` / `WorkspaceTemplate` の CRD スキーマ変更
- ワークスペース状態機械の状態追加・遷移条件変更
- 退避形式（オブジェクトキー構造・アーカイブ形式）の変更
- 実行セッションの多重化手段の変更（クライアント一覧・読み書き可否の取得契約が変わる）
- ブランチ専用データベースの配置先変更（共用インスタンス → ワークスペースごとインスタンス等）
- Claude Code の実行記録スキーマ変更（ターン完了・モデル・利用枠の判定が壊れる）

## Architecture

### Existing Architecture Analysis

本リポジトリは `apps/<app-name>/` 1 ディレクトリ = Argo CD Application 1 つ = Kubernetes namespace 1 つの対応を ApplicationSet が強制する。全 Application が一律 `prune: true` + `selfHeal: true` で同期され、リポジトリからマニフェストを削除するとクラスタ上のリソースも削除される。

実物の確認結果（steering の記述と一致しない点があるため実物を根拠とする）:

- ApplicationSet には `apps/base` に対する `exclude: true` が存在するが、当該ディレクトリは存在せず残骸である
- ルート `argocd/` ディレクトリ、`apps/mailu/`、`apps/authentik-fickledev/` はいずれも存在せず、Application の二重定義は発生していない
- クラスタ上の Application は 18 個で `apps/` 配下の 18 ディレクトリと一致する
- forward auth は稼働中である（`apps/oauth2-proxy/` + `apps/kanidm/` + `apps/common/middlewares.yaml` の `forward-auth-chain`）

維持すべき制約:

- StorageClass は `local-path` のみ。`ReclaimPolicy: Delete`、`WaitForFirstConsumer`、容量拡張不可、ノード固定
- クラスタに ResourceQuota / LimitRange は存在せず、既存アプリの requests 宣言は実使用を下回る。スケジューラから見た空きは実態より大きい
- `PriorityClass` は Kubernetes 標準の `system-*` 2 つのみで、既存アプリはすべて優先度 0
- ノードごとの利用可能な容量とその見積もりは本 spec の範囲外とし、資源配分の値は運用者が設定する（§Performance & Scalability）

### Architecture Pattern & Boundary Map

**Selected pattern**: Kubernetes 調停ループ（Operator パターン）。`Workspace` カスタムリソースを唯一の宣言点とし、単一の制御プレーンがワークスペースと全付帯リソースを調停する。

```mermaid
graph TB
    subgraph External
        Chat[Chat Platform]
        Browser[Developer Browser]
        IDE[Developer IDE]
        Gitea[Gitea Remote]
    end
    subgraph AgentLayer
        Hermes[Hermes Agent]
        Skill[Coding Skill Bundle]
    end
    subgraph ControlPlane
        WSC[Workspace Controller]
        TQG[Task Queue and Quota Governor]
        BBR[Blackboard Reconciler]
    end
    subgraph AccessLayer
        Tunnel[cloudflared Tunnel]
        Traefik[Traefik with forward auth chain]
        TGW[Terminal Gateway]
        SubRouter[Subnet Router]
    end
    subgraph WorkspaceRuntime
        Pod[Workspace Pod]
        Sess[Session Supervisor]
        Evac[Evacuation Agent]
        Test[Test Runner]
    end
    subgraph SharedInfra
        KubeAPI[Kubernetes API]
        CNPG[CNPG Branch Instance]
        S3[Garage Object Storage]
        Infisical[Infisical Operator]
    end
    Chat --> Hermes
    Hermes --> Skill
    Skill --> KubeAPI
    Hermes --> TQG
    KubeAPI --> WSC
    WSC --> KubeAPI
    TQG --> KubeAPI
    BBR --> KubeAPI
    WSC --> CNPG
    Browser --> Tunnel
    Tunnel --> Traefik
    Traefik --> TGW
    TGW --> Pod
    IDE --> Tunnel
    IDE --> SubRouter
    SubRouter --> Pod
    TGW --> KubeAPI
    Pod --> Sess
    Pod --> Evac
    Pod --> Test
    Evac --> S3
    Test --> S3
    Pod --> Gitea
    Infisical --> KubeAPI
```

**Architecture Integration**:

- **境界の分け方**: 「ワークスペースのあるべき姿を宣言する層（Agent Layer）」「宣言を実体へ落とす層（Control Plane）」「実体の中で動く層（Workspace Runtime）」「実体へ到達する層（Access Layer）」の 4 つに分ける。Access Layer は Control Plane を経由せずワークスペースへ直接到達するため、制御プレーンの停止が既存ワークスペースへの接続を妨げない（19.8）
- **単一書き手の原則**: `Workspace` リソースとその付帯リソースの書き手は Workspace Controller のみとする。Blackboard の直列化（10.9）は、Kubernetes API の楽観的並行制御と単一書き手の組み合わせで成立させ、独自のロック機構を設けない
- **既存パターンの踏襲**: 恒常稼働コンポーネントは `apps/<app-name>/` に Helm chart または Kustomize で配置し、秘匿情報は `InfisicalSecret` で同期する
- **新規コンポーネントの根拠**: 制御プレーンは既存の何物でも代替できない。共有端末ゲートウェイは、必須経路でワークスペースごとの常駐物を禁じる 4.3 を満たしつつブラウザ到達性を提供する唯一の形態である

#### 決定: ワークスペース実体を素の Kubernetes プリミティブで構成する

V-1 の判定として、外部のワークスペースオペレータ（採用候補）を用いず、StatefulSet + PVC + Service を制御プレーンが直接生成する方式を選ぶ。

- 採用候補には払い出し要求の層で永続ボリュームを保持する機構がなく、13.6（明示的な破棄要求がない限り作業ディレクトリを削除しない）と 16.7 以降の退避要件を標準機能で満たせない
- 採用候補の利点である事前起動プールは、ベースイメージを全ノードへ事前配置する 15.3 を満たせば不要になる。コールドスタートは Pod スケジュール・コンテナ起動・作業ディレクトリ初期化のみとなり D-1 に収まる
- 制御プレーンはデータベース・ルーティング・Git 資格情報・Blackboard の調停のためにいずれにせよ必要であり、Pod と PVC の生成を加える増分は小さい
- 事前起動プールを持たないことで、S-6（事前起動インスタンスのノード分散方針）は論点そのものが消える

**Trade-off**: 払い出しがコールドスタートに固定され、D-1 の達成は事前配置されたベースイメージの品質に依存する。事前配置が漏れたノードでは初回 pull が発生し D-1 を超えうるため、15.3 の事前配置完了を払い出し対象の条件とする。

### Technology Stack

| Layer | Choice / Version | Role in Feature | Notes |
|-------|------------------|-----------------|-------|
| CLI / Session | Claude Code（固定バージョン）+ 端末多重化ツール | 実行セッションの提供と多重接続の管理 | 自動更新は無効化（5.6）。ターン状態は実行記録、接続状態は多重化ツールから取得 |
| Control Plane | Kubernetes コントローラ（単一 Deployment・3 調停ループ） | `Workspace` の調停、タスクディスパッチ、Blackboard | 状態ストアは Kubernetes API のみ。独自データベースを持たない |
| Access | Traefik `IngressRoute` + 既存 `forward-auth-chain` Middleware、共有端末ゲートウェイ（SSH 認証局を兼ねる）、Tailscale `Connector` 1 台、OpenSSH sshd（Workspace Pod・証明書認証のみ） | ブラウザ到達（必須）と統合開発環境到達（任意） | ワイルドカード証明書 `tls-fickledev-com` を再利用。SSH は `TrustedUserCAKeys` と `AuthorizedPrincipalsFile` で検証する |
| Data / Storage | CNPG 1.30.0（`Database` / `DatabaseRole` `v1`）、`local-path` PVC、Garage オブジェクトストレージ | ブランチ専用 DB、作業ディレクトリ、退避先とレポート保管先 | ブランチ用 CNPG インスタンスは本番と別に新設 |
| Agent | Hermes Agent（固定バージョン・単一インスタンス） | 依頼の振り分け、進捗集約、チャット連携 | 推論バックエンドは Claude Code と別系統（6.12 / 18.5） |
| Infrastructure | k3s v1.35、Argo CD ApplicationSet、Infisical Operator、負値 `PriorityClass` | 宣言的デプロイ、秘匿情報同期、退避順序の明示 | 既存アプリのワークロード定義は変更しない。変更は証明書の複製先リストのみ（§Modified Files） |

## File Structure Plan

### Directory Structure

```
apps/
├── devplatform/                      # 制御プレーンと共有ゲートウェイ (Helm chart)
│   ├── Chart.yaml
│   ├── values.yaml
│   ├── README.md                     # 配備手順。利用者が用意するものと自動発行の内訳
│   ├── image/
│   │   └── workspace/Dockerfile      # ワークスペース用ベースイメージのビルド定義
│   └── templates/
│       ├── crd-workspace.yaml        # Workspace CRD
│       ├── crd-workspacetemplate.yaml
│       ├── workspacetemplate.yaml    # 既定テンプレート実体 (GitOps 管理)
│       ├── controller-deployment.yaml
│       ├── controller-rbac.yaml      # ワークスペース NS 限定の Role/RoleBinding
│       ├── gateway-deployment.yaml   # 共有端末ゲートウェイ
│       ├── gateway-ingressroute.yaml # ワイルドカードホストの受け口
│       ├── workspace-namespace.yaml  # ワークスペース専用 NS
│       ├── workspace-quota.yaml      # ResourceQuota (値は運用者が設定)
│       ├── workspace-networkpolicy.yaml
│       ├── priorityclass.yaml        # 負値の優先度クラス
│       ├── image-prestage-daemonset.yaml
│       ├── evacuation-credentials-job.yaml # 退避先 S3 の資格情報を配備時に発行する Job と RBAC
│       └── infisical-secret.yaml     # 利用者が用意する秘匿情報のみ (自動発行分は任意ブロック)
├── devplatform-db/                   # ブランチ専用 CNPG インスタンス (Kustomize)
│   ├── kustomization.yaml
│   ├── namespace.yaml
│   └── cluster.yaml                  # Prune/Delete=false 注釈付き
├── hermes-agent/                     # 常駐エージェント (Helm chart)
│   ├── Chart.yaml
│   ├── values.yaml
│   ├── image/Dockerfile
│   └── templates/
│       ├── statefulset.yaml
│       ├── pvc.yaml
│       ├── skill-configmap.yaml      # コーディング環境操作スキル (19.3)
│       ├── rbac.yaml                 # ワークスペース操作用 ServiceAccount
│       └── infisical-secret.yaml
└── tailscale-operator/               # 任意経路 (経路 B) — Connector 1 台 (Helm chart)
    ├── Chart.yaml                    # 上流 tailscale-operator chart への依存
    ├── Chart.lock
    ├── values.yaml
    └── templates/
        ├── connector.yaml            # subnet router (クラスタ内に 1 台のみ)
        └── infisical-secret.yaml     # operator の OAuth クライアント資格情報
```

上流 tailscale-operator は Helm chart でのみ配布されるため、`apps/cert-manager` /
`apps/reflector` と同じくラッパー chart で取り込む。ラッパー側の `templates/` には
本設計が追加する `Connector` と秘匿情報の同期定義のみを置く。

`apps/tailscale-operator/` は ApplicationSet の generator で exclude し、既定では
Application を生成しない。operator は OAuth クライアント資格情報が無いと起動時に
落ち続けるだけで待機しないため、tailnet を持たない配備先では必須経路が動いていても
CrashLoop が残る。任意経路を選ぶ利用者が資格情報を登録した上で exclude を外す。

ワークスペース実体（`Workspace` リソース・StatefulSet・PVC・`Database` 等）は実行時に制御プレーンが生成するもので、リポジトリには存在しない（17.4）。

### Modified Files

- `apps/devplatform/templates/gateway-deployment.yaml` — SSH 認証局の鍵ペアを保持する Secret の名前を共有端末ゲートウェイへ渡す
- `apps/devplatform/templates/gateway-rbac.yaml` — 鍵ペアを確定させるための Secret 権限を、認証局の 2 つの Secret に限定して与える
- `apps/devplatform/templates/infisical-secret.yaml` — 同期定義を、外部の発行元がなければ入手できない秘匿情報だけに絞る。自動発行されるものの同期定義は既定で出力せず、利用者が自前の値を持ち込むときだけ有効化する
- `apps/devplatform/image/workspace/Dockerfile` — sshd をワークスペース用ベースイメージへ導入する。イメージには環境固有の値を一切含めず、信頼する認証局は実行時に供給する
- `apps/devplatform/templates/workspacetemplate.yaml` — VS Code Server 分の永続ボリューム容量とメモリを資源予算へ計上する
- `apps/oauth2-proxy/` — Bearer JWT の素通しを有効にし、Terminal Gateway のホスト名だけが使う forward auth Middleware を追加する
- `apps/common/middlewares.yaml` — 既存の `forward-auth` Middleware が判定ワークロードへ渡すヘッダを Cookie に限定する。oauth2-proxy の Bearer 素通しはインスタンス全体に効くため、`Authorization` を 渡す Middleware を Terminal Gateway 専用のものに限ることで素通しをホスト名へ閉じ込める。転送先への実リクエストからヘッダを削るものではなく、他ホストの既存挙動は変わらない
- `apps/cluster-issuer/wildcard-certificate.yaml` — ワイルドカード証明書 `tls-fickledev-com` の複製先ネームスペースに `devplatform` とワークスペース専用ネームスペースを追加する。当該 Secret は `cert-manager` ネームスペースの `Certificate` が持ち、reflector の明示リスト（`reflection-allowed-namespaces` と `reflection-auto-namespaces` の 2 つのアノテーション、現在は `argocd,garage,home-assistant,oauth2-proxy,mailbox`）でのみ複製される。追加しない場合、ワークスペースのホスト名に対する TLS 終端で Traefik が既定の自己署名証明書へフォールバックし、全ワークスペース URL がブラウザで証明書エラーとなる。設定不備としてではなく無音の劣化として現れるため、実装時の見落としを避ける必要がある

既存アプリの**ワークロード定義**（Deployment / StatefulSet / values.yaml 等）は変更しない。既存アプリの保護は負値 `PriorityClass` の新設のみで達成し、既存アプリ側へ高優先度クラスを付与する変更や requests の追加は行わない。oauth2-proxy への変更はワークロード定義ではなく、単一ホスト名に対する Bearer JWT の扱いを定める認可設定であり、他ホスト名の既存挙動を変えない。上記の証明書は特定アプリのワークロードではなくクラスタ共通の発行物であり、その複製先リストの更新は本設計が新設するネームスペースを列挙に加えるだけの変更である。

## System Flows

### ワークスペース払い出し

```mermaid
sequenceDiagram
    participant H as Hermes Agent
    participant K as Kubernetes API
    participant C as Workspace Controller
    participant DB as CNPG Branch Instance
    participant P as Workspace Pod
    H->>K: create Workspace
    C->>K: watch Workspace
    C->>K: create PVC and StatefulSet and Service
    C->>K: create Database and DatabaseRole
    C->>K: create IngressRoute and NetworkPolicy
    C->>K: create git credential Secret
    K->>P: schedule and start
    P->>P: restore or clone working directory
    P->>DB: apply migration and seed
    P->>P: start session under multiplexer
    P->>P: auth smoke check via real session path
    P->>K: update Workspace status Ready
    C->>H: status Ready with URLs and session id
```

払い出しが途中で失敗した場合、Controller は生成済みの付帯リソースを削除して `Failed` へ遷移させ、理由を `status.conditions` に記録する（1.8）。既存ワークスペースがある場合は新規生成せず既存の参照を返す（1.6）。

### ワークスペースの状態機械

```mermaid
stateDiagram-v2
    [*] --> Provisioning
    Provisioning --> Ready
    Provisioning --> Failed
    Ready --> Suspended
    Suspended --> Ready
    Ready --> Failed
    Failed --> Terminating
    Ready --> Terminating
    Suspended --> Terminating
    Terminating --> [*]
```

`Ready` から `Suspended` への遷移は、接続と実行中タスクの双方が D-2 の間存在しないことを条件とする（13.1）。中断は StatefulSet の `replicas` を 0 にすることで実現し、PVC と `Database` は保持する（13.2 / 8.10）。`Terminating` へは明示的な破棄要求のみが遷移させる（13.6）。破棄時は退避完了を前提条件とし、退避が終わるまで PVC を削除しない。

### 双方向駆動の排他制御

```mermaid
sequenceDiagram
    participant D as Developer Client
    participant M as Session Multiplexer
    participant S as Session Supervisor
    participant H as Hermes Agent
    D->>M: attach read only by default
    H->>S: query writable client list
    S->>M: list clients with readonly flag
    S-->>H: no writable client
    H->>S: send instruction
    D->>M: request handover
    M->>D: promote to writable
    H->>S: query writable client list
    S-->>H: writable client present
    H->>H: suspend input and mark human in the loop
    D->>M: detach
    H->>S: query writable client list
    S-->>H: no writable client
    H->>S: resume input
```

Hermes Agent は入力送出のたびに読み書き可能クライアントの有無を確認する（3.7）。この確認は多重化ツールのクライアント一覧を情報源とし、画面表示の走査に依存しない。

## Requirements Traceability

| Requirement | Summary | Components | Interfaces | Flows |
|-------------|---------|------------|------------|-------|
| 1.1–1.10 | ワークスペースの動的プロビジョニング | Workspace Controller | `WorkspaceSpec` / `WorkspaceStatus` | 払い出し |
| 2.1–2.10 | 実行セッションの常駐と外部操作 | Session Supervisor | `SessionControl` | — |
| 3.1–3.8 | 開発者と Hermes Agent の双方向駆動 | Session Supervisor, Hermes Agent | `SessionControl.listClients` | 双方向駆動 |
| 4.1–4.6, 4.9 | 恒久セットアップ不要の到達 | Terminal Gateway, Ingress Router | `GatewayRoute` | — |
| 4.7, 4.10–4.12 | 統合開発環境からの到達（任意） | Subnet Router, Terminal Gateway, Workspace SSH Endpoint | `IssuedCertificate` | — |
| 4.8 | 接続中はアイドルとみなさない | Workspace Controller, Terminal Gateway, Session Supervisor | `WorkspaceStatus.lastActivityAt` | 状態機械 |
| 5.1–5.9 | Claude Code の認証 | Workspace Controller, Session Supervisor | `WorkspaceTemplateSpec.auth` | 払い出し |
| 6.1–6.12 | 依頼の振り分けと引き渡し | Hermes Agent, Coding Skill Bundle | `WorkspaceSpec`, `SessionControl` | 払い出し |
| 7.1–7.16 | 利用枠の管理と流量制御 | Task Queue and Quota Governor, Session Supervisor | `TaskQueue`, `UsageProbe` | — |
| 8.1–8.10 | ブランチ専用データベース | Workspace Controller, DB Bootstrap | CNPG `Database` / `DatabaseRole` | 払い出し |
| 9.1–9.12 | E2E 自動テストとセルフヒーリング | Test Runner, Session Supervisor | `TestRun` | — |
| 10.1–10.9 | ブランチ間コンテキスト共有 | Blackboard Reconciler | `BlackboardEntry` | — |
| 11.1–11.7 | 外部アクセスとプレビュールーティング | Ingress Router, Terminal Gateway | Traefik `IngressRoute` | — |
| 12.1–12.8 | チャットからの投入と通知 | Hermes Agent | `ChatCommand`, `Notification` | — |
| 13.1–13.9 | ライフサイクル管理 | Workspace Controller | `WorkspaceStatus.phase` | 状態機械 |
| 14.1–14.3, 14.6–14.14 | セキュリティと権限管理 | Workspace Controller, Hermes Agent, RBAC, NetworkPolicy | ServiceAccount, `GitCredential` | — |
| 14.4, 14.5 | 秘匿情報の管理 | Platform Manifests, Terminal Gateway | `InfisicalStaticSecret`, `Secret` | — |
| 15.1–15.3, 15.7, 15.8 | イメージと恒常稼働コンポーネント | Platform Manifests | Helm values, DaemonSet | — |
| 15.4–15.6, 15.9–15.11 | ワークスペースのリソース制御 | Workspace Controller | ResourceQuota, `PriorityClass` | 払い出し |
| 15.12 | パッケージキャッシュの永続化 | Session Supervisor | `WorkspaceTemplateSpec.storage` | — |
| 16.1–16.9 | データ整合性と耐久性 | Workspace Controller, Evacuation Agent | `EvacuationSnapshot` | 状態機械 |
| 17.1–17.7 | GitOps 構成管理 | Platform Manifests | Argo CD sync options | — |
| 18.1–18.17 | Hermes Agent の導入と常駐 | Hermes Agent | StatefulSet, PVC | — |
| 19.1–19.8 | コーディング環境操作能力の付与 | Coding Skill Bundle | `skill-configmap` | — |
| 20.1–20.9 | Git 資格情報とブランチ完了処理 | Workspace Controller, Hermes Agent | `GitCredential`, `PullRequest` | — |

全 208 件の受入基準がいずれかのコンポーネントに割り当てられている。対応先のない受入基準はない。

## Components and Interfaces

| Component | Domain/Layer | Intent | Req Coverage | Key Dependencies (P0/P1) | Contracts |
|-----------|--------------|--------|--------------|--------------------------|-----------|
| Workspace Controller | Control Plane | `Workspace` の調停と付帯リソースの生成・削除 | 1, 5, 8, 13, 14, 15, 16, 20.1 | Kubernetes API (P0), CNPG (P0) | State, Service |
| Task Queue and Quota Governor | Control Plane | タスクのディスパッチ制御と利用枠の判定 | 7 | Kubernetes API (P0), Session Supervisor (P0) | Service, State |
| Blackboard Reconciler | Control Plane | ブランチ間コンテキストと `CLAUDE.md` の生成 | 10 | Kubernetes API (P0) | State |
| Session Supervisor | Workspace Runtime | 実行セッションの起動・多重化・外部操作 | 2, 3, 4.8, 5.7, 7.10, 9.11 | Claude Code (P0), 多重化ツール (P0) | Service |
| Evacuation Agent | Workspace Runtime | 作業内容のノード外退避と再構成 | 16.6–16.9 | Garage (P0) | Batch |
| Test Runner | Workspace Runtime | テスト実行・分類・セルフヒーリング | 9.1–9.10 | Session Supervisor (P0), Garage (P1) | Batch |
| DB Bootstrap | Workspace Runtime | マイグレーションと初期データ投入 | 8.5–8.8 | CNPG Branch Instance (P0) | Batch |
| Terminal Gateway | Access Layer | ブラウザから実行セッションへの到達と、統合開発環境向け制御面・SSH 証明書発行 | 4.1–4.6, 4.8, 4.9, 4.11, 4.12, 11.1 | Traefik (P0), Session Supervisor (P0), Kubernetes API (P0) | API |
| Workspace SSH Endpoint | Workspace Runtime | 証明書認証による作業ディレクトリと実行セッションへの到達 | 4.7, 4.10, 4.11 | Terminal Gateway (P0) | State |
| Ingress Router | Access Layer | ホスト名ごとのルーティング設定の生成 | 11 | Traefik (P0) | State |
| Hermes Agent | Agent Layer | 依頼の振り分け・進捗集約・チャット連携 | 6, 12, 18, 20.5–20.9 | 推論バックエンド (P0), Kubernetes API (P0) | Service, Event |
| Coding Skill Bundle | Agent Layer | ワークスペース操作能力の供給 | 19 | Hermes Agent (P0) | State |
| Platform Manifests | Control Plane | 恒常稼働コンポーネントとベースイメージの宣言的定義 | 14.4, 14.5, 15.1–15.3, 15.7, 15.8, 17 | Argo CD (P0), Infisical (P0) | State |

### Control Plane

#### Workspace Controller

| Field | Detail |
|-------|--------|
| Intent | `Workspace` リソースの宣言を、実体と全付帯リソースへ調停する |
| Requirements | 1.1, 1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.8, 1.9, 1.10, 4.8, 5.1, 5.2, 5.4, 8.1, 8.2, 8.3, 8.4, 8.9, 8.10, 13.1, 13.2, 13.3, 13.4, 13.5, 13.6, 13.7, 13.8, 13.9, 14.1, 14.2, 14.7, 14.8, 14.9, 14.12, 14.13, 14.14, 15.4, 15.5, 15.6, 15.9, 15.10, 15.11, 16.1, 16.2, 16.4, 16.5, 16.9, 20.1 |

**Responsibilities & Constraints**

- `Workspace` とその付帯リソース（PVC・StatefulSet・Service・`Database`・`DatabaseRole`・`IngressRoute`・`NetworkPolicy`・Git 資格情報 Secret・`CLAUDE.md` ConfigMap）の唯一の書き手である
- 1 ワークスペースに対し 1 つの PVC のみを割り当て、同一 PVC を複数ワークスペースから参照させない（16.1 / 16.2）
- 破棄以外の経路で PVC を削除しない。Finalizer により、退避完了を確認するまで削除処理を完了させない（13.6 / 16.4）
- ブランチ名からリソース名とホスト名を導出する際、DNS ラベル制約に適合する正規化を施し、衝突時は決定的なハッシュ接尾辞を付与する（11.2）
- ワークスペース専用ネームスペース外のリソースを操作しない

**Dependencies**

- Inbound: Hermes Agent — `Workspace` の生成・削除要求（P0）
- Outbound: Kubernetes API — 全付帯リソースの調停（P0）
- External: CNPG オペレータ — `Database` / `DatabaseRole` の実体化（P0）
- External: Garage — 退避完了の確認（P1）

**Contracts**: Service [x] / API [ ] / Event [ ] / Batch [ ] / State [x]

##### Service Interface

```typescript
type WorkspacePhase =
  | "Provisioning"
  | "Ready"
  | "Suspended"
  | "Failed"
  | "Terminating";

type ProvisionError =
  | { kind: "QuotaExceeded"; resource: "memory" | "cpu" | "pods" | "disk" }
  | { kind: "BranchNotFound"; branch: string; base: string | null }
  | { kind: "DatabaseUnavailable"; reason: string }
  | { kind: "ImageNotStaged"; node: string; image: string }
  | { kind: "AuthProbeFailed"; detail: string };

interface WorkspaceControllerService {
  reconcile(name: string): Result<WorkspaceStatus, ProvisionError>;
  suspend(name: string): Result<WorkspaceStatus, ProvisionError>;
  resume(name: string): Result<WorkspaceStatus, ProvisionError>;
  destroy(name: string): Result<void, ProvisionError>;
}
```

- Preconditions: `WorkspaceTemplate` が存在し、参照するベースイメージが**当該テンプレートの配置先ノード**へ事前配置済みであること（15.3 / 15.4）
- Postconditions: `Ready` に到達したとき、`status` にワークスペース識別子・接続 URL・セッション識別子が設定されている（1.7）
- Invariants: 1 つの `Workspace` に対し PVC は常に 1 つ。`Terminating` 以外の状態で PVC を削除しない

##### State Management

- **状態モデル**: `Workspace.status.phase` を単一の真実とし、付帯リソースの存在は `status.conditions` で表現する
- **永続化と整合性**: 状態ストアは Kubernetes API のみ。独自データベースを持たない。楽観的並行制御（`resourceVersion`）により競合書き込みを検出する
- **並行性**: ワークスペースごとに調停をシリアライズする。同一 `Workspace` の並行調停を行わない
- **アイドル判定**: `status.lastActivityAt` を Terminal Gateway の接続イベントと Task Queue の実行状態から更新し、D-2 経過で `Suspended` へ遷移させる（4.8 / 13.1）

**Implementation Notes**

- Integration: 中断は StatefulSet の `replicas` を 0/1 で切り替える。`Database` は中断中も削除しない（8.10）。破棄時は `Database` を削除し（8.9）、`databaseReclaimPolicy: delete` により実データベースも消える
- Validation: 払い出し前に ResourceQuota の残余を確認し、不足時は `Provisioning` に留めて要求元へリソース待ちを通知する（15.6）。配置先ノードの作業ディレクトリ用ディスク使用量が §Performance & Scalability の D 表で定めるノードごとのディスク予算を超える場合も、同様に払い出しを拒否する（15.11）
- Risks: ノード固定 PVC のため退避されたワークスペースは同一ノードの空きが回復するまで再開できない。13.9 の通知に退避状況を併記して、再開不能と作業内容喪失を区別できるようにする

#### Task Queue and Quota Governor

| Field | Detail |
|-------|--------|
| Intent | Claude Code タスクの同時実行数を制限し、利用枠の到達を検知して流量を制御する |
| Requirements | 7.1, 7.2, 7.4, 7.5, 7.6, 7.7, 7.8, 7.9, 7.11, 7.12 |

**Responsibilities & Constraints**

- 同時に実行中のタスク数を運用者の設定した上限以下に保つ（7.1）。上限到達時はキューへ保持し、枠が空き次第ディスパッチする（7.2）
- 利用枠の到達を、画面表示や出力メッセージの文字列に依存しない手段で検知する（7.5）。判定は Session Supervisor が提供する構造化された利用枠情報とセッションの実行記録に含まれるエラー種別のみを根拠とする
- 認証エラー検知時は全ワークスペースへの投入を停止する（7.9）

**Dependencies**

- Inbound: Hermes Agent — タスク投入（P0）
- Outbound: Session Supervisor — 利用枠情報の取得とタスク送出（P0）
- Outbound: Kubernetes API — キュー状態の永続化（P0）

**Contracts**: Service [x] / API [ ] / Event [ ] / Batch [ ] / State [x]

##### Service Interface

```typescript
type QuotaScope = "model" | "session" | "weekly";

interface UsageSnapshot {
  readonly scope: QuotaScope;
  readonly remainingRatio: number;
  readonly resetAt: string;
  readonly observedAt: string;
}

type DispatchDecision =
  | { kind: "Dispatch"; workspace: string }
  | { kind: "Hold"; reason: "ConcurrencyLimit" | "QuotaExhausted"; retryAfterSec: number }
  | { kind: "Halt"; reason: "AuthError"; detail: string };

interface TaskQueueService {
  enqueue(task: TaskRequest): Result<TaskId, EnqueueError>;
  decide(): DispatchDecision;
  observeUsage(workspace: string): Result<ReadonlyArray<UsageSnapshot>, ProbeError>;
  stats(): QueueStats;
}

interface QueueStats {
  readonly queued: number;
  readonly running: number;
  readonly recentQuotaHits: ReadonlyArray<{ scope: QuotaScope; at: string }>;
}
```

- Preconditions: 対象ワークスペースが `Ready` であること
- Postconditions: `Halt` を返した後は、運用者への通知が送出されるまで新規ディスパッチを行わない
- Invariants: 実行中タスク数は常に運用者の設定した上限以下

##### State Management

- **状態モデル**: キューは `Workspace` と独立した `TaskRequest` リソースの集合として表現し、`status.phase`（待機中 / 実行中 / 検証中 / 人手介入中 / 完了 / 失敗）を持つ（6.10）
- **永続化**: Kubernetes API。制御プレーンの再起動でキューを失わない
- **並行性**: ディスパッチ判断は単一ループで行い、同時実行数の判定に競合を生じさせない

**Implementation Notes**

- Integration: モデル別枠の到達時は別モデルへ切り替えて継続する（7.7）。セッション枠・週次枠の到達時はディスパッチを停止し通知して復帰を待つ（7.8）
- Validation: 各ターンで実際に使用されたモデルを実行記録から取得し、指定と異なる場合に通知する（7.4）
- Risks: S-2 のとおり、用いる認証情報のプロファイル上でプラン種別が実契約と異なって扱われる事象が観測されている。モデル別枠の切り替え（7.7）が期待どおり機能しない可能性があり、7.4 の検知が実質的な安全網になる

#### Blackboard Reconciler

| Field | Detail |
|-------|--------|
| Intent | ブランチ間の作業コンテキストを記録し、各ワークスペースの `CLAUDE.md` を生成する |
| Requirements | 10.1, 10.2, 10.3, 10.4, 10.5, 10.6, 10.7, 10.8, 10.9 |

**Responsibilities & Constraints**

- 各ブランチの作業概要・変更中ファイル一覧・公開インターフェースを `Workspace.status.blackboard` に保持する（10.1）
- `CLAUDE.md` の内容を ConfigMap として生成し、共通部分の内容と順序を全ワークスペースで同一に保ち、ブランチ固有の内容を共通部分より後に配置する（10.5）。これによりプロンプトキャッシュの再利用を妨げない
- 同一ファイルを複数のアクティブブランチが変更中である場合に警告を出力する（10.7）

**Dependencies**

- Inbound: Session Supervisor — 変更中ファイルの報告（P1）
- Outbound: Kubernetes API — ConfigMap の生成（P0）
- Outbound: Hermes Agent — 競合警告（P1）

**Contracts**: Service [ ] / API [ ] / Event [ ] / Batch [ ] / State [x]

##### State Management

```typescript
interface BlackboardEntry {
  readonly branch: string;
  readonly summary: string;
  readonly changedFiles: ReadonlyArray<string>;
  readonly publicInterfaces: ReadonlyArray<string>;
  readonly active: boolean;
  readonly updatedAt: string;
}
```

- **状態モデル**: エントリは対応する `Workspace` の status に埋め込む。破棄時は `active: false` としてマークする（10.8）
- **直列化**: 書き手を Blackboard Reconciler 単独に限定し、`CLAUDE.md` ConfigMap の更新を単一の書き込みで行う。部分反映状態が外部から観測されることはない（10.9）。独自のロック機構は設けない
- **反映時点**: ConfigMap は Pod へマウントされ kubelet が更新する。Session Supervisor がターン開始時に作業ディレクトリへ複写することで、反映時点を次のターン開始時に固定する（10.6）

### Workspace Runtime

#### Session Supervisor

| Field | Detail |
|-------|--------|
| Intent | 実行セッションを多重化された端末の中で維持し、外部プロセスからの読み書きとターン状態の判定を可能にする |
| Requirements | 2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 2.8, 2.9, 2.10, 3.1, 3.2, 3.3, 3.4, 4.8, 5.3, 5.5, 5.6, 5.7, 5.8, 7.3, 7.10, 7.13, 7.14, 7.15, 7.16, 9.11, 9.12, 10.6, 15.12, 16.3, 20.2, 20.3, 20.4 |

**Responsibilities & Constraints**

- Claude Code を端末多重化ツールの中で起動し、クライアントの接続状態によらず稼働を継続させる（2.1 / 2.3）
- 1 作業ディレクトリに対し同時に動作する Claude Code プロセスを 1 つに制限する（2.2 / 16.3）
- ターン状態は Claude Code の構造化された実行記録から、接続クライアント状態は多重化ツールから取得する。いずれも画面表示の走査に依存しない（2.9 / 2.10 / 3.2）
- 開発者クライアントを既定で読み取り専用として接続させ、明示的な引き継ぎ要求で読み書き可能へ昇格させる（3.3 / 3.4）
- 設定領域をワークスペースごとに独立させ、開発者個人の設定・拡張を読み込ませない（5.3 / 7.15）
- システムプロンプトの内容をワークスペース間で同一に保ち、ワークスペース固有情報を含めない（7.13 / 7.14）
- パッケージキャッシュを作業ディレクトリと同じ永続領域へ配置し、中断・再開をまたいだ再ダウンロードを避ける（15.12）
- 当該ワークスペースへの SSH セッション数を状態として公開し、Workspace Controller が調停ループで取得できるようにする（4.8）。依存の向きは Control Plane → Workspace Runtime を保ち、Session Supervisor から `Workspace` の `status` を書かない

**Dependencies**

- Inbound: Terminal Gateway — ブラウザ経由のクライアント接続（P0）
- Inbound: Task Queue and Quota Governor — タスク送出と利用枠の照会（P0）
- Inbound: Hermes Agent — 指示送出とターン状態の照会（P0）
- External: Claude Code — 実行セッションの実体（P0）
- External: 端末多重化ツール — クライアント管理と読み書き制御（P0）

**Contracts**: Service [x] / API [ ] / Event [ ] / Batch [ ] / State [ ]

##### Service Interface

```typescript
type TurnState =
  | { kind: "Idle" }
  | { kind: "Running"; startedAt: string }
  | { kind: "AwaitingTool"; reason: string }
  | { kind: "Completed"; model: string; endedAt: string }
  | { kind: "Failed"; detail: string };

interface SessionClient {
  readonly id: string;
  readonly writable: boolean;
  readonly attachedAt: string;
}

type SendError =
  | { kind: "WritableClientPresent"; clientId: string }
  | { kind: "SessionNotRunning" }
  | { kind: "InputRejected"; detail: string };

interface SessionControl {
  sendInput(text: string, clientId?: string): Result<void, SendError>;
  holdWritable(clientId: string): Result<void, SessionError>;
  releaseWritable(clientId: string): Result<void, SessionError>;
  readOutput(sinceSeq: number): Result<ReadonlyArray<OutputChunk>, SessionError>;
  listClients(): Result<ReadonlyArray<SessionClient>, SessionError>;
  turnState(): Result<TurnState, SessionError>;
  usage(): Result<ReadonlyArray<UsageSnapshot>, ProbeError>;
  releaseContext(): Result<void, SessionError>;
}
```

- Preconditions: `sendInput` は `clientId` 以外の読み書き可能な開発者クライアントが接続していないときのみ成功する（3.5 の実効的な保証点）
- Preconditions: Terminal Gateway 経由のブラウザは多重化ツールへ接続しないため、引き継ぎを `holdWritable` で申告し、切断時に `releaseWritable` で返す。申告されたクライアントは `listClients` に読み書き可能として現れる（3.2 / 3.6）
- Postconditions: `readOutput` は時系列順のチャンクを返す（2.6）
- Invariants: `usage()` は追加のモデルリクエストを発生させない。Claude Code がローカル状態として公開する範囲のみを返す（7.10）

**Implementation Notes**

- Integration: 起動時に確認を要する設定を事前投入し、対話的な確認を発生させない（2.8）。認証の疎通確認は実運用と同一の経路・セッション形態で 1 回のモデルリクエストを発行して行う（5.7）
- Integration: 依頼完了時に蓄積コンテキストを解放する（7.16）。コミットは自律実行と手動介入を識別可能な author / trailer で記録し（20.2 / 20.3）、force push を行わない（20.4）
- Validation: Claude Code プロセスの異常終了を検知して Hermes Agent へ通知する（2.5）
- Risks: 対話的なブラウザ検証（9.11）は可視ブラウザと拡張機能を要し、長期の認証情報で起動したセッションでは無効化される（C-9）。開発者が接続しており、かつそのセッションが対話的ログインで認証されている場合に限り成立する。自律ループの成立条件にはしない（9.12）

#### Evacuation Agent

| Field | Detail |
|-------|--------|
| Intent | 作業ディレクトリの内容をノード外へ退避し、ノード喪失時の再構成を可能にする |
| Requirements | 16.6, 16.7, 16.8, 16.9, 13.9 |

**Responsibilities & Constraints**

- ターン完了時に、コミットされていない変更をノード外の保管先へ退避する（16.7）
- 中断時は作業ディレクトリの内容を退避してから停止する（16.8）。実行中の書き込み処理の完了を待つ（16.6）
- 退避は最新スナップショットを上書きする方式とし、世代管理を行わない

**Dependencies**

- Inbound: Session Supervisor — ターン完了通知（P0）
- Inbound: Workspace Controller — 中断・破棄の前段としての退避要求（P0）
- External: Garage オブジェクトストレージ — 退避先（P0）

**Contracts**: Service [ ] / API [ ] / Event [ ] / Batch [x] / State [ ]

##### Batch / Job Contract

- **Trigger**: ターン完了イベント、中断要求、破棄要求
- **Input / validation**: 作業ディレクトリのうち、リモートに存在しないローカルコミットと、未コミットの変更（追跡対象の変更と、無視対象を除く未追跡ファイル）。VS Code Server が作業ディレクトリ配下へ置くファイル（`.vscode-server`）は収集対象から除外する。除外しない場合、ターン完了ごとの退避量が大きく膨らむ
- **Output / destination**: 2 つのオブジェクトを `workspace/<workspace-id>/latest/` 配下へ配置する。ローカルコミットは Git バンドル、未コミット変更は圧縮アーカイブとする
- **Idempotency & recovery**: 同一キーへの上書きにより冪等。復元は、リモートからのクローン → バンドルの適用 → アーカイブの展開の順で行う

```typescript
interface EvacuationSnapshot {
  readonly workspaceId: string;
  readonly branch: string;
  readonly headCommit: string;
  readonly bundleKey: string;
  readonly dirtyArchiveKey: string;
  readonly capturedAt: string;
  readonly sizeBytes: number;
}
```

**Implementation Notes**

- Integration: Workspace Controller の Finalizer は、破棄の完了前に最新の `EvacuationSnapshot` の存在を確認する。退避と破棄の順序競合を防ぐ
- Integration: 退避先がクラスタ内のオブジェクトストレージである場合、その資格情報には外部の発行元が存在しないため、配備時の Job がアクセスキーを発行してワークスペース専用ネームスペースの Secret に置く。目的の Secret が既にあれば何もしない。Secret を失っても、オブジェクトストレージ側に同名の鍵が残っている限り同じ資格情報を読み直して復元でき、退避データへの到達性は失われない。外部のオブジェクトストレージを退避先とする場合は自動発行を無効にし、同じ形の Secret を利用者が用意する
- Validation: 退避先が利用不可の場合、中断を行わず `Ready` に留めて通知する。退避なしの停止を許さない
- Risks: 退避頻度がターン単位のため、ターン内で失われた変更は復元できない。これは 16.9 の「直近に退避した内容から再構成可能」の範囲として許容する

#### Test Runner

| Field | Detail |
|-------|--------|
| Intent | テストを実行し、失敗を分類して修正を要求し、上限までセルフヒーリングを反復する |
| Requirements | 9.1, 9.2, 9.3, 9.4, 9.5, 9.6, 9.7, 9.8, 9.9, 9.10 |

**Responsibilities & Constraints**

- 対象リポジトリが宣言するユニットテストとブラウザ E2E テストを実行する（9.1）。実行は開発者の接続の有無によらない（9.10）
- 失敗の証拠（テスト名・エラーメッセージ・スタックトレース・スクリーンショット参照）を収集し（9.2）、種別（実装の不具合 / テストの脆弱性 / 環境の問題）を分類する（9.3）
- 修正後は失敗したテストのみを再実行する（9.5）。試行回数が D-3 に達したらループを終了する（9.6）

**Dependencies**

- Inbound: Session Supervisor — 実装タスク完了通知（P0）
- Outbound: Session Supervisor — 分類結果と証拠の送出（P0）
- Outbound: Garage — レポートとトレースの保管（P1）

**Contracts**: Service [ ] / API [ ] / Event [ ] / Batch [x] / State [ ]

##### Batch / Job Contract

- **Trigger**: 実装タスクの完了
- **Input / validation**: リポジトリの規約が宣言するテスト実行コマンド
- **Output / destination**: HTML レポートとトレースログを Garage の `reports/<workspace-id>/<run-id>/` へ配置し、ブラウザから閲覧可能にする（9.8 / 9.9）
- **Idempotency & recovery**: 実行 ID 単位で冪等。中断された実行は次回の完全実行で置き換える

```typescript
type FailureCategory = "ImplementationDefect" | "FlakyTest" | "EnvironmentIssue";

interface TestFailure {
  readonly testName: string;
  readonly message: string;
  readonly stackTrace: string | null;
  readonly screenshotKey: string | null;
  readonly category: FailureCategory;
}

interface TestRunResult {
  readonly runId: string;
  readonly attempt: number;
  readonly passed: boolean;
  readonly failures: ReadonlyArray<TestFailure>;
  readonly reportUrl: string;
}
```

**Implementation Notes**

- Integration: ベースイメージの既定で、ブラウザが共有メモリ不足でクラッシュしない起動条件を与える。最終的な起動オプションは対象リポジトリのテスト設定側にあり、本基盤が強制できるのは既定値までである
- Risks: 失敗種別の分類（9.3）に正解率の基準は定めない。誤分類はセルフヒーリングの試行回数を消費するが、D-3 の上限で有界になる

#### DB Bootstrap

| Field | Detail |
|-------|--------|
| Intent | ブランチ専用データベースへスキーマと初期データを適用する |
| Requirements | 8.5, 8.6, 8.7, 8.8 |

**Responsibilities & Constraints**

- データベースが利用可能になった後にマイグレーションを実行し、最新スキーマを適用する（8.5）
- 初期データが定義されている場合のみ投入する（8.6）
- 失敗時はワークスペースを利用不可としてマークし、失敗ログを Hermes Agent へ通知する（8.7）

**Dependencies**

- Inbound: Workspace Controller — 起動順序の制御（P0）
- External: CNPG Branch Instance — 接続先（P0）

**Contracts**: Service [ ] / API [ ] / Event [ ] / Batch [x] / State [ ]

##### Batch / Job Contract

- **Trigger**: `Database` と `DatabaseRole` が利用可能になったとき
- **Input / validation**: リポジトリ規約が宣言するマイグレーション手順と初期データ定義
- **Output / destination**: 接続情報を環境変数として作業ディレクトリのプロセスへ提供する（8.8）
- **Idempotency & recovery**: マイグレーションはツール側の冪等性に依存する。初期データ投入は空のデータベースに対してのみ行う

#### Workspace SSH Endpoint

| Field | Detail |
|-------|--------|
| Intent | 統合開発環境からの任意経路に対し、証明書認証によって作業ディレクトリと実行セッションへの到達を提供する |
| Requirements | 4.7, 4.10, 4.11 |

**Responsibilities & Constraints**

- Workspace Pod 内で sshd を稼働させ、SSH 認証局の公開鍵のみを信頼する。パスワード認証と通常の公開鍵認証は無効にし、`authorized_keys` への書き込み経路を持たない（4.12）
- 証明書の principal が当該ワークスペースの識別子と一致する場合にのみ接続を許可する（4.11）
- 接続中のみ存在する編集用サーバ（VS Code Server）の稼働を許容する（4.10）。常駐物として扱わない
- 実行セッションの表示は Session Supervisor の `attach` を SSH 越しに起動する形で行い、この経路のための別系統を設けない

**Dependencies**

- Inbound: Terminal Gateway — SSH 認証局が発行した短命証明書（P0）
- Inbound: Subnet Router — 私設ネットワーク経由の到達（P0）
- Outbound: Session Supervisor — 実行セッションへのアタッチ（P0）

**Contracts**: Service [ ] / API [ ] / Event [ ] / Batch [ ] / State [x]

##### State Management

- State model: 信頼する認証局の公開鍵と、許可する principal の定義。いずれもワークスペース起動時に確定し、実行中に変化しない
- Persistence & consistency: 認証局の公開鍵は Secret として Workspace Pod へマウントし、ワークスペース用ベースイメージには含めない。イメージは特定のクラスタ・認証局に依存しない環境中立な成果物として保ち、公開レジストリから誰でも pull して使える状態にする。principal の定義は払い出し時に確定する
- Degradation: 認証局の公開鍵が供給されていないワークスペースでは sshd を起動せず、必須経路であるブラウザ経路のみで稼働する（4.3）。任意経路だけが失われる
- Concurrency strategy: 複数の SSH 接続を許容する。実行セッションへの同時アタッチの扱いは端末多重化ツールに委ねる

**Implementation Notes**

- Integration: VS Code Server 分の永続ボリューム容量とメモリを `WorkspaceTemplate` の資源予算へ計上する
- Validation: あるワークスペースの証明書で別のワークスペースへ接続できないことを回帰試験の必須項目とする
- Risks: sshd の追加により Workspace Pod の攻撃面が広がる。到達は私設ネットワークまたは Terminal Gateway の中継に限られ、いずれも認証済みの経路である
- Risks: 実行セッションの読み取り専用は多重化ツールの利便性機能であり、アクセス制御ではない。この経路で SSH できる主体は実行セッションへ読み書きでアタッチできる。権限分離は SSH 到達の可否によって行う

### Access Layer

#### Terminal Gateway

| Field | Detail |
|-------|--------|
| Intent | クラスタ内に 1 つだけ配置し、ホスト名から対象ワークスペースを解決してブラウザから実行セッションへ到達させる。統合開発環境向けの制御面と SSH 認証局を兼ねる |
| Requirements | 4.1, 4.2, 4.3, 4.4, 4.5, 4.6, 4.8, 4.9, 4.11, 4.12, 11.1 |

**Responsibilities & Constraints**

- 必須経路においてワークスペースごとに常駐する編集用サーバを置かないという制約（4.3）を満たすため、必須経路の常駐物はゲートウェイ 1 つに固定する
- 外部サービス上のデバイス登録・ノード登録を一切生成しない（4.4 / 4.5）
- ブラウザ経路の認証は既存の forward auth 経路へ委ね、自前で認証を実装しない（4.6 / 4.9 / 11.5）
- 統合開発環境向けの API 面では Bearer JWT を自ら検証し、検証を通らない要求を拒否する（4.12）。前段の forward auth の通過をもって認可済みとみなさない
- SSH 認証局として、対象ワークスペースの識別子を principal に刻んだ短命証明書を発行する（4.11）。認証局の鍵ペアには外部の発行元が存在しないため、起動時に Kubernetes API 上で確定させる。既に秘密鍵の Secret があればそれを用い、無ければ生成して作る。既存の鍵を上書きしないことが、発行済み証明書を無効にしないための唯一の担保である
- 秘密鍵から公開鍵を導出し、ワークスペース専用ネームスペースへ書き出す（4.11）。ワークスペースの sshd が信頼する認証局はこの 1 つだけであり、両者が同一の鍵ペアであることを導出によって保証する。秘密鍵はゲートウェイのネームスペースから出さない
- 接続・切断を Workspace Controller へ通知し、アイドル判定の情報源とする（4.8）

**Dependencies**

- Inbound: Traefik — `forward-auth-chain` 通過後のリクエスト（P0）
- Outbound: Session Supervisor — 対象ワークスペースの実行セッション（P0）
- Outbound: Kubernetes API — ホスト名からワークスペースへの解決（P0）
- Outbound: Kubernetes API — `Workspace` の読み書き（P0）
- Outbound: Kubernetes API — SSH 認証局の鍵ペアの読み書き（P1。確定できない場合は証明書発行のみが停止する）

**Contracts**: Service [ ] / API [x] / Event [ ] / Batch [ ] / State [ ]

##### API Contract

| Method | Endpoint | Request | Response | Errors |
|--------|----------|---------|----------|--------|
| GET | `/` | ホストヘッダ | 端末クライアント | 404, 502 |
| GET | `/ws` | WebSocket アップグレード | 双方向ストリーム | 401, 404, 409, 502 |
| POST | `/handover` | `{ sessionId }` | `{ writable: true }` | 401, 404, 409 |
| GET | `/api/workspaces` | — | `WorkspaceSummary[]` | 401, 502 |
| POST | `/api/workspaces` | `CreateWorkspaceRequest` | `WorkspaceSummary` | 400, 401, 409, 502 |
| DELETE | `/api/workspaces/{id}` | — | 204 | 401, 404, 502 |
| GET | `/api/workspaces/{id}/session` | — | `SessionStatus` | 401, 404, 502 |
| POST | `/api/ssh/certificate` | `{ workspaceId, publicKey }` | `IssuedCertificate` | 400, 401, 404, 502 |

- ブラウザ経路（`/`, `/ws`, `/handover`）では、認証済みリクエストであることは前段の forward auth が保証する。ゲートウェイは認証ヘッダを信頼せず、到達したこと自体を認証済みの証跡として扱う
- `/api/` 配下はすべて `Authorization: Bearer` を要し、ゲートウェイ自身がトークンを検証する
- `409` は読み書き可能クライアントが既に存在する場合、および同一ブランチのワークスペースが既に存在する場合に返す

**Implementation Notes**

- Integration: 接続は既定で読み取り専用とし、`/handover` により読み書きへ昇格させる（3.3 / 3.4）
- Integration: forward auth の前段で Bearer JWT を素通しさせる設定は、Terminal Gateway のホスト名に限定して適用する。トークンの `aud` は認可サーバ側のクライアント識別子と整合させる。不正・欠落トークンに対してはログイン画面への誘導ではなく拒否を返す設定とする
- Degradation: 認証局を確定できない場合、ゲートウェイは起動を続け証明書発行だけが利用不可となる。必須経路であるブラウザ経路の到達性は保たれる（4.3）
- Validation: `POST /api/workspaces` の本文は `Workspace` の検証規則に委ね、ゲートウェイ側で独自の制約を重ねない。`POST /api/ssh/certificate` は要求の `workspaceId` が実在し、Bearer JWT の主体が当該ワークスペースへアクセスしてよいことを確認してから署名する
- Risks: 必須経路の到達性がこのゲートウェイ 1 つに集約される。停止時は全ワークスペースへブラウザから到達できない。縮退経路は任意経路（Subnet Router）であり、統合開発環境を導入済みの開発者のみが到達できる。ゲートウェイはステートレスなため複数レプリカ化が可能であり、単一障害点の緩和は運用上の判断とする

#### Ingress Router

| Field | Detail |
|-------|--------|
| Intent | ワークスペースごとのホスト名に対するルーティング設定を生成・削除する |
| Requirements | 11.1, 11.2, 11.3, 11.4, 11.5, 11.6, 11.7 |

**Responsibilities & Constraints**

- アプリケーションプレビュー・ワークスペースへの接続先・テストレポートの 3 系統に対しルーティングを生成する（11.1）
- ホスト名はブランチ名から一意に導出し、ワイルドカード証明書 `tls-fickledev-com` の下で TLS 終端する（11.2）。**導出結果は `fickledev.com` 直下の 1 ラベルでなければならない。** 当該証明書の SAN は `*.fickledev.com` のみで、ワイルドカードは 1 ラベルにしか一致しないため、`<識別子>.dev.fickledev.com` のような多段のホスト名は適用対象外となる。適用外のホスト名では Traefik が既定の自己署名証明書へフォールバックし、設定不備としてではなく無音の TLS 劣化として現れる（reflector の複製先を追加し忘れた場合と同一の失敗モード）。3 系統（アプリケーションプレビュー・接続先・テストレポート）はホスト名の階層ではなく単一ラベル内の命名規則で区別する
- 払い出し・破棄にあたり cloudflared のトンネル設定変更を要しない（11.4）

**Contracts**: Service [ ] / API [ ] / Event [ ] / Batch [ ] / State [x]

##### State Management

- Traefik `IngressRoute` を Workspace Controller が生成し、既存の `forward-auth-chain` Middleware を参照する（11.5 / 11.6）。当該 Middleware は `argocd` ネームスペースにあり、Traefik は `--providers.kubernetescrd` のみで `allowCrossNamespace` を有効にしていないため、他ネームスペースからは Kubernetes CRD プロバイダの修飾名 `argocd-forward-auth-chain@kubernetescrd` として参照する（`<namespace>-<name>@kubernetescrd` 形式。`apps/common/middlewares.yaml` のチェーン定義と `apps/garage/values.yaml` の既存参照が同形式）。`namespace` フィールドによる素の名前指定は解決されない
- 破棄時は所有参照による GC で削除される（11.7）
- 外部からの通信はすべて cloudflared のアウトバウンドトンネル経由とし、宅内ルータのインバウンドポートを開放しない（11.3）

**Implementation Notes**

- 11.4（払い出し・破棄でトンネル設定の変更を要しない）の成立は、ワイルドカードのホスト名を Traefik へ向ける ingress エントリが 1 つ存在することに依存する。この設定はインフラ用リポジトリ `my-home-network` の `terraform/cloudflare_zero_trust.tf` にある `cloudflare_zero_trust_tunnel_cloudflared_config.kubernetes` が唯一の定義元で、現状は `crafty` / `kanidm` / `argocd` / `gitea` / `forwardauth` をホスト名ごとに明示列挙し、末尾を `http_status:404` で閉じている。Traefik へ向ける既存エントリ（`argocd` / `forwardauth`）は `service = "https://traefik.kube-system.svc.cluster.local:443"` に `origin_request.origin_server_name` でホスト名を与える形をとっており、ワイルドカードのエントリもこの記法に合わせる。公開ホスト名の DNS レコードは同リポジトリの `terraform/cloudflare_dns.tf` の `local.tunnel_cnames` が定義元で、こちらにもワイルドカードの CNAME を追加する。cloudflared は ingress 配列を先頭から順に評価するため、末尾の catch-all より前に置く
- トレードオフ: ワイルドカードのエントリを追加すると、明示列挙されていないホスト名がすべて Traefik へ到達するようになる。現状は Cloudflare 側が 404 を返して遮断しているため、遮断点がエッジからクラスタ内の Traefik と forward auth へ移る。未定義のホスト名に対する既定の応答は Traefik 側の責務になる。これを避ける代替として、ワークスペース専用のサブドメインに対する証明書（`*.<sub>.fickledev.com`）を別途発行し、ワイルドカードの適用範囲をそのサブドメインに閉じる案がある。ただし証明書の追加発行と reflector の複製先設定が増えるため、本設計では既存証明書の再利用を採る

### Agent Layer

#### Hermes Agent

| Field | Detail |
|-------|--------|
| Intent | 依頼を受け付けてリポジトリとブランチを決定し、ワークスペースへ引き渡して進捗を集約する |
| Requirements | 6.1–6.12, 12.1–12.8, 14.3, 14.6, 14.10, 14.11, 18.1–18.17, 19.7, 19.8, 20.5, 20.6, 20.7, 20.8 |

**Responsibilities & Constraints**

- 依頼を個々の実装タスクへ分解しない（6.5）。分解はワークスペース内の Claude Code が担う
- 単一インスタンスとして稼働し、同一の永続データ領域に対し複数インスタンスを起動しない（18.2）
- 自身の推論を Claude Code とは別のバックエンドで実行し、Claude Code の利用枠を消費しない（6.12 / 18.5）
- ワークスペース内のセッションへ、自身のコンテナ外で実行される手段によって到達する（6.9 / 19.7）
- 開発者の明示的な承認を得ていない Pull Request を既定ブランチへ統合しない（20.7）

**Dependencies**

- Inbound: チャットプラットフォーム — 送信方向の接続のみ（P0）
- Outbound: Kubernetes API — `Workspace` の生成・削除（P0）
- Outbound: Session Supervisor — 指示送出とターン状態の照会（P0）
- External: 推論バックエンド — 自身の推論（P0）

**Contracts**: Service [x] / API [ ] / Event [x] / Batch [ ] / State [ ]

##### Service Interface

```typescript
type WorkKind = "SpecDriven" | "DirectFix";

interface Dispatch {
  readonly repository: string;
  readonly branch: string;
  readonly baseBranch: string | null;
  readonly kind: WorkKind;
}

type RequestPhase =
  | "Queued"
  | "Running"
  | "Verifying"
  | "HumanInTheLoop"
  | "Completed"
  | "Failed";

interface HermesService {
  classify(request: string): Result<Dispatch, ClassifyError>;
  handOff(dispatch: Dispatch): Result<WorkspaceRef, ProvisionError>;
  progress(requestId: string): Result<RequestPhase, LookupError>;
}
```

- Preconditions: 推論バックエンドが利用可能であること。利用不可の場合は依頼の受付を停止し通知する（18.15）
- Invariants: 読み書き可能な開発者クライアントが接続している間、対象セッションへ入力を送出しない（3.5 / 3.7）

##### Event Contract

- **Published events**: タスク受理、実装完了、テスト完了、失敗・停滞・セルフヒーリング上限到達、利用枠到達による停止、Pull Request 作成と承認要求
- **Subscribed events**: チャットのスラッシュコマンド、Workspace の状態変化、Task Queue の枠到達
- **Ordering / delivery guarantees**: 順序保証なし。各通知はタスク識別子を含み、受信側で対応付け可能とする。通知に秘匿情報を含めない（12.7 / 14.6）

**Implementation Notes**

- Integration: チャット連携は送信方向の接続のみで成立させ、外部からの受信ポートを開放しない（18.9）。許可リストは未設定時に全件拒否となる既定を維持する（14.11）
- Validation: 再起動時に中断時点の会話履歴とセッション同一性を復元し（18.11）、中断された処理を未完了として検知して再投入または通知を行う（18.13）
- Risks: S-5 のとおり、停止シグナル受信時に付随プロセスが終了しない未修正の不具合がある。猶予時間を短く設定して強制終了を前提とし（18.4）、起動時に永続データの整合性を確認する手順を持つ。永続データが読み取り不能な場合は受付を停止して通知する（18.12）

#### Coding Skill Bundle

| Field | Detail |
|-------|--------|
| Intent | ワークスペース操作能力を、稼働中の Hermes Agent へ後から追加・取り外し可能な単位として供給する |
| Requirements | 19.1, 19.2, 19.3, 19.4, 19.5, 19.6 |

**Responsibilities & Constraints**

- スキルと資格情報を宣言的なマニフェストから配置し、マニフェストを唯一の変更元とする（19.3）
- 取り外し後も Hermes Agent の他機能が動作し続ける（19.4）
- 付与にあたり Hermes Agent のインスタンスを追加起動しない（19.6）

**Contracts**: Service [ ] / API [ ] / Event [ ] / Batch [ ] / State [x]

##### State Management

- ConfigMap としてスキル定義を、Secret としてワークスペース操作用 ServiceAccount の資格情報を供給し、Hermes Agent の Pod へマウントする
- Claude Code の起動と操作には Hermes Agent が備える既存のスキル（外部ホストでのコマンド実行）を利用する（19.5）

#### Platform Manifests

| Field | Detail |
|-------|--------|
| Intent | 恒常稼働コンポーネントとベースイメージを宣言的に定義し、Argo CD の同期対象とする |
| Requirements | 14.4, 14.5, 15.1, 15.2, 15.3, 15.7, 15.8, 17.1, 17.2, 17.3, 17.4, 17.5, 17.6, 17.7 |

**Responsibilities & Constraints**

- 恒常稼働コンポーネントのマニフェストを `apps/<app-name>/` 配下に Helm chart または Kustomize で配置する（17.1 / 17.2）。push により Argo CD の自動同期で反映される（17.3）
- ベースイメージを宣言的なビルド定義から生成し（15.1）、不変なバージョン識別子で参照する（15.2 / 18.16）。イメージは環境中立に保ち、認証局・ホスト名・利用者に固有の値を焼き込まない。そうした値は Secret のマウントまたは環境変数として実行時に Pod へ供給する
- 全ノードへの事前配置を DaemonSet で行い、完了したバージョンのみを払い出し対象とする（15.3）。要件は「全ノード」を対象とするが、ワークスペースの配置先は `k3s-agent-z440` に限定されるため（§ワークスペースの配置ノード）、配置先でないノードでの配置未完了が払い出しを妨げないよう、払い出しの前提条件（15.4）は**配置先ノードにおける配置完了**で判定する。DaemonSet 自体は要件どおり全ノードを対象とし、配置先の追加時に前提条件の判定対象が自動的に追随する形とする
- 恒常稼働コンポーネントに CPU とメモリの requests / limits を設定し（15.7 / 18.14）、配置ノードを明示指定する（15.8）
- 秘匿情報は `InfisicalSecret` として参照定義のみを配置し、値をコミットしない（14.4 / 14.5）。外部シークレットストアへ利用者が登録するのは、外部のアカウントや契約がなければ入手できないものに限る。クラスタ内で発行できる資格情報（SSH 認証局の鍵ペア、退避先オブジェクトストレージのアクセスキー、データベースの superuser 資格情報）は配備時に発行し、登録を求めない
- 恒常稼働コンポーネントの永続データを PVC またはオブジェクトストレージとして定義する（17.6）

**Contracts**: Service [ ] / API [ ] / Event [ ] / Batch [ ] / State [x]

##### State Management

- **Argo CD の管理範囲**: CRD と `WorkspaceTemplate` は GitOps 管理下に置き、実行時に払い出される `Workspace` とその付帯リソースは管理対象外とする（17.4）。ApplicationSet は `apps/` 配下のディレクトリのみを走査するため、ワークスペース専用ネームスペースのリソースは自動的に対象外となる
- **削除からの保護**: CRD とワークスペースの永続ボリューム要求に `Prune=false` / `Delete=false` の同期設定を付与する（17.5）。全 Application が一律 `prune: true` + `selfHeal: true` で同期されるため、この注釈が唯一の防御となる
- **クラスタ内で発行する資格情報**: 発行物をマニフェストとしてレンダリングしない。Argo CD は `helm template` でマニフェストを生成しクラスタを参照しないため、「既存があれば維持し、無ければ生成する」をテンプレートでは表現できず、同期のたびに値が置き換わる。発行は実行時の主体（当該資格情報を使うワークロード自身、または配備時の Job）が行い、既存の Secret があれば何もしない冪等な操作とする。生成された Secret は Argo CD の追跡対象外となるうえ、`Prune=false` / `Delete=false` の注釈を併せて付けて一律の prune/selfHeal から二重に守る
- **利用者による上書き**: 自動発行される資格情報はいずれも「対象の Secret を先に用意する」ことで上書きできる。外部シークレットストアからの同期定義を各資格情報について任意で有効化でき、既定では出力しない
- **検証**: マニフェストの規約適合はコミット時のローカル hook で検証する（17.7）。リポジトリのリモートは Gitea であり CI は稼働していない

## Data Models

### Domain Model

- **集約ルート**: `Workspace`。ブランチ 1 つに対応し、作業ディレクトリ・実行セッション・ブランチ専用データベース・ルーティング・Git 資格情報・Blackboard エントリを所有する
- **不変条件**: 1 つの `Workspace` は 1 つの作業ディレクトリのみを持つ。同一ブランチに対する `Workspace` は同時に 1 つのみ存在する
- **ドメインイベント**: 払い出し完了、ターン完了、テスト完了、中断、再開、破棄

### Logical Data Model

`WorkspaceTemplate`（GitOps 管理・クラスタスコープ外の名前空間リソース）:

| Field | Type | Required | Default | Description |
|-------|------|----------|---------|-------------|
| `spec.image` | string | 必須 | — | ベースイメージ。不変なバージョン識別子で指定する（15.2） |
| `spec.resources.requests.memory` | quantity | 必須 | — | 運用者が `WorkspaceTemplate` に設定 |
| `spec.resources.limits.memory` | quantity | 必須 | — | 運用者が `WorkspaceTemplate` に設定 |
| `spec.resources.requests.cpu` | quantity | 必須 | — | 運用者が `WorkspaceTemplate` に設定 |
| `spec.resources.limits.cpu` | quantity | 必須 | — | 運用者が `WorkspaceTemplate` に設定 |
| `spec.storage.size` | quantity | 必須 | `20Gi` | 作業ディレクトリ。拡張不可のため初期値が上限 |
| `spec.nodeName` | string | 必須 | `k3s-agent-z440` | 配置先ノード。Pod テンプレートの `nodeSelector` へ展開される。ノード固定 PVC のため払い出し後は変更できず、スケジューラ任せにしない（§ワークスペースの配置ノード）。配置先を増やす場合はテンプレートを分ける |
| `spec.priorityClassName` | string | 必須 | `devplatform-workspace` | 負値の優先度クラス（15.10） |
| `spec.database.clusterRef` | string | 必須 | — | ブランチ専用 CNPG インスタンス参照 |
| `spec.auth.secretRef` | string | 必須 | — | 長期の認証情報を保持する Secret（5.1） |
| `spec.evacuation.bucket` | string | 必須 | — | 退避先バケット |

`Workspace`（実行時生成・Argo CD 管理対象外）:

| Field | Type | Required | Default | Description |
|-------|------|----------|---------|-------------|
| `spec.repository` | string | 必須 | — | 対象リポジトリ |
| `spec.branch` | string | 必須 | — | 対象ブランチ |
| `spec.baseBranch` | string | 任意 | `null` | ブランチ不在時の派生元（1.5） |
| `spec.templateRef` | string | 必須 | — | `WorkspaceTemplate` 参照 |
| `spec.desiredPhase` | enum | 任意 | `Ready` | `Ready` / `Suspended` |
| `status.phase` | enum | — | `Provisioning` | 状態機械の現在値 |
| `status.workspaceId` | string | — | — | 識別子（1.7） |
| `status.urls.preview` | string | — | — | アプリプレビュー |
| `status.urls.session` | string | — | — | 接続先（1.7） |
| `status.urls.report` | string | — | — | テストレポート |
| `status.sessionId` | string | — | — | セッション識別子（1.7） |
| `status.lastActivityAt` | string | — | — | アイドル判定の基準（4.8 / 13.1） |
| `status.lastEvacuation` | object | — | — | `EvacuationSnapshot` |
| `status.blackboard` | object | — | — | `BlackboardEntry` |
| `status.conditions` | array | — | `[]` | 付帯リソースごとの状態と失敗理由（1.8） |

参照整合性: `Workspace` の削除は Finalizer により、退避完了確認・データベース削除・ルーティング削除の後に完了する。付帯リソースは所有参照を持ち、`Workspace` の削除で GC される。

### Physical Data Model

ブランチ専用データベース（CNPG `Database` / `DatabaseRole`、いずれも `v1`）:

| Field | Type | Required | Value | Requirement |
|-------|------|----------|-------|-------------|
| `Database.spec.cluster.name` | string | 必須 | ブランチ専用インスタンス | 8.1 |
| `Database.spec.name` | string | 必須（不変） | ブランチ名から導出 | 8.2 |
| `Database.spec.owner` | string | 必須 | 対応する `DatabaseRole` 名 | 8.2 |
| `Database.spec.ensure` | enum | 任意 | `present` | 8.2 |
| `Database.spec.databaseReclaimPolicy` | enum | 任意 | `delete` | 8.9 |
| `Database.spec.connectionLimit` | integer | 任意 | ブランチあたりの上限 | 8.1 の実効的な保護 |
| `DatabaseRole.spec.clientCertificate` | object | 任意 | 有効化 | 8.2（資格情報の自動生成） |

ブランチ専用インスタンスは本番クラスタとは別に新設し（8.1）、本番のバックアップ対象に含めない（8.4）。合計ストレージ容量に運用者の設定した上限を適用する（8.3）。

Garage オブジェクトストレージのキー設計:

- 退避: `workspace/<workspace-id>/latest/bundle.git`、`workspace/<workspace-id>/latest/dirty.tar.zst`
- レポート: `reports/<workspace-id>/<run-id>/index.html` および同階層のトレース

### Data Contracts & Integration

- **Blackboard → ワークスペース**: `CLAUDE.md` は ConfigMap として配送し、Session Supervisor がターン開始時に作業ディレクトリへ複写する。共通部分を先、ブランチ固有部分を後に配置する固定順序をスキーマとして扱う（10.5）
- **Session Supervisor → Task Queue**: 利用枠情報は `UsageSnapshot` の配列として提供する。Claude Code のローカル状態に由来するフィールドのみを含め、追加のモデルリクエストを伴わない（7.10）
- **整合性**: 分散トランザクションを用いない。付帯リソースの生成は調停ループの再試行により結果整合とし、失敗時は `Provisioning` に留めて再試行する

## Error Handling

### Error Strategy

調停ループは失敗を状態として表現し、例外で中断しない。回復可能な失敗は指数バックオフで再試行し、回復不能な失敗は `Failed` へ遷移させて通知する。データ損失につながる操作（PVC 削除・データベース削除）は、退避完了の確認を前提条件とする。

### Error Categories and Responses

**要求起因の失敗**: ブランチ不在は指定ベースブランチからの新規作成で回復する（1.5）。同一ブランチの重複要求は既存参照を返す（1.6）。許可されていないチャット発信元はタスクを投入せず拒否応答を返す（12.8 / 14.11）。

**システム起因の失敗**: 払い出し失敗は生成途中のリソースを削除して理由を返す（1.8）。リソース上限到達は払い出しを保留してリソース待ちを通知する（15.6 / 15.11）。認証疎通確認の失敗はワークスペースを利用不可としてマークし通知する（5.8）。マイグレーション失敗も同様に扱う（8.7）。ノード喪失時は再開不能である旨と退避状況を併せて通知する（13.9）。推論バックエンドまたは永続データの障害時は依頼の受付を停止して通知する（18.12 / 18.15）。

**流量制御による停止**: モデル別枠の到達は別モデルへの切り替えで継続する（7.7）。セッション枠・週次枠の到達はディスパッチを停止し通知して復帰を待つ（7.8）。認証エラーは全ワークスペースへの投入を停止する（7.9）。セルフヒーリングは D-3 で有界とし、上限到達時に最終失敗を通知する（9.6）。ターンまたは依頼が D-4 を超えて進捗しない場合は停滞として検知し通知する（6.8 / 6.11）。

**権限違反**: 権限外の Kubernetes リソース操作は RBAC により拒否される（14.9）。既定ブランチおよび本基盤の構成管理リポジトリの既定ブランチへの push は拒否される（14.13）。

### Monitoring

本基盤は観測性基盤を導入しない（Non-Goals）。障害調査は Pod のログと Kubernetes API の直接参照に依存する。運用者への通知経路はチャット連携のみであり、これが停止すると通知手段が失われる。この単一障害点を許容し、チャット送出失敗時は Pod のログへ記録して縮退する。破棄済みワークスペースの事後調査は原理的に行えない。

## Testing Strategy

### Unit Tests

- ブランチ名からリソース名・ホスト名を導出する正規化と衝突回避
- 状態機械の遷移条件（アイドル判定・中断・再開・破棄の可否）
- 利用枠到達の判定（枠種別の識別と、文字列非依存であること）
- 退避スナップショットのキー生成と冪等性
- `CLAUDE.md` 生成における共通部分の内容と順序の同一性

### Integration Tests

- 払い出しから `Ready` までの全付帯リソース生成と、失敗時のロールバック（1.8）
- 中断・再開をまたいだ作業ディレクトリとブランチ専用データベースの保持（13.2 / 13.3 / 8.10）
- 読み書き可能クライアント接続中に Hermes Agent の入力送出が停止し、切断後に再開すること（3.5 / 3.6）
- ワークスペース間の直接通信および他ネームスペースへの到達が遮断されること（14.7 / 14.8）
- 破棄が退避完了を前提とすること、および退避先障害時に中断が行われないこと

### E2E Tests

- チャットからの依頼投入 → ワークスペース払い出し → 実装 → テスト → Pull Request 作成 → 承認 → 統合 → 破棄候補通知
- ブラウザから共有ゲートウェイ経由でセッションへ到達し、読み取り専用から読み書きへ昇格して割り込むこと
- ノード喪失を模した状況からの、退避内容による作業ディレクトリ再構成（16.9）

### Performance / Load

- 払い出し所要時間が D-1 以内であること（事前配置済みイメージ前提）
- `ResourceQuota` の上限に達した状態で払い出しが要求されたとき、保留されリソース待ちが通知されること（15.6）
- ワークスペース 1 個の定常時とテスト実行時の資源使用量の実測（運用者が配分値を決めるための材料）

## Security Considerations

- ワークスペース操作用の ServiceAccount は、ワークスペース専用ネームスペース内のリソース操作権限のみを持つ Role へ束縛する。クラスタ全体の管理権限と他ネームスペースへのアクセス権限を付与しない（14.1 / 14.2）
- Hermes Agent はワークスペース操作にあたり当該 ServiceAccount のみを用い、自身が他用途で保持する権限を用いない（14.3）
- ワークスペース間の直接通信と、他ネームスペースのサービス・Secret への到達を NetworkPolicy で遮断する（14.7 / 14.8）。許可する egress は Git リモート・Anthropic API・ブランチ専用データベース・オブジェクトストレージに限る
- ワークスペースへ払い出す Git 資格情報は、対象リポジトリのみに到達でき、本基盤の構成管理リポジトリへの書き込み権限を持たない（14.12 / 14.14）。push 先は作業対象ブランチに限定し、既定ブランチへの push を拒否する（14.13）
- 秘匿情報は Infisical Operator により実行時に同期し、リポジトリには参照定義のみを置く（14.4 / 14.5）。クラスタ内で発行できる資格情報は配備時に発行し、値はリポジトリにも外部シークレットストアにも置かない
- 認証トークンは Claude Code 以外のプロセスから使用しない（5.9 / 14.4）
- Hermes Agent の管理用インターフェースに認証を設定する（14.10）
- SSH 認証局の秘密鍵は Terminal Gateway 自身のネームスペースに置き、他のワークロードから参照させない。ゲートウェイに与える Secret 権限は認証局の 2 つの Secret に限定し、同ネームスペースおよびワークスペース専用ネームスペースの他の秘匿情報へは到達させない（14.4 / 14.5 / 14.8）。ワークスペース専用ネームスペースへ書き出すのは公開鍵のみで、秘密鍵は複製しない。漏洩時の影響範囲が全ワークスペースに及ぶため、鍵の更新手順を運用手順として定める
- SSH 証明書の principal を対象ワークスペースの識別子に限定し、接続先で principal の一致を必須とする。これによりワークスペース間の越境接続を防ぐ（4.11 / 14.7）。証明書の有効期限を短く保ち、失効の管理を発行時点で完結させる
- Terminal Gateway の API 面は Bearer JWT の検証を自ら行い、前段の forward auth の通過をもって認可済みとみなさない（4.12）。素通し設定は Terminal Gateway のホスト名に限定して適用する

## Performance & Scalability

### 資源配分の責務

ワークスペースへ配分する計算資源の値（同時ワークスペース数、ワークスペースあたりの CPU・メモリ・ディスク、同時実行タスク数、データベースの容量上限）は本設計では決定しない。クラスタの容量見積もりは本 spec の範囲外であり、値は運用者が配備時に設定する。

本設計が定めるのは、上限を設定する機構と、上限に到達したときの振る舞いである。

- ワークスペース専用ネームスペースへ `ResourceQuota` を適用し、Pod 数・合計メモリ・合計 CPU を制限する（15.5）。値は運用者が設定する
- ワークスペース Pod へ CPU・メモリの requests / limits と、作業ディレクトリの容量を適用する（15.9）。値は `WorkspaceTemplate` が保持する
- 上限に達している状態で払い出しが要求された場合、払い出しを保留して要求元へリソース待ちを通知する（15.6）
- ノードのディスク使用量が上限を超える場合、新規の払い出しを拒否する（15.11）
- 同時に実行中のタスク数を運用者の設定した上限以下に保ち、超過分はキューへ保持する（7.1 / 7.2）
- ブランチ専用データベースインスタンスの合計ストレージへ上限を適用し、到達時に新規データベースの作成を拒否する（8.3）

### 決定した値と根拠

| 項目 | 値 | 根拠 | 見直し条件 |
|------|-----|------|-----------|
| D-1 払い出し所要時間の上限 | 180 秒 | 事前配置済みイメージ前提のコールドスタート（スケジュール・起動・作業ディレクトリ初期化・データベース準備・セッション起動）に余裕を持たせた値 | 実測が恒常的に 60 秒を下回る場合は短縮する |
| D-2 アイドル判定 / 保持期間 | 30 分 / 7 日 | 割り込み前提の作業で 30 分の無接続は作業終了と見なせる。保持期間はブランチ作業の中断が週をまたぐ想定 | 中断されたワークスペースの再開率が低い場合に短縮する |
| D-3 セルフヒーリング試行上限 | 3 | 分類の誤りによる無駄な反復を有界にしつつ、環境起因の一過性失敗を吸収できる回数 | 上限到達率が高い場合、分類精度の改善を優先する |
| D-4 停滞判定 | ターン 15 分 / 依頼 2 時間 | ツール実行を含むターンの実測上限を超える値。依頼はセルフヒーリングの反復を含む | 誤検知が頻発する場合に延長する |

### ワークスペースの配置ノード

永続ボリュームが `local-path` によりノードへ固定されるため（C-7）、**配置ノードは払い出し時に決まり、後から変更できない**。配置をスケジューラの判断に委ねると、どのノードへ着地するかを制御できず、以後そのノードに固定される。したがって配置先を明示的に指定する。

`WorkspaceTemplate` の Pod テンプレートが配置先を指す `nodeSelector` を保持し、制御プレーンが生成する StatefulSet へ引き継ぐ。テンプレートを分けることで配置先を選べる形とし、どのノードを配置先とするかは運用者が決める。

配置先ノードが逼迫または障害となった場合の挙動:

- **逼迫時**: 負値 `PriorityClass` によりワークスペース Pod が先に退避対象となる（15.10）。退避された Pod は永続ボリュームがノード固定であるため他ノードへ移動できず、退避は実質的に「そのノードの空きが回復するまで停止」を意味する。13.9 の通知経路で開発者へ可視化する
- **障害時**: 当該ノード上の全ワークスペースが停止し、そのノードへの新規払い出しも受け付けられなくなる。退避済みの作業内容（16.7 以降）からの再構成は他ノード上でも可能だが、自動フェイルオーバーは行わない。ノード障害は 13.9 により再開不可として通知する

### 既存アプリ保護の限界

クラスタに ResourceQuota も LimitRange も存在せず、既存アプリの requests 宣言が実使用を下回る。ワークスペース専用ネームスペースへ `ResourceQuota` を適用しても、スケジューラから見た空きが実態より大きいため既存アプリは保護されない。本設計が採る実効的な保護は、ワークスペース Pod へ負値の `PriorityClass` を割り当てて逼迫時に先に退避させることのみである（15.10）。既存アプリへ requests を追加する変更は本仕様の範囲外とし、既存アプリのワークロード定義は変更しない。
