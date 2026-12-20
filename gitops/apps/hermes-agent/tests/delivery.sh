#!/usr/bin/env bash
# 結果通知と Git 完了処理 (12.3-12.7, 14.6, 20.5-20.9) の検証。
# 通知は文面が要件なのではなく「何を情報源にし、何を載せないか」が要件なので、
# 外部契約 (URL のフィールド名・状態の読み出し先・禁止事項) の一致だけを見る。
set -uo pipefail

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

frontmatter() { # 標準入力の SKILL.md から先頭の YAML frontmatter だけを取り出す
  awk 'NR==1 && $0=="---" {inside=1; next} inside && $0=="---" {exit} inside {print}'
}

has() { # has <スキル本文のファイル> <探す文字列>
  if grep -qF -- "$2" "$1"; then echo true; else echo false; fi
}

ctr='.[] | select(.kind=="StatefulSet") | .spec.template.spec.containers[0]'

for skill in devplatform-notify devplatform-git; do
  body="$(mktemp)"
  skill_md "$skill" >"$body"

  check "$skill の ConfigMap がある" "true" \
    "$([ -s "$body" ] && echo true || echo false)"
  check "$skill を read-only でマウント" "true" \
    "$(yq -s -r "$ctr | .volumeMounts[] | select(.mountPath==\"/opt/skills/devplatform/$skill\") | .readOnly == true" "$RENDERED")"

  fm="$(mktemp)"
  frontmatter <"$body" >"$fm"
  check "$skill の frontmatter が妥当な YAML" "true" \
    "$(yq -r '.name != null' "$fm" 2>/dev/null || echo invalid)"
  check "$skill の name がディレクトリ名と一致" "$skill" \
    "$(yq -r '.name // empty' "$fm" 2>/dev/null)"
  check "$skill に description がある" "true" \
    "$(yq -r '(.description // "") | length > 0' "$fm" 2>/dev/null || echo invalid)"
  rm -f "$fm"

  eval "body_$(echo "$skill" | tr '-' '_')=$body"
done

notify="$body_devplatform_notify"
git_skill="$body_devplatform_git"
trap 'rm -f "$notify" "$git_skill"' EXIT

# --- 9.4 結果通知 (12.3-12.7, 14.6) ---
# 差分の概要は Session Supervisor の実エンドポイントから取る (12.3)。
check "差分の情報源が /changed-files (12.3)" "true" "$(has "$notify" "/changed-files")"
# 3 URL は WorkspaceURLs の契約。1 つでも欠けるとテスト完了通知が要件を満たさない (12.4)。
for field in urls.preview urls.session urls.report; do
  check "テスト完了通知に $field (12.4)" "true" "$(has "$notify" "$field")"
done
# 失敗・停滞・セルフヒーリング上限の 3 つが揃って 12.5 になる。
check "セルフヒーリング上限を通知 (12.5)" "true" "$(has "$notify" "SelfHealingExhausted")"
check "D-3 の実値 3 回 (12.5)" "true" "$(has "$notify" "3 回")"
check "停滞を通知 (12.5)" "true" "$(has "$notify" "停滞")"
# 枠到達は制御プレーンが判別済みの状態を読む。文字列走査で判別し直さない (12.6/7.5)。
check "枠到達の判別結果を読む (12.6)" "true" "$(has "$notify" "QuotaExhausted")"
check "認証エラーを読む (12.6)" "true" "$(has "$notify" "AuthError")"
check "復帰見込みは resetsAt から (12.6)" "true" "$(has "$notify" "resetsAt")"
# 秘匿情報の禁止列挙 (12.7/14.6)。項目名ではなく「載せない対象」が挙がっているか。
check "秘匿情報の禁止がある (12.7)" "true" "$(has "$notify" "get secret")"
check "トークンを載せない (14.6)" "true" "$(has "$notify" "トークン")"
check "クエリ文字列の扱いに触れる (14.6)" "true" "$(has "$notify" "クエリ文字列")"
# 順序保証が無いため受信側の対応付けにタスク識別子が要る。
check "通知にタスク識別子を含める" "true" "$(has "$notify" "TaskRequest")"

# --- 9.10 Git 完了処理と統合の承認 (20.5-20.9) ---
check "push はワークスペース内で行う (20.5)" "true" "$(has "$git_skill" "exec")"
# 20.4 の pre-push フックを迂回させない。
check "force push の禁止 (20.4)" "true" "$(has "$git_skill" "force push")"
check "--no-verify の禁止 (20.4)" "true" "$(has "$git_skill" "--no-verify")"
check "PR を作成する (20.6)" "true" "$(has "$git_skill" "/api/v1/repos/")"
check "PR の URL を通知する (20.6)" "true" "$(has "$git_skill" "devplatform-notify")"
# 承認なしの統合を行わないことが要件そのもの (20.7)。
check "承認なしの統合を禁止 (20.7)" "true" "$(has "$git_skill" "承認を得ていない")"
check "放置された PR を自動統合しない (20.7)" "true" "$(has "$git_skill" "自動で統合しない")"
# 承認の判定はチャットの文面ではなく Gitea のレビューを正とする。
check "承認は Gitea のレビュー (20.7)" "true" "$(has "$git_skill" "APPROVED")"
check "統合の手順がある (20.8)" "true" "$(has "$git_skill" "merge")"
# 20.9 は Lifecycle Manager が持つ条件と二重実装しない。
check "破棄候補は通知に留める (20.9)" "true" "$(has "$git_skill" "破棄候補")"
check "DestroyCandidate を書かない (20.9)" "true" "$(has "$git_skill" "DestroyCandidate")"

# --- Gitea トークンの扱い ---
gitea_env='.[] | select(.kind=="StatefulSet") | .spec.template.spec.containers[0].env[] | select(.name=="GITEA_TOKEN")'
check "Gitea トークンは Secret 参照 (14.4)" "true" \
  "$(yq -s -r "$gitea_env | .valueFrom.secretKeyRef.name != null" "$RENDERED")"
check "Gitea トークンに平文の value を持たない (14.4)" "true" \
  "$(yq -s -r "$gitea_env | has(\"value\") | not" "$RENDERED")"
check "Gitea の同期定義がある (14.5)" "true" \
  "$(yq -s -r '[.[] | select(.kind=="InfisicalStaticSecret") | .spec.targets[].template.data | has("gitea-token")] | any' "$RENDERED")"
# ベース URL は秘匿情報ではないので平文でよいが、トークンと同じ Secret から来てはならない。
check "Gitea のベース URL が env にある" "true" \
  "$(yq -s -r '[.[] | select(.kind=="StatefulSet") | .spec.template.spec.containers[0].env[] | select(.name=="GITEA_BASE_URL")] | length > 0' "$RENDERED")"

exit "$fail"
