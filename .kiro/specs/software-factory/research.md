# ギャップ分析: software-factory

対象は `requirements.md`（要件 1 本・受入基準 9 件、未承認）。最終的な方式の決定は設計段階で行う。

## 1. 要件と資産の対応

凡例: **Missing** = 資産が無い、**Constraint** = 既存の構造が制約になる。

| 要件 | 既存資産 | ギャップ |
|---|---|---|
| 1.1 即応答と非同期 | なし | **Missing** |
| 1.2 チケットと状態 | devplatform の TaskRequest（k3s 内） | **Missing**: VCS 上のチケット形式 |
| 1.3 仕様化工程と省略条件 | `.kiro/` の spec 駆動、`.claude/commands/kiro/` | **Missing**: 承認の門と省略条件の列挙 |
| 1.4 worktree と検証の門 | CI（`ci.yml`） | **Missing**: サンドボックス内で検証を走らせる仕組み |
| 1.5 差分で取り込み | — | `agent-sandbox-node` の 3.3 と同じ |
| 1.6 仕掛かり数の上限とキュー | devplatform の利用枠判定（k3s 内） | **Missing** |
| 1.7 工程ごとの上限 | — | `agent-sandbox-node` の 4.3 と同じ |
| 1.8 通知（既存経路） | `systemd_failure_notify`（Discord webhook） | **Constraint**: 通知経路が未確定。`backup-durability-and-alerting` の 4.4 と完了通知の性質が合うか要確認 |
| 1.9 振り分け | Hermes の `devplatform-dispatch` | **Missing**: エージェント非依存の振り分け規則 |

## 2. 実装方式の選択肢

- **Hermes のスキルを拡張する**: ディスパッチ先にサンドボックスを加える。変更は小さいが、Hermes を k3s に残すとライン全体が k3s に依存し、エージェント非依存（要件 1.9）に反する。
- **サンドボックス内に新設する**: チケットは git 上のファイル、worktree、検証、通知をサンドボックスで完結させる。devplatform と機能が重なる部分（TaskRequest、利用枠判定、ディスパッチ）を二重に持つ。

規模は L、リスクは High（試算上の目安）。状態機械と工程ごとの上限が新規になる。

## 3. 設計段階で要調査の項目

1. 通知経路を `backup-durability-and-alerting` の定める単一の経路に揃えたとき、ラインの完了・レビュー待ちの通知（要件 1.8）が同要件 4.4（対話的な連絡手段への逐次送信を用いない）と両立するか。
2. devplatform を使い続けるか、このラインで置き換えるか。TaskRequest・利用枠判定・ディスパッチが要件 1.2・1.6・1.9 と重なる。
