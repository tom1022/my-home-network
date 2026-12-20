# hermes-agent

自律並行開発基盤の窓口となる常駐エージェント (Hermes Agent) を配備する Helm chart。
上流 [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent) の
公式イメージをそのまま使い、この chart が与えるのは配備形態・推論バックエンドの接続先・
チャット連携とアクセス制御の設定だけである。

依頼の振り分け、進捗集約、ワークスペース操作といった基盤固有の振る舞いは、
スキルとして供給する。付け外しの単位はスキルであり、上流のイメージは変更しない。

## 前提となるクラスタ構成

| 依存 | 用途 | 本リポジトリ内の定義 |
|---|---|---|
| Argo CD + ApplicationSet | `apps/*` の同期 | `apps/argocd/` |
| Infisical Kubernetes Operator | 秘匿情報の同期 | `apps/infisical-operator/` |
| devplatform | ワークスペースの払い出し先 | `apps/devplatform/` |

`apps/hermes-agent/` を置いた時点で ApplicationSet が `hermes-agent` という
Application と同名 namespace を自動生成する。

## 利用者が用意するもの

Infisical の `prod` 環境 (`values.yaml` の `infisical.projectId` /
`environmentSlug` / `secretPath`) に登録する。値をリポジトリへ置いてはならない。

| Infisical のキー | 中身 | 必須 |
|---|---|---|
| `ANTHROPIC_API_KEY` | Anthropic API キー (従量課金)。他のアプリと共用できる | 必須 |
| `HERMES_SLACK_BOT_TOKEN` | Slack の bot トークン (`xoxb-`) | `chat.platform: slack` のとき必須 |
| `HERMES_SLACK_APP_TOKEN` | Slack の app-level トークン (`xapp-`)。Socket Mode に要る | `chat.platform: slack` のとき必須 |
| `HERMES_DISCORD_BOT_TOKEN` | Discord の bot トークン | `chat.platform: discord` のとき必須 |
| `HERMES_API_SERVER_KEY` | API server の Bearer キー (8 文字以上) | `admin.apiServer.enabled: true` のときのみ |
| `HERMES_GITEA_TOKEN` | Gitea のアクセストークン。Pull Request の作成・参照・統合に使う | `codingSkills.enabled: true` のとき必須 |

`HERMES_GITEA_TOKEN` は Pull Request を扱うためだけのものである。作業ブランチの
push はワークスペースが自前の資格情報で行うので、このトークンに Git の書き込み権限は
要らない。Gitea のトークンは利用者単位でリポジトリ単位に絞れないため、**本基盤の構成を
管理するリポジトリ (`giteaadmin/gitops-apps`) の既定ブランチへ書き込めないユーザー**で
発行する。トークンのスコープではなく、そのユーザーの権限と既定ブランチの保護設定が
実際の境界になる。

`ANTHROPIC_API_KEY` は他のアプリと共用するキーで、Secret は namespace をまたいで
マウントできないため、同じ値をこの namespace へも同期する。

秘匿情報以外に、配備先に合わせて `values.yaml` で調整するもの:

- `inference.provider` / `inference.model` / `inference.baseUrl` / `inference.probePath` —
  推論バックエンド。Anthropic API に直接接続し、API キーは従量課金で Claude Code の
  サブスクリプション枠とは別。`baseUrl` と `probePath` は `inference-probe` の疎通確認にだけ使う
- `chat.platform` — `slack` (既定) または `discord`
- `chat.allowedUsers` / `chat.allowedChannels` — 指示を受け付ける対象
- `codingSkills.gitea.baseUrl` — Gitea の API のベース URL。既定は git remote と同じホスト
- `nodeSelector` — 配置ノード
- `resources` — 実測後に調整する。既定値は暫定
- `persistence.size` — 会話履歴とメモリの成長に合わせる

## アクセス制御

指示を受け付ける対象は `chat.allowedUsers` / `chat.allowedChannels` で限定する。
**この 2 つを空のまま配備した場合、上流は全てのメッセージを拒否する。**
許可リストを迂回する `GATEWAY_ALLOW_ALL_USERS` / `SLACK_ALLOW_ALL_USERS` /
`DISCORD_ALLOW_ALL_USERS` は、値の如何によらずマニフェストから出力しない。
「未設定なら全件拒否」という上流の既定が、設定漏れによって崩れる経路を持たせないため。

管理ダッシュボードは `hermes.fickledev.com` で公開する。経路は Cloudflare Tunnel の
ワイルドカード → Traefik → forward-auth-chain (oauth2-proxy / Kanidm) → ダッシュボード
自身の OIDC (Kanidm の public クライアント `hermes-dashboard`。Kanidm 側の定義は
my-home-network リポジトリの terraform-kanidm)。ダッシュボードではエージェントへの
指示・設定変更・MCP 追加ができるため、前段 1 つの突破で操作を許さないよう二段で守る。
`admin.dashboard.enabled: false` にすると 9119 のポート・Service・Ingress が消える。
API server (`admin.apiServer`) は既定で無効で、有効化するには上表の Bearer キーが要る。

チャット連携は Slack Socket Mode (既定) と Discord Gateway のいずれも
WebSocket の送信方向接続のみで成立する。ダッシュボード以外に受信ポートは開かない。

## 自動で用意されるもの

この chart は資格情報を発行しない。`/opt/data` (永続ボリューム) 配下の
会話履歴・セッション・メモリ・スキルは、上流が初回起動時に初期化する。

`config.yaml` は ConfigMap を唯一の変更元とし、Pod の初期化時に永続ボリューム上へ
複製される。上流は起動時に `config.yaml` へスキーマ移行を書き戻し、エージェント自身も
設定を編集しうるが、複製が毎回の起動で走るためリポジトリ側の内容が常に勝つ。

## コーディング環境操作能力

`codingSkills.enabled` (既定 `true`) が、この基盤のワークスペースを操作する能力の
付け外しを決める。稼働中のエージェントへ後から足せる単位になっており、外しても
チャット応答・推論バックエンド・会話履歴はそのまま動き続ける。

有効なとき、以下が Pod へ足される。

| 足されるもの | 中身 |
|---|---|
| スキル | `skills/<名前>/SKILL.md` を ConfigMap 化し、`/opt/skills/devplatform/<名前>/` へ read-only でマウント |
| 資格情報 | ServiceAccount `hermes-agent-workspace-operator` (下表の権限のみ) |
| ツール | 初期化コンテナが `kubectl` を `/opt/kubectl/kubectl` へ配置し、絶対パスを `KUBECTL` 環境変数で渡す |

スキルを増やすときは `skills/` にディレクトリを 1 つ作り、`SKILL.md` を置くだけでよい。
ConfigMap・ボリューム・マウントはディレクトリの走査から生成される。

### 供給されるスキル

| スキル | 役割 |
|---|---|
| `devplatform-workspace` | ワークスペースの払い出し・中断・再開・破棄と、実行セッションへの到達手順 |
| `devplatform-dispatch` | 依頼からリポジトリとブランチを決め、仕様駆動か直接実装かを判別してセッションへ渡す |
| `devplatform-progress` | セッション出力と仕様成果物から進捗を判定し、停滞を検知して `TaskRequest` へ記録する |
| `devplatform-session` | 入力送出の前に接続状態を確かめ、開発者が読み書きで繋いでいる間は送らずに待つ |
| `devplatform-recovery` | 自身の再起動をまたいで中途半端に残った依頼を棚卸しし、再開か通知かを決める |
| `devplatform-notify` | 実装完了・テスト結果・失敗や停滞・利用枠到達をチャットへ知らせる共通の出口 |
| `devplatform-git` | 検証済みの変更を push し、Pull Request を作って承認を待ち、承認されたものだけを統合する |

ワークスペース側からこちらへ通知が届くことはない。受信ポートを開いていないためで、
起きたことは `devplatform-notify` の手順に従って読みに行く。読みに行く先はいずれも
永続化された記録なので、読み落としても次に読んだときに拾い直せる。

`skills.external_dirs` は上流の言うとおり書き込み保護境界ではない。マウントを
read-only にしていることが「マニフェストを唯一の変更元とする」を成り立たせている。

### ServiceAccount の権限範囲

`codingSkills.workspaceNamespace` (既定 `devplatform-workspaces`) に束縛した Role
1 つだけを持つ。ClusterRole は作らず、他の namespace へは一切到達できない。

| 対象 | 動詞 |
|---|---|
| `workspaces` | get / list / watch / create / update / patch / delete |
| `workspaces/status`, `workspacetemplates` | get / list / watch |
| `taskrequests` | get / list / watch / create / update / patch / delete |
| `taskrequests/status` | get / list / watch / update / patch |
| `pods`, `pods/log` | get / list |
| `pods/exec` | create |

`pods/exec` は、実行セッションへ到達する唯一の経路。ワークスペースの 8787 番ポートは
NetworkPolicy によって `devplatform` namespace からしか届かないため、この namespace の
外からはワークスペース Pod の中でコマンドを実行して到達する。Claude Code はワークスペース
の中で動き、この Pod の中では動かない。

`codingSkills.enabled: false` にすると、スキル・Role・RoleBinding・ServiceAccount・
`kubectl` の配布がすべて消え、`automountServiceAccountToken: false` になって
Kubernetes の資格情報を一切持たなくなる。

## 更新と停止

永続データの実体は SQLite (WAL) であり、同じデータディレクトリへ複数のインスタンスを
向けてはならない。そのため StatefulSet の `replicas: 1` + `RollingUpdate` とし、
同一 ordinal を停止し切ってから新しい Pod を起動する形にしている。
`replicas` を増やしてはならない。

上流には停止要求を受けても終了しない未修正の不具合が複数ある。
`terminationGracePeriodSeconds` (既定 30 秒) を短く取り、猶予満了後の強制終了を
前提としている。強制終了されても次のインスタンスは起動できる。

## 起動前の確認

チャットの受付を始める前に、初期化コンテナが 2 つのことを確かめる。どちらかが失敗すると
Pod は起動せず、その結果として依頼の受付が止まる。

- `data-integrity` — `/opt/data` へ書けること、`state.db` が開けて破損していないこと。
  停止要求で終了しない上流の不具合により強制終了が常態になるため、次の起動側で確かめる。
  初回起動 (`state.db` が無い) は正常として通す。
- `inference-probe` — `inference.baseUrl` へ到達できること (接続・DNS・TLS)。

**どちらの失敗も、チャットには流れない。** 起動前の段階では通知を送る主体そのものが
まだ動いていないため、運用者への伝達は Pod の状態とログに限られる。通知経路がチャット
連携しかないことに伴う縮退で、design.md の Monitoring 節が許容している範囲にある。
Pod が `Init:Error` や `CrashLoopBackOff` で止まっているとき、チャットの bot は
無反応になる。応答が無い場合はまずここを見る。

```sh
kubectl -n hermes-agent describe pod hermes-agent-0
kubectl -n hermes-agent logs hermes-agent-0 -c data-integrity
```

## 縮退している点

- **推論バックエンドと永続データの確認は起動時の 1 回のみ。** 稼働中にバックエンドが
  落ちた場合や、稼働中にデータが壊れた場合は検知しない。
- **スキルの索引は起動時にしか作られない。** `skills/` の内容を変えると Pod が作り直され、
  その間 (数十秒) はチャットの応答が止まる。
- **承認の強制はリモート側にある。** `devplatform-git` スキルは Gitea のレビューが
  `APPROVED` であることを確かめてから統合するが、これは手順であって強制点ではない。
  既定ブランチを実際に守るのは Gitea 側のブランチ保護設定なので、承認済みレビューを
  必須にする設定をリモートに入れておく。

## 配備手順

1. 上表の依存を配備する。
2. Infisical の `prod` 環境に、利用者が用意するキーを登録する。
3. `values.yaml` を配備先に合わせて調整する。特に `chat.allowedUsers` を入れる
   (空のままでは全てのコマンドが拒否される)。
4. `apps/hermes-agent` を push する。
5. `./scripts/validate-manifests.sh` と `./apps/hermes-agent/tests/run.sh` で
   レンダリング結果を確認する (前者は pre-commit hook からも実行される)。

同期後、`hermes-agent` Pod が Running になっていること、初期化コンテナ
`data-integrity` と `inference-probe` が成功していること、チャット側で bot が
オンラインになっていることを確認する。

## イメージ

上流の公式イメージ `nousresearch/hermes-agent` を使う。ビルドは不要。
タグは日付ベースの release タグを固定して参照し、`latest` / `main` は使わない
(main への push ごとに動くため)。`values.yaml` の `image.digest` に manifest list の
digest を置き、`repository:tag@digest` の形で不変参照にしている。
digest は multi-arch の index を指すので、ノードのアーキテクチャに応じて解決される。

## テスト

`tests/run.sh` が `helm template` の出力に対してアサーションを実行する。
リモートで CI が稼働していないため、`scripts/validate-manifests.sh`
(レンダリングが通るか) より一段細かい「レンダリング結果が要件どおりか」の検証を
ここに置いている。
