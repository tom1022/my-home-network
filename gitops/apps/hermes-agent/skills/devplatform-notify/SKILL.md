---
name: devplatform-notify
description: 開発依頼の実装完了・テスト結果・失敗や停滞・利用枠到達をチャットへ通知する。他の devplatform スキルが「知らせる」と判断したときの共通の出口として使う。
version: 1.0.0
metadata:
  hermes:
    category: devplatform
    tags:
      - notification
      - workspace
      - chat
---

# 結果の通知

自律並行開発基盤で起きたことを、依頼を出した相手へチャットで伝える。送信の手段は
すでに設定されているチャット連携そのもので、通知のための別の経路を作らない。

このスキルは「何を情報源にし、何を載せ、何を載せてはならないか」だけを決める。
`devplatform-progress` / `devplatform-recovery` / `devplatform-git` の各スキルは、
知らせるべき事象を見つけたらここへ渡す。

## 通知は取りに行って作る

**ワークスペース側から通知が飛んでくることはない。** こちらは受信ポートを開いておらず、
基盤の押し出し通知 (`HERMES_NOTIFY_URL`) は宛先が未設定のまま無効になっている。
起きたことは必ず自分で読みに行く。読みに行く先はすべて永続化された記録なので、
通知が 1 回落ちても次に読んだときに拾い直せる。

```sh
NS="$DEVPLATFORM_WORKSPACE_NAMESPACE"
ws() { $KUBECTL -n "$NS" exec "$POD" -c workspace -- "$@"; }
```

## すべての通知に入れるもの

- **タスク識別子** — `TaskRequest` の名前。通知の到着順は保証されておらず、受け取った側が
  どの依頼の話かを対応付ける手がかりがこれしかない。
- 対象のリポジトリとブランチ。
- いま依頼がどの状態にあるか (`TaskRequest` の `status.phase`)。

## 実装タスクが完了したとき

変更差分の概要を伝える。ファイル一覧は実行セッションから取る。

```sh
ws curl -sS http://localhost:8787/changed-files
```

`{"files": [...]}` が返る。作業ディレクトリのコミットされていない変更を含めた、
いま何を触っているかの一覧である。件数が多いときは全部貼らず、ディレクトリ単位に
まとめて「どのあたりを触ったか」が分かる粒度にする。差分の中身そのもの
(`git diff` の出力) を貼らない。秘匿情報が紛れ込む経路になる。

## テスト実行が完了したとき

結果の要約と 3 つの URL を伝える。URL は `Workspace` の `status` から読む。

```sh
$KUBECTL -n "$NS" get workspace "$WS" \
  -o jsonpath='{.status.urls.preview}{"\n"}{.status.urls.session}{"\n"}{.status.urls.report}'
```

- `urls.preview` — アプリのプレビュー
- `urls.session` — ワークスペースへの接続先
- `urls.report` — テストレポート

3 つとも載せる。空のものがあれば、その項目はまだ用意されていない旨を書く。
勝手にホスト名を組み立てて補わない。

結果の要約は実行の永続記録から取る。通知の成否によらずこちらが正になる。

```sh
ws sh -c 'cat /workspace/testruns/*/result.json'
```

`passed` が成否、`attempt` が何回目の実行か、`failures[]` に `testName` /
`message` / `category` が入っている。要約にはテスト名と分類までを載せ、スタック
トレースは載せない。詳細はレポート URL の先にある。

## 失敗・停滞・セルフヒーリング上限に達したとき

理由を必ず添える。理由の取り出し先は事象ごとに違う。

| 事象 | 読む場所 | 見るもの |
|---|---|---|
| ターンの失敗 | `GET /turn` | `kind` が `Failed`、`errorKind` に API 側の種別 |
| プロセスの異常終了 | `GET /turn` | `kind` が `Failed`、`detail` に終了の状況 |
| テストの失敗 | `result.json` | `passed` が false、`failures[]` |
| セルフヒーリング上限 | `result.json` | `attempt` が 4 に達しても `passed` が false |
| 停滞 | `devplatform-progress` の判定結果 | ターン 15 分 / 依頼 2 時間の超過 |

セルフヒーリングは修正の試行 **3 回**を上限に打ち切られる (D-3)。最初の実行は修正の
試行ではないので、打ち切られた時点の `attempt` は 4 になる。3 で打ち切られたと読むと、
まだ最後の 1 回が走っているうちに「もう直らない」と伝えることになる。上限に達した通知
(`SelfHealingExhausted` に相当する状態) は「まだ直っていない」ことを明示し、最後の
失敗内容とレポート URL を添える。自動での修正はもう走らないので、人が引き取る必要が
あることが伝わる書き方にする。

停滞の通知には、停滞と判断した根拠 (どちらの閾値を超えたか) と、
`devplatform-progress` が判別した原因を添える。原因が分からないままでも通知する。
黙って待ち続けない。

## 利用枠に到達して処理が止まったとき

**枠の種別を自分で判定し直さない。** 制御プレーンのタスクキューがすでに判別し、
結果を `TaskRequest` の条件として書いている。

```sh
$KUBECTL -n "$NS" get taskrequest "$TASK" \
  -o jsonpath='{.status.conditions[?(@.type=="Dispatched")].reason}{"\t"}{.status.conditions[?(@.type=="Dispatched")].message}'
```

`reason` に出る値と意味:

- `QuotaExhausted` — 利用枠に到達してディスパッチが止まっている。`message` に
  どの枠 (`model` / `session` / `weekly`) が尽きたかが入る。
- `AuthError` — 認証情報の問題で全ワークスペースへの投入が止まっている。復帰には
  人の対処が要る。
- `ConcurrencyLimit` — 同時実行数の上限。枠の話ではないので停止として通知しない。
  待っているだけである。
- `WorkspaceNotReady` — ワークスペースがまだ整っていない。これも停止ではない。

復帰見込みは実行セッションが持つ利用枠の記録から取る。

```sh
ws curl -sS http://localhost:8787/usage
```

`UsageSnapshot` の配列が返る。`active` が true で `remainingPercent` が尽きている
ものが効いている枠で、その `resetsAt` が復帰の見込み時刻になる。`resetsAt` が
空のときは「復帰時刻は不明」と書く。自分で見積もった時刻を書かない。

## 載せてはならないもの

通知の文面だけでなく、ログ出力・プロンプトへの引用を含めて、以下を平文で扱わない。

- ServiceAccount のトークン、`/var/run/secrets/` 配下の内容
- Git の資格情報 (デプロイキー・アクセストークン・`.git-credentials`)
- データベースの接続文字列と資格情報
- 推論バックエンドの API キー、チャットの bot トークン、Gitea のトークン
- `$KUBECTL get secret` の出力。`-o yaml` / `-o json` はもちろん、`describe` も
  含めて実行しない。値を見る必要がある場面はこのスキルには存在しない
- 環境変数の一覧 (`env` / `printenv`)。上記が全部載る

実務上つまずきやすいところ:

- **URL を貼るときはクエリ文字列を落とす。** 署名付き URL には有効期限つきの
  トークンがクエリ文字列に入る。`?` 以降を切ってから貼るか、貼れないなら貼らない。
- **エラーメッセージをそのまま転記しない。** 接続失敗の文面には接続文字列が丸ごと
  含まれることがある。ホスト名とエラーの種別まで書き、残りは落とす。
- **ログの引用は必要な行だけにする。** `--tail` で範囲を絞り、目で確認してから貼る。

判断に迷ったら載せない。詳細が要るなら、レポート URL やワークスペースへの接続先を
案内して、本人に見に行ってもらう。
