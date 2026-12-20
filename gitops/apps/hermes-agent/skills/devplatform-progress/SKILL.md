---
name: devplatform-progress
description: 処理中の開発依頼の進捗を実行セッションと仕様成果物から判定し、停滞を検知して依頼単位の状態を TaskRequest へ記録する。依頼を送出したあとの追跡と、状態の照会に使う。
version: 1.0.0
metadata:
  hermes:
    category: devplatform
    tags:
      - kubernetes
      - workspace
      - progress
---

# 進捗の集約と停滞の検知

依頼を実行セッションへ送出したあと、処理が進んでいるかを見る。到達手順は
`devplatform-session` スキル、ワークスペースの読み方は `devplatform-workspace`
スキルにある。

## 進捗の情報源は 2 つだけ

1. **実行セッションの出力** — `GET /output`。前回の `chunks[].seq` を `since` に渡すと
   続きだけが返る。取りこぼしも重複も出ない。
2. **リポジトリ上の仕様成果物** — `.kiro/specs/<feature>/` の `requirements.md` /
   `design.md` / `tasks.md`。`SpecDriven` の依頼では `tasks.md` のチェックボックスが
   `- [ ]` から `- [x]` へ変わる数が進捗そのものになる。

```sh
ws() { $KUBECTL -n "$NS" exec "$POD" -c workspace -- "$@"; }
ws curl -sS "http://localhost:8787/output?since=$SINCE"
ws sh -c 'grep -c "^- \[x\]" /workspace/.kiro/specs/*/tasks.md'
```

作業ディレクトリの実パスはワークスペースごとに違う。`GET /changed-files` が返すパスから
辿るか、`ws pwd` で確認する。

## ターンの完了は実行記録から判定する

```sh
ws curl -sS http://localhost:8787/turn
```

返る `kind` は次の 5 値。

- `Idle` — 走っていない
- `Running` — モデルが応答を生成中
- `AwaitingTool` — ツール実行の完了待ち
- `Completed` — ターンが終わった (`endedAt` が入る)
- `Failed` — 失敗した (`errorKind` に API 側の種別、`detail` に文面)

**画面表示の走査でターンの完了を判断してはならない。** `GET /output` の本文から
「完了」「done」のような文字列を探す、プロンプトが戻ったように見えるかを見る、といった
判定をしない。表示は装飾やツール出力で容易に変わり、`Completed` と `AwaitingTool` を
取り違える。`GET /turn` は Claude Code が書く構造化された実行記録から導かれており、
この 2 つを区別できる唯一の情報源である。

`GET /output` を読むのは、何が起きたかを人へ伝えるためであって、状態を決めるためでは
ない。

## 停滞の判定

閾値は 2 つ。

- **ターンの停滞: 15 分。** `kind` が `Running` または `AwaitingTool` のまま、`startedAt`
  から 15 分を超えて `Completed` にも `Failed` にもならない状態。ツール実行を含むターンの
  実測上限を超える値として決めてある。
- **依頼の停滞: 2 時間。** 依頼を送出してから、あるいは直近の進捗から 2 時間を超えて
  `tasks.md` のチェックボックスも `chunks[].seq` も動かない状態。セルフヒーリングの
  反復を含めた上での上限。

ターンが停滞したら、原因を判別してから通知する。次の順に見る。

1. `GET /turn` の `kind` と `errorKind` — `Failed` なら API 側の種別 (`rate_limit_error`、
   `authentication_error` など) がそのまま原因になる。
2. `GET /clients` — `writable: true` のクライアントが居れば停滞ではなく人手介入。
   状態を `HumanIntervention` にして通知しない。
3. Pod のログ — `$KUBECTL -n "$NS" logs "$POD" -c workspace --tail=200`。プロセスが
   落ちている場合はここに出る。
4. `Workspace` の `status.conditions` — 付帯リソース側の障害はここに出る。

依頼が停滞したときは、状態を `Failed` にはせず停滞として記録し、`devplatform-notify`
スキルで要求元へ知らせる。通知の文面はそちらが決める。ここで文面を組み立てない。

## 依頼単位の状態は TaskRequest に持つ

依頼の状態は `TaskRequest` の `status.phase` に置く。Hermes 側に別の状態ストアを作らない。
再起動をまたいで残り、`$KUBECTL` で照会できることが要件そのものである。

| 依頼の状態 | `status.phase` |
|---|---|
| 待機中 | `Pending` |
| 実行中 | `Running` |
| 検証中 | `Verifying` |
| 人手介入中 | `HumanIntervention` |
| 完了 | `Completed` |
| 失敗 | `Failed` |

`Pending` から `Running` への遷移は制御プレーンのタスクキューが書く。**こちらから
`Running` を書かない。** 枠が空くまで `Pending` に留め置くのはキューの役目で、横から
書き換えると同時実行数の上限が壊れる。それ以降の遷移 (`Verifying` /
`HumanIntervention` / `Completed` / `Failed`) はこちらが書く。

```sh
$KUBECTL -n "$NS" patch taskrequest "$TASK" --subresource=status --type merge \
  -p '{"status":{"phase":"Verifying"}}'
```

照会:

```sh
$KUBECTL -n "$NS" get taskrequests
$KUBECTL -n "$NS" get taskrequest "$TASK" -o jsonpath='{.status.phase}'
```

`Pending` のまま進まない理由は `status.conditions` の `Dispatched` に出る。枠待ちなのか
ワークスペースがまだ `Ready` でないのかはここで分かる。
