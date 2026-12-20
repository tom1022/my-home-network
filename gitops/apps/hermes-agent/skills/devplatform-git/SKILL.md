---
name: devplatform-git
description: 検証済みの依頼について作業ブランチを push し、統合を求める Pull Request を作成して承認を待ち、承認されたものだけを統合する。依頼が完了したあとの締めくくりに使う。
version: 1.0.0
metadata:
  hermes:
    category: devplatform
    tags:
      - git
      - gitea
      - pull-request
      - workspace
---

# 変更の確定と統合の承認

依頼の処理が検証済みとして終わったあと、作業ブランチをリモートへ出し、統合の可否を
人に決めてもらう。ワークスペースの操作方法は `devplatform-workspace` スキル、依頼の
状態の読み方は `devplatform-progress` スキルにある。

```sh
NS="$DEVPLATFORM_WORKSPACE_NAMESPACE"
ws() { $KUBECTL -n "$NS" exec "$POD" -c workspace -- "$@"; }
```

## 始める条件

テストが通り、依頼が検証済みになっていること。`devplatform-progress` の手順で
`TaskRequest` の `status.phase` が `Verifying` を抜けて完了に向かえる状態を確かめてから
始める。テストが失敗したまま push しない。

## 1. push はワークスペースの中で行う

```sh
ws git -C /workspace/repo push origin HEAD
```

**こちらから直接 push しない。** Git の書き込み資格情報を持っているのはワークスペース
だけで、しかもそれは自分の作業ブランチにしか届かないよう払い出されている。手元に別の
資格情報を用意して push すると、その制限の外へ出てしまう。

やってはいけないこと:

- **force push を行わない。** `--force` も `--force-with-lease` も使わない。リモートが
  すでに持っているコミットを落とす操作は、ワークスペース側の pre-push フックが拒否する。
- **`--no-verify` を付けない。** そのフックを迂回する唯一の手段がこれである。付けた
  時点で force push の防御が無くなる。
- ブランチの削除 (`push --delete`) を行わない。
- 既定ブランチへ直接 push しない。資格情報の側でも拒否されるが、試みること自体をしない。

push が拒否されたときは、原因を読んでそのまま通知する。迂回策を探さない。

## 2. Pull Request を作成する

PR の作成は Gitea の API で行う。ワークスペースの資格情報はリポジトリのブランチにしか
届かないため、この操作だけはこちら側のトークン (`$GITEA_TOKEN`) を使う。

```sh
curl -sS -X POST \
  -H "Authorization: token $GITEA_TOKEN" \
  -H "Content-Type: application/json" \
  "$GITEA_BASE_URL/api/v1/repos/$OWNER/$REPO/pulls" \
  -d "$(jq -n --arg head "$BRANCH" --arg base "$BASE" --arg title "$TITLE" --arg body "$BODY" \
        '{head:$head, base:$base, title:$title, body:$body}')"
```

`$BASE` は依頼のベースブランチ。`Workspace` の `spec.baseBranch` にあり、省略されて
いればリポジトリの既定ブランチになる。

応答の `number` が PR 番号、`html_url` が人が開く URL になる。この 2 つを控える。

作成したら `devplatform-notify` スキルで、PR の URL と変更概要を添えて承認を求める。
文面はそちらの規約に従う。ここで通知の文面を組み立てない。

## 3. 承認は Gitea のレビューだけを見る

**チャットでの「OK」を承認として扱わない。** チャットの発言は自然文で、条件付きの
同意や別の話題への相槌を承認と読み違える余地がある。既定ブランチへの統合は取り消しの
利かない操作なので、判定は明示的で後から辿れる形に限る。

```sh
curl -sS -H "Authorization: token $GITEA_TOKEN" \
  "$GITEA_BASE_URL/api/v1/repos/$OWNER/$REPO/pulls/$NUMBER/reviews" |
  jq -r '.[] | select(.state=="APPROVED") | "\(.user.login)\t\(.submitted_at)"'
```

`state` が `APPROVED` のレビューが 1 件以上あることが承認の条件である。
`COMMENT` や `REQUEST_CHANGES` は承認ではない。

**開発者の明示的な承認を得ていない Pull Request を既定ブランチへ統合しない。**
これは判断の余地がある方針ではなく、守る対象そのものである。

- 承認が付かないまま時間が経った PR を、期限切れとして自動で統合しない。放置は承認では
  ない。催促するか、そのままにしておく。
- 「レビューが不要そうな小さい変更だから」といった理由で飛ばさない。変更の大きさは
  条件に入っていない。
- 自分でレビューを付けて自分で承認しない。

この確認はこちら側の手順であって、強制点ではない。リモート側のブランチ保護
(承認済みレビューを必須にする設定) が実際に統合を止める唯一の仕組みになる。手順の側が
壊れても既定ブランチが守られるよう、リモートにその設定を入れておく。

## 4. 承認されたら統合する

```sh
curl -sS -X POST \
  -H "Authorization: token $GITEA_TOKEN" \
  -H "Content-Type: application/json" \
  "$GITEA_BASE_URL/api/v1/repos/$OWNER/$REPO/pulls/$NUMBER/merge" \
  -d '{"Do":"merge"}'
```

統合できたら依頼を完了として記録する (`TaskRequest` の `status.phase` を `Completed`)。
統合が競合などで失敗したら `Failed` にはせず、理由を通知して人の判断を待つ。

## 5. PR が閉じたらワークスペースを破棄候補として知らせる

PR が統合されたか却下された (`state` が `closed` で `merged` が false) 時点で、その
ブランチのワークスペースは役目を終えている。

```sh
curl -sS -H "Authorization: token $GITEA_TOKEN" \
  "$GITEA_BASE_URL/api/v1/repos/$OWNER/$REPO/pulls/$NUMBER" |
  jq -r '"\(.state)\t\(.merged)"'
```

`devplatform-notify` スキルで、対象のワークスペースを**破棄候補**として知らせる。
知らせるだけで、こちらからは破棄しない。破棄は明示的な要求があったときにだけ行う
操作で、作業ディレクトリの中身は戻せない。

**`Workspace` の `status` に `DestroyCandidate` 条件を書かない。** この条件は制御プレーンの
Lifecycle Manager が、中断状態が保持期間を超えたときに書くものである。`status` の
書き手は制御プレーン 1 つに保たれており、こちらから書くと同じ条件を 2 箇所が別々の
理由で立てることになる。読むのは構わない。

## 使うトークンについて

`$GITEA_TOKEN` は PR の作成・参照・統合のためだけのものである。Git の push には使わない
(それはワークスペースの資格情報の仕事)。このトークンで基盤の構成を管理するリポジトリ
(`gitops-apps`) を書き換えない。
