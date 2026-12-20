# Technical Design Document

## Overview

本設計は、`autonomous-parallel-dev-platform` が払い出したワークスペースへ開発者の手元の VSCode から接続するクライアント拡張機能を定義する。開発者は VSCode を離れることなく、ワークスペースの一覧・払い出し・破棄、作業ディレクトリの編集、Claude Code 実行セッションの閲覧と引き継ぎを行える。

**Users**: 開発者が日常の実装作業で用いる。ブラウザからの必須経路を置き換えるものではなく、統合開発環境を導入済みの開発者が選ぶ任意経路にあたる。

**Impact**: 開発者マシンに拡張機能が 1 つ増える。クラスタ側は Terminal Gateway に API 面・Bearer JWT 検証・SSH 認証局の責務が加わり、Workspace Pod に sshd が加わる。既存 spec の 4.3 / 4.7 / 4.8 の改訂を前提とする。

### Goals

- 開発者が VSCode の外へ出ずに、ワークスペースの払い出しから編集・セッションの引き継ぎ・破棄までを行える状態にする
- ファイルの参照と編集、言語サーバ、デバッガ、タスク実行を VSCode 標準の機能のまま提供する
- 接続元マシンごとの事前登録なしに接続を成立させ、手元のマシンが変わっても準備作業を要さない状態を保つ
- 到達経路を後から差し替え可能にし、私設ネットワークへの依存を段階的に外せる状態にする

### Non-Goals

- ファイル参照・編集・言語サーバ・デバッガ・タスク実行の実装（VSCode 標準の Remote-SSH に委ねる）
- 独自のターミナル描画機構と、独自の読み書き排他機構
- ブラウザからの必須経路の置き換え
- VSCode 以外の統合開発環境への対応
- Terminal Gateway・Workspace Controller・Session Supervisor の内部実装（`autonomous-parallel-dev-platform` が所有する）
- ワークスペース内で開発される個々のアプリケーションに対する支援機能

## Boundary Commitments

### This Spec Owns

- VSCode 拡張機能の全体構成と、その内部の責務分割
- 拡張機能の認証手続き（認可要求の組み立て、トークンの保管と更新、サインアウト時の破棄）
- 開発者マシン上のファイルに対する取り扱い（`~/.ssh/config` の書き込み範囲、鍵と証明書の保管場所と権限）
- 拡張機能から見た Terminal Gateway API の契約（要求と応答の形、失敗時の扱い）
- SSH の到達情報の組み立てと、到達経路の切り替え
- Claude Code 実行セッションの表示と引き継ぎの操作系

### Out of Boundary

- `Workspace` カスタムリソースのスキーマと調停ロジック — `autonomous-parallel-dev-platform` が所有する
- Terminal Gateway・Session Supervisor・Workspace Controller の実装 — 同上。本設計は必要な責務追加を規定するが、実装は当該 spec のタスクに属する
- 既存の forward auth 経路（oauth2-proxy + Kanidm + Traefik Middleware）の構成 — 本設計は Bearer 素通しの設定変更を規定するが、経路そのものの設計は変更しない
- 私設ネットワーク（Subnet Router）の構成 — `autonomous-parallel-dev-platform` の 6.3 が所有する
- ワークスペースの資源配分と容量見積もり

### Allowed Dependencies

- VSCode 拡張機能 API 1.90 以降 — `AuthenticationProvider`、`TreeDataProvider`、`SecretStorage`、`env.asExternalUri`、`window.createTerminal`
- VSCode 標準の Remote-SSH 拡張機能 — 作業ディレクトリへの到達
- OpenSSH クライアント（開発者マシン）と OpenSSH サーバ（Workspace Pod）
- Terminal Gateway が公開する API — 唯一の制御面
- Kanidm — OAuth2 認可サーバ

依存の向きは **types → config → api → services → providers/commands** の一方向とし、逆流を禁じる。`services` は VSCode API のうち副作用を伴うもの（`SecretStorage`、ファイル入出力、端末生成）を扱い、`providers/commands` は VSCode への露出のみを担う。`api` は VSCode API に依存しない。

### Revalidation Triggers

- Terminal Gateway API の要求・応答スキーマの変更
- `Workspace` カスタムリソースの `spec` フィールドの追加・削除（払い出し要求の本文が連動する）
- SSH 証明書の principal 規約の変更
- Session Supervisor の `attach` サブコマンドの引数変更
- 認証方式（認可サーバ、トークンの形式、素通し設定）の変更
- 到達経路の追加（第 3 の経路を設ける場合）

## Architecture

### Existing Architecture Analysis

`autonomous-parallel-dev-platform` は 4 層（Agent Layer / Control Plane / Access Layer / Workspace Runtime）に分かれ、Access Layer は Control Plane を経由せずワークスペースへ直接到達する。制御プレーンの停止が既存ワークスペースへの接続を妨げない性質（19.8）を保つため、本設計もこの向きを崩さない。

実装状態の確認結果:

- Session Supervisor は実装済みで、`tmux list-clients -F '#{client_readonly}'` を接続クライアント一覧の唯一の情報源としている。HTTP 面は `GET /output` / `POST /input` / `GET /clients` / `GET /turn` / `GET /browser-verification`
- Session Supervisor のバイナリは `attach` サブコマンドを持ち、`--takeover` の有無で読み取り専用と読み書きを切り替える。実体は `tmux attach-session -t <session> [-r]`
- Terminal Gateway は未実装。Deployment テンプレートのみが存在する
- `Workspace` の `spec` は `repository`・`branch`・`baseBranch`・`templateRef`・`desiredPhase`。`status` は `phase`・`workspaceId`・`urls`・`sessionId`・`lastActivityAt` などを持つ
- 制御プレーンと Session Supervisor は Go 実装

維持すべき制約:

- Access Layer から Control Plane のコンポーネントへ依存しない。Kubernetes API を介した `Workspace` の操作は例外として許容する（本設計が持ち込む改訂）
- `Workspace` の `status` の書き手は Workspace Controller のみ（単一書き手の原則）
- 秘匿情報は Infisical Operator 経由でのみ供給する

### Architecture Pattern & Boundary Map

**Selected pattern**: 既存機能への委譲を最大化した薄いクライアント。拡張機能は VSCode 標準の Remote-SSH と Session Supervisor の既存コマンドを組み合わせる制御役に徹し、ファイル入出力・端末描画・排他制御を自ら実装しない。

```mermaid
graph TB
    subgraph DeveloperMachine
        VSCode[VSCode]
        Ext[Parallel Workspace Client]
        RemoteSSH[Remote SSH Extension]
        SSHConfig[ssh config and key material]
        Browser[Local Browser]
    end
    subgraph ClusterAccess
        Traefik[Traefik with forward auth chain]
        TGW[Terminal Gateway]
        SubRouter[Subnet Router]
    end
    subgraph ControlPlane
        KubeAPI[Kubernetes API]
    end
    subgraph WorkspaceRuntime
        Sshd[Workspace sshd]
        CodeServer[VS Code Server]
        Sup[Session Supervisor]
        Tmux[Terminal Multiplexer]
    end
    Kanidm[Kanidm]

    Ext --> Browser
    Browser --> Kanidm
    Ext --> Traefik
    Traefik --> TGW
    TGW --> KubeAPI
    Ext --> SSHConfig
    Ext --> RemoteSSH
    RemoteSSH --> SubRouter
    SubRouter --> Sshd
    Sshd --> CodeServer
    Sshd --> Sup
    Sup --> Tmux
    VSCode --> Ext
```

**Architecture Integration**:

- **境界の分け方**: 拡張機能は「制御面」と「データ面」を分ける。制御面（一覧・払い出し・破棄・状態取得・証明書発行）は Terminal Gateway への HTTPS のみ、データ面（ファイル編集・セッション表示）は SSH のみを通る。両者は互いに独立し、片方の停止がもう片方を止めない
- **既存パターンの踏襲**: 拡張機能は Access Layer に属するクライアントであり、Control Plane のコンポーネントへ直接依存しない。制御面の要求はすべて Terminal Gateway を経由する
- **新規コンポーネントの根拠**: 拡張機能以外にクラスタ側の新規常駐物を追加しない。Terminal Gateway への責務追加と Workspace Pod への sshd 追加で足りる
- **Steering 準拠**: クラスタ側の変更は `apps/devplatform/` の Helm chart 内に閉じる。秘匿情報（SSH 認証局の秘密鍵）は `InfisicalSecret` で供給する

#### 決定: 拡張機能を開発者マシン側でのみ動作させる

`package.json` の `extensionKind` を `["ui"]` に固定する。

- 拡張機能が書き換える `~/.ssh/config` と保管する鍵・証明書は開発者マシンのものである。リモート側で動作するとこれらの書き込み先が Workspace Pod 内になり、目的を達しない
- 認可コードの受け口となるループバックのリスナも開発者マシン側にある方が単純で、リモート接続の有無で経路が変わらない
- セッション表示の端末は拡張機能が動作する側に生成される。開発者マシン側の端末から `ssh <host> -t supervisor attach` を実行することで、Remote-SSH の接続状態にかかわらず同じ手順でセッションへ到達できる

**Trade-off**: Remote-SSH で接続済みの状態でも、セッション表示のために SSH 接続をもう 1 本張る。接続数は増えるが、動作が接続状態に依存しない利点を優先する。

#### 決定: セッションの読み書き切り替えを再アタッチで行う

多重化ツールには実行時にクライアントの読み取り専用フラグを切り替える手段（`switch-client -r`）が存在する。ただし読み取り専用クライアント自身はキー入力を受け付けないため、外部から対象クライアントを指定して実行する必要があり、Session Supervisor にその中継を新設することになる。

本設計は既存の `attach` サブコマンドの再実行で切り替える。端末を閉じて `--takeover` の有無を変えて開き直すだけで済み、サーバ側に新たな実装を要さない。

**Trade-off**: 切り替えのたびに端末が張り直される。多重化ツールが画面内容を保持するため表示は継続するが、端末のスクロールバック履歴は失われる。

#### 決定: ゲートウェイ経由の到達を SSH-over-WebSocket の中継として実現する

第 2 段階の到達経路は、Terminal Gateway に WebSocket の中継を 1 本設け、拡張機能が同梱する中継プログラムを SSH 設定の `ProxyCommand` に指定する形をとる。

- 中継プログラムは標準入出力と WebSocket を橋渡しするだけで、SSH のプロトコルを解釈しない。認証は制御面と同じ Bearer を用い、SSH 認証（証明書）とは独立に働く
- Terminal Gateway 側も中継の中身を解釈しない。既存の forward auth 経路と同じホスト名・同じポートに相乗りするため、外部公開の設定が増えない
- 私設ネットワーク経由との違いは SSH 設定ブロックの内容に閉じる。拡張機能の操作体系と Workspace Pod 側の構成はどちらの経路でも同一である

**Trade-off**: 第 1 段階では中継プログラムが同梱されるだけで使われない。実装は第 2 段階に属し、本設計は契約と配置のみを確定させる。

### Technology Stack

| Layer | Choice / Version | Role in Feature | Notes |
|-------|------------------|-----------------|-------|
| Frontend / CLI | TypeScript 5.x、VSCode 拡張機能 API 1.90 以降 | 拡張機能本体 | `any` を用いない。VSCode API への依存を `providers` / `commands` / `services` に閉じる |
| Frontend / CLI | VSCode Remote-SSH 拡張機能 | 作業ディレクトリへの到達 | 拡張機能の依存として宣言する。ファイル入出力は一切実装しない |
| Backend / Services | Terminal Gateway（Go、`autonomous-parallel-dev-platform` が実装） | 制御面の唯一の入口。JWT 検証と SSH 認証局を兼ねる | 本設計は責務と契約を規定する。実装は当該 spec の 6.1 / 6.3 |
| Backend / Services | Kanidm（既存）、oauth2-proxy（既存） | OAuth2 認可サーバ、forward auth | public client + PKCE。ループバックのリダイレクトを明示的に許可する必要がある |
| Data / Storage | VSCode SecretStorage、開発者マシンのファイルシステム | トークン・秘密鍵・証明書の保管 | 独自の資格情報保管機構を持たない |
| Infrastructure / Runtime | OpenSSH（サーバ 8.x 以降、クライアント 8.x 以降） | ワークスペースへの到達と証明書認証 | `TrustedUserCAKeys` と `AuthorizedPrincipalsFile` を用いる |

新規の外部依存は追加しない。拡張機能は Node.js 標準ライブラリと VSCode API の範囲で実装する。

## File Structure Plan

### Directory Structure（新規リポジトリ `parallel-workspace-client`）

```
src/
├── types/                      # 依存の最下層。VSCode API を参照しない
│   ├── workspace.ts            # WorkspaceSummary, WorkspacePhase 等
│   ├── session.ts              # TurnState, SessionClient
│   └── errors.ts               # 判別可能な共用体としての失敗表現
├── config/
│   └── settings.ts             # 設定項目の読み出しと検証
├── api/                        # Terminal Gateway クライアント。VSCode API を参照しない
│   ├── client.ts               # 要求の組み立てと応答の検証、失敗の分類
│   └── endpoints.ts            # エンドポイントの定義
├── services/                   # 副作用を伴う処理
│   ├── auth/
│   │   ├── provider.ts         # AuthenticationProvider 実装
│   │   └── pkce.ts             # 検証子と課題値の生成
│   ├── ssh/
│   │   ├── keys.ts             # 鍵ペア生成と証明書の保管、期限前の再発行
│   │   ├── config-block.ts     # ssh config の目印付きブロックの読み書き
│   │   └── config-lock.ts      # 設定ファイル書き換えの排他
│   └── session/
│       └── terminal.ts         # セッション表示端末の生成と破棄
├── providers/
│   └── workspace-tree.ts       # TreeDataProvider
├── commands/                   # コマンド登録。ここだけが UI 文言を持つ
│   └── index.ts
└── extension.ts                # 活性化とコンテナ組み立て
bin/
└── ssh-proxy.js                # ProxyCommand から起動される中継。標準入出力と WebSocket を橋渡しする
```

`bin/ssh-proxy.js` は拡張機能のプロセスとは独立に起動される。VSCode API を参照せず、接続先と Bearer を引数と環境変数から受け取る。

`services` 配下は 1 ディレクトリ 1 関心とし、`api` を介してのみ外部へ出る。`providers` と `commands` は `services` を呼ぶだけで、外部通信を直接行わない。

### Modified Files（`gitops-apps` 側）

- `.kiro/specs/autonomous-parallel-dev-platform/requirements.md` — 4.3 の適用範囲を必須経路へ限定。4.7 に任意経路限定のサーバ側プロセス許容と証明書の要件を追加。4.8 のアイドル判定の情報源に SSH セッションを追加
- `.kiro/specs/autonomous-parallel-dev-platform/design.md` — Terminal Gateway の API Contract に本設計の 5 本を追加し、責務に Bearer JWT 検証と SSH 認証局を追加。Allowed Dependencies の依存規則に但し書きを追加。Workspace Runtime に sshd を追加。Session Supervisor に SSH セッション数の公開を追加。Requirements Traceability の 4.7 / 4.8 の行を更新
- `.kiro/specs/autonomous-parallel-dev-platform/tasks.md` — 6.1 に API と JWT 検証、6.2 に SSH 由来のアイドル情報源、6.3 に sshd・SSH 認証局・証明書発行を追加
- `apps/devplatform/templates/gateway-deployment.yaml` — SSH 認証局の秘密鍵の参照を追加
- `apps/devplatform/templates/infisical-secret.yaml` — SSH 認証局の秘密鍵と公開鍵の同期定義を追加。秘密鍵は Terminal Gateway のネームスペースへ、公開鍵はワークスペース専用ネームスペースへ同期する
- `apps/devplatform/templates/workspacetemplate.yaml` — VS Code Server 分の資源予算を反映
- `apps/devplatform/image/workspace/Dockerfile` — sshd の導入。認証局公開鍵はイメージに含めず、Secret として実行時に Workspace Pod へ供給する
- `apps/oauth2-proxy/` — Terminal Gateway のホスト名に対して Bearer JWT の素通しを有効にする設定

第 2 段階では、上記に加えて Terminal Gateway に `GET /api/ssh/proxy` の中継を実装する。Workspace Pod 側と拡張機能の操作体系に変更は生じない。

## System Flows

### ワークスペースへの接続

```mermaid
sequenceDiagram
    participant Dev as Developer
    participant Ext as Extension
    participant Auth as Kanidm
    participant TGW as Terminal Gateway
    participant Sshd as Workspace sshd

    Dev->>Ext: 接続を要求
    alt 未サインイン
        Ext->>Auth: 認可要求 with PKCE
        Auth-->>Ext: 認可コード
        Ext->>Auth: トークン交換
        Auth-->>Ext: アクセストークン
    end
    Ext->>Ext: 鍵ペアを生成
    Ext->>TGW: 証明書発行要求 with Bearer
    TGW->>TGW: principal にワークスペース識別子を刻む
    TGW-->>Ext: 短命証明書
    Ext->>Ext: ssh config の目印内を更新
    Ext->>Dev: Remote SSH で接続を開始
    Dev->>Sshd: SSH 接続
    Sshd->>Sshd: 認証局署名と principal を検証
    Sshd-->>Dev: 作業ディレクトリ
```

証明書の発行は接続要求のたびに行い、保管済みの証明書が有効期限内であればその再利用に留める。発行が拒否された場合は SSH 接続を開始しない。

### セッションの表示と引き継ぎ

```mermaid
stateDiagram-v2
    [*] --> NotAttached
    NotAttached --> ReadOnly: セッション表示を要求
    ReadOnly --> Writable: 引き継ぎを要求して受理
    ReadOnly --> ReadOnly: 引き継ぎを要求して拒否
    Writable --> ReadOnly: 引き継ぎの解除を要求
    ReadOnly --> NotAttached: 端末を閉じる
    Writable --> NotAttached: 端末を閉じる
```

状態は拡張機能が保持せず、Terminal Gateway から取得した接続クライアント一覧から導出する。引き継ぎの拒否は読み書き可能なクライアントが既に存在する場合に起こり、読み取り専用の接続はそのまま維持される。

## Requirements Traceability

| Requirement | Summary | Components | Interfaces | Flows |
|-------------|---------|------------|------------|-------|
| 1.1–1.10 | 認証とトークンの取り扱い | Authentication Provider, Platform API Client | `vscode.AuthenticationProvider`, `PlatformApiClient` | 接続 |
| 2.1–2.7 | ワークスペースの一覧と状態表示 | Workspace Explorer, Platform API Client | `GET /api/workspaces` | — |
| 3.1–3.8 | ワークスペースの払い出しと破棄 | Workspace Explorer, SSH Connection Manager | `POST /api/workspaces`, `DELETE /api/workspaces/{id}` | — |
| 4.1–4.9 | SSH 証明書の取得と保管 | SSH Connection Manager, SSH Certificate Authority | `POST /api/ssh/certificate` | 接続 |
| 5.1–5.9 | 作業ディレクトリへの接続 | SSH Connection Manager, Workspace SSH Endpoint | `SshConfigBlock` | 接続 |
| 6.1–6.6 | Claude Code セッションの閲覧 | Session Presenter | `supervisor attach` | 表示と引き継ぎ |
| 7.1–7.7 | 操作の引き継ぎ | Session Presenter, Platform API Client | `GET /api/workspaces/{id}/session` | 表示と引き継ぎ |
| 8.1–8.5 | 拡張機能の動作環境 | Extension Host Composition, Settings | `extensionKind`, 設定項目 | — |
| 9.1–9.5 | 到達経路の段階的な切り替え | SSH Connection Manager, Terminal Gateway API Surface, Settings | `SshConfigBlock`, `GET /api/ssh/proxy` | 接続 |
| 10.1–10.6 | 失敗時の振る舞いと診断 | Platform API Client, Diagnostics | `ClientError` | — |
| 11.1–11.4 | 配布 | Extension Host Composition, Settings | `package.json` | — |

全 76 件の受入基準がいずれかのコンポーネントに割り当てられている。

## Components and Interfaces

| Component | Domain/Layer | Intent | Req Coverage | Key Dependencies (P0/P1) | Contracts |
|-----------|--------------|--------|--------------|--------------------------|-----------|
| Authentication Provider | Client / services | サインインとトークンの生存管理 | 1 | Kanidm (P0), SecretStorage (P0) | Service |
| Platform API Client | Client / api | Terminal Gateway への要求の組み立てと失敗の分類 | 1, 2, 3, 4, 7, 10 | Terminal Gateway (P0), Authentication Provider (P0) | Service |
| Workspace Explorer | Client / providers | ワークスペースの一覧表示とライフサイクル操作 | 2, 3 | Platform API Client (P0) | Service, State |
| SSH Connection Manager | Client / services | 鍵と証明書の管理、SSH 設定の生成、接続の開始 | 3, 4, 5, 9 | Platform API Client (P0), Remote-SSH (P0) | Service, State |
| Session Presenter | Client / services | セッション表示端末の生成と引き継ぎ操作 | 6, 7 | SSH Connection Manager (P0), Platform API Client (P0) | Service |
| Extension Host Composition | Client / extension | 活性化・設定・診断の組み立て | 8, 10, 11 | すべて (P0) | Service |
| Terminal Gateway API Surface | Platform / Access Layer | 制御面の唯一の入口 | 1, 2, 3, 4, 7, 9 | Kubernetes API (P0), Session Supervisor (P0) | API |
| SSH Certificate Authority | Platform / Access Layer | 短命証明書の発行 | 4 | Infisical (P0) | API |
| Workspace SSH Endpoint | Platform / Workspace Runtime | 証明書認証による作業ディレクトリへの到達 | 5 | SSH Certificate Authority (P0) | State |

### Client

#### Authentication Provider

| Field | Detail |
|-------|--------|
| Intent | VSCode の認証プロバイダとしてサインインを提供し、トークンの取得・更新・破棄を担う |
| Requirements | 1.1, 1.2, 1.3, 1.4, 1.5, 1.6, 1.7, 1.10 |

**Responsibilities & Constraints**

- 認可コードフローに PKCE を用いる。クライアントシークレットを保持しない（1.2）
- 認可のためのリダイレクト先を `env.asExternalUri` で解決する（1.3）
- 認可コードの受け口は開発者マシンのループバック上の `http://127.0.0.1:8086/oauth2/callback` とする。認可サーバは登録済みのリダイレクト先と完全一致しない要求を拒否するため、ポートとパスは固定値であり、空きポートの動的確保はできない。`localhost` が `::1` へ解決される環境に備え、`http://localhost:8086/oauth2/callback` も同じ受け口として認可サーバ側に登録する
- トークンは `SecretStorage` にのみ保管し、設定・ワークスペース設定・ログへ書き出さない（1.4）
- 有効期限切れは更新で継続し、更新の失敗は保管済みトークンの破棄と再サインインの案内で終える（1.5 / 1.6）
- 独自の資格情報保管機構を実装しない（1.10）

**Dependencies**

- Outbound: Kanidm — 認可と交換（P0）
- External: `vscode.SecretStorage` — トークンの保管（P0）
- External: `vscode.env.asExternalUri` — リダイレクト先の解決（P0）

**Contracts**: Service [x] / API [ ] / Event [ ] / Batch [ ] / State [ ]

##### Service Interface

```typescript
interface PlatformSession {
  readonly accessToken: string;
  readonly expiresAt: string;
  readonly account: { readonly id: string; readonly label: string };
}

type AuthError =
  | { kind: "AuthorizationDenied"; detail: string }
  | { kind: "TokenExchangeFailed"; detail: string }
  | { kind: "RefreshFailed"; detail: string }
  | { kind: "NotConfigured"; missing: ReadonlyArray<string> };

interface PlatformAuthProvider {
  getSession(options: { createIfNone: boolean }): Promise<Result<PlatformSession | undefined, AuthError>>;
  refresh(): Promise<Result<PlatformSession, AuthError>>;
  signOut(): Promise<void>;
}
```

- Preconditions: `getSession` は設定（認可サーバの所在とクライアント識別子）が与えられている場合にのみ成功しうる
- Postconditions: `signOut` の完了後、`SecretStorage` にトークンが残らず、保管済みの秘密鍵と証明書も削除されている（1.7）
- Invariants: `PlatformSession` の内容はログ出力の対象にならない

**Implementation Notes**

- Integration: 認可サーバ側では public client として登録し、PKCE を必須とする。リダイレクト先として `http://localhost:8086/oauth2/callback` と `http://127.0.0.1:8086/oauth2/callback` の 2 つを明示的に許可する。ポート 8086 とパス `/oauth2/callback` は認可サーバ側の登録と拡張機能側の実装で同一でなければならず、設定項目にはしない（利用者の環境ではなくプロトコル上の取り決めであり、11.3 が禁じる環境固有値には当たらない）
- Validation: 認可応答の `state` を検証し、要求と応答の対応を確認する
- Risks: リダイレクトの受け口をループバックのリスナとするか、VSCode の URI ハンドラとするかで、開発者マシンの環境依存性が変わる。ループバックは固定ポート 8086 を他プロセスが使用していると確保に失敗する。URI ハンドラは拡張機能の識別子に依存する。両者を切り替え可能にせず、ループバックを既定として、ポート確保に失敗した場合は 8086 が使用中である旨を案内する

#### Platform API Client

| Field | Detail |
|-------|--------|
| Intent | Terminal Gateway への要求を組み立て、応答を検証し、失敗を判別可能な形へ分類する |
| Requirements | 1.8, 1.9, 2.4, 2.7, 3.2, 3.5, 4.2, 4.6, 7.1, 10.1, 10.2, 10.3 |

**Responsibilities & Constraints**

- すべての要求に取得済みトークンを Bearer として付与する（1.8）
- 認証エラーは一度だけ更新して再試行し、再度拒否された場合はサインインを促す（1.9）
- 到達不能・認証失敗・対象不在・競合を互いに区別できる形で返す（10.1 / 10.2 / 10.3）
- VSCode API に依存しない。通知やログの提示は呼び出し側が行う

**Dependencies**

- Inbound: Workspace Explorer, SSH Connection Manager, Session Presenter — 制御面の要求（P0）
- Outbound: Terminal Gateway — 全要求（P0）
- Outbound: Authentication Provider — トークンの取得と更新（P0）

**Contracts**: Service [x] / API [ ] / Event [ ] / Batch [ ] / State [ ]

##### Service Interface

```typescript
type WorkspacePhase = "Provisioning" | "Ready" | "Suspended" | "Failed" | "Terminating";

interface WorkspaceSummary {
  readonly id: string;
  readonly name: string;
  readonly repository: string;
  readonly branch: string;
  readonly phase: WorkspacePhase;
  readonly sshHost: string | undefined;
  readonly sessionId: string | undefined;
}

interface CreateWorkspaceRequest {
  readonly repository: string;
  readonly branch: string;
  readonly baseBranch?: string;
  readonly templateRef: string;
}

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

interface SessionStatus {
  readonly turnState: TurnState;
  readonly clients: ReadonlyArray<SessionClient>;
}

interface IssuedCertificate {
  readonly certificate: string;
  readonly validUntil: string;
  readonly principal: string;
}

type ClientError =
  | { kind: "Unreachable"; detail: string }
  | { kind: "Unauthorized" }
  | { kind: "NotFound"; resource: string }
  | { kind: "Conflict"; detail: string }
  | { kind: "Rejected"; status: number; detail: string };

interface PlatformApiClient {
  listWorkspaces(): Promise<Result<ReadonlyArray<WorkspaceSummary>, ClientError>>;
  createWorkspace(request: CreateWorkspaceRequest): Promise<Result<WorkspaceSummary, ClientError>>;
  deleteWorkspace(id: string): Promise<Result<void, ClientError>>;
  getSessionStatus(id: string): Promise<Result<SessionStatus, ClientError>>;
  issueCertificate(id: string, publicKey: string): Promise<Result<IssuedCertificate, ClientError>>;
}
```

- Preconditions: 呼び出し時点で有効なトークンを取得できること
- Postconditions: 応答は上記の型に適合することを検証したうえで返す。未知のフィールドは無視する
- Invariants: `ClientError` は網羅的であり、分類できない失敗は `Rejected` へ落とす

**Implementation Notes**

- Integration: `createWorkspace` の要求本文は `Workspace` の `spec` に一致させ、独自スキーマを持たない
- Validation: 応答の検証に失敗した場合は `Rejected` として扱い、内容をログへ記録する
- Risks: 応答スキーマの変更は Revalidation Trigger にあたる

#### Workspace Explorer

| Field | Detail |
|-------|--------|
| Intent | ワークスペースの一覧をサイドバーへ表示し、払い出しと破棄の操作を提供する |
| Requirements | 2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 3.1, 3.2, 3.3, 3.4, 3.5, 3.6, 3.8 |

**Responsibilities & Constraints**

- 未サインインの場合は一覧の代わりにサインインを促す（2.3）
- ビューが可視の間のみ定期更新を行い、不可視の間は行わない（2.5 / 2.6）
- 取得に失敗しても直前の内容を保持し、ビューを空にしない（2.7）
- 破棄は対象の識別子とブランチを示したうえで明示的な確認を求める（3.6）。接続中の場合はその旨を確認時に併せて示す（3.8）

**Dependencies**

- Outbound: Platform API Client — 一覧・払い出し・破棄（P0）
- Outbound: SSH Connection Manager — 破棄完了時の後始末（P1）

**Contracts**: Service [x] / API [ ] / Event [ ] / Batch [ ] / State [x]

##### State Management

- State model: 直近に取得できた `WorkspaceSummary` の配列と、進行中の操作の識別子の集合
- Persistence & consistency: 永続化しない。活性化のたびに取得し直す
- Concurrency strategy: 同一ワークスペースに対する払い出し・破棄の要求は 1 つに制限し、進行中は当該項目の操作を受け付けない

**Implementation Notes**

- Integration: 払い出しは受理をもって操作を返し、完了は定期更新で反映する（3.2 / 3.4）
- Validation: 破棄の確認は取り消し可能な選択として提示し、既定を取り消し側に置く
- Risks: 定期更新の間隔が短いと制御面への負荷が増える。設定で変更可能にし、既定は控えめに置く

#### SSH Connection Manager

| Field | Detail |
|-------|--------|
| Intent | 鍵と証明書を管理し、SSH 設定を生成して Remote-SSH による接続を開始する |
| Requirements | 3.7, 4.1, 4.2, 4.3, 4.4, 4.5, 4.6, 4.7, 4.8, 4.9, 5.1, 5.2, 5.3, 5.4, 5.5, 5.6, 5.7, 5.8, 5.9, 9.1, 9.2, 9.3, 9.5 |

**Responsibilities & Constraints**

- 独自のファイルシステム提供機構を実装せず、ファイルの参照と編集を Remote-SSH に委ねる（5.2）
- ワークスペースごとに鍵ペアを生成し、証明書を発行させる（4.1 / 4.2）
- 秘密鍵と証明書を開発者本人のみが読み書きできる権限で保管する（4.4）
- 有効期限が切れている場合は接続に先立って再発行する（4.5）
- 接続中は残存有効期間を監視し、閾値を下回った時点で再発行して保管済みの証明書を差し替える（4.9）。Remote-SSH による接続の再確立は拡張機能のコマンドを経由しないため、再確立の時点で有効な証明書が置かれている状態を保つ必要がある
- SSH 設定への書き込みを目印で囲まれた区間に限定し、区間外を変更しない（5.3 / 5.4）
- 同一ワークスペースへの繰り返しで内容が重複せず同じ結果へ収束する（5.5）
- 目印を伴わない同名のホスト定義が存在する場合は書き換えず、衝突を提示して中止する（5.6）
- 破棄完了時に当該ワークスペースの設定ブロック・鍵・証明書を削除する（3.7）
- 到達経路の選択に応じて設定ブロックの内容を切り替える（9.1 / 9.2 / 9.3）。私設ネットワーク経由では接続先をワークスペースのホスト名とし、ゲートウェイ経由では `ProxyCommand` に同梱の中継プログラムを指定する
- 証明書の残存有効期間が閾値を下回った時点で再発行し、保管済みの証明書を差し替える（4.9）

**Dependencies**

- Outbound: Platform API Client — 証明書の発行（P0）
- External: OpenSSH クライアント — 鍵の生成と接続（P0）
- External: Remote-SSH 拡張機能 — 接続の実行（P0）

**Contracts**: Service [x] / API [ ] / Event [ ] / Batch [ ] / State [x]

##### Service Interface

```typescript
type SshRoute = "subnet-router" | "gateway-proxy";

interface SshTarget {
  readonly hostAlias: string;
  readonly identityFile: string;
  readonly certificateFile: string;
  readonly route: SshRoute;
  readonly proxyCommand: string | undefined;
}

type SshError =
  | { kind: "ConfigConflict"; hostAlias: string }
  | { kind: "CertificateRejected"; detail: string }
  | { kind: "KeyGenerationFailed"; detail: string }
  | { kind: "RouteUnreachable"; route: SshRoute; detail: string };

interface SshConnectionManager {
  prepare(workspace: WorkspaceSummary): Promise<Result<SshTarget, SshError>>;
  connect(target: SshTarget): Promise<Result<void, SshError>>;
  renewIfExpiring(workspaceId: string): Promise<Result<void, SshError>>;
  forget(workspaceId: string): Promise<void>;
}
```

- Preconditions: `connect` は `prepare` が成功した `SshTarget` に対してのみ呼ばれる
- Postconditions: `prepare` の完了後、SSH 設定の目印区間に当該ホストの定義が 1 つだけ存在する
- Postconditions: `renewIfExpiring` の完了後、保管済みの証明書の残存有効期間が閾値を上回っている
- Invariants: 目印の外にある行は `prepare` の前後で一致する

##### State Management

- State model: 開発者マシン上の `~/.ssh/config` の目印区間と、鍵・証明書のファイル群
- Persistence & consistency: 目印区間はワークスペース識別子ごとの定義の集合として、毎回全体を書き直す。区間の書き換えは一時ファイルへ書いてから置き換える
- Concurrency strategy: 書き換えの全体をロックファイルの排他作成（`O_EXCL`）で囲む。複数の VSCode ウィンドウがそれぞれ拡張機能を動かすため、プロセス内の直列化では足りない。ロックを取得できない場合は一定時間待機し、取得できないまま期限に達した場合は書き換えずに中止する。読み出し・加工・書き込みはロックの内側で完結させる（5.9）

**Implementation Notes**

- Integration: 到達経路の切り替えは設定ブロックの内容のみに影響し、操作の見え方を変えない（9.4）
- Validation: 目印の開始と終了が対で存在しない場合は破損とみなし、書き換えずに提示する
- Risks: 開発者の私物ファイルを扱うため、区間外を壊した時点で信頼を失う。書き換えは常に区間の全置換とし、部分的な行編集を行わない
- Risks: 異常終了したプロセスがロックを残しうる。ロックファイルには取得時刻を記録し、一定時間を超えて古いものは無効とみなす

#### Session Presenter

| Field | Detail |
|-------|--------|
| Intent | Claude Code 実行セッションを端末に表示し、引き継ぎの要求と解除を提供する |
| Requirements | 6.1, 6.2, 6.3, 6.4, 6.5, 6.6, 7.1, 7.2, 7.3, 7.4, 7.5, 7.6, 7.7 |

**Responsibilities & Constraints**

- 端末を 1 つ生成し、SSH 越しに Session Supervisor の `attach` サブコマンドを実行する（6.1）
- 独自のターミナル描画機構を持たない（6.2）
- 端末の名称を開発者自身のシェルと区別可能にする（6.3）
- 引き継ぎは `--takeover` を付けた再アタッチとして行う（7.2）。解除は付けない再アタッチ（7.4）
- 状態は Terminal Gateway から取得した接続クライアント一覧から導出し、拡張機能側で保持しない（7.6）
- 端末が開かれていない間は引き継ぎ要求を受け付けない（7.7）
- 端末を閉じても実行セッション自体を終了させない（6.6）

**Dependencies**

- Outbound: SSH Connection Manager — 接続先の解決（P0）
- Outbound: Platform API Client — ターン状態と接続クライアント一覧（P0）
- External: `vscode.window.createTerminal` — 端末の生成（P0）

**Contracts**: Service [x] / API [ ] / Event [ ] / Batch [ ] / State [ ]

##### Service Interface

```typescript
type AttachMode = "read-only" | "writable";

type SessionError =
  | { kind: "NotAttached" }
  | { kind: "HandoverRejected"; holder: string }
  | { kind: "SessionUnavailable"; detail: string };

interface SessionPresenter {
  open(workspace: WorkspaceSummary): Promise<Result<void, SessionError>>;
  setMode(workspaceId: string, mode: AttachMode): Promise<Result<void, SessionError>>;
  close(workspaceId: string): Promise<void>;
}
```

- Preconditions: `setMode` は `open` 済みのワークスペースに対してのみ受け付ける（7.7）
- Postconditions: `setMode` の完了後、接続クライアント一覧における当該クライアントの読み書き可否が要求と一致する
- Invariants: 拡張機能は読み書きの排他を自ら判定しない。判定の根拠は常に取得した一覧である（6.5 / 7.6）

**Implementation Notes**

- Integration: 引き継ぎの可否は再アタッチの結果として現れる。読み書き可能なクライアントが既に存在する場合、多重化ツールは読み書きでの接続を許すため、拡張機能は再アタッチ前に一覧を確認し、既に保持者が存在する場合は要求を送らず拒否として提示する（7.3）
- Validation: ステータス表示はターン状態と保持者の有無を併記し、いずれも取得できない場合は不明として示す
- Risks: 再アタッチにより端末のスクロールバック履歴が失われる。多重化ツールが画面内容を保持するため直近の表示は継続するが、それ以前の履歴は端末側に残らない

#### Extension Host Composition

| Field | Detail |
|-------|--------|
| Intent | 活性化・設定・診断の組み立てと、VSCode への露出 |
| Requirements | 8.1, 8.2, 8.3, 8.4, 8.5, 10.4, 10.5, 10.6, 11.1, 11.2, 11.3, 11.4 |

**Responsibilities & Constraints**

- `extensionKind` を `["ui"]` とし、開発者マシン側でのみ動作する（8.1 / 8.2）
- 接続先・到達経路・タイムアウト・更新間隔を設定項目として公開し、実装へ環境固有の値を埋め込まない（8.3 / 11.2 / 11.3）
- 設定が不足している場合は不足項目を提示する（8.5）
- 診断のための出力チャネルを提供し、トークン・秘密鍵・証明書の内容を含めない（10.4 / 10.5）
- 同一の失敗の繰り返しに対して通知を繰り返さない（10.6）

**Contracts**: Service [x] / API [ ] / Event [ ] / Batch [ ] / State [ ]

**Implementation Notes**

- Integration: Remote-SSH 拡張機能への依存を `extensionDependencies` として宣言する
- Validation: 設定値は活性化時に検証し、不正な値は既定へ落とさず提示する
- Risks: `extensionKind` を `["ui"]` に固定するため、Remote-SSH で接続済みでもセッション表示のために SSH 接続をもう 1 本張る

### Platform（`autonomous-parallel-dev-platform` へ委ねる責務追加）

#### Terminal Gateway API Surface

| Field | Detail |
|-------|--------|
| Intent | 拡張機能に対する制御面の唯一の入口として、ワークスペースの操作とセッション状態を提供する |
| Requirements | 1.8, 2.1, 2.4, 3.1, 3.2, 3.6, 7.1, 9.3 |

**Responsibilities & Constraints**

- Bearer JWT を検証し、検証を通らない要求を拒否する。前段の forward auth はブラウザ経路のためのものであり、本 API 面の認可判断は Gateway 自身が行う
- ワークスペースの一覧・払い出し・破棄を Kubernetes API を介して行う。Control Plane のコンポーネントへは依存しない
- セッション状態は Session Supervisor から取得して中継する。独自に判定しない

**Dependencies**

- Inbound: Parallel Workspace Client — 制御面の全要求（P0）
- Outbound: Kubernetes API — `Workspace` の読み書き（P0）
- Outbound: Session Supervisor — ターン状態と接続クライアント一覧（P0）

**Contracts**: Service [ ] / API [x] / Event [ ] / Batch [ ] / State [ ]

##### API Contract

| Method | Endpoint | Request | Response | Errors |
|--------|----------|---------|----------|--------|
| GET | `/api/workspaces` | — | `WorkspaceSummary[]` | 401, 502 |
| POST | `/api/workspaces` | `CreateWorkspaceRequest` | `WorkspaceSummary` | 400, 401, 409, 502 |
| DELETE | `/api/workspaces/{id}` | — | 204 | 401, 404, 502 |
| GET | `/api/workspaces/{id}/session` | — | `SessionStatus` | 401, 404, 502 |
| POST | `/api/ssh/certificate` | `{ workspaceId, publicKey }` | `IssuedCertificate` | 400, 401, 404, 502 |
| GET | `/api/ssh/proxy` | `workspaceId`、WebSocket アップグレード | 双方向ストリーム | 400, 401, 404, 502 |

- すべての要求は `Authorization: Bearer` を要する。既存のブラウザ経路（`/`, `/ws`, `/handover`）は変更しない
- `409` は同一ブランチのワークスペースが既に存在する場合に返す
- `POST /api/workspaces` の本文は `Workspace` の `spec` に対応する
- `GET /api/ssh/proxy` は WebSocket へアップグレードし、対象ワークスペースの SSH 受け口へ双方向のバイト列を中継する。中継の中身を解釈しない。この経路は第 2 段階でのみ用いる

**Implementation Notes**

- Integration: forward auth の前段で Bearer JWT を素通しさせる設定を、Terminal Gateway のホスト名に限定して適用する。トークンの `aud` は認可サーバ側のクライアント識別子と整合させる。不正・欠落トークンに対してはログイン画面への誘導ではなく拒否を返す設定とする
- Validation: `POST /api/workspaces` の本文は `Workspace` の検証規則に委ね、Gateway 側で独自の制約を重ねない
- Risks: 本 API 面の追加により、Terminal Gateway の停止時に制御面が失われる。既に確立した SSH 接続は影響を受けない。Gateway はステートレスであることを保ち、複数レプリカ化を運用上の選択肢として残す

#### SSH Certificate Authority

| Field | Detail |
|-------|--------|
| Intent | 対象ワークスペースに限定された短命の SSH 証明書を発行する |
| Requirements | 4.2, 4.3, 4.5, 4.6 |

**Responsibilities & Constraints**

- 証明書の principal に対象ワークスペースの識別子を刻み、他ワークスペースへの接続に使えない状態にする（4.3）
- 有効期限を短く設定し、失効の管理を発行時点で完結させる
- 認証局の秘密鍵は Infisical 経由でのみ供給し、Terminal Gateway 以外のワークロードから参照させない
- 要求者が当該ワークスペースへアクセスしてよいことを、Bearer JWT の主体で判断する

**Contracts**: Service [ ] / API [x] / Event [ ] / Batch [ ] / State [ ]

**Implementation Notes**

- Integration: 発行は `POST /api/ssh/certificate` として Terminal Gateway の API 面に含める
- Validation: 要求の `workspaceId` が実在し、要求者がアクセス可能であることを確認してから署名する
- Risks: 認証局の秘密鍵が漏洩すると全ワークスペースへ接続できる。鍵の更新手順を運用手順として定め、証明書の有効期限を短く保つ

#### Workspace SSH Endpoint

| Field | Detail |
|-------|--------|
| Intent | 証明書認証によって作業ディレクトリと実行セッションへの到達を提供する |
| Requirements | 5.1, 5.7, 6.1 |

**Responsibilities & Constraints**

- 認証局の公開鍵のみを信頼し、パスワード認証と通常の公開鍵認証を無効にする
- 証明書の principal と当該ワークスペースの識別子が一致する場合にのみ接続を許可する
- VS Code Server の導入を許容する。これは接続中のみ存在するプロセスであり、常駐物ではない

**Contracts**: Service [ ] / API [ ] / Event [ ] / Batch [ ] / State [x]

##### State Management

- State model: 認証局の公開鍵と、許可する principal の定義。いずれもワークスペース起動時に確定し、実行中に変化しない
- Persistence & consistency: 認証局の公開鍵はワークスペース用ベースイメージに含める。principal の定義は払い出し時に確定する
- Concurrency strategy: 複数の SSH 接続を許容する。実行セッションへの同時アタッチの扱いは多重化ツールに委ねる

**Implementation Notes**

- Integration: VS Code Server が作業ディレクトリ配下へ置くファイルを Evacuation Agent の収集対象から除外する。除外しない場合、ターン完了ごとの退避量が大きく膨らむ
- Validation: あるワークスペースの証明書で別のワークスペースへ接続できないことを、回帰試験の必須項目とする
- Risks: sshd の追加により Workspace Pod の攻撃面が広がる。到達は私設ネットワークまたは Terminal Gateway の中継に限られ、いずれも認証済みの経路である

#### Session Supervisor（既存コンポーネントへの追加）

| Field | Detail |
|-------|--------|
| Intent | SSH 接続の存在をアイドル判定の情報源として公開する |
| Requirements | 5.7 |

**Responsibilities & Constraints**

- SSH セッション数を既存の状態公開へ加える。Workspace Controller が調停ループで取得する
- 依存の向きは Control Plane から Workspace Runtime への一方向を保つ。Session Supervisor から `Workspace` の `status` を書かない

**Implementation Notes**

- Integration: 既存 spec の 4.8 と Requirements Traceability に Session Supervisor を追加する改訂を伴う
- Risks: この追加なしに私設ネットワーク経由で編集していると、接続中にもかかわらず中断が起こりうる

## Data Models

### Domain Model

本設計は永続的なドメインデータを持たない。拡張機能が扱う状態は以下の 3 種で、いずれも権威は他所にある。

- **ワークスペースの状態** — 権威は `Workspace` カスタムリソース。拡張機能は取得した内容を表示用に保持するのみで、書き戻さない
- **セッションの読み書き状態** — 権威は多重化ツールの接続クライアント一覧。拡張機能は保持しない
- **資格情報** — トークンは `SecretStorage`、秘密鍵と証明書は開発者マシンのファイルシステム。いずれもワークスペース識別子ごとに独立し、相互に参照しない

### Data Contracts & Integration

- `CreateWorkspaceRequest` は `Workspace` の `spec` に一致させる。`spec` へのフィールド追加は Revalidation Trigger にあたる
- `SessionStatus` は Session Supervisor の `GET /clients` と `GET /turn` を Terminal Gateway が束ねたもの。`SessionClient.writable` は多重化ツールの読み取り専用フラグの否定である
- `IssuedCertificate.principal` は対象ワークスペースの識別子と一致する。一致しない証明書は接続先で拒否される

## Error Handling

### Error Strategy

拡張機能は失敗を判別可能な共用体として表現し、例外で制御を飛ばさない。失敗の提示は呼び出し側のコマンドが担い、`api` と `services` は分類のみを返す。回復可能な失敗（トークンの期限切れ、証明書の期限切れ）は 1 回だけ自動で回復を試み、それ以上は繰り返さない。

### Error Categories and Responses

**認証起因の失敗**: トークンの期限切れは更新して再試行する（1.5 / 1.9）。更新の失敗は保管済みトークンを破棄して再サインインを促す（1.6）。設定不足は不足項目を列挙して提示する（8.5）。

**到達起因の失敗**: 制御面へ到達できない場合は、認証失敗と区別できる形で提示する（10.2）。SSH 接続の失敗はどの到達経路で失敗したかを併せて示す（5.8 / 9.5）。

**対象起因の失敗**: 対象のワークスペースが存在しない場合は一覧から取り除いて提示する（10.3）。同一ブランチの重複による払い出しの拒否は、既存のワークスペースを示して提示する。

**開発者マシンの状態起因の失敗**: SSH 設定に目印を伴わない同名ホスト定義がある場合は書き換えずに中止する（5.6）。目印の対応が壊れている場合も同様に扱う。鍵の生成に失敗した場合は接続を開始しない。

**引き継ぎの拒否**: 読み書き可能なクライアントが既に存在する場合、要求を送らずに拒否として提示し、読み取り専用の接続を維持する（7.3）。

### Monitoring

拡張機能は出力チャネルへ診断情報を記録する。記録対象は操作の開始と終了、失敗の分類と理由であり、トークン・秘密鍵・証明書の内容を含めない（10.5）。同一の失敗が繰り返される場合、通知は初回のみとし、以降は出力チャネルへの記録に留める（10.6）。

クラスタ側の観測性は既存 spec の Non-Goals に従い、本設計でも導入しない。

## Testing Strategy

### Unit Tests

- SSH 設定の目印区間の書き換え — 区間外の完全一致保存、繰り返し実行時の収束、目印の対応が壊れた入力の検出（5.3 / 5.4 / 5.5）
- 目印を伴わない同名ホスト定義が存在する入力に対する中止（5.6）
- 応答の検証と `ClientError` への分類 — 到達不能・認証失敗・不在・競合の識別（10.1 / 10.2 / 10.3）
- PKCE の検証子と課題値の生成、および `state` の照合（1.2）
- 証明書の有効期限判定と、期限切れ前の再発行の要否（4.5 / 4.9）
- ロックを保持したまま停止した痕跡に対する、古いロックの無効化判定（5.9）

### Integration Tests

- サインインからワークスペース一覧の取得まで — 期限切れトークンでの自動更新と、更新失敗時の再サインイン誘導（1.5 / 1.6 / 1.9）
- 接続の準備 — 鍵生成・証明書発行・SSH 設定の書き込みが一連で成立し、失敗時に中間状態を残さないこと（4.1 / 4.2 / 5.1）
- 破棄の完了に伴う設定ブロック・鍵・証明書の削除（3.7）
- 引き継ぎの拒否 — 読み書き可能なクライアントが既に存在する状態での要求（7.3）
- ビューの可視・不可視に応じた定期更新の開始と停止（2.5 / 2.6）
- 2 つのプロセスが同時に SSH 設定を書き換えたとき、双方のブロックが残ること（5.9）

### E2E Tests

- 払い出し → 接続 → 編集 → セッション表示 → 引き継ぎ → 解除 → 破棄の通し
- 引き継ぎ中に常駐エージェントの入力送出が停止し、解除後に再開すること（既存 spec 3.5 / 3.6 との整合確認）
- 到達経路を切り替えた際に、操作の見え方が変わらないこと（9.4）

### Security Regression

- **越境の拒否** — あるワークスペースの証明書で別のワークスペースへ SSH できないこと。principal の検証が緩むと全ワークスペースが相互に開くため、最優先の回帰項目とする
- Bearer JWT の期限切れ・別発行者・署名改竄がいずれも拒否されること
- Bearer 素通しの設定が Terminal Gateway のホスト名の外へ及ばないこと

## Security Considerations

- SSH 証明書の principal を対象ワークスペースの識別子に限定し、接続先で principal の一致を必須とする。証明書の有効期限を短く保ち、失効の管理を発行時点で完結させる
- SSH 認証局の秘密鍵は Infisical 経由でのみ Terminal Gateway へ供給する。他のワークロードから参照させない。漏洩時の影響範囲が全ワークスペースに及ぶため、鍵の更新手順を運用手順として定める
- Terminal Gateway の API 面は Bearer JWT の検証を自ら行う。前段の forward auth の通過をもって認可済みとみなさない
- Bearer の素通し設定は Terminal Gateway のホスト名に限定して適用する。適用範囲が広がると他サービスまで JWT で通過可能になる
- 拡張機能はトークン・秘密鍵・証明書をログ・通知・設定ファイルへ出力しない。トークンは `SecretStorage` にのみ保管し、秘密鍵と証明書は開発者本人のみが読み書きできる権限で保管する
- サインアウト時にトークン・秘密鍵・証明書をすべて削除する
- 開発者マシンの `~/.ssh/config` は拡張機能の所有物ではない。書き込みを目印で囲まれた区間に限定し、区間外を変更しない
- 実行セッションの読み取り専用は多重化ツールの利便性機能であり、アクセス制御ではない。ワークスペースへ SSH できる主体は実行セッションへ読み書きでアタッチできる。これは既存 spec の 3.5 が想定する「開発者による引き継ぎ」と同じ状態であり、常駐エージェントは接続クライアント一覧を見て退く。権限分離は SSH 到達の可否によって行われる

## Performance & Scalability

- 制御面の定期更新はビューが可視の間に限る。既定の間隔は控えめに置き、設定で変更可能にする
- 証明書の発行は接続の準備時のみに行い、有効期限内は再利用する
- VS Code Server の導入分（永続ボリューム容量とメモリ）を `WorkspaceTemplate` の予算へ計上する。実所要量は実測して既定値へ反映する
- Terminal Gateway への負荷は、接続中の開発者数 × 更新間隔に比例する。ワークスペース数には比例しない
