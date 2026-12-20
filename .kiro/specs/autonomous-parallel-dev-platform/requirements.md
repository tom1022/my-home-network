# Requirements Document

## Introduction

自宅 k3s クラスタ上に、自律型 AI エージェント（Hermes Agent + Claude Code）が複数ブランチの開発・テスト・検証を並行実行するための専用基盤を構築する。

各ブランチには独立したワークスペース（隔離された実行環境 + Git 作業ディレクトリ + ブランチ専用データベース）が動的に払い出される。ワークスペース内では Claude Code が実行セッションとして稼働し続け、そのセッションに対して Hermes Agent と開発者の双方が指示を送れる。開発者はエージェントに任せた作業へ必要なときだけ割り込み、方向を修正して再びエージェントへ戻せる。

開発者の接続元マシンは毎回変わる前提とし、必須の到達手段はクライアント側の事前セットアップを要求しない。加えて、必須の到達手段においてワークスペースごとに編集用サーバを常駐させる構成と、払い出しごとに外部サービス上の登録が増え続ける構成は採らない。具体的な接続手段は設計で決める。

責務は粒度で分ける。Hermes Agent が担うのは「どのリポジトリの、どのブランチで、仕様駆動フローを要する作業か軽微な修正か」という粗い振り分けまでであり、要件・設計・実装タスクへの分解はワークスペース内の Claude Code が自身の仕様駆動ワークフローで行い、その成果物をリポジトリ上に残す。Hermes Agent は個々の実装タスクを自ら分解しない。

Hermes Agent は本基盤の構築に合わせて新規に導入する。ただし本基盤専用のコンポーネントとしては扱わない。まず汎用の常駐エージェントとして立ち上げ、その上へコーディング環境の操作能力を付与する順序をとる。Hermes Agent 自体の権限や機能を本基盤の範囲へ制限せず、後から他用途のスキルを追加できる状態を保つ。

本基盤は既存の GitOps リポジトリ規約に従い、Argo CD が管理する Kubernetes マニフェストとして宣言的に定義・デプロイされる。

## Boundary Context

- **In scope**:
  - Hermes Agent の k3s クラスタ上への新規導入（常駐配置、推論バックエンド接続、メモリ・スキル基盤、チャット連携）
  - ワークスペース（実行環境 / 作業ディレクトリ / ブランチ専用 DB / ルーティング）の動的払い出し・中断・再開・破棄
  - 実行中の Claude Code セッションに対する開発者と Hermes Agent の双方向駆動、および両者の排他制御
  - 接続元マシンが毎回変わる前提でのリモート接続手段
  - Hermes Agent によるリポジトリ・ブランチの決定、作業種別の振り分け、ワークスペースへの引き渡しと進捗集約
  - Claude Code の実行流量制御（同時実行数、モデル別枠の使い分け、制限到達の検知と通知）
  - ブラウザ E2E テスト・ユニットテストの自動実行と、分類を伴うセルフヒーリングループ
  - 開発者が接続している間の、エージェントによる対話的なブラウザ検証
  - ブランチ間コンテキスト共有（Agent Blackboard）と `CLAUDE.md` 動的生成
  - Traefik ワイルドカードルーティングと既存の forward auth 経路によるゼロトラスト公開
  - Discord / Slack からのタスク投入と結果通知
  - アイドル時のワークスペース中断と状態永続化
  - ワークスペースからの Git 操作の権限制限と、作業完了後のブランチの扱い
  - 本基盤自体を構成する Kubernetes マニフェストの GitOps 管理

- **Out of scope**:
  - ワークスペース内で開発される個々のアプリケーションの機能要件・ビジネスロジック
  - Anthropic / Cloudflare / Gitea 等の外部サービス自体の可用性設計
  - k3s クラスタそのものの構築・ノード運用・OS 管理
  - CI/CD による本番デプロイパイプライン（本基盤は開発・検証環境に限定）
  - マルチテナント（複数の異なる開発者組織）対応
  - 信頼できないコードに対するカーネルレベルの分離（gVisor / Kata の導入は本仕様の範囲外の別作業）
  - 要件・設計・実装タスクへの分解ロジック（ワークスペース内の Claude Code が担う）
  - Hermes Agent の本基盤以外の用途（家庭内機器の操作等）に関する個別の設計・スキル実装
  - 本基盤自体の観測性基盤（ログ集約・メトリクス収集・可視化）の構築
  - エージェントが実行した内容の監査記録の保存と参照
  - クラスタの容量見積もり、および同時実行数・ワークスペースあたりの資源配分の決定（本基盤は上限を設定する機構と上限到達時の振る舞いを提供し、値は運用者が配備時に決める）

- **Adjacent expectations**:
  - 本基盤の恒常稼働コンポーネントのマニフェストは `apps/<app-name>/` 配下に配置され、Argo CD ApplicationSet で同期される。同 ApplicationSet はディレクトリ名をネームスペース名として強制するため、ワークスペース専用ネームスペースはこの対応関係の外に置かれる
  - Argo CD の同期は全 Application 一律で `prune` と `selfHeal` が有効であり、本リポジトリへの push はクラスタ状態へ即時反映され、リソース削除にも及ぶ
  - 秘匿情報は Infisical Kubernetes Operator を通じて外部シークレットストアからクラスタへ同期される。リポジトリに置くのは参照定義のみで、値はいかなる形式でもコミットしない
  - ワークスペース実体の実現手段として `kubernetes-sigs/agent-sandbox` を採用候補とする。本仕様は特定の実現手段に依存せず、要件を満たす手段を設計フェーズで選定する
  - Hermes Agent は本基盤の構築に合わせて新規に導入する。汎用の常駐エージェントとして先に立ち上げ、その上へコーディング環境の操作能力を付与する順序をとる
  - 仕様駆動ワークフローの成果物（要件・設計・タスク一覧とその進捗）は、ワークスペース内の Claude Code が自身のワークフローで生成し対象リポジトリ内へ永続化する。本基盤はこれを進捗の情報源として参照するのみで、生成には関与しない
  - ブランチ専用データベースは既存の CloudNativePG (CNPG) オペレータを利用する
  - ストレージは既存の `local-path` StorageClass を前提とする。ReadWriteOnce・ノード固定・スナップショット非対応であり、加えて再利用ポリシーは `Delete`、ボリューム拡張は不可である
  - Ingress は Traefik/k3s、外部公開は既存の cloudflared トンネルを利用する。クラスタ側の cloudflared はトークンのみで起動し、トンネルの ingress ルールと公開ホスト名の DNS レコードはインフラ用リポジトリ (`my-home-network`) の Terraform で宣言的に管理される。本リポジトリの外にあるため、外部公開経路の設定変更は当該リポジトリ側の作業を伴う
  - ワークスペースの公開ホスト名は既存のワイルドカード証明書の適用範囲に従う。当該証明書は `*.fickledev.com` のみを対象とし、ワイルドカードは 1 ラベルにしか一致しないため、ホスト名は `fickledev.com` 直下の 1 ラベルに限られる
  - 認証は既存の forward auth 経路（oauth2-proxy + Kanidm + Traefik middleware）を利用する
  - 本リポジトリのリモートは自ホストの Gitea であり、CI は稼働していない。マニフェスト検証はコミット時のローカル hook で実行される
  - クラスタにログ集約・メトリクス収集の基盤は稼働しておらず、本基盤もこれを導入しない。障害調査は Pod のログと `kubectl` による直接参照に依存する
  - クラスタに ResourceQuota および LimitRange は設定されていない。既存アプリ側に下限保証が無い状態でワークスペースが同居する
  - 本基盤が対象とするリポジトリは、テスト実行コマンド・マイグレーション手順・初期データ定義を規約に沿って宣言しているものとする
  - 本リポジトリはこれまでブラウザ経由の管理 UI を提供しない方針を採ってきたが、本基盤はアプリケーションのプレビューとテストレポートの閲覧についてこの方針を変更する。必須の到達経路ではワークスペースごとに編集用サーバを常駐させないため、作業ディレクトリの編集手段は実行セッション経由か、手元の統合開発環境からの接続で成立させる
  - 対話的なブラウザ検証は開発者の手元のブラウザと拡張機能に依存する。本基盤はこれをクラスタ内に配置せず、開発者が接続している間に限り利用できる補助手段として扱う

## 前提条件と制約

以下は設計判断ではなく、外部から与えられた制約である。

- **C-1**: Claude Code は Anthropic のサブスクリプションプランで利用する。API 従量課金は採用しない
- **C-2**: Claude Code は改変していない公式バイナリを実行する。取得した認証トークンをバイナリの外部で使用してはならない（Anthropic の利用規約上、第三者経路でのサブスクリプション認証は禁止されており、サーバ側で遮断される）
- **C-3**: 開発者の接続元マシンは毎回変わる。必須の到達手段は、クライアント側に恒久的なセットアップ（SSH 鍵の配置、証明書のインストール等）を要求してはならない。手元の統合開発環境からの接続は任意の到達手段であり、この経路に限りクライアント側への導入を許容する
- **C-4**: 本基盤は本番稼働中の k3s クラスタ上に同居する。既存アプリのリソースを奪ってはならない。本基盤が負う責務は、資源の上限を設定する機構と既存アプリを優先させる仕組みを提供することであり、配分する値そのものは運用者が決める
- **C-5**: Hermes Agent は汎用エージェントとして先に構築され、本基盤はそこへコーディング環境の操作能力を付与する形をとる。本基盤専用のインスタンスを別途起動してはならず、Hermes Agent 自体の権限・機能を本基盤の範囲へ制限してはならない
- **C-6**: 要件・設計・実装タスクへの分解は、ワークスペース内の Claude Code が仕様駆動ワークフローとして実行する。本基盤の他コンポーネントがこれを代替・重複実装してはならない
- **C-7**: ワークスペースの作業内容を保持する永続ボリュームは、ノードに固定され、スナップショットを取得できず、容量を拡張できない
- **C-8**: ブラウザ操作は 2 系統を用いる。スクリプト化された E2E テストの実行は Playwright、エージェントによる対話的なブラウザ検証は Claude in Chrome とする
- **C-9**: Claude in Chrome は可視のブラウザと拡張機能の導入を前提とし、ヘッドレス環境では動作しない。加えて対話的なログインで認証したセッションでのみ有効であり、長期の認証情報で起動したセッションでは無効化される。したがって開発者が接続していない状態の自律実行では利用できない

## 決定が必要な項目

以下は値が未定であり、受入基準はこれらを参照する。設計フェーズの完了までに確定させる。

計算資源の配分値（同時ワークスペース数、ワークスペースあたりの CPU・メモリ・ディスク、同時実行タスク数、データベースの容量上限）はここに含めない。これらは運用者が配備時に設定する値であり、本基盤は上限を設定する機構と上限到達時の振る舞いのみを定める。

- **D-1**: 払い出し要求の受理から利用可能になるまでの所要時間の上限
- **D-2**: ワークスペースをアイドルとみなすまでの経過時間、および中断状態のまま保持する期間
- **D-3**: セルフヒーリングの試行回数の上限
- **D-4**: ターンおよび依頼が進捗していないと判定するまでの経過時間

## Requirements

### Requirement 1: ワークスペースの動的プロビジョニング

**Objective:** As a 開発者, I want ブランチ単位で隔離された開発ワークスペースを払い出したい, so that 複数の作業を互いに干渉させずに並行して進められる

#### Acceptance Criteria

1. When ワークスペースの払い出し要求を受け付けたとき, the Workspace Provisioner shall 対象ブランチ用のワークスペース実体を専用ネームスペースに生成する
2. When ワークスペース実体の生成要求が受理されたとき, the Workspace Provisioner shall 事前に定義されたワークスペーステンプレートに基づいて実行環境を起動する
3. The Workspace Provisioner shall テンプレート定義にもとづき、ワークスペースごとに独立した永続ボリュームを割り当てる
4. When ワークスペースが割り当てられたとき, the Workspace Provisioner shall 空の作業ディレクトリに対象ブランチの内容を展開して初期化する
5. If 要求されたブランチがリモートリポジトリに存在しないとき, the Workspace Provisioner shall 指定されたベースブランチから新規ブランチを作成する
6. If 同一ブランチのワークスペースが既に存在するとき, the Workspace Provisioner shall 新規に払い出さず既存ワークスペースへの参照を返す
7. When ワークスペースが利用可能になったとき, the Workspace Provisioner shall ワークスペース識別子・接続 URL・セッション識別子を要求元に返す
8. If ワークスペースの払い出しが失敗したとき, the Workspace Provisioner shall 生成途中のリソースを削除し、失敗理由を要求元に返す
9. The Workspace Provisioner shall 払い出し要求の受理から当該ワークスペースが利用可能になるまでの所要時間を D-1 で定める上限以内に収める
10. When ワークスペースを払い出したとき, the Workspace Provisioner shall ブランチとワークスペース実体の対応を記録し、以後の操作で参照可能にする

### Requirement 2: 実行セッションの常駐と外部からの操作

**Objective:** As a 開発者, I want ワークスペース内で Claude Code のセッションを稼働させ続けたい, so that 接続を切っても作業文脈が失われず、いつでも続きから再開できる

#### Acceptance Criteria

1. When ワークスペースが起動したとき, the Workspace Pod shall Claude Code の実行セッションを開始し、クライアントの接続状態によらず稼働を継続させる
2. The Workspace Pod shall 1 ワークスペースにつき 1 つの Claude Code 実行セッションを維持する
3. While ワークスペースが中断状態でない間, the Workspace Pod shall 接続クライアントの有無にかかわらず実行セッションと Claude Code プロセスを終了させない
4. When 接続が切断されたとき, the Workspace Pod shall セッションの表示内容と入力履歴を保持する
5. If Claude Code プロセスが異常終了したとき, the Workspace Pod shall 終了を検知して Hermes Agent へ通知する
6. The Workspace Pod shall セッションの出力を、セッションに接続していない外部プロセスから時系列順に取得可能にする
7. The Workspace Pod shall セッションへの入力送出を、セッションに接続していない外部プロセスから可能にする
8. The Workspace Pod shall Claude Code の初回起動時に確認を要する設定を事前に投入し、対話的な確認を発生させない
9. The Workspace Pod shall 各ターンの完了を、画面表示の走査によらず構造化された実行記録から判定可能にする
10. The Workspace Pod shall ターンの完了と、ツール実行のための中断とを区別可能にする

### Requirement 3: 開発者と Hermes Agent による双方向駆動

**Objective:** As a 開発者, I want タスクを実行中の Claude に対して私と Hermes Agent の双方から指示を出したい, so that エージェントに任せた作業へ必要なときだけ割り込んで方向を修正できる

#### Acceptance Criteria

1. The Workspace Pod shall 1 つの実行セッションに対し、開発者と Hermes Agent のいずれからの指示送出も受け付ける
2. The Workspace Pod shall セッションへ接続中のクライアントの一覧と、各クライアントが読み書き可能か否かを外部プロセスから取得可能にする
3. When 開発者がセッションに接続するとき, the Workspace Pod shall 既定で読み取り専用モードで接続させる
4. When 開発者が操作の引き継ぎを明示的に要求したとき, the Workspace Pod shall 読み書き可能モードでの接続を許可する
5. While 読み書き可能な開発者クライアントがセッションに接続している間, the Hermes Agent shall 当該セッションへの入力送出を停止する
6. When 読み書き可能な開発者クライアントが切断したとき, the Hermes Agent shall 当該セッションへの入力送出を再開する
7. The Hermes Agent shall 入力を送出する前に、対象セッションへの読み書き可能クライアントの接続状態を確認する
8. When 開発者が操作を引き継いだとき, the Hermes Agent shall 進行中タスクの状態を「人手介入中」として記録する

### Requirement 4: 接続元を選ばないリモート接続

**Objective:** As a 開発者, I want 手元のマシンが毎回変わっても即座にワークスペースへ接続したい, so that 環境構築の手間なくどこからでも作業を継続できる

#### Acceptance Criteria

1. The Platform shall 各ワークスペースに対し、接続元マシンへの恒久的なセットアップを要さずに作業ディレクトリと実行セッションへ到達する手段を提供する
2. When 開発者が認証を通過してワークスペースの接続先へアクセスしたとき, the Platform shall 接続元マシンへの追加インストールを要さずに作業ディレクトリの参照と編集を可能にする
3. The Platform shall 必須の到達経路において、ワークスペースごとに常駐する編集用サーバプロセスを配置しない
4. The Platform shall ワークスペースの払い出しにあたり、外部サービス上のデバイス登録またはノード登録を新規に生成しない
5. When ワークスペースが破棄されたとき, the Platform shall 当該ワークスペースに由来する登録情報を外部サービス上に残存させない
6. The Platform shall 接続元マシンごとの資格情報の事前登録を要さずに接続を認証する
7. Where 開発者が手元の統合開発環境からの接続を必要とする場合, the Platform shall 当該環境から作業ディレクトリと実行セッションへ到達する手段を提供し、この経路に限りクライアント側への導入を要してよい
8. While 開発者がワークスペースへ接続している間, the Lifecycle Manager shall ブラウザ経由の接続と SSH セッションのいずれをも接続とみなし、当該ワークスペースをアイドルとみなさない
9. If 認証を通過していないアクセスがあったとき, the Platform shall 接続を拒否する
10. Where 開発者が手元の統合開発環境からの接続を必要とする場合, the Platform shall 当該経路に限り、ワークスペース内での SSH サーバの稼働と、接続中のみ存在する編集用サーバプロセスの稼働を許容する
11. Where 開発者が手元の統合開発環境からの接続を必要とする場合, the Platform shall 当該経路の SSH 認証に短命な証明書を用い、その principal によって接続先を対象ワークスペースへ限定する
12. Where 開発者が手元の統合開発環境からの接続を必要とする場合, the Platform shall 当該経路においても接続元マシンごとの資格情報の事前登録を要さずに接続を認証する

### Requirement 5: Claude Code の認証

**Objective:** As a プラットフォーム運用者, I want 全ワークスペースで手動ログインなしに Claude Code を利用したい, so that ワークスペースの払い出しを完全に自動化できる

#### Acceptance Criteria

1. The Platform shall Claude Code の認証に、対話的なログイン操作を要さない長期の認証情報を用い、Kubernetes Secret として管理する
2. When Workspace Pod を起動するとき, the Workspace Provisioner shall 認証情報を Claude Code へ渡し、ワークスペース内での対話的なログイン操作を不要にする
3. The Workspace Pod shall Claude Code の設定領域をワークスペースごとに独立させ、他ワークスペースと共有しない
4. When Workspace Pod を起動するとき, the Workspace Provisioner shall 設定領域内に残存する保存済み認証情報を削除する
5. The Workspace Pod shall サブスクリプションプラン以外の認証経路が有効にならない状態で Claude Code を起動する
6. The Workspace Pod shall Claude Code の自動更新を無効化し、バージョンを固定して起動する
7. When ワークスペースの初期化が完了したとき, the Workspace Pod shall 実運用で依頼を処理するのと同一の経路およびセッション形態で 1 回のモデルリクエストを発行し、認証の疎通を確認する
8. If 認証の疎通確認が失敗したとき, the Workspace Pod shall ワークスペースを利用不可としてマークし、Hermes Agent へ通知する
9. The Platform shall 認証トークンを Claude Code 以外のプロセスから使用しない

### Requirement 6: 依頼の振り分けとワークスペースへの引き渡し

**Objective:** As a 開発者, I want 自然言語の依頼を投入するだけで適切なブランチの作業環境が用意され作業が始まってほしい, so that 定型的な段取り作業に手を取られずに済む

#### Acceptance Criteria

1. When 開発依頼を受け付けたとき, the Hermes Agent shall 対象リポジトリと対象ブランチを決定する
2. When 対象が決定したとき, the Hermes Agent shall 当該依頼が仕様駆動ワークフローを要する作業か、直接実装可能な軽微な変更かを判別する
3. When 判別が完了したとき, the Hermes Agent shall 対象ブランチのワークスペース払い出しを要求する
4. When ワークスペースが利用可能になったとき, the Hermes Agent shall 依頼内容と判別結果を対象の実行セッションへ送出する
5. The Hermes Agent shall 依頼を個々の実装タスクへ分解しない
6. While 依頼が処理中である間, the Hermes Agent shall セッションの出力とリポジトリ上の仕様成果物を情報源として進捗を判定する
7. While 依頼が処理中である間, the Hermes Agent shall ターンの完了を構造化された実行記録から判定し、画面表示の走査に依存しない
8. If ターンが D-4 で定める時間を超えて完了しないとき, the Hermes Agent shall 停滞として検知し、当該セッションの状態を取得して原因を判別する
9. The Hermes Agent shall ワークスペース内のセッションへ、自身のコンテナ外で実行される手段によって到達する
10. While 依頼が処理中である間, the Hermes Agent shall 依頼単位の状態（待機中 / 実行中 / 検証中 / 人手介入中 / 完了 / 失敗）を永続化し、照会可能にする
11. If 依頼が D-4 で定める時間を超えて進捗しないとき, the Hermes Agent shall 停滞として記録し、要求元へ通知する
12. The Hermes Agent shall 自身の推論処理を Claude Code とは別の推論バックエンドで実行し、Claude Code の利用枠を消費しない

### Requirement 7: 利用枠の管理と流量制御

**Objective:** As a プラットフォーム運用者, I want Claude Code の利用枠の消費を制御したい, so that サブスクリプションの制限に阻まれて並行開発が止まらない

#### Acceptance Criteria

1. The Task Queue Service shall 同時に実行中の Claude Code タスク数を、運用者が設定した上限以下に制限する
2. When 同時実行数が上限に達している状態で新規タスクが投入されたとき, the Task Queue Service shall 当該タスクをキューに保持し、実行枠が空き次第ディスパッチする
3. The Workspace Pod shall 各ワークスペースで使用する既定のモデルを設定可能とする
4. The Workspace Pod shall 各ターンで実際に使用されたモデルを構造化された実行記録から取得し、指定と異なるモデルへ切り替わった場合にこれを検知して通知する
5. The Task Queue Service shall 利用枠の到達を、画面表示や出力メッセージの文字列に依存しない手段で検知する
6. When 利用枠の到達を検知したとき, the Task Queue Service shall 到達した枠の種別（モデル別 / セッション / 週次）を判別する
7. If 到達した枠がモデル別のものであるとき, the Task Queue Service shall 別モデルへの切り替えを行ってタスクを継続する
8. If 到達した枠がセッションまたは週次のものであるとき, the Task Queue Service shall 新規タスクのディスパッチを停止し、Hermes Agent と運用者へ通知したうえで復帰を待機する
9. If 認証エラーが検知されたとき, the Task Queue Service shall 全ワークスペースへのタスク投入を停止し、運用者へ通知する
10. The Workspace Pod shall 利用枠の残量とリセット時刻を、Claude Code が自身のローカル状態として公開する範囲で、追加のモデルリクエストを発生させずに外部プロセスへ提供する
11. The Task Queue Service shall 取得した利用枠の残量にもとづいて新規タスクのディスパッチ可否を判断する
12. The Task Queue Service shall キュー滞留数・実行中タスク数・直近の枠到達履歴を照会可能にする
13. The Workspace Pod shall Claude Code に渡すシステムプロンプトの内容をワークスペース間で同一に保ち、プロンプトキャッシュの再利用を妨げない
14. The Workspace Pod shall ワークスペース固有の情報をシステムプロンプトから除外する
15. The Workspace Pod shall 開発者個人の設定・拡張を Claude Code へ読み込ませない
16. When 依頼の処理が完了したとき, the Workspace Pod shall セッションの蓄積コンテキストを解放する

### Requirement 8: ブランチ専用データベース

**Objective:** As a 開発者, I want ブランチごとに独立したデータベースを自動で用意したい, so that スキーマ変更やテストデータ投入が他ブランチに影響しない

#### Acceptance Criteria

1. The Platform shall 全ワークスペースが共用する単一のデータベースインスタンスを 1 つ払い出し、既存アプリが使用する本番データベースクラスタとは別のインスタンスとして配置する
2. When ワークスペースを払い出すとき, the Workspace Provisioner shall 当該インスタンス上に、ブランチ専用のデータベースと専用の接続資格情報を作成する
3. The Platform shall 当該インスタンスの合計ストレージ容量に、運用者が設定した上限を適用し、上限到達時に新規データベースの作成を拒否する
4. The Platform shall ブランチ専用データベースを本番データベースのバックアップ対象に含めない
5. When データベースが利用可能になったとき, the Workspace Pod shall マイグレーションツールを実行し、リポジトリ上の最新スキーマを適用する
6. If マイグレーション適用が完了し、かつ初期データが定義されているとき, the Workspace Pod shall 当該初期データを投入する
7. If マイグレーションまたは初期データ投入が失敗したとき, the Workspace Pod shall ワークスペースを利用不可としてマークし、失敗ログを Hermes Agent へ通知する
8. The Workspace Pod shall データベース接続情報を環境変数として作業ディレクトリのプロセスへ提供する
9. When ワークスペースが破棄されたとき, the Workspace Provisioner shall 対応するデータベースを削除する
10. While ワークスペースが中断状態にある間, the Workspace Provisioner shall 対応するデータベースを削除しない

### Requirement 9: E2E 自動テストとセルフヒーリング

**Objective:** As a 開発者, I want 実装後のテスト実行と失敗時の修正をエージェントに自律実行させたい, so that 動作する状態になるまでの往復を待たずに済む

#### Acceptance Criteria

1. When Claude Code が実装タスクを完了したとき, the Test Runner shall ワークスペース内でアプリケーションを起動し、対象リポジトリが宣言するユニットテストとブラウザ E2E テストを実行する
2. If テストが失敗したとき, the Test Runner shall 失敗テスト名・エラーメッセージ・スタックトレース・スクリーンショットの参照を収集する
3. When テスト失敗の証拠を収集したとき, the Test Runner shall 失敗の種別（実装の不具合 / テストの脆弱性 / 環境の問題）を分類する
4. When 失敗種別の分類が完了したとき, the Test Runner shall 分類結果と証拠を Claude Code へ送出し、修正を要求する
5. When 修正が完了したとき, the Test Runner shall 失敗したテストのみを再実行して修正を検証する
6. If セルフヒーリングの試行回数が D-3 で定める上限に達したとき, the Test Runner shall ループを終了し、最終的な失敗内容を Hermes Agent へ通知する
7. When 全テストが成功したとき, the Test Runner shall タスクを検証済みとしてマークし、Hermes Agent へ通知する
8. When テスト実行が終了したとき, the Test Runner shall テスト結果の HTML レポートとトレースログをオブジェクトストレージへ保存する
9. The Test Runner shall 保存したレポートをブラウザから閲覧可能にする
10. The Test Runner shall ブラウザ E2E テストを、開発者の接続の有無によらず実行可能にする
11. Where 開発者がワークスペースへ接続している間にエージェントによる対話的なブラウザ検証を要求した場合, the Workspace Pod shall 開発者の手元のブラウザを介して対象アプリケーションを操作し、観測結果を実行セッションへ返す
12. The Workspace Pod shall 対話的なブラウザ検証を、開発者が接続していない状態で実行されるセルフヒーリングループの成立条件としない

### Requirement 10: ブランチ間コンテキスト共有（Agent Blackboard）

**Objective:** As a 開発者, I want 並行稼働するエージェント同士が互いの作業内容を認識できるようにしたい, so that 同一ファイルの二重編集やインターフェース不整合を防げる

#### Acceptance Criteria

1. The Blackboard Service shall 各ブランチについて作業概要・変更中ファイル一覧・公開インターフェースを記録する
2. When ワークスペースが払い出されたとき, the Blackboard Service shall 当該ブランチのエントリを作成し、作業概要を登録する
3. When エージェントがファイルを変更したとき, the Blackboard Service shall 対象ブランチの変更中ファイル一覧を更新する
4. When ワークスペースの払い出し時または Blackboard の内容が更新されたとき, the Blackboard Service shall 各作業ディレクトリの `CLAUDE.md` を再生成し、他ブランチの作業概要と公開インターフェースを反映する
5. The Blackboard Service shall `CLAUDE.md` の再生成にあたり、共通部分の内容と順序をワークスペース間で同一に保ち、ブランチ固有の内容を共通部分より後に配置する
6. When `CLAUDE.md` を再生成したとき, the Blackboard Service shall 再生成後の内容が実行中のセッションへ反映される時点を、当該セッションの次のターン開始時とする
7. If 複数のアクティブなブランチが同一ファイルを変更中であると検知されたとき, the Blackboard Service shall 競合対象のファイル名と関係ブランチを含む警告を Hermes Agent へ出力する
8. When ワークスペースが破棄されたとき, the Blackboard Service shall 当該ブランチのエントリを非アクティブとしてマークする
9. The Blackboard Service shall 複数ワークスペースからの書き込みを直列化し、書き込みの一部のみが反映された状態を外部から観測させない

### Requirement 11: 外部アクセスとプレビュールーティング

**Objective:** As a 開発者, I want 各ブランチのアプリプレビュー・ワークスペースへの接続先・テストレポートに外部から URL でアクセスしたい, so that 外出先や他者との共有時にも動作確認ができる

#### Acceptance Criteria

1. When ワークスペースが払い出されたとき, the Ingress Router shall 当該ブランチのアプリケーション・ワークスペースへの接続先・テストレポートそれぞれに対するルーティング設定を作成する
2. The Ingress Router shall ホスト名をブランチ名から一意に導出し、他ブランチと衝突させない。導出したホスト名は既存のワイルドカード証明書が適用される単一ラベルの形式に収める
3. The Platform shall 外部からの通信をすべて cloudflared のアウトバウンドトンネル経由で受け入れ、宅内ルータのインバウンドポートを開放しない
4. The Platform shall ワークスペースの払い出しおよび破棄にあたり、cloudflared のトンネル設定の変更を要しない構成とする
5. The Platform shall ワークスペースへのリクエストを既存の forward auth 経路へ委ね、認証を通過したリクエストのみをワークスペースへ到達させる
6. If 認証を通過していないリクエストが到達したとき, the Ingress Router shall 当該リクエストを拒否する
7. When ワークスペースが破棄されたとき, the Ingress Router shall 対応するルーティング設定を削除する

### Requirement 12: チャット Bot からのタスク投入と結果通知

**Objective:** As a 開発者, I want Discord / Slack から開発タスクを投入し結果を受け取りたい, so that PC の前にいなくても開発サイクルを進行させられる

#### Acceptance Criteria

1. When 開発者がスラッシュコマンドを実行したとき, the Chat Bot Interface shall 指示内容を Hermes Agent へ新規タスクとして投入する
2. When タスクを受理したとき, the Chat Bot Interface shall タスク識別子を含む受理応答をコマンド実行元へ返す
3. When 実装タスクが完了したとき, the Chat Bot Interface shall 変更差分の概要をチャットへ通知する
4. When テスト実行が完了したとき, the Chat Bot Interface shall テスト結果の要約・アプリプレビュー URL・IDE URL・テストレポート URL をチャットへ通知する
5. If タスクが失敗・停滞・セルフヒーリング上限到達のいずれかに至ったとき, the Chat Bot Interface shall 理由を含む通知をチャットへ送信する
6. If 利用枠の到達により処理が停止したとき, the Chat Bot Interface shall 停止理由と復帰見込みをチャットへ通知する
7. The Chat Bot Interface shall 通知メッセージに認証トークン等の秘匿情報を含めない
8. If 許可されていないユーザーまたはチャンネルからコマンドが実行されたとき, the Chat Bot Interface shall タスクを投入せず拒否応答を返す

### Requirement 13: ワークスペースのライフサイクル管理

**Objective:** As a プラットフォーム運用者, I want 使われていないワークスペースを自動で中断したい, so that 限られた自宅クラスタのリソースを稼働中の作業に振り向けられる

#### Acceptance Criteria

1. While ワークスペースへの接続と実行中タスクの双方が D-2 で定める時間にわたり存在しない間, the Lifecycle Manager shall 当該ワークスペースを中断状態へ遷移させる
2. When ワークスペースを中断するとき, the Lifecycle Manager shall 実行環境を停止し、作業ディレクトリの内容を保持する
3. When 中断済みワークスペースへの接続要求またはタスク投入があったとき, the Lifecycle Manager shall ワークスペースを再開し、保持していた作業ディレクトリへ再接続する
4. When ワークスペースを再開したとき, the Lifecycle Manager shall Claude Code の実行セッションを再作成する
5. The Lifecycle Manager shall ワークスペースの稼働状態を、現在の準備完了状態にもとづいて判定する
6. The Lifecycle Manager shall 明示的な破棄要求がない限り、ワークスペースの作業ディレクトリを削除しない
7. When 開発者がワークスペースの破棄を要求したとき, the Lifecycle Manager shall 実行環境・作業ディレクトリ・データベース・ルーティング設定を削除する
8. If ワークスペースが D-2 で定める保持期間を超えて中断状態のまま経過したとき, the Lifecycle Manager shall 破棄候補として通知する
9. If ワークスペースの作業ディレクトリが配置されたノードが利用不可であるとき, the Lifecycle Manager shall 再開が不可能である旨を通知し、当該ワークスペースの作業内容の退避状況を併せて示す

### Requirement 14: セキュリティと権限管理

**Objective:** As a プラットフォーム運用者, I want エージェントの権限と秘匿情報の露出を最小化したい, so that 自律実行される処理がクラスタ全体へ影響を及ぼさない

#### Acceptance Criteria

1. The Platform shall ワークスペース操作用の Kubernetes 資格情報を専用の ServiceAccount として発行し、ワークスペース専用ネームスペース内のリソース操作権限のみを付与する
2. The Platform shall 当該 ServiceAccount にクラスタ全体の管理権限および他ネームスペースへのアクセス権限を付与しない
3. The Hermes Agent shall ワークスペースの操作にあたり当該 ServiceAccount の資格情報のみを使用し、自身が本基盤以外の用途で保持する権限を用いない
4. The Platform shall 認証トークンおよび API キーを Kubernetes Secret として管理し、マニフェスト上に平文で保持しない
5. The Platform shall 秘匿情報を外部シークレットストアから実行時にクラスタへ同期し、リポジトリには参照定義のみを配置する
6. The Hermes Agent shall プロンプト出力・ログ出力・チャット通知に秘匿情報を平文で含めない
7. The Platform shall ワークスペース間の直接通信を遮断する
8. The Platform shall ワークスペースから他ネームスペースのサービスおよび Secret への到達を遮断する
9. If 権限外の Kubernetes リソース操作が試行されたとき, the Platform shall 当該操作を拒否する
10. The Platform shall Hermes Agent が公開する管理用インターフェースに認証を設定し、認証なしで到達可能な状態にしない
11. The Platform shall チャット経由の指示を受け付ける対象を明示的な許可リストで限定し、未設定時に全件拒否となる設定を維持する
12. The Platform shall ワークスペースから到達可能な Git リモートを、当該ワークスペースの対象リポジトリに限定する
13. The Platform shall ワークスペースからの push 先を作業対象ブランチに限定し、既定ブランチおよび本基盤の構成を管理するリポジトリの既定ブランチへの push を拒否する
14. The Platform shall ワークスペースに付与する Git 資格情報を、本基盤の構成を管理するリポジトリへの書き込み権限を持たないものとする

### Requirement 15: リソース管理と起動性能

**Objective:** As a プラットフォーム運用者, I want ワークスペースの起動を高速かつリソース上限内に収めたい, so that 並行開発時に既存アプリを含むクラスタ全体を枯渇させない

#### Acceptance Criteria

1. The Platform shall 開発に必要なランタイムとツールをプリインストールしたベースイメージを、宣言的なビルド定義から生成する
2. The Platform shall ベースイメージを不変なバージョン識別子で参照し、可変タグを参照しない
3. When ベースイメージを更新したとき, the Platform shall 全ノードへの事前配置が完了してから当該バージョンを払い出し対象とする
4. When ワークスペースを払い出すとき, the Workspace Provisioner shall 事前に配置されたベースイメージを使用する
5. The Platform shall ワークスペース専用ネームスペースに ResourceQuota を適用し、運用者が設定した値によって同時起動可能な最大 Pod 数・合計メモリ・合計 CPU を制限する
6. If リソース上限に達している状態でワークスペースの払い出しが要求されたとき, the Workspace Provisioner shall 払い出しを保留し、要求元へリソース待ちである旨を通知する
7. The Platform shall 恒常稼働コンポーネントに CPU およびメモリの requests / limits を設定する
8. The Platform shall 恒常稼働コンポーネントの配置ノードを明示的に指定する
9. The Workspace Pod shall 運用者が設定した CPU・メモリ・ディスクの requests / limits を適用した状態で起動する
10. The Platform shall ワークスペースの Pod に既存アプリより低い優先度を設定し、ノードのリソースが逼迫した場合にワークスペース側を退避対象とする
11. The Platform shall ワークスペースが動作するノードのディスク使用量に上限を設定し、上限到達時に新規の払い出しを拒否する
12. The Workspace Pod shall パッケージキャッシュを作業ディレクトリと同じ永続領域に配置し、中断・再開をまたいで再ダウンロードを行わない

### Requirement 16: データ整合性と作業内容の耐久性

**Objective:** As a 開発者, I want 並行実行や障害によって作業内容が失われないことを保証したい, so that 復旧作業に時間を取られない

#### Acceptance Criteria

1. The Workspace Provisioner shall 1 つのワークスペースに対して 1 つの独立した作業ディレクトリのみを割り当てる
2. The Workspace Provisioner shall 同一の作業ディレクトリを複数のワークスペースから同時に使用させない
3. The Workspace Pod shall 1 つの作業ディレクトリに対して同時に動作する Claude Code プロセスを 1 つに制限する
4. When ワークスペースが破棄されたとき, the Workspace Provisioner shall 対応する作業ディレクトリを削除する
5. If ワークスペースの異常終了により作業ディレクトリにロックが残存したとき, the Workspace Provisioner shall 次回の再開時にロックを解除する
6. When ワークスペースを中断するとき, the Workspace Pod shall 実行中の書き込み処理の完了を待ってから停止する
7. When Claude Code がターンを完了したとき, the Workspace Pod shall 作業ディレクトリのコミットされていない変更を、ノード外に配置された保管先へ退避する
8. When ワークスペースを中断するとき, the Workspace Pod shall 作業ディレクトリの内容をノード外の保管先へ退避してから停止する
9. If 作業ディレクトリが配置されたノードが失われたとき, the Platform shall 直近に退避した内容から作業ディレクトリを再構成可能にする

### Requirement 17: GitOps によるプラットフォーム構成管理

**Objective:** As a プラットフォーム運用者, I want 本基盤自体の構成を宣言的に管理したい, so that 変更履歴を追跡でき、クラスタ再構築時に同じ状態を再現できる

#### Acceptance Criteria

1. The Platform shall 恒常稼働コンポーネントの Kubernetes マニフェストを本リポジトリの `apps/<app-name>/` 配下に配置する
2. The Platform shall 配置したマニフェストを既存リポジトリ規約に従い Helm chart 形式または Kustomize 形式のいずれかで構成する
3. When マニフェストの変更がリポジトリへ push されたとき, the Platform shall Argo CD の自動同期によりクラスタ状態へ反映させる
4. The Platform shall ワークスペースのテンプレート定義を GitOps 管理下に置き、実行時に払い出されるワークスペース実体を Argo CD の管理対象外とする
5. The Platform shall カスタムリソース定義およびワークスペースの永続ボリューム要求に、Argo CD の自動削除の対象から除外する同期設定を付与する
6. The Platform shall 恒常稼働コンポーネントの永続データを PersistentVolumeClaim またはオブジェクトストレージとして定義する
7. The Platform shall 本基盤のマニフェストが規約に適合することを、コミット時に自動検証する

### Requirement 18: Hermes Agent の導入と常駐運用

**Objective:** As a プラットフォーム運用者, I want 汎用の常駐エージェントをクラスタ上に立ち上げたい, so that 本基盤の窓口として使いつつ、将来の他用途にも同じ基盤を使い回せる

#### Acceptance Criteria

1. The Platform shall Hermes Agent を k3s クラスタ上に常駐プロセスとして配置する
2. The Platform shall Hermes Agent を単一のインスタンスとして稼働させ、同一の永続データ領域に対して複数のインスタンスを同時に起動しない
3. When Hermes Agent を更新するとき, the Platform shall 旧インスタンスの停止後に新インスタンスを起動する
4. If 停止要求から所定の猶予時間内に Hermes Agent が終了しないとき, the Platform shall 当該インスタンスを強制終了し、永続データの破損を伴わずに次のインスタンスを起動可能にする
5. The Platform shall Hermes Agent の推論処理に、Claude Code の利用枠を消費しない独立した推論バックエンドを接続する
6. The Platform shall Hermes Agent の永続データを単一の永続ボリュームに集約し、再起動をまたいで保持する
7. The Platform shall Hermes Agent の実行イメージに、ワークスペースの操作および Claude Code の起動に必要なツール一式を含める
8. The Platform shall Hermes Agent にチャットプラットフォームとの連携を構成する
9. The Platform shall チャット連携を送信方向の接続のみで成立させ、外部からの受信ポートを開放しない
10. The Platform shall Hermes Agent へ本基盤以外の用途のスキルを後から追加できる構成とする
11. When Hermes Agent が再起動したとき, the Hermes Agent shall 中断時点の会話履歴とセッション同一性を復元する
12. If Hermes Agent の永続データが読み取り不能であるとき, the Hermes Agent shall 依頼の受付を停止し、運用者へ通知する
13. If Hermes Agent の再起動により実行中の処理が中断されたとき, the Hermes Agent shall 当該依頼を未完了として検知し、再投入または運用者への通知を行う
14. The Platform shall Hermes Agent に CPU およびメモリの requests / limits を設定する
15. If 推論バックエンドが利用不可であるとき, the Hermes Agent shall 依頼の受付を停止し、運用者へ通知する
16. The Platform shall Hermes Agent の実行イメージを不変なバージョン識別子で参照し、可変タグを参照しない
17. The Platform shall Hermes Agent の構成を宣言的なマニフェストとして管理する

### Requirement 19: Hermes Agent へのコーディング環境操作能力の付与

**Objective:** As a プラットフォーム運用者, I want 既に稼働している汎用エージェントへコーディング環境の操作能力を後から足したい, so that 専用インスタンスを増やさずに済み、エージェントの他用途にも影響しない

#### Acceptance Criteria

1. The Platform shall コーディング環境の操作能力を、稼働中の Hermes Agent へ後から追加可能な単位（スキルおよび資格情報）として提供する
2. When 当該能力を Hermes Agent へ付与するとき, the Platform shall ワークスペース操作用の資格情報とワークスペース管理手順をスキルとして供給する
3. The Platform shall 供給するスキルを宣言的なマニフェストから配置し、マニフェストを唯一の変更元とする
4. The Platform shall 当該能力を Hermes Agent から取り外し可能とし、取り外し後も Hermes Agent の他の機能が動作し続けるようにする
5. The Platform shall Claude Code の起動と操作に Hermes Agent が備える既存のスキルを利用する
6. The Platform shall 当該能力の付与にあたり Hermes Agent のインスタンスを追加起動しない
7. The Hermes Agent shall Claude Code をワークスペース内で実行させ、自身のコンテナ内では実行しない
8. If Hermes Agent が利用不可であるとき, the Platform shall 払い出し済みワークスペースへの開発者の直接接続を妨げない

### Requirement 20: Git 資格情報とブランチの完了処理

**Objective:** As a 開発者, I want エージェントが行った変更が追跡可能な形で確定され、作業後のブランチが整理されてほしい, so that 誰がいつ何を変更したかを追え、不要なブランチとワークスペースが残らない

#### Acceptance Criteria

1. The Platform shall ワークスペースが Git リモートへ接続するための資格情報を、ワークスペースごとに払い出す
2. The Workspace Pod shall コミットの author を、本基盤が自律実行したものと識別可能な identity として記録する
3. The Workspace Pod shall 開発者が手動で介入して行った変更を、その旨が識別可能な形で記録する
4. The Workspace Pod shall force push を行わない
5. When 依頼の処理が検証済みとして完了したとき, the Hermes Agent shall 作業ブランチの変更をリモートへ push する
6. When 作業ブランチを push したとき, the Hermes Agent shall 統合を要求する Pull Request を作成し、その URL と変更概要を開発者へ通知して承認を求める
7. The Platform shall 開発者の明示的な承認を得ていない Pull Request を既定ブランチへ統合しない
8. When 開発者が統合を承認したとき, the Hermes Agent shall 当該 Pull Request を統合する
9. When Pull Request が統合または却下されたとき, the Lifecycle Manager shall 対応するワークスペースを破棄候補として通知する

## 検証待ち事項

以下は要件を確定する前に実機検証が必要であり、結果によって上記の一部が変わる。

- **V-1**: ワークスペース実体の実現手段が Requirement 1・13・16 を満たすか。採用候補では、払い出し要求の削除に連動して作業ディレクトリの永続ボリュームも削除され、保持を指示する設定は要求オブジェクト自体の保持にとどまることをソース上で確認済み。また事前起動済みインスタンスを用いる場合、永続ボリュームの配置ノードは充填時点で確定し払い出し時に選択できない。Requirement 13-6（明示的な破棄要求がない限り作業ディレクトリを削除しない）と Requirement 16-7 以降の退避要件を、採用候補の標準機能で満たせるか、別手段を要するかを判定する必要がある

## 設計フェーズで決定する事項

以下は要件を左右しないが、設計フェーズで判断を要する。

- **S-1**: 実行セッションへの接続を多重化する手段の選定（Requirement 3-2）。実行セッションの機構自体は、複数クライアントが同時に接続した場合に表示内容と入力を共有することを実機で確認済みである。一方、接続中クライアントの一覧と各クライアントの読み書き可否を外部プロセスから取得する手段は備えておらず、これらを満たす多重化手段を併用する必要がある
- **S-2**: モデル別枠の使い分け（Requirement 7-7）が、ワークスペースで用いる認証情報の下で実際に機能するか。既定モデルが降格しないことは実機で確認済みである。ただし当該認証情報のプロファイル上でプラン種別が実際の契約と異なって扱われる事象を観測しており、契約に応じた枠を利用できるかは未確認
- **S-3**: Hermes Agent からワークスペース内のセッションへ到達する手段の選定（Requirement 6-9）。Hermes Agent は SSH による外部ホストでのコマンド実行を標準で備える一方、Kubernetes API 経由の実行は備えておらず、後者を採る場合は拡張機構による自作を要する
- **S-4**: Hermes Agent に接続する推論バックエンドのモデル選定。複数の応答形式に対応する仕組みを備えており、非対応の形式に遭遇した場合はエラーまたは代替バックエンドへの切り替えとなる。どのモデルを主系・代替系に割り当てるかを決める
- **S-5**: Hermes Agent の停止時に内部処理が終了しない事象への対処（Requirement 18-4）。強制終了を前提とした猶予時間の設定と、永続データの整合性を保つ手順を決める
- **S-6**: 事前起動済みインスタンスを用いる場合のノード分散方針。配置は充填時点で確定するため、分散を制御するにはテンプレート側でスケジューリング条件を指定する必要がある

## 追跡事項

- **T-1**: 上流にて、ワークスペースを Kubernetes 上の独立した Pod として払い出す実行バックエンドが機能要望として提起されている。本仕様の構成と目的が重複するため、実装が進んだ場合は自作範囲を縮小できる可能性がある。動向を追う
- **T-2**: 本基盤が依存する対話型実行の利用枠の扱いについて、提供元が課金体系の変更を予告した上で保留している。変更が施行された場合、前提条件 C-1 の成立性に影響する
