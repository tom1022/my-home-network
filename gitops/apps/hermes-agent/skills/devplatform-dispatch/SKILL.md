---
name: devplatform-dispatch
description: 自然言語の開発依頼から対象リポジトリ・対象ブランチ・作業の種別を決め、ワークスペースを払い出して依頼を実行セッションへ引き渡す。「〜を作って」「〜を直して」のような開発依頼を受け取ったときに使う。
version: 1.0.0
metadata:
  hermes:
    category: devplatform
    tags:
      - kubernetes
      - workspace
      - dispatch
---

# 開発依頼の振り分け

開発依頼を受け取ったら、対象を決めて判別し、ワークスペースを払い出して依頼をそのまま
実行セッションへ渡す。実際の実装は渡した先の Claude Code が行う。

ワークスペースの操作手順そのものは `devplatform-workspace` スキルにある。ここでは
「何を渡すか」だけを決める。

## やってはいけないこと

- **依頼を個々の実装タスクへ分解しない。** タスクへの分解は、渡した先の Claude Code が
  リポジトリの中身を見ながら行う。こちらは何がしたいかを決め、渡す先を用意するだけ。
  「まずファイル A を直して、次にテストを足して」のような手順書を作って送らない。
- 実装内容そのものを決めない。設計判断・ファイル選択・修正方針を先回りして指示しない。
- 依頼の文面を要約したり言い換えたりして渡さない。判別結果を添えて**原文のまま**渡す。

## 手順 1: 対象リポジトリと対象ブランチを決める

リポジトリ:

1. 依頼文にリポジトリ名が明示されていればそれを使う。
2. 明示が無ければ、直前までの会話で扱っていたリポジトリを使う。
3. どちらも無ければ、対象を依頼元へ聞き返す。推測で選ばない。

ブランチ:

1. 依頼文にブランチ名が明示されていればそれを使う。
2. 依頼が既存の作業の続きなら、`devplatform-workspace` の一覧で該当ブランチの
   ワークスペースが既にあるか調べ、あればそれを使う。
3. 新しい作業なら、依頼内容から短いブランチ名を作る。英小文字・数字・ハイフンのみで、
   `feat/`・`fix/`・`docs/` のいずれかを前置きする。分岐元は既定ブランチ (`main`) を
   `baseBranch` に指定する。

`Workspace` の `metadata.name` は DNS ラベルなので、ブランチ名の `/` を `-` に置き換えた
ものを使う。

## 手順 2: 作業の種別を判別する

`SpecDriven` (仕様駆動ワークフローを要する) か `DirectFix` (直接実装できる軽微な変更) の
2 値で判別する。この 2 つ以外の値を使わない。

`SpecDriven` にするもの:

- 新機能の追加、既存機能の作り直し
- 外部から見えるインターフェース (API・CLI・スキーマ・設定ファイルの形) が変わる
- データモデルの変更やマイグレーションを伴う
- 複数のコンポーネントにまたがる
- 「どうあるべきか」が依頼文から一意に決まらず、要件の確定が先に要る

`DirectFix` にするもの:

- 既存の振る舞いを変えない修正 (typo、書式、コメント、リンク切れ)
- 再現手順がはっきりしている単一箇所のバグ修正
- 設定値・バージョン・依存の更新
- 失敗している既存テストを通す修正

**迷ったら `SpecDriven`。** 仕様駆動で始めたものを途中で直接実装へ落とすのは容易だが、
逆は要件の取りこぼしとしてしか現れず、実装が一巡してから気づくことになる。

## 手順 3: ワークスペースの払い出しを要求する

`devplatform-workspace` スキルの手順で `Workspace` を作る。既に同じブランチの
ワークスペースがあるときは作り直さない。

```sh
NS="$DEVPLATFORM_WORKSPACE_NAMESPACE"
cat <<EOF | $KUBECTL -n "$NS" apply -f -
apiVersion: devplatform.fickledev.com/v1alpha1
kind: Workspace
metadata:
  name: $NAME
spec:
  repository: $REPO
  branch: $BRANCH
  baseBranch: main
  templateRef: default
EOF
```

`status.phase` が `Ready` になるまで待つ。

```sh
$KUBECTL -n "$NS" wait --for=jsonpath='{.status.phase}'=Ready \
  workspace/"$NAME" --timeout=300s
```

`Ready` にならないときは `status.conditions` を読む。リソース待ちで保留されている場合は
そのまま待てばよく、`Failed` なら理由を依頼元へ伝えて止まる。払い出しは 180 秒以内に
終わる設計なので、`--timeout` はその倍を上限にしてある。

## 手順 4: 依頼を `TaskRequest` として投入する

送出の前に依頼を `TaskRequest` にする。この名前が以降の通知すべてに載るタスク識別子に
なり、状態の置き場 (`devplatform-progress`) と停止理由の読み出し先
(`devplatform-notify`) もこの 1 つのオブジェクトになる。

```sh
cat <<EOF | $KUBECTL -n "$NS" apply -f -
apiVersion: devplatform.fickledev.com/v1alpha1
kind: TaskRequest
metadata:
  name: $TASK
spec:
  workspaceRef: $NAME
EOF
```

`status.phase` が `Running` になるまで待つ。

```sh
$KUBECTL -n "$NS" wait --for=jsonpath='{.status.phase}'=Running \
  taskrequest/"$TASK" --timeout=600s
```

**`Running` を待たずにセッションへ送らない。** Claude Code の同時実行数の上限を持って
いるのは制御プレーンのタスクキューだけで、`Running` はキューが枠を割り当てた合図で
ある。直接送ると上限を素通りし、走っているタスクの数がキューの数え方と食い違う。

待っている間に進まないときは `status.conditions` の `Dispatched` を読む。
`ConcurrencyLimit` と `WorkspaceNotReady` は待てばよく、`QuotaExhausted` と
`AuthError` は停止なので `devplatform-notify` スキルで知らせる。

## 手順 5: 依頼を実行セッションへ送出する

送出先はワークスペース内のセッションの `POST /input`。到達と拒否の扱いは
`devplatform-session` スキルに従う。送出前の接続状態の確認を飛ばさない。

送る本文は、判別結果を 1 行目に置き、依頼の原文を続ける。

- `SpecDriven` のとき: 仕様駆動ワークフローで進めるよう伝え、`/kiro:spec-init` から
  始めるよう書く。どんな仕様にするかはこちらで決めない。
- `DirectFix` のとき: 仕様を作らず直接実装してよいと伝える。

```
種別: SpecDriven
以下の依頼に着手してください。仕様駆動ワークフローで進め、/kiro:spec-init から
始めてください。タスクへの分解はあなたが行ってください。

<依頼の原文をそのまま>
```

送出したら、以降の進捗の追跡は `devplatform-progress` スキルへ引き継ぐ。
