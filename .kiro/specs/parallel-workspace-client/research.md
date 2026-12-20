# Research & Design Decisions

## Summary

- **Feature**: `parallel-workspace-client`
- **Discovery Scope**: Complex Integration（既存 spec `autonomous-parallel-dev-platform` の Access Layer へ接続する新規クライアント成果物であり、既存 spec 側の要求改訂を伴う）
- **Key Findings**:
  - Session Supervisor は実装済みで、`tmux list-clients -F '#{client_readonly}'` を接続クライアント一覧の唯一の情報源としている。SSH 経由でアタッチしたクライアントも同じ一覧に現れるため、読み書きの排他は接続経路によらず成立する
  - Session Supervisor のバイナリには `attach` サブコマンドが既に存在し、`--takeover` の有無で読み取り専用と読み書きを切り替える。クライアント側に必要なセッション操作はこのコマンドの実行のみで、新たなサーバ側実装を要さない
  - Terminal Gateway は未実装（tasks 6.1）であり、本仕様が求める API・Bearer JWT 検証・SSH CA の責務は後付けの改修ではなく初回実装へ織り込める
  - Remote-SSH は接続先へ VS Code Server を導入する。これは既存 spec の 4.3（ワークスペースごとに常駐する編集用サーバプロセスを配置しない）に抵触するため、4.3 の適用範囲を必須経路へ限定する改訂が前提となる

## Research Log

### 既存プラットフォーム実装の実物確認

- **Context**: 本仕様はクライアント側だけで完結せず、Terminal Gateway と Session Supervisor の実装状態に依存する。設計を仮定の上に置かないために実物を確認した
- **Sources Consulted**: `apps/devplatform/supervisor/internal/session/tmux.go`、`apps/devplatform/supervisor/internal/session/http.go`、`apps/devplatform/supervisor/cmd/supervisor/main.go`、`apps/devplatform/templates/crd-workspace.yaml`、`apps/devplatform/templates/gateway-deployment.yaml`、`.kiro/specs/autonomous-parallel-dev-platform/tasks.md`
- **Findings**:
  - `tmux.go` の `clientFormat` は `#{client_name}|#{client_readonly}|#{client_created}` で、`ListClients` が `tmux list-clients` の出力をそのまま `SessionClient` へ写している。`Writable` は `client_readonly` が `0` であることと同値
  - `Tmux.Attach(readOnly bool)` は `tmux attach-session -t <session>` を実行し、読み取り専用のとき `-r` を付ける。`cmd/supervisor/main.go` の `attach` サブコマンドが `--takeover` フラグでこれを切り替える
  - Session Supervisor の HTTP 面は `GET /output` / `POST /input` / `GET /clients` / `GET /turn` / `GET /browser-verification` の 5 本
  - `Workspace` カスタムリソースの `spec` は `repository`（必須）・`branch`（必須）・`baseBranch`（任意）・`templateRef`（必須）・`desiredPhase`（`Ready` / `Suspended`）。`status` は `phase` / `workspaceId` / `urls` / `sessionId` / `lastActivityAt` などを持ち、Workspace Controller のみが書き込む
  - 制御プレーンと Session Supervisor はいずれも Go で実装されている。Terminal Gateway の Deployment テンプレートは存在するが実装は存在しない
  - `apps/tailscale-operator/` は未作成。任意経路（既存 spec の研究資料でいう経路 B）は宣言も実装もされていない
- **Implications**:
  - セッションの読み書き排他はクライアント側で再実装しない。拡張機能は `supervisor attach` を実行するだけでよく、`--takeover` の有無が引き継ぎ操作そのものになる
  - 拡張機能が必要とする情報（ターン状態・接続クライアント一覧）は Session Supervisor が既に公開している。Terminal Gateway はこれをワークスペース単位で束ねて外部へ出す役割に留まる
  - `POST /api/workspaces` の要求本文は `Workspace` の `spec` に一致させられる。独自のスキーマを定義しない

### 実行セッションへの到達経路と排他の成立条件

- **Context**: SSH でシェルを得た開発者が実行セッションへ直接アタッチできる場合、Hermes Agent の排他判定が壊れるのではないかという懸念があった
- **Sources Consulted**: `apps/devplatform/supervisor/internal/session/tmux.go`、既存 spec `design.md` の Session Supervisor 節、既存 spec `requirements.md` の 3.1–3.8
- **Findings**:
  - 排他の情報源は多重化ツールの接続クライアント一覧であり、アタッチの経路を問わない。SSH シェルから直接アタッチしたクライアントも一覧に現れ、読み書き可能であればそのとおりに現れる
  - 3.5 は「読み書き可能な開発者クライアントが接続している間、Hermes Agent は入力送出を停止する」であり、経路を条件にしていない
  - 3.3（既定で読み取り専用）はクライアントの接続手続きに対する要求であり、開発者が自らの意思で読み書きアタッチすることを禁じるものではない
- **Implications**:
  - SSH 経由のアタッチを遮蔽する機構（多重化ツールのソケットを別 UID で隔離する等）は不要。当初検討したが、守るべき要求が何も壊れていないため採用しない
  - 拡張機能はセッション表示のために独自のターミナルを持たず、VSCode 標準のターミナルで SSH 越しに `supervisor attach` を実行する。開発者から見えるターミナルは VSCode 標準の 1 種類に統一される

### Remote-SSH がワークスペースへ持ち込むもの

- **Context**: 既存 spec の 4.3 がワークスペースごとの常駐編集用サーバを禁じている。Remote-SSH の採用可否がこの条項に依存する
- **Sources Consulted**: 既存 spec `requirements.md` の 4.1–4.9、`design.md` の Terminal Gateway 節
- **Findings**:
  - Remote-SSH は接続時に接続先へ VS Code Server を導入し、接続中はそのプロセスが動作する。加えて接続先に SSH サーバが必要になる
  - 4.7 の例外は「この経路に限りクライアント側への導入を要してよい」と書かれており、サーバ側のプロセス追加を免除していない
  - 4.3 の設計意図は Terminal Gateway 節の記述から読み取れるとおり「必須経路の常駐物をワークスペース数に比例させない」ことにある
- **Implications**:
  - 4.3 の適用範囲を必須経路へ限定し、4.7 に任意経路限定の例外を明記する改訂が必要になる。この改訂なしに Remote-SSH は採用できない
  - VS Code Server の導入分の資源（永続ボリューム容量とメモリ）を `WorkspaceTemplate` の予算へ計上する必要がある
  - VS Code Server は作業ディレクトリ配下に相当量のファイルを置く。Evacuation Agent の未追跡ファイル収集に入るとターンごとに退避量が膨らむため、収集対象からの除外が必要になる

### アイドル判定の情報源

- **Context**: 4.8 は接続中のワークスペースをアイドルとみなさないことを求める。既存設計はこの情報源を Terminal Gateway の接続・切断通知に置いている
- **Sources Consulted**: 既存 spec `design.md` の Requirements Traceability（4.8 の行）、Terminal Gateway 節、`crd-workspace.yaml` の `status.lastActivityAt`
- **Findings**:
  - 4.8 の担当は Workspace Controller と Terminal Gateway で、`status.lastActivityAt` が判定基準
  - 私設ネットワーク経由の SSH は Terminal Gateway を経由しないため、この経路での接続は `lastActivityAt` を更新しない
- **Implications**:
  - SSH で編集している最中に中断が起きうる。Session Supervisor が SSH セッション数を公開し、Workspace Controller が調停ループで取得する形にすれば、依存の向き（Control Plane → Workspace Runtime）を保ったまま解決できる
  - 既存 spec の 4.8 と Requirements Traceability に Session Supervisor を加える改訂が必要になる

### 外部依存の検証

- **Context**: 認証方式・SSH 証明書・拡張機能の動作場所・多重化ツールの読み書き切り替えは、いずれも設計の骨格を決める。仮定のまま設計へ持ち込まないために公式ドキュメントで確認した
- **Sources Consulted**: oauth2-proxy 設定リファレンス、Kanidm の OAuth2 統合ドキュメントと Supported Features、VS Code の Remote Extensions 資料、OpenSSH の証明書運用資料、tmux のマニュアル
- **Findings**:
  - oauth2-proxy の Bearer JWT 素通しは成立する。ただしトークンの `aud` が対象クライアントの識別子、または追加発行者として登録した発行者と対応する audience に一致する必要がある。加えて、不正・欠落トークンに対する既定の挙動はログイン画面への誘導であり、API 用途では拒否を返す設定へ変更する必要がある
  - Kanidm は public client を作成でき、public client では PKCE が必須で無効化できない。ループバックのリダイレクトは明示的な有効化を要する
  - Kanidm はデバイス認可フロー（RFC 8628）に対応していない。要望として登録されているが未実装
  - `extensionKind` に配列を与えた場合、実行場所は環境側の解決規則で決まる。リモート接続時、拡張機能をリモート側で動かすとファイル入出力の対象がリモートのファイルシステムになる
  - `env.asExternalUri` はリモート接続時にループバックのポートを転送し、ローカルのブラウザから到達可能な URI へ変換する
  - OpenSSH の証明書認証は成立する。接続先で認証局の公開鍵を信頼し、principal とログイン可能なアカウントの対応を定義する。証明書は有効期限と principal を刻んで発行する。クライアント側は鍵と証明書のファイルを併記するか、命名規約に従って証明書の指定を省略できる
  - 多重化ツールには実行時に読み取り専用フラグを切り替える手段が存在する。ただし読み取り専用クライアント自身はキー入力を受け付けないため、切り替えは外部から対象クライアントを指定して実行する必要がある
  - 多重化ツールの読み取り専用はアクセス制御ではなく利便性のための機能である旨がマニュアルに明記されている
- **Implications**:
  - 認証はデバイス認可フローを選べない。認可コードフローと PKCE の一択になる
  - 拡張機能をリモート側で動作させると `~/.ssh/config` の書き込み先が接続先のファイルシステムになり目的を達しない。動作場所を開発者マシン側へ固定する
  - 読み書きの切り替えは実行時トグルでも実現しうるが、Session Supervisor に外部からの中継を新設する必要がある。既存の `attach` サブコマンドの再実行で足りるため、新設しない
  - 読み取り専用がアクセス制御でない以上、権限分離は SSH 到達の可否で行う。この性質を Security Considerations に明記する

## Architecture Pattern Evaluation

| Option | Description | Strengths | Risks / Limitations | Notes |
|--------|-------------|-----------|---------------------|-------|
| Remote-SSH への委譲（採用） | ファイル参照・編集・言語サーバ・デバッガ・タスク実行を VSCode 標準の Remote-SSH に任せ、拡張機能は Remote-SSH で扱えない事柄に絞る | 実装量が最小。開発者の既存の操作感がそのまま保たれる。VSCode の更新に追従する保守が発生しない | 接続先に SSH サーバと VS Code Server が必要になり、4.3 の改訂を要する | 「使い慣れたインターフェース」という要求の核が言語サーバとデバッガである以上、これを満たせる唯一の選択肢 |
| `FileSystemProvider` の自作 | 拡張機能が Terminal Gateway 経由でファイルを読み書きする独自のファイルシステムを実装する | 接続先に SSH サーバも VS Code Server も不要。認証が Terminal Gateway の 1 系統に統一される | 拡張機能がクライアント側で動くため言語サーバがワークスペースのコードを解決できず、デバッガもタスク実行も成立しない。実装量が数倍 | 目的である開発体験の改善と逆行するため不採用 |
| VS Code Server の常駐配置 | ワークスペースごとにブラウザから使える編集用サーバを常駐させる | ブラウザだけで編集できる。クライアント側の導入が不要 | 4.3 に正面から抵触する。ワークスペース数に比例して常駐物が増える | 既存 spec が明示的に排除している形態のため検討対象外 |
| 独自ターミナル（Webview と端末エミュレータ） | セッション表示を拡張機能の Webview 内に描画し、引き継ぎ操作を同じ面に置く | 引き継ぎ状態と端末表示を 1 つの画面にまとめられる | 端末の描画・フォント・キーバインド・コピー貼り付け・アクセシビリティを自前で維持し続ける必要がある。VSCode 標準の挙動から乖離する | 「使い慣れたインターフェース」という要求に反するため不採用 |

## Design Decisions

### Decision: `ファイル編集を VSCode 標準の Remote-SSH へ委ね、独自のファイルシステムを実装しない`

- **Context**: 開発者は VSCode を離れずに作業したい。その中身は補完・定義ジャンプ・デバッグを含む
- **Alternatives Considered**:
  1. `FileSystemProvider` の自作 — 接続先の追加プロセスは不要だが言語サーバとデバッガが成立しない
  2. VS Code Server の常駐配置 — 4.3 に抵触する
- **Selected Approach**: Remote-SSH を到達手段とし、拡張機能は SSH の到達情報の生成とワークスペース操作に責務を絞る
- **Rationale**: 言語サーバとデバッガはワークスペース側でコードを解決できて初めて成立する。ファイルの読み書きだけを肩代わりする方式ではこれを満たせず、要求の中心を落とす
- **Trade-offs**: 接続先に SSH サーバと VS Code Server が必要になり、既存 spec の 4.3 / 4.7 の改訂が前提になる。VS Code Server の資源と退避除外の考慮が増える
- **Follow-up**: VS Code Server の実所要容量とメモリを実測し、`WorkspaceTemplate` の既定値へ反映する

### Decision: `セッション表示を Remote-SSH のターミナル内のコマンド実行として実現する`

- **Context**: Claude Code の実行セッションを VSCode 内で閲覧し、必要なときだけ引き継ぎたい
- **Alternatives Considered**:
  1. `Pseudoterminal` API と Terminal Gateway の双方向ストリームを橋渡しする
  2. Webview に端末エミュレータを載せる
- **Selected Approach**: VSCode 標準のターミナルを 1 本開き、SSH 越しに Session Supervisor の `attach` サブコマンドを実行する。引き継ぎは `--takeover` を付けた再アタッチ
- **Rationale**: 必要な機能はサーバ側に実装済みで、クライアント側に追加すべき通信も描画もない。開発者から見えるターミナルが VSCode 標準の 1 種類に統一され、2 系統の端末が並ぶ状態を避けられる
- **Trade-offs**: 読み取り専用と読み書きの切り替えが再アタッチになり、端末のスクロールバック履歴が失われる。多重化ツールには実行時の切り替え手段が存在するが、読み取り専用クライアント自身からは実行できず、Session Supervisor に外部からの中継を新設する必要がある
- **Follow-up**: 再アタッチ時に表示内容が保持されることを実機で確認する

### Decision: `SSH 認証を証明書方式とし、接続先への鍵登録を行わない`

- **Context**: 4.6 は接続元マシンごとの資格情報の事前登録を要さない接続を求める。Remote-SSH は SSH 認証を必要とする
- **Alternatives Considered**:
  1. 短命の鍵ペアを生成し、Terminal Gateway が接続先の許可鍵ファイルへ期限付きで書き込む
  2. 開発者が公開鍵を手作業で登録する
- **Selected Approach**: Terminal Gateway を SSH 認証局とし、公開鍵に対して短命の証明書を発行する。接続先は認証局の公開鍵を信頼し、証明書の principal で対象を限定する
- **Rationale**: 許可鍵ファイルへの書き込み経路と期限切れの掃除という可変状態を持たずに済む。有効期限が証明書自身に含まれるため、失効の管理が発行時点で完結する
- **Trade-offs**: 認証局の秘密鍵という新たな高価値の秘匿情報が生まれる。漏洩時は全ワークスペースへの接続が可能になるため、Infisical 経由での配布と Terminal Gateway 以外からの参照禁止を前提とする
- **Follow-up**: 認証局鍵の更新手順（rotation）を運用手順として定める

### Decision: `拡張機能の認証を OAuth2 認可コードフローと PKCE で行う`

- **Context**: Terminal Gateway は既存の forward auth 経路の背後にあり、ブラウザのクッキーで認証される。拡張機能はクッキーを持てない
- **Alternatives Considered**:
  1. デバイス認可フロー
  2. 長期の個人アクセストークンを設定へ手で記述する
  3. 私設ネットワーク専用の経路を切り、認証をネットワーク層の制御へ委ねる
- **Selected Approach**: VSCode の認証プロバイダとして認可コードフローと PKCE を実装し、取得した JWT を Bearer として Terminal Gateway へ提示する
- **Rationale**: 私設ネットワーク経由の経路とゲートウェイ経由の経路の双方で同一の認証が使える。長期資格情報を平文で保持せず、公開時にも標準的な手順で導入できる
- **Trade-offs**: forward auth の前段で Bearer を素通しさせる設定が必要になり、Terminal Gateway 自身が JWT 検証の責務を負う
- **Follow-up**: 素通し設定の適用範囲を Terminal Gateway のホスト名に限定し、既存の他サービスへ影響しないことを確認する

### Decision: `拡張機能を開発者マシン側でのみ動作させる`

- **Context**: VSCode の拡張機能は開発者マシン側とリモート側のどちらでも動作させられる。セッション表示の端末をワークスペース内へ生成したい動機から、当初はリモート側での動作を含める案を検討した
- **Alternatives Considered**:
  1. 双方を許容し、環境側の解決規則に委ねる
  2. リモート側に固定する
- **Selected Approach**: 開発者マシン側に固定する
- **Rationale**: 拡張機能が書き換える SSH 設定と保管する鍵・証明書は開発者マシンのものである。リモート側で動作するとこれらの対象が接続先のファイルシステムになり、目的を達しない。認可コードの受け口も開発者マシン側にある方が単純で、リモート接続の有無で経路が変わらない
- **Trade-offs**: Remote-SSH で接続済みの状態でも、セッション表示のために SSH 接続をもう 1 本張る
- **Follow-up**: 接続数の増加が実運用で問題にならないことを確認する

### Decision: `到達経路を段階に分け、第 1 段階を私設ネットワーク経由とする`

- **Context**: 公開を視野に入れると私設ネットワークの導入は採用障壁になる。一方で初期から中継を実装すると着手が遅れる
- **Alternatives Considered**:
  1. 最初から Terminal Gateway 経由の中継のみを実装する
  2. 私設ネットワーク経由のみとし、公開時に作り直す
- **Selected Approach**: 第 1 段階は既存 spec が予定する私設ネットワーク経由の直接 SSH、第 2 段階で Terminal Gateway による中継を追加する。拡張機能は到達経路を設定で選び、操作の見え方を変えない
- **Rationale**: 第 1 段階で開発体験上の目的（VSCode を離れない）は達成される。第 2 段階は到達手段の差し替えに閉じ、利用者から見た操作は変わらない
- **Trade-offs**: 中継の実装が完了するまで、公開しても外部の利用者は私設ネットワークを要する
- **Follow-up**: 第 2 段階の中継が第 1 段階の設定と共存できることを、経路切り替えの試験で確認する

## Risks & Mitigations

- **認証局の秘密鍵の集中** — 漏洩すると全ワークスペースへ SSH できる。Infisical 経由でのみ供給し、Terminal Gateway 以外のワークロードから参照させない。証明書の有効期限を短く保ち、principal でワークスペースを限定する
- **証明書の principal 検証の緩み** — 接続先の設定が緩むと、あるワークスペースの証明書で別のワークスペースへ入れる。越境の拒否を回帰試験の必須項目とする
- **`~/.ssh/config` の破壊** — 開発者の私物ファイルを書き換えるため、目印の外を触った時点で信頼を失う。書き込み範囲を目印で囲まれた区間に限定し、目印を伴わない同名ホスト定義があれば書き換えずに中止する
- **Bearer 素通し設定の適用範囲の広がり** — forward auth の設定を誤ると、他サービスまで JWT で通過可能になる。適用対象を Terminal Gateway のホスト名に限定する
- **VS Code Server による退避量の膨張** — 作業ディレクトリ配下に置かれるファイルが退避対象に入ると、ターンごとの退避が肥大化する。Evacuation Agent の収集対象から明示的に除外する
- **Terminal Gateway の単一障害点化** — 既存設計で既にブラウザ経路が集約されているところへ、証明書発行とワークスペース操作が加わる。停止時は既に確立した SSH 接続のみが生き残る。ステートレスであることを保ち、複数レプリカ化を運用上の選択肢として残す

## References

- `.kiro/specs/autonomous-parallel-dev-platform/requirements.md` — 4.1–4.9（接続元を選ばないリモート接続）、3.1–3.8（双方向駆動）
- `.kiro/specs/autonomous-parallel-dev-platform/design.md` — Access Layer、Session Supervisor、Boundary Commitments
- `apps/devplatform/supervisor/internal/session/tmux.go` — 接続クライアント一覧と読み取り専用アタッチの実装
- `apps/devplatform/supervisor/cmd/supervisor/main.go` — `attach` サブコマンドと `--takeover` フラグ
- `apps/devplatform/templates/crd-workspace.yaml` — `Workspace` の `spec` / `status` スキーマ
- [oauth2-proxy Configuration Overview](https://oauth2-proxy.github.io/oauth2-proxy/configuration/overview/) — Bearer JWT の素通しと関連オプション
- [Kanidm OAuth2 Integration](https://kanidm.github.io/kanidm/master/integrations/oauth2.html) — public client と PKCE、ループバックのリダイレクト
- [Kanidm Supported Features](https://kanidm.github.io/kanidm/stable/supported_features.html) — デバイス認可フローの非対応
- [VS Code Remote Extensions](https://code.visualstudio.com/api/advanced-topics/remote-extensions) — `extensionKind` の解決規則と `asExternalUri`
- [tmux manual](https://man.openbsd.org/tmux.1) — 読み取り専用アタッチ、`client_readonly`、`switch-client -r`
