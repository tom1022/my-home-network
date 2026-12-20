---
name: devplatform-workspace
description: 自律並行開発基盤のワークスペースを払い出し・中断・再開・破棄し、ワークスペース内の実行セッションへ到達する。ブランチごとの開発環境を用意する必要があるとき、または既存ワークスペースの状態を調べるときに使う。
version: 1.0.0
metadata:
  hermes:
    category: devplatform
    tags:
      - kubernetes
      - workspace
      - claude-code
---

# ワークスペースの操作

自宅 k3s クラスタ上の自律並行開発基盤 (devplatform) を操作する。ワークスペースは
ブランチ 1 本につき 1 つの隔離された開発環境で、作業ディレクトリ・ブランチ専用
データベース・実行セッション (Claude Code) を持つ。

## 前提

- `$KUBECTL` に kubectl の絶対パスが入っている。素の `kubectl` は PATH に無いので必ず
  この変数を使う。
- `$DEVPLATFORM_WORKSPACE_NAMESPACE` が対象の namespace。以下では `$NS` と書く。
- 権限はこの namespace 内に限られる。他の namespace やクラスタ全体の操作は拒否される。
  拒否されたときに別の資格情報を探してはならない。

```sh
NS="$DEVPLATFORM_WORKSPACE_NAMESPACE"
```

## やってはいけないこと

- **Claude Code をこのコンテナの中で実行しない。** Claude Code はワークスペースの中で
  動いており、こちらから起動し直したり手元で走らせたりしない。到達は必ず
  `$KUBECTL exec` 経由で行う。
- ワークスペースの実体 (StatefulSet / PVC / Secret / IngressRoute) を直接作らない・
  消さない。これらは制御プレーンが `Workspace` リソースから調停する。こちらが触るのは
  `Workspace` と `TaskRequest` だけ。
- `Workspace` の `status` を書き換えない。読むだけ。

## ワークスペースの一覧

```sh
$KUBECTL -n "$NS" get workspaces
```

各行の `PHASE` が状態機械の現在値で、`Provisioning` / `Ready` / `Suspended` /
`Failed` / `Terminating` のいずれか。詳細は次で読む。

```sh
$KUBECTL -n "$NS" get workspace "$NAME" -o yaml
```

見るべき `status` のフィールド:

- `phase` — 上記の状態
- `workspaceId` — ワークスペース識別子
- `sessionId` — 実行セッション識別子
- `urls.preview` / `urls.session` / `urls.report` — アプリプレビュー・セッション接続先・
  テストレポートの各 URL
- `conditions` — 付帯リソースごとの状態と失敗理由。`phase` が `Failed` や
  `Provisioning` のまま進まないときはここに理由が出る

## 払い出し

`Workspace` を 1 つ作る。制御プレーンが実体を調停し、`status.phase` が `Ready` に
なったら使える。

```sh
cat <<EOF | $KUBECTL -n "$NS" apply -f -
apiVersion: devplatform.fickledev.com/v1alpha1
kind: Workspace
metadata:
  name: <ブランチから導いた DNS ラベル>
spec:
  repository: <owner/repo。SSH 短縮形や HTTPS URL でもよい>
  branch: <作業ブランチ>
  baseBranch: <省略可。branch がリモートに無いときの分岐元>
  templateRef: default
EOF
```

- `templateRef` は `$KUBECTL -n "$NS" get workspacetemplates` で確認できる。既定は
  `default`。
- 同じブランチのワークスペースが既にあるときは作り直さず、既存のものを使う。
- 払い出しがリソース待ちで保留されることがある。`status.conditions` にその旨が出るので、
  `Ready` になるまで待つ。

## 中断・再開

`spec.desiredPhase` を切り替える。作業ディレクトリとブランチ専用データベースは保持され、
再開すると同じ内容へ戻る。

```sh
$KUBECTL -n "$NS" patch workspace "$NAME" --type merge -p '{"spec":{"desiredPhase":"Suspended"}}'
$KUBECTL -n "$NS" patch workspace "$NAME" --type merge -p '{"spec":{"desiredPhase":"Ready"}}'
```

`desiredPhase` に指定できるのは `Ready` と `Suspended` だけ。

## 破棄

`Workspace` を消すと、実行環境・作業ディレクトリ・データベース・ルーティング設定が
まとめて消える。**元に戻せない。** 明示的な破棄要求があるときだけ実行する。

```sh
$KUBECTL -n "$NS" delete workspace "$NAME"
```

## 実行セッションへ到達する

セッションは、ワークスペース Pod の中で 8787 番ポートに HTTP API を出している。この
namespace の外からはネットワーク的に届かないので、Pod の中でコマンドを実行して到達する。

まず Pod を引く。ラベルはワークスペース名で付いている。

```sh
POD=$($KUBECTL -n "$NS" get pod -l devplatform.fickledev.com/workspace="$NAME" -o name | head -n 1)
```

Pod の中で `curl` を叩く。コンテナは `workspace`。

```sh
ws() { $KUBECTL -n "$NS" exec "$POD" -c workspace -- curl -sS "$@"; }
```

### ターンの状態を読む

```sh
ws http://localhost:8787/turn
```

Claude Code の構造化された実行記録から導いた状態が返る。画面表示を読み取ってターンの
完了を判断してはならない。

### 出力を読む

```sh
ws "http://localhost:8787/output?since=0"
```

`chunks[].seq` が次に渡す `since` の値。前回の `seq` を渡すと続きだけが返り、取りこぼしも
重複も出ない。

### 入力を送る

```sh
ws -X POST -H 'Content-Type: application/json' \
  --data '{"text":"<セッションへ送る文字列>"}' \
  http://localhost:8787/input
```

送れたときは本文の無い 204 が返る。返る主なエラー:

- `409` + `{"kind":"WritableClientPresent","clientId":...}` — 開発者が読み書きで接続中。
  **送ってはならない。** 切断されるまで待つ。
- `409` + `{"kind":"SessionNotRunning"}` — セッションが動いていない。ワークスペースが
  `Ready` かを確認する。
- `500` + `{"kind":"InputRejected"}` — 送出そのものが失敗した。

### 接続中のクライアントを見る

```sh
ws http://localhost:8787/clients
```

`writable: true` のクライアントが 1 つでもあれば、入力を送ってはならない。

### その他

```sh
ws http://localhost:8787/changed-files   # 作業ディレクトリの変更中ファイル
ws http://localhost:8787/ssh-sessions    # ワークスペースを掴んでいる SSH 接続数
```

## タスクの投入

Claude Code の同時実行数は基盤側で上限管理されている。セッションへ直接送るのではなく
枠を取ってから流したい場合は `TaskRequest` を作る。制御プレーンが枠の空きを見て
`status.phase` を `Pending` から `Running` へ進める。

```sh
cat <<EOF | $KUBECTL -n "$NS" apply -f -
apiVersion: devplatform.fickledev.com/v1alpha1
kind: TaskRequest
metadata:
  name: <一意な名前>
spec:
  workspaceRef: <Workspace の metadata.name>
EOF
```

`status.phase` は `Pending` / `Running` / `Verifying` / `HumanIntervention` /
`Completed` / `Failed`。`Pending` のまま進まない理由は `status.conditions` の
`Dispatched` に出る。
