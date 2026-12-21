# Requirements Document

## Project Description (Input)

依頼の投入から仕様化、実装、検証、レビュー、通知までを1本のラインとして回す Software Factory を、`agent-sandbox-node` が用意するサンドボックスの上に作る。短い指示で仕事を投げても、品質の門を通った成果物だけが手元に戻ってくる状態にする。

## Boundary Context

- **In scope**: 依頼の受付とチケット化、仕様化、実装と検証、レビュー、通知、仕掛かり数とキュー、エージェントへの振り分け
- **Out of scope**: サンドボックス自体の構成・隔離・到達手段・常駐実行（spec `agent-sandbox-node` が扱う）
- **Adjacent expectations**: `agent-sandbox-node` のサンドボックスが稼働していることを前提にする

## Requirements

### Requirement 1: Software Factory としての生産ライン

**Objective:** As an 運用者, I want 依頼の投入から仕様化、実装、検証、レビュー、通知までを1本のラインとして回したい, so that 短い指示で仕事を投げても、品質の門を通った成果物だけが手元に戻ってくる

#### Acceptance Criteria

1. The ライン shall 依頼を受け付けたら即座に応答を返し、作業は非同期で進める。依頼の投入側を作業の完了まで待たせない。
2. The ライン shall 投入された依頼をチケット化し、状態（受付、仕様化、実装、検証、レビュー待ち、完了、停止）を保持する。状態はバージョン管理下か宣言として保持し、エージェントが交代しても追跡できる。
3. The ライン shall 実装の前に依頼を仕様に落とす工程を持つ。仕様の形式は既存の spec 駆動のやり方（requirements、design、tasks）に合わせ、仕様が承認されるまで実装へ進めない。ただし、影響範囲の小さい依頼は仕様化を省略できる条件を列挙する。
4. The ライン shall 実装を作業単位ごとに分離された作業領域（worktree 等）で行い、検証（テスト、CI、lint 等）を通らない成果物をレビュー待ちへ進めない。
5. The 運用者 shall レビュー待ちの成果物を差分で確認し、取り込むか捨てるかを決められる。取り込みは運用者の操作を経る。介入手段は `agent-sandbox-node` の Requirement 3 に従う。
6. The ライン shall 仕掛かり数の上限を持つ。上限はサンドボックスに割り当てた資源から定め、上限を超えた依頼はキューで待たせる。キューには優先順位を持たせられる。
7. The ライン shall 工程ごとに時間と予算の上限を持ち、上限に達したら停止して運用者へ知らせる。`agent-sandbox-node` の Requirement 4 の上限と整合させる。
8. The ライン shall 完了、停止、レビュー待ちを運用者へ知らせる。通知は既存の通知経路を用いる。
9. The ライン shall 実装作業の依頼をどのエージェントへ渡すかの規則を定める。振り分け先は Muse、Hermes、Claude Code 等のいずれでもよく、特定のエージェントに依存しない。`agent-sandbox-node` の Requirement 5 と整合させる。
