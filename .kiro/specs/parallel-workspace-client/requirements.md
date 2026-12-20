# Requirements Document

## Introduction

`autonomous-parallel-dev-platform` が払い出したワークスペースへ、開発者の手元の VSCode から接続するクライアント拡張機能を定義する。開発者は VSCode を離れることなく、ワークスペースの一覧・払い出し・破棄、作業ディレクトリの編集、Claude Code 実行セッションの閲覧と引き継ぎを行える。

本仕様は既存 spec `autonomous-parallel-dev-platform` の Requirement 4.7（統合開発環境からの任意経路）の実装形態にあたる。当該経路は任意であり、ブラウザからの必須経路を置き換えるものではない。必須経路が満たす制約（ワークスペースごとの常駐編集用サーバを置かない、外部サービス上のデバイス登録を増やさない）は本仕様の対象外の経路に対する制約であり、本仕様はその適用範囲を必須経路に限定する改訂を前提とする。

ファイルの参照・編集、言語サーバ、デバッガ、タスク実行は VSCode 標準の Remote-SSH に委ねる。本拡張機能はそれらを自前で実装せず、Remote-SSH では扱えない事柄——ワークスペースのライフサイクル操作、SSH の到達情報の組み立て、Claude Code セッションの状態表示と引き継ぎ——に責務を絞る。

## Boundary Context

- **In scope**:
  - VSCode 拡張機能の認証・ワークスペース操作・SSH 接続情報の生成・セッション表示と引き継ぎ
  - 拡張機能が依存する Terminal Gateway API の外形的な振る舞い（拡張機能から見た契約）
  - 開発者マシン上のファイル（`~/.ssh/config`、鍵、証明書）に対する取り扱い
- **Out of scope**:
  - Terminal Gateway・Workspace Pod・Session Supervisor の内部実装（`autonomous-parallel-dev-platform` が所有する）
  - ワークスペースの払い出しロジック、状態機械、資源配分
  - Claude Code 自体の挙動、Hermes Agent の判断ロジック
  - ファイル編集・言語サーバ・デバッガ・タスク実行の実装（VSCode 標準の Remote-SSH が担う）
  - VSCode 以外の統合開発環境への対応
- **Adjacent expectations**（`autonomous-parallel-dev-platform` 側へ求める改訂）:
  - Requirement 4.3 の適用範囲を必須経路に限定する
  - Requirement 4.7 を改訂し、任意経路に限り接続中のみ存在するサーバ側プロセス（sshd と VS Code Server）を許容する
  - Requirement 4.8 のアイドル判定の情報源に SSH セッションを含める
  - Terminal Gateway に本仕様が依存する API・Bearer JWT 検証・SSH CA の責務を追加する
  - Access Layer の依存規則に、Terminal Gateway が Kubernetes API を介して `Workspace` カスタムリソースを操作してよい旨を追加する
  - Workspace Pod に sshd を追加し、VS Code Server の資源予算を計上する。Evacuation Agent の収集対象から `.vscode-server` を除外する

## Requirements

### Requirement 1: 認証とトークンの取り扱い

**Objective:** As a 開発者, I want VSCode の標準的な認証の枠組みでプラットフォームへサインインしたい, so that 資格情報を手作業で設定ファイルへ書かずに接続できる

#### Acceptance Criteria

1. The Parallel Workspace Client shall VSCode の認証プロバイダとして登録され、VSCode のアカウント管理画面からサインイン状態を確認できる状態にする
2. When 開発者がサインインを開始したとき, the Parallel Workspace Client shall OAuth2 認可コードフローに PKCE を用いて認可要求を組み立てる
3. When 認可要求のためにブラウザを開くとき, the Parallel Workspace Client shall `asExternalUri` を用いてリダイレクト先を解決し、リモート接続中でも認可を完了できる状態にする
4. The Parallel Workspace Client shall 取得したトークンを VSCode の SecretStorage にのみ保管し、設定ファイル・ワークスペース設定・ログのいずれにも書き出さない
5. When アクセストークンの有効期限が切れたとき, the Parallel Workspace Client shall リフレッシュトークンによる更新を試み、開発者の操作を要さずに継続する
6. If トークンの更新に失敗したとき, then the Parallel Workspace Client shall 再サインインを促す通知を提示し、保管済みのトークンを破棄する
7. When 開発者がサインアウトしたとき, the Parallel Workspace Client shall 保管済みのトークン・秘密鍵・証明書をすべて削除する
8. The Parallel Workspace Client shall プラットフォームへのすべての要求に取得済みのトークンを Bearer として付与する
9. If 要求が認証エラーで拒否されたとき, then the Parallel Workspace Client shall 一度だけトークンを更新して再試行し、再び拒否された場合はサインインを促す
10. The Parallel Workspace Client shall 認証に関わる自前の資格情報保管機構を実装しない

### Requirement 2: ワークスペースの一覧と状態表示

**Objective:** As a 開発者, I want 払い出し済みのワークスペースを VSCode の中で一覧したい, so that どのブランチの作業がどの状態にあるかを確認するために別の画面へ移らずに済む

#### Acceptance Criteria

1. The Parallel Workspace Client shall サイドバーにワークスペース一覧を表示するビューを提供する
2. The Parallel Workspace Client shall 各ワークスペースについて、識別子・対象ブランチ・状態を表示する
3. While 開発者がサインインしていない間, the Parallel Workspace Client shall 一覧の代わりにサインインを促す表示を提示する
4. When 開発者が一覧の再読み込みを要求したとき, the Parallel Workspace Client shall 最新の一覧を取得して表示を更新する
5. While ワークスペース一覧のビューが表示されている間, the Parallel Workspace Client shall 一定間隔で一覧を更新する
6. While ワークスペース一覧のビューが表示されていない間, the Parallel Workspace Client shall 定期的な一覧の取得を行わない
7. If 一覧の取得に失敗したとき, then the Parallel Workspace Client shall 直前に取得できた内容を保持したまま失敗を提示し、ビューを空にしない

### Requirement 3: ワークスペースの払い出しと破棄

**Objective:** As a 開発者, I want VSCode からワークスペースを払い出して破棄したい, so that 作業の開始と終了のためにチャットやブラウザへ移動せずに済む

#### Acceptance Criteria

1. When 開発者が払い出しを要求したとき, the Parallel Workspace Client shall 対象ブランチと利用するテンプレートの入力を受け付ける
2. When 払い出し要求を送出したとき, the Parallel Workspace Client shall 要求の受理を提示し、払い出しの完了を待たずに操作を返す
3. While 払い出しが進行している間, the Parallel Workspace Client shall 当該ワークスペースを一覧上で進行中と識別できる状態で表示する
4. When 払い出しが完了したとき, the Parallel Workspace Client shall 一覧の表示を更新し、接続可能であることを提示する
5. If 払い出しが失敗したとき, then the Parallel Workspace Client shall 失敗の理由を提示する
6. When 開発者が破棄を要求したとき, the Parallel Workspace Client shall 対象の識別子とブランチを示したうえで明示的な確認を求め、確認が得られた場合にのみ破棄要求を送出する
7. When 破棄が完了したとき, the Parallel Workspace Client shall 当該ワークスペースに対応する SSH 設定ブロック・鍵・証明書を開発者マシンから削除する
8. If 開発者が接続中のワークスペースの破棄を要求したとき, then the Parallel Workspace Client shall 接続中である旨を確認時に提示する

### Requirement 4: SSH 証明書の取得と保管

**Objective:** As a 開発者, I want 接続元マシンごとの鍵登録なしにワークスペースへ SSH できたい, so that 手元のマシンが変わっても事前準備なく作業を再開できる

#### Acceptance Criteria

1. When 開発者がワークスペースへの接続を要求したとき, the Parallel Workspace Client shall 当該ワークスペース専用の鍵ペアを生成する
2. When 鍵ペアを生成したとき, the Parallel Workspace Client shall 公開鍵と対象ワークスペースの識別子を提示して証明書の発行を要求する
3. The Parallel Workspace Client shall 発行された証明書が対象ワークスペース以外への接続に使えないことを前提とし、他ワークスペースへの接続に流用しない
4. The Parallel Workspace Client shall 秘密鍵と証明書を開発者本人のみが読み書きできる権限で保管する
5. When 保管済みの証明書の有効期限が切れているとき, the Parallel Workspace Client shall 接続に先立って証明書を再発行する
6. If 証明書の発行が拒否されたとき, then the Parallel Workspace Client shall 拒否の理由を提示し、SSH 接続を開始しない
7. The Parallel Workspace Client shall 秘密鍵の内容をログ・通知・設定ファイルのいずれにも出力しない
8. The Parallel Workspace Client shall 接続元マシンごとの資格情報の事前登録を要求しない
9. While ワークスペースへ接続している間, the Parallel Workspace Client shall 証明書の残存有効期間が閾値を下回った時点で再発行し、接続元の統合開発環境が接続を再確立する時点で有効な証明書が保管済みである状態を保つ

### Requirement 5: 作業ディレクトリへの接続

**Objective:** As a 開発者, I want ワークスペースの作業ディレクトリを普段どおりの VSCode で開きたい, so that 使い慣れた編集・補完・デバッグの操作をそのまま使える

#### Acceptance Criteria

1. When 開発者がワークスペースへの接続を要求したとき, the Parallel Workspace Client shall SSH の到達情報を開発者マシンの SSH 設定へ書き出したうえで、VSCode の Remote-SSH による接続を開始する
2. The Parallel Workspace Client shall 独自のファイルシステム提供機構を実装せず、ファイルの参照と編集を VSCode の Remote-SSH に委ねる
3. The Parallel Workspace Client shall SSH 設定への書き込みを、識別可能な開始と終了の目印で囲まれた範囲に限定する
4. The Parallel Workspace Client shall 目印の外にある既存の SSH 設定を変更・削除・並べ替えしない
5. When 同一のワークスペースに対して接続を繰り返したとき, the Parallel Workspace Client shall SSH 設定の内容を重複させず、同じ結果に収束させる
6. If SSH 設定ファイルに目印を伴わない同名のホスト定義が既に存在するとき, then the Parallel Workspace Client shall 既存の定義を書き換えず、衝突を提示して接続を中止する
7. When 接続が確立したとき, the Parallel Workspace Client shall 当該ワークスペースの作業ディレクトリを開いた状態にする
8. If SSH 接続が失敗したとき, then the Parallel Workspace Client shall 失敗の理由を提示し、原因の切り分けに必要な到達経路の情報を併せて示す
9. While 別の実行中の拡張機能が SSH 設定を書き換えている間, the Parallel Workspace Client shall 自身の書き換えを待機させ、双方の書き込み内容が失われない状態を保つ

### Requirement 6: Claude Code セッションの閲覧

**Objective:** As a 開発者, I want 実行中の Claude Code セッションを VSCode の中で眺めたい, so that エージェントの作業状況を確認するために別のツールへ移動せずに済む

#### Acceptance Criteria

1. When 開発者がセッションの表示を要求したとき, the Parallel Workspace Client shall VSCode の標準ターミナルを 1 つ開き、対象ワークスペースの実行セッションへ読み取り専用として接続する
2. The Parallel Workspace Client shall 独自のターミナル描画機構を実装せず、VSCode 標準のターミナルを用いる
3. The Parallel Workspace Client shall セッションを表示するターミナルを、開発者自身のシェルのターミナルと名称で区別可能にする
4. While セッションへ読み取り専用で接続している間, the Parallel Workspace Client shall 開発者の入力をセッションへ送出しない
5. The Parallel Workspace Client shall 実行セッションの読み書きの排他状態を、プラットフォームが公開する接続クライアント一覧から取得し、独自の排他機構を持たない
6. When 開発者がセッションの表示を閉じたとき, the Parallel Workspace Client shall 当該クライアントの接続のみを終了し、実行セッション自体を終了させない

### Requirement 7: 操作の引き継ぎ

**Objective:** As a 開発者, I want 実行中のセッションへ必要なときだけ割り込みたい, so that エージェントに任せた作業の方向を手元から修正できる

#### Acceptance Criteria

1. The Parallel Workspace Client shall 現在のターン状態と、読み書きを保持しているクライアントの有無をステータス表示として提示する
2. When 開発者が引き継ぎを要求したとき, the Parallel Workspace Client shall 読み書き可能なクライアントとしてセッションへ接続し直す
3. If 読み書き可能なクライアントが既に存在するために引き継ぎが拒否されたとき, then the Parallel Workspace Client shall 拒否された旨を提示し、読み取り専用の接続を維持する
4. When 開発者が引き継ぎの解除を要求したとき, the Parallel Workspace Client shall 読み取り専用のクライアントとして接続し直す
5. While 開発者が読み書き可能なクライアントとして接続している間, the Parallel Workspace Client shall その状態をステータス表示で識別可能にする
6. The Parallel Workspace Client shall 引き継ぎ状態の判定をプラットフォームが公開する情報のみに基づいて行い、拡張機能側で状態を保持しない
7. While セッションを表示するターミナルが開かれていない間, the Parallel Workspace Client shall 引き継ぎの要求を受け付けない

### Requirement 8: 拡張機能の動作環境

**Objective:** As a 開発者, I want リモート接続の有無にかかわらず拡張機能が同じように使えたい, so that 接続の前後で操作方法が変わらない

#### Acceptance Criteria

1. The Parallel Workspace Client shall 開発者マシン側でのみ動作し、リモート接続の有無によって動作場所を変えない
2. While リモートへ接続している間, the Parallel Workspace Client shall リモートへ接続していない場合と同一の手順でワークスペースの一覧・払い出し・破棄・接続の開始・セッションの表示を提供する
3. The Parallel Workspace Client shall プラットフォームの接続先を設定として外部から与えられる形にし、特定の環境に固有の値を実装に埋め込まない
4. The Parallel Workspace Client shall 開発者マシンの既定のシェル・端末設定・キーバインドを前提とせず、VSCode の標準的な設定で動作する
5. If 必要な設定が与えられていないとき, then the Parallel Workspace Client shall 設定が不足している旨と設定すべき項目を提示する

### Requirement 9: 到達経路の段階的な切り替え

**Objective:** As a プラットフォーム運用者, I want 到達経路を後から差し替えたい, so that 導入初期は既存の私設ネットワーク経由で始め、公開時に前提を外せる

#### Acceptance Criteria

1. The Parallel Workspace Client shall SSH の到達経路を設定で選択可能にする
2. Where 私設ネットワーク経由の経路が選択されている場合, the Parallel Workspace Client shall ワークスペースへ直接 SSH する到達情報を生成する
3. Where ゲートウェイ経由の経路が選択されている場合, the Parallel Workspace Client shall SSH の通信をゲートウェイへ中継する到達情報を生成する
4. The Parallel Workspace Client shall 到達経路の選択によって、ワークスペースの一覧・払い出し・破棄・セッション表示・引き継ぎの操作方法を変えない
5. If 選択された経路で到達できないとき, then the Parallel Workspace Client shall どの経路で失敗したかを含めて提示する

### Requirement 10: 失敗時の振る舞いと診断

**Objective:** As a 開発者, I want 接続できないときに何が起きたか分かるようにしたい, so that プラットフォーム側の問題か手元の問題かを切り分けられる

#### Acceptance Criteria

1. The Parallel Workspace Client shall プラットフォームへの要求が失敗したとき、失敗した操作・対象・理由を提示する
2. If プラットフォームへ到達できないとき, then the Parallel Workspace Client shall 到達不能である旨を提示し、認証の失敗と区別可能にする
3. If 対象のワークスペースが存在しないとき, then the Parallel Workspace Client shall 一覧から当該ワークスペースを取り除き、その旨を提示する
4. The Parallel Workspace Client shall 診断のためのログ出力先を提供し、失敗時に参照できる状態にする
5. The Parallel Workspace Client shall ログにトークン・秘密鍵・証明書の内容を含めない
6. The Parallel Workspace Client shall 同一の失敗が繰り返される場合に、通知を繰り返し提示しない

### Requirement 11: 配布

**Objective:** As a 利用者, I want 拡張機能を通常の手順で導入したい, so that 独自の配布経路や手作業のビルドを要さずに使い始められる

#### Acceptance Criteria

1. The Parallel Workspace Client shall VSCode の標準的な拡張機能パッケージとして配布可能な形で構成される
2. The Parallel Workspace Client shall 接続先・到達経路・タイムアウトを設定項目として公開し、利用者の環境に合わせて変更可能にする
3. The Parallel Workspace Client shall 特定の組織・ホスト名・利用者に固有の値を既定値として含めない
4. The Parallel Workspace Client shall 動作に必要な前提（プラットフォーム側の API と認証の構成）を利用者が確認できる形で記述する
