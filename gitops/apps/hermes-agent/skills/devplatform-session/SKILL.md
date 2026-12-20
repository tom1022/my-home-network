---
name: devplatform-session
description: ワークスペース内の実行セッションへ入力を送るときの、接続状態の確認と開発者への譲り方を定める。セッションへ何かを送ろうとするときは必ずこのスキルの手順に従う。
version: 1.0.0
metadata:
  hermes:
    category: devplatform
    tags:
      - kubernetes
      - workspace
      - claude-code
---

# 実行セッションへの到達と書き込みの譲り方

セッションへの到達手段そのもの (Pod の引き方、`curl` の叩き方、エンドポイントの一覧) は
`devplatform-workspace` スキルにある。ここでは**入力を送ってよいかの判断**だけを定める。

## やってはいけないこと

- **Claude Code をこのコンテナの中で実行しない。** Claude Code はワークスペースの中で
  動いている。手元で `claude` を起動する、依頼をこのコンテナで処理して結果だけ送る、
  といったことをしない。到達は必ず `$KUBECTL exec` で、実行はワークスペースの中で起きる。
- 読み書き可能な開発者クライアントが接続している間に入力を送らない。割り込みになる。
- 拒否されたときに別の経路 (tmux へ直接、SSH、別の資格情報) を探さない。

## 送出の手順

### 1. 接続状態を確認する

送る前に必ず確認する。

```sh
NS="$DEVPLATFORM_WORKSPACE_NAMESPACE"
POD=$($KUBECTL -n "$NS" get pod -l devplatform.fickledev.com/workspace="$NAME" -o name | head -n 1)
$KUBECTL -n "$NS" exec "$POD" -c workspace -- curl -sS http://localhost:8787/clients
```

`writable: true` のクライアントが 1 つでもあれば送らない。待機へ入る。

### 2. 送る

```sh
$KUBECTL -n "$NS" exec "$POD" -c workspace -- curl -sS -w '%{http_code}' \
  -X POST -H 'Content-Type: application/json' \
  --data "$(jq -n --arg t "$TEXT" '{text:$t}')" \
  http://localhost:8787/input
```

成功は本文の無い `204`。

### 3. 拒否されたときの扱い

こちらの事前確認は目安にすぎない。確認してから送るまでの間に開発者が接続することがあり、
**実際の強制点は Session Supervisor 側にある。** `POST /input` の応答を必ず見る。

- `409` + `{"kind":"WritableClientPresent","clientId":...}` — 開発者が読み書きで接続中。
  待機へ入る。
- `409` + `{"kind":"SessionNotRunning"}` — セッションが動いていない。`Workspace` の
  `status.phase` が `Ready` かを確認する。`Suspended` なら再開してから送り直す。
- `500` + `{"kind":"InputRejected"}` — 送出そのものが失敗した。1 度だけ送り直し、
  それでも失敗するなら Pod のログを見て原因を報告する。

## 開発者が接続している間の待機

`WritableClientPresent` を受けたら、次を行う。

1. 進行中の `TaskRequest` の `status.phase` を `HumanIntervention` にする。開発者が
   操作を引き継いだという記録であり、この間の停滞を停滞として数えないための印でもある。

   ```sh
   $KUBECTL -n "$NS" patch taskrequest "$TASK" --subresource=status --type merge \
     -p '{"status":{"phase":"HumanIntervention"}}'
   ```

2. **30 秒間隔**で `GET /clients` を見る。開発者の作業は数分から数十分続くので、これより
   短い間隔で叩いても `kubectl exec` の回数が増えるだけで何も早くならない。
3. `writable: true` が居なくなったら、`status.phase` を `Running` に戻し、送れなかった
   入力をそのまま送る。文面を作り直さない。
4. 待機が 2 時間を超えたら、依頼の停滞として `devplatform-progress` スキルの扱いへ回す。
   開発者が引き継いだまま戻ってこないケースと、本当に止まっているケースを、こちらで
   区別しない。

待機中に依頼をキャンセルしない。開発者がセッションを握っているだけで、作業自体は
生きている。
