#!/usr/bin/env bash
# 依頼の受付から統合・破棄候補の通知までを一続きに辿り、段階と段階の接点が
# 両側で噛み合っているかを見る (9.6, 12.4, 12.5, 20.6, 20.9)。
#
# 各スキル単体の検証は dispatch.sh / delivery.sh / recovery.sh にある。ここが見るのは
# その間、つまり「前の段階が残す成果物を、次の段階が実際に読める形で置いているか」で、
# 受け手のスキル本文だけでなく、その成果物を作る側 (制御プレーン / Supervisor の実装、
# CRD スキーマ) を突き合わせる。片側だけを直すと経路が黙って切れるため。
set -uo pipefail

tests_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$tests_dir/../../.." && pwd)"

fail=0
check() { # check <説明> <期待値> <実際値>
  if [ "$2" != "$3" ]; then
    echo "$1: 期待 '$2' 実際 '$3'"
    fail=1
  fi
}

skill_md() { # skill_md <スキル名>
  yq -s -r \
    ".[] | select(.kind==\"ConfigMap\") | select(.metadata.name==\"hermes-agent-skill-$1\") | .data[\"SKILL.md\"] // empty" \
    "$RENDERED"
}

has() { # has <ファイル> <探す文字列>
  if grep -qF -- "$2" "$1"; then echo true; else echo false; fi
}

src_has() { # src_has <リポジトリ相対パス> <探す文字列>
  if grep -qrF -- "$2" "$repo_root/$1"; then echo true; else echo false; fi
}

first_line() { # first_line <ファイル> <探す文字列> — 見つからなければ 0
  grep -nF -- "$2" "$1" | head -1 | cut -d: -f1 | grep -E '^[0-9]+$' || echo 0
}

before() { # before <ファイル> <先に来る文字列> <後に来る文字列>
  a="$(first_line "$1" "$2")"
  b="$(first_line "$1" "$3")"
  if [ "$a" -gt 0 ] && [ "$b" -gt 0 ] && [ "$a" -lt "$b" ]; then echo true; else echo false; fi
}

declare -A body
for skill in devplatform-dispatch devplatform-session devplatform-progress \
  devplatform-notify devplatform-git devplatform-workspace devplatform-recovery; do
  f="$(mktemp)"
  skill_md "$skill" >"$f"
  body[$skill]="$f"
done
trap 'rm -f "${body[@]}"' EXIT

dispatch="${body[devplatform-dispatch]}"
session="${body[devplatform-session]}"
progress="${body[devplatform-progress]}"
notify="${body[devplatform-notify]}"
git_skill="${body[devplatform-git]}"

crd_ws="apps/devplatform/templates/crd-workspace.yaml"
crd_task="apps/devplatform/templates/crd-taskrequest.yaml"
ctrl_api="apps/devplatform/controller/api/v1alpha1"
sup="apps/devplatform/supervisor"

# --- 1. 依頼の受付 → ワークスペースの払い出し → 枠取り ---
# 依頼が載る器は Workspace と TaskRequest の 2 つ。書き込む側 (スキル) の綴りが
# CRD スキーマと食い違うと apply が黙って落ちる。
for field in repository branch baseBranch templateRef; do
  check "依頼が指定する $field を Workspace CRD が受ける" "true" "$(src_has "$crd_ws" "$field:")"
done
check "依頼ごとに TaskRequest を作る" "true" "$(has "$dispatch" "kind: TaskRequest")"
check "TaskRequest が指す workspaceRef を CRD が受ける" "true" "$(src_has "$crd_task" "workspaceRef:")"
# 通知はすべてタスク識別子を伴う (12.4/12.5)。器が無ければ識別子も無い。
check "TaskRequest がタスク識別子の出どころ" "true" "$(has "$notify" "TaskRequest")"

# Ready を書くのは Workspace Reconciler、Pending → Running を書くのはタスクキュー。
check "Ready は制御プレーンが書く" "true" "$(src_has "$ctrl_api/workspace_types.go" 'WorkspacePhaseReady        WorkspacePhase = "Ready"')"
check "Running はタスクキューが書く" "true" "$(src_has "apps/devplatform/controller/internal/controller/taskqueue.go" "TaskPhaseRunning")"
check "こちらから Running を書かない" "true" "$(has "$progress" '`Running` を書かない')"
# 枠を取らずに送ると同時実行数の上限を素通りする (7.1/7.2)。
check "送出は枠の確保より後" "true" "$(before "$dispatch" "Running" "/input")"

# --- 2. 送出 → 実装 ---
check "送出先 POST /input が実在する" "true" "$(src_has "$sup/internal/session/http.go" "POST /input")"
check "接続確認の GET /clients が実在する" "true" "$(src_has "$sup/internal/session/http.go" "GET /clients")"
check "待機の合図 WritableClientPresent が実在する" "true" "$(src_has "$sup/internal/session" "WritableClientPresent")"
check "409 を返す側が実在する" "true" "$(src_has "$sup/internal/session" "StatusConflict")"

# --- 3. 実装 → テスト。人手を挟まずに始まる (9.1) ---
check "ターン完了は GET /turn から" "true" "$(src_has "$sup/internal/session/http.go" "GET /turn")"
check "テストはターン完了を自分で拾って始まる" "true" "$(src_has "$sup/cmd/supervisor/main.go" ".Watch(")"
# 押し出し通知は無効なので、記録が残る場所そのものが接点になる。
check "実行記録の置き場が /workspace" "true" "$(src_has "$sup/cmd/supervisor/main.go" 'defaultMountRoot = "/workspace"')"
check "実行記録の置き場が testruns" "true" "$(src_has "$sup/cmd/supervisor/main.go" 'testArtifactDir = "testruns"')"
check "実行記録の名前が result.json" "true" "$(src_has "$sup/internal/testrun/heal.go" 'resultFile = "result.json"')"
check "通知はその置き場を読む" "true" "$(has "$notify" "/workspace/testruns/*/result.json")"
for field in passed attempt failures testName category; do
  check "テスト結果の $field を実行記録が持つ (12.4)" "true" "$(src_has "$sup/internal/testrun/runner.go" "json:\"$field\"")"
  check "テスト完了通知が $field を読む (12.4)" "true" "$(has "$notify" "$field")"
done

# --- 4. セルフヒーリング上限 → 最終的な失敗の通知 (9.6, 12.5) ---
max_attempts="$(sed -n 's/^const MaxHealingAttempts = \([0-9]*\).*/\1/p' "$repo_root/$sup/internal/testrun/heal.go")"
check "D-3 の上限を実装から読めた" "true" "$([ -n "$max_attempts" ] && echo true || echo false)"
check "上限に達したら通知する" "true" "$(src_has "$sup/internal/testrun/heal.go" "l.Notify(EventSelfHealingExhausted")"
check "通知が上限の回数を実装と揃える" "true" "$(has "$notify" "$max_attempts 回")"
# 最初の 1 回は修正の試行ではないので、打ち切り時の attempt は上限 + 1 になる。
# ここがずれると 1 回早く「もう直らない」と通知してしまう。
exhausted_attempt='`attempt` が '"$((max_attempts + 1))"
check "打ち切りの判定が最終 attempt と一致する" "true" "$(has "$notify" "$exhausted_attempt")"

# --- 5. 検証済み → push → Pull Request の作成 (20.6) ---
check "検証済みの記録先が両側で一致する" "true" \
  "$([ "$(has "$progress" "Verifying")" = true ] && has "$git_skill" "Verifying")"
check "PR 作成までの各段階が人の承認を待たない" "true" \
  "$(grep -lF "承認" "$dispatch" "$session" "$progress" "$notify" >/dev/null 2>&1 && echo false || echo true)"
check "PR の作成は承認の確認より先" "true" "$(before "$git_skill" "/pulls" "APPROVED")"

# --- 6. 承認 → 統合 → 破棄候補の通知 (20.7-20.9) ---
check "統合は承認の確認より後" "true" "$(before "$git_skill" "APPROVED" "/merge")"
check "破棄候補は統合の後に知らせる" "true" "$(before "$git_skill" "/merge" "破棄候補")"
check "DestroyCandidate を書くのは Lifecycle Manager" "true" \
  "$(src_has "apps/devplatform/controller/internal/controller/lifecycle.go" 'conditionDestroyCandidate = "DestroyCandidate"')"

# --- 7. 各段階の通知が同じ出口を通り、秘匿情報を運ばない (12.7) ---
for skill in devplatform-progress devplatform-recovery devplatform-git; do
  check "$skill の通知が devplatform-notify を通る" "true" "$(has "${body[$skill]}" "devplatform-notify")"
done
# 禁止を書いてあるのは notify だけなので、他のスキルに現れたら実行手順として現れている。
for forbidden in "get secret" "printenv" "cat /var/run/secrets"; do
  for skill in devplatform-dispatch devplatform-session devplatform-progress \
    devplatform-git devplatform-workspace devplatform-recovery; do
    check "$skill が $forbidden を使わない (12.7)" "false" "$(has "${body[$skill]}" "$forbidden")"
  done
done

exit "$fail"
